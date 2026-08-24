import 'package:flutter_test/flutter_test.dart';
import 'package:spendora/application/services/budget/account_balance_sync.dart';
import 'package:spendora/application/services/budget/transfer_linker.dart';
import 'package:spendora/data/models/transaction_model.dart';
import 'package:spendora/domain/entities/account.dart';
import 'package:spendora/domain/entities/transaction.dart';
import 'package:spendora/domain/enums/account_class.dart';
import 'package:spendora/domain/enums/account_type.dart';
import 'package:spendora/domain/enums/currency.dart';
import 'package:spendora/domain/enums/transaction_source.dart';
import 'package:spendora/domain/enums/transaction_status.dart';
import 'package:spendora/domain/enums/transaction_type.dart';
import 'package:spendora/domain/value_objects/entity_id.dart';
import 'package:spendora/domain/value_objects/money.dart';

/// One movement of money, described twice - once by the bank it left and once
/// by the bank it arrived at - and the rule that decides when two rows are
/// allowed to be called the same movement.
///
/// **What these tests prove:** that the two halves of a real inter-bank
/// transfer end up in one group and are counted once; and, for every condition
/// the rule turns on, that removing or loosening that condition makes a test
/// here fail. The second half is the point. A linker that links too eagerly
/// destroys a real transaction silently, so each rule below is paired with the
/// plausible-but-wrong predicate somebody might substitute for it, and a case
/// that separates the two.
///
/// The mutations these are written against, one per rule:
///
/// | rule | the wrong predicate it must survive |
/// |---|---|
/// | the receiving side is an *inflow* | "`signedAmount` is positive", which admits a neutral adjustment |
/// | the sending side is a *transfer* | "`isExpense`", which excludes `transfer` itself and admits an ordinary purchase |
/// | the two accounts differ | dropping the comparison, which folds a row into its own account |
/// | a named destination must agree | dropping the check, which links a CIB→QNB transfer to an arrival at a third bank |
/// | both accounts are owned | checking only one side |
/// | equal amount *and* currency | comparing minor units alone, which calls $50.00 and E£50.00 the same money |
/// | within 72 hours | an off-by-one at the boundary, in either direction |
/// | one candidate only | picking the nearest instead of refusing |
/// | already grouped | re-linking a row that has a partner already |
///
/// **What they do not prove:** that anything writes a group id to the database,
/// or that ingestion calls the linker at all. That wiring is
/// `MessageIngestionService.processBatch`'s, and it is pinned separately in
/// `transfer_link_ingestion_test.dart` - including the part that matters most
/// here, that the linker is run once over a whole-ledger view rather than a
/// message at a time, because every refusal below can only refuse over
/// candidates it was shown. These are the arithmetic and the judgement, over
/// plain lists.
const _cib = AccountId('acc-cib');
const _qnb = AccountId('acc-qnb');
const _boa = AccountId('acc-boa');
const _stranger = AccountId('acc-not-mine');

final _owned = {_cib, _qnb, _boa};

final _at = DateTime(2026, 8, 20, 10, 0);

var _sequence = 0;

/// A transaction with every field the linker looks at settable independently.
///
/// Deliberately uncoupled: [type] does not imply a [transferTo], [status] is
/// free, and [groupId] can be preset. A helper that tied any two of these
/// together would make the disagreeing case unconstructible, and a test that
/// cannot be written is a rule that cannot be defended.
Transaction _tx({
  required TransactionType type,
  required AccountId accountId,
  int amountMinor = 500000,
  Currency currency = Currency.egp,
  DateTime? at,
  AccountId? transferTo,
  TransactionStatus status = TransactionStatus.confirmed,
  String? groupId,
  String? id,
}) {
  final now = DateTime(2026, 8, 1);
  return Transaction(
    id: TransactionId(id ?? 'tx-${_sequence++}'),
    accountId: accountId,
    transactionType: type,
    amount: Money.fromMinor(amountMinor, currency),
    transactionDate: at ?? _at,
    source: TransactionSource.androidSms,
    status: status,
    transferToAccountId: transferTo,
    transferGroupId: groupId,
    createdAt: now,
    updatedAt: now,
  );
}

/// The sending half of an inter-bank transfer: the row the outgoing SMS makes.
Transaction _sent({
  AccountId accountId = _cib,
  AccountId? transferTo = _qnb,
  int amountMinor = 500000,
  Currency currency = Currency.egp,
  DateTime? at,
  TransactionStatus status = TransactionStatus.confirmed,
  String? groupId,
  String? id,
}) =>
    _tx(
      type: TransactionType.transfer,
      accountId: accountId,
      transferTo: transferTo,
      amountMinor: amountMinor,
      currency: currency,
      at: at,
      status: status,
      groupId: groupId,
      id: id,
    );

/// The receiving half: what the destination bank's "credited" SMS becomes.
///
/// `income`, because there is no `transferIn` type - the receiving bank says
/// money arrived and says nothing about where from, so ingestion has no way to
/// call it anything else. That is exactly why the two halves need linking.
Transaction _received({
  AccountId accountId = _qnb,
  int amountMinor = 500000,
  Currency currency = Currency.egp,
  DateTime? at,
  TransactionStatus status = TransactionStatus.confirmed,
  String? groupId,
  String? id,
}) =>
    _tx(
      type: TransactionType.income,
      accountId: accountId,
      amountMinor: amountMinor,
      currency: currency,
      at: at,
      status: status,
      groupId: groupId,
      id: id,
    );

Account _account(AccountId id, {int openingMinor = 0}) => Account(
      id: id,
      name: id.value,
      type: AccountType.bank,
      accountClass: AccountClass.asset,
      currentBalance: Money.egp(openingMinor),
      openingBalance: Money.egp(openingMinor),
      currency: Currency.egp,
      createdAt: DateTime(2026, 8, 1),
      updatedAt: DateTime(2026, 8, 1),
    );

List<TransferLink> _link(List<Transaction> transactions) => deriveTransferLinks(
      transactions: transactions,
      ownedAccountIds: _owned,
    );

void main() {
  group('two banks describing one movement', () {
    test('an outgoing and an incoming SMS for one movement share a group', () {
      final sent = _sent(at: _at);
      final received = _received(at: _at.add(const Duration(minutes: 12)));

      final links = _link([sent, received]);

      expect(links, hasLength(1));
      expect(links.single.sentId, sent.id);
      expect(links.single.receivedId, received.id);

      final grouped = applyTransferLinks(
        transactions: [sent, received],
        links: links,
      );
      final ids = grouped.map((tx) => tx.transferGroupId).toSet();
      expect(ids, hasLength(1), reason: 'both halves, one group');
      expect(ids.single, isNotNull);
      expect(ids.single, links.single.groupId);
    });

    test('the group id is derived, so linking twice is not two groups', () {
      final sent = _sent(id: 'a');
      final received = _received(id: 'b', at: _at.add(const Duration(hours: 1)));

      final first = _link([sent, received]).single.groupId;
      final second = _link([received, sent]).single.groupId;

      expect(first, second,
          reason: 'the same pair in either order is the same group');
    });

    test('two movements in one list are two groups, not one', () {
      // A group id that ignored which rows it came from - a constant, or a
      // counter reset per call - would put both movements in one group, and
      // the collapse would then swallow one of them whole.
      final transactions = [
        _sent(accountId: _cib, transferTo: _qnb, amountMinor: 500000, id: 'o1'),
        _received(
          accountId: _qnb,
          amountMinor: 500000,
          at: _at.add(const Duration(minutes: 5)),
          id: 'i1',
        ),
        _sent(accountId: _boa, transferTo: _qnb, amountMinor: 220000, id: 'o2'),
        _received(
          accountId: _qnb,
          amountMinor: 220000,
          at: _at.add(const Duration(minutes: 8)),
          id: 'i2',
        ),
      ];

      final links = _link(transactions);
      expect(links, hasLength(2));
      expect(links.map((link) => link.groupId).toSet(), hasLength(2));

      final collapsed = collapseTransferGroups(
        applyTransferLinks(transactions: transactions, links: links),
      );
      expect(
        collapsed.map((tx) => tx.id.value).toList(),
        ['o1', 'o2'],
        reason: 'one surviving row per movement, in the order given',
      );
    });

    test('a row still awaiting review is linkable', () {
      // Money that has already moved has already moved, categorised or not -
      // `deriveAccountBalance` counts a `needsReview` row for the same reason.
      // A linker restricted to `confirmed` rows would ignore most of the
      // inbox, which is the only place two-sided transfers come from.
      final links = _link([
        _sent(status: TransactionStatus.needsReview),
        _received(
          status: TransactionStatus.needsReview,
          at: _at.add(const Duration(hours: 2)),
        ),
      ]);

      expect(links, hasLength(1));
    });

    test('a row the user has ignored is left out', () {
      // "This is not mine." Folding it into a transfer would quietly bring it
      // back into the arithmetic through the other half.
      final links = _link([
        _sent(status: TransactionStatus.ignored),
        _received(at: _at.add(const Duration(hours: 2))),
      ]);

      expect(links, isEmpty);
    });
  });

  group('counting the movement once', () {
    test('a linked pair counts once, not twice, in analytics', () {
      // The bug, stated as arithmetic. E£5,000 leaves CIB for QNB. QNB's own
      // SMS arrives as income. `deriveAccountBalance` reads both ends of the
      // transfer through `getAffectingAccount`, so QNB is credited by the
      // transfer row *and* by its own income row: E£10,000 for a E£5,000
      // movement.
      final sent = _sent(amountMinor: 500000);
      final received = _received(
        amountMinor: 500000,
        at: _at.add(const Duration(minutes: 20)),
      );
      final qnb = _account(_qnb);

      final doubled = deriveAccountBalance(
        account: qnb,
        transactions: [sent, received],
      );
      expect(doubled, Money.egp(1000000), reason: 'the bug this closes');

      final counted = deriveAccountBalance(
        account: qnb,
        transactions: collapseTransferGroups(
          applyTransferLinks(
            transactions: [sent, received],
            links: _link([sent, received]),
          ),
        ),
      );
      expect(counted, Money.egp(500000));
    });

    test('the sending account is unaffected by the collapse', () {
      final sent = _sent(amountMinor: 500000);
      final received = _received(
        amountMinor: 500000,
        at: _at.add(const Duration(minutes: 20)),
      );

      final collapsed = collapseTransferGroups(
        applyTransferLinks(
          transactions: [sent, received],
          links: _link([sent, received]),
        ),
      );

      expect(
        deriveAccountBalance(
          account: _account(_cib, openingMinor: 900000),
          transactions: collapsed,
        ),
        Money.egp(400000),
      );
    });

    test('an ungrouped row survives the collapse untouched', () {
      final salary = _received(accountId: _boa, amountMinor: 123400);

      expect(collapseTransferGroups([salary]), [salary]);
    });

    test('a group whose sending half is missing keeps what it has', () {
      // A filter upstream, a deletion, a half-migrated database: whatever the
      // reason, a group with nothing to survive it must not have its only row
      // dropped. Losing money is worse than counting it twice, because the
      // second is visible.
      final orphan = _received(groupId: 'grp-1');

      expect(collapseTransferGroups([orphan]), [orphan]);
    });
  });

  group('direction', () {
    test('equal amounts on the same day in the same direction are not linked',
        () {
      final links = _link([
        _sent(accountId: _cib, transferTo: _qnb),
        _sent(
          accountId: _qnb,
          transferTo: _boa,
          at: _at.add(const Duration(hours: 1)),
        ),
      ]);

      expect(links, isEmpty);
    });

    test('two arrivals of the same amount are not linked to each other', () {
      final links = _link([
        _received(accountId: _cib),
        _received(accountId: _qnb, at: _at.add(const Duration(hours: 1))),
      ]);

      expect(links, isEmpty);
    });

    test('an adjustment is not the receiving half of anything', () {
      // The mutation this exists for: reading direction off the *sign* of
      // `Transaction.signedAmount` rather than off the type's declared
      // direction. `adjustment` is neutral and `signedAmount` returns it
      // unsigned, so a sign test reads it as an arrival and links it.
      final adjustment = _tx(
        type: TransactionType.adjustment,
        accountId: _qnb,
        at: _at.add(const Duration(hours: 1)),
      );

      expect(_link([_sent(), adjustment]), isEmpty);
    });

    test('an unclassified row is not the receiving half of anything', () {
      // Same mutation, the other neutral type. A message the parser could not
      // read is the last row that should be silently merged into another.
      final unknown = _tx(
        type: TransactionType.unknown,
        accountId: _qnb,
        at: _at.add(const Duration(hours: 1)),
      );

      expect(_link([_sent(), unknown]), isEmpty);
    });

    test('a purchase is not the sending half of a transfer', () {
      // Stricter than "one outflow, one inflow", on purpose. A purchase is
      // money paid to somebody else, and money paid to somebody else has no
      // second side among the user's own accounts. Without this, an E£5,000
      // purchase on CIB and an E£5,000 salary into QNB three days apart are
      // indistinguishable from a transfer, and linking them would delete the
      // salary.
      final purchase = _tx(type: TransactionType.purchase, accountId: _cib);
      final salary = _received(at: _at.add(const Duration(hours: 3)));

      expect(_link([purchase, salary]), isEmpty);
    });

    test('a transfer is the sending half even though it is not an expense', () {
      // The other side of the same coin, and the mutation that looks tidiest:
      // `TransactionType.isExpense` is false for `transfer` - it covers only
      // outflow, `atmWithdrawal` and `cashExpense` - so a sender predicate
      // written as `isExpense` would refuse the one case this file is about.
      expect(TransactionType.transfer.isExpense, isFalse,
          reason: 'if this ever changes, the mutation stops being catchable');

      expect(
        _link([_sent(), _received(at: _at.add(const Duration(hours: 1)))]),
        hasLength(1),
      );
    });
  });

  group('the two accounts', () {
    test('a transfer to an account the user does not own is left alone', () {
      // Money sent to somebody else's account. There is no second half of it
      // in this app, and the arrival that happens to look like one belongs to
      // some other movement entirely.
      final links = _link([
        _sent(transferTo: _stranger),
        _received(at: _at.add(const Duration(hours: 1))),
      ]);

      expect(links, isEmpty);
    });

    test('an arrival on an account the user does not own is left alone', () {
      final links = _link([
        _sent(transferTo: null),
        _received(
          accountId: _stranger,
          at: _at.add(const Duration(hours: 1)),
        ),
      ]);

      expect(links, isEmpty);
    });

    test('a departure from an account the user does not own is left alone', () {
      final links = _link([
        _sent(accountId: _stranger, transferTo: null),
        _received(at: _at.add(const Duration(hours: 1))),
      ]);

      expect(links, isEmpty);
    });

    test('a named destination must be the account the money arrived at', () {
      // The sending bank said where it went. An arrival somewhere else is not
      // that money, however alike the two rows look.
      final links = _link([
        _sent(transferTo: _qnb),
        _received(accountId: _boa, at: _at.add(const Duration(hours: 1))),
      ]);

      expect(links, isEmpty);
    });

    test('a sender that named nowhere may still be matched', () {
      // Most outgoing SMS name an account number this app cannot resolve, so
      // requiring a destination would make the rule fire almost never.
      final links = _link([
        _sent(transferTo: null),
        _received(at: _at.add(const Duration(hours: 1))),
      ]);

      expect(links, hasLength(1));
    });

    test('the two halves must be different accounts', () {
      // A withdrawal and a deposit on one account are two movements, not one.
      final links = _link([
        _sent(accountId: _cib, transferTo: null),
        _received(accountId: _cib, at: _at.add(const Duration(hours: 1))),
      ]);

      expect(links, isEmpty);
    });
  });

  group('amount and currency', () {
    test('two amounts differing by one minor unit are not linked', () {
      final links = _link([
        _sent(amountMinor: 500000),
        _received(
          amountMinor: 499999,
          at: _at.add(const Duration(hours: 1)),
        ),
      ]);

      expect(links, isEmpty);
    });

    test('equal amounts in different currencies are not linked', () {
      // 500000 minor units either way. Comparing minor units alone calls
      // $5,000.00 and E£5,000.00 the same money; there is no exchange rate
      // anywhere in this app, so nothing here can say whether they are.
      final links = _link([
        _sent(amountMinor: 500000, currency: Currency.usd),
        _received(
          amountMinor: 500000,
          currency: Currency.egp,
          at: _at.add(const Duration(hours: 1)),
        ),
      ]);

      expect(links, isEmpty);
    });

    test('equal amounts in the same foreign currency are linked', () {
      // The currency must *match*, not be EGP. Nothing here converts, so two
      // USD rows are as comparable as two EGP ones.
      final links = _link([
        _sent(amountMinor: 500000, currency: Currency.usd),
        _received(
          amountMinor: 500000,
          currency: Currency.usd,
          at: _at.add(const Duration(hours: 1)),
        ),
      ]);

      expect(links, hasLength(1));
    });
  });

  group('the 72-hour window', () {
    test('equal amounts more than 72 hours apart are not linked', () {
      final links = _link([
        _sent(at: _at),
        _received(at: _at.add(const Duration(hours: 72, minutes: 1))),
      ]);

      expect(links, isEmpty);
    });

    test('exactly 72 hours apart is still one movement', () {
      expect(transferMatchWindow, const Duration(hours: 72));

      final links = _link([
        _sent(at: _at),
        _received(at: _at.add(transferMatchWindow)),
      ]);

      expect(links, hasLength(1));
    });

    test('the window is symmetric: an arrival dated before the departure', () {
      // Bank clocks disagree and SMS timestamps are minute-precision, so the
      // credit can be stamped earlier than the debit. A one-sided comparison
      // would drop exactly the pairs whose clocks were furthest apart.
      final links = _link([
        _sent(at: _at),
        _received(at: _at.subtract(const Duration(hours: 3))),
      ]);

      expect(links, hasLength(1));
    });

    test('more than 72 hours before the departure is not linked either', () {
      final links = _link([
        _sent(at: _at),
        _received(at: _at.subtract(const Duration(hours: 72, minutes: 1))),
      ]);

      expect(links, isEmpty);
    });
  });

  group('ambiguity', () {
    test('three candidate rows produce no link at all', () {
      // One departure, two arrivals it could be. Nothing in the rows says
      // which, and picking the nearer one would be a coin toss whose losing
      // side deletes a real transaction. Refuse, and leave both arrivals in
      // the list for the user to merge by hand.
      final links = _link([
        _sent(transferTo: null, at: _at),
        _received(
          accountId: _qnb,
          at: _at.add(const Duration(minutes: 10)),
          id: 'near',
        ),
        _received(
          accountId: _boa,
          at: _at.add(const Duration(hours: 20)),
          id: 'far',
        ),
      ]);

      expect(links, isEmpty);
    });

    test('two departures competing for one arrival produce no link', () {
      final links = _link([
        _sent(accountId: _cib, transferTo: null, at: _at, id: 'from-cib'),
        _sent(
          accountId: _boa,
          transferTo: null,
          at: _at.add(const Duration(hours: 1)),
          id: 'from-boa',
        ),
        _received(
          accountId: _qnb,
          at: _at.add(const Duration(minutes: 30)),
          id: 'arrival',
        ),
      ]);

      expect(links, isEmpty);
    });

    test('an unambiguous pair still links beside a third, unrelated row', () {
      // The refusal is scoped to the rows that are actually in contention. A
      // linker that gave up on the whole list the moment anything was
      // ambiguous would be useless on a real inbox.
      final links = _link([
        _sent(transferTo: _qnb, amountMinor: 500000, at: _at, id: 'out'),
        _received(
          accountId: _qnb,
          amountMinor: 500000,
          at: _at.add(const Duration(minutes: 10)),
          id: 'in',
        ),
        _received(
          accountId: _boa,
          amountMinor: 777700,
          at: _at.add(const Duration(minutes: 15)),
          id: 'salary',
        ),
      ]);

      expect(links, hasLength(1));
      expect(links.single.sentId, const TransactionId('out'));
      expect(links.single.receivedId, const TransactionId('in'));
    });

    test('a named destination resolves what would otherwise be ambiguous', () {
      // Two arrivals of the same amount, but the sending bank named QNB. That
      // is evidence, not a tiebreak: the BOA arrival is excluded by the rule
      // itself, so only one candidate ever exists.
      final links = _link([
        _sent(transferTo: _qnb, at: _at, id: 'out'),
        _received(
          accountId: _qnb,
          at: _at.add(const Duration(minutes: 10)),
          id: 'qnb',
        ),
        _received(
          accountId: _boa,
          at: _at.add(const Duration(minutes: 11)),
          id: 'boa',
        ),
      ]);

      expect(links, hasLength(1));
      expect(links.single.receivedId, const TransactionId('qnb'));
    });

    test('no row is ever named by two links', () {
      final links = _link([
        _sent(transferTo: null, at: _at, id: 'out'),
        _received(accountId: _qnb, at: _at, id: 'a'),
        _received(accountId: _boa, at: _at, id: 'b'),
        _received(accountId: _qnb, at: _at, id: 'c'),
      ]);

      final named = <TransactionId>[];
      for (final link in links) {
        named
          ..add(link.sentId)
          ..add(link.receivedId);
      }
      expect(named.toSet(), hasLength(named.length));
    });
  });

  group('rows that already have a partner', () {
    test('an already-grouped row is not re-linked into a second group', () {
      final links = _link([
        _sent(groupId: 'grp-existing', at: _at),
        _received(at: _at.add(const Duration(hours: 1))),
      ]);

      expect(links, isEmpty);
    });

    test('an already-grouped arrival is not re-linked either', () {
      final links = _link([
        _sent(at: _at),
        _received(
          groupId: 'grp-existing',
          at: _at.add(const Duration(hours: 1)),
        ),
      ]);

      expect(links, isEmpty);
    });

    test('a grouped pair beside an ungrouped pair leaves the first alone', () {
      final links = _link([
        _sent(groupId: 'grp-1', at: _at, id: 'old-out'),
        _received(groupId: 'grp-1', at: _at, id: 'old-in'),
        _sent(
          accountId: _boa,
          transferTo: _qnb,
          amountMinor: 111100,
          at: _at,
          id: 'new-out',
        ),
        _received(
          accountId: _qnb,
          amountMinor: 111100,
          at: _at.add(const Duration(minutes: 5)),
          id: 'new-in',
        ),
      ]);

      expect(links, hasLength(1));
      expect(links.single.sentId, const TransactionId('new-out'));
      expect(links.single.groupId, isNot('grp-1'));
    });
  });

  group('the transfer_group_id column', () {
    test('a group id survives the round trip through the model', () {
      final grouped = _sent(groupId: 'grp-7');

      final restored =
          TransactionModel.fromMap(TransactionModel.fromEntity(grouped).toMap())
              .toEntity();

      expect(restored.transferGroupId, 'grp-7');
    });

    test('an ungrouped transaction round-trips as ungrouped', () {
      final plain = _sent();

      final restored =
          TransactionModel.fromMap(TransactionModel.fromEntity(plain).toMap())
              .toEntity();

      expect(restored.transferGroupId, isNull);
    });

    test('a row written before the column existed reads back as ungrouped', () {
      // Every row on every device predates v8. The key is simply absent from
      // the map, and a cast that is not nullable would throw on open.
      final preV8 = <String, dynamic>{
        'id': 'tx-old',
        'account_id': 'acc-cib',
        'transaction_type': 'purchase',
        'amount_minor': 12345,
        'currency': 'EGP',
        'transaction_date': '2026-01-05T09:00:00.000',
        'source': 'androidSms',
        'confidence_score': 1.0,
        'status': 'confirmed',
        'created_at': '2026-01-05T09:00:00.000',
        'updated_at': '2026-01-05T09:00:00.000',
      };

      expect(TransactionModel.fromMap(preV8).transferGroupId, isNull);
      expect(TransactionModel.fromMap(preV8).toEntity().transferGroupId,
          isNull);
    });

    test('the map carries the column even when it is null', () {
      // Present-and-null, not absent: `toMap` feeds an INSERT, and a column
      // left out of one is not cleared - it keeps whatever the row had.
      expect(TransactionModel.fromEntity(_sent()).toMap(),
          contains('transfer_group_id'));
    });

    test('grouping a transaction is a change other layers can see', () {
      // `props` decides equality, and repository streams and Riverpod
      // providers dedupe on it. A group id left out of `props` is a change
      // that never reaches the UI.
      final plain = _sent(id: 'tx-1');
      // `updatedAt` pinned, so the group id is the only field that differs.
      // Left to default it would move on its own and this would pass even with
      // `transferGroupId` missing from `props`.
      final grouped = plain.copyWith(
        transferGroupId: 'grp-9',
        updatedAt: plain.updatedAt,
      );

      expect(grouped.transferGroupId, 'grp-9');
      expect(grouped, isNot(plain));
    });

    test('clearing the envelope does not throw the group away', () {
      // `clearEnvelope` rebuilds field by field, so a field left out of it is
      // silently dropped - the trap `reportedBalance` already documents.
      expect(_sent(groupId: 'grp-3').clearEnvelope().transferGroupId, 'grp-3');
    });
  });
}
