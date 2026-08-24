import 'budget_providers.dart';
import 'data_refresh.dart';
import 'dart:io';

import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../domain/entities/raw_financial_message.dart';
import '../services/categorization/categorization_engine.dart';
import '../services/message_ingestion/message_ingestion.dart';
import '../services/parsing/message_parser_registry.dart';
import 'notification_providers.dart';
import 'preferences_providers.dart';
import 'repository_providers.dart';

/// Provider for the message parser registry.
final messageParserRegistryProvider = Provider<MessageParserRegistry>((ref) {
  return MessageParserRegistry();
});

/// Provider for the categorization engine.
final categorizationEngineProvider = Provider<CategorizationEngine>((ref) {
  final ruleRepository = ref.watch(merchantRuleRepositoryProvider);
  final envelopeRepository = ref.watch(envelopeRepositoryProvider);
  return CategorizationEngine(
    ruleRepository: ruleRepository,
    envelopeRepository: envelopeRepository,
  );
});

/// Provider for SMS permission service.
final smsPermissionServiceProvider = Provider<SmsPermissionService>((ref) {
  return SmsPermissionService();
});

/// Provider for SMS inbox reader.
final smsInboxReaderProvider = Provider<SmsInboxReader>((ref) {
  final permissionService = ref.watch(smsPermissionServiceProvider);
  return SmsInboxReader(permissionService: permissionService);
});

/// Provider for share intent handler.
final shareIntentHandlerProvider = Provider<ShareIntentHandler>((ref) {
  final handler = ShareIntentHandler();
  ref.onDispose(() => handler.dispose());
  return handler;
});

/// Provider for iOS message source.
final iosMessageSourceProvider = Provider<IosMessageSource>((ref) {
  final source = IosMessageSource();
  ref.onDispose(() => source.dispose());
  return source;
});

/// Provider for checking if we're on iOS.
final isIosProvider = Provider<bool>((ref) => Platform.isIOS);

/// Provider for checking if we're on Android.
final isAndroidProvider = Provider<bool>((ref) => Platform.isAndroid);

/// Provider for message ingestion service.
///
/// `onSalaryDetected` is wired to `NotificationDispatcher.salaryDetected`, which
/// reads `notifySalary` and `genericNotifications` at the moment of delivery and
/// composes the alert. The pipeline itself stays free of the notification
/// subsystem, and of any knowledge of what the body is allowed to say.
final messageIngestionServiceProvider = Provider<MessageIngestionService>((ref) {
  final parserRegistry = ref.watch(messageParserRegistryProvider);
  final categorizationEngine = ref.watch(categorizationEngineProvider);
  final transactionRepository = ref.watch(transactionRepositoryProvider);
  final accountRepository = ref.watch(accountRepositoryProvider);
  final budgetPeriodRepository = ref.watch(budgetPeriodRepositoryProvider);
  final envelopeSpendSync = ref.watch(envelopeSpendSyncProvider);

  return MessageIngestionService(
    parserRegistry: parserRegistry,
    categorizationEngine: categorizationEngine,
    transactionRepository: transactionRepository,
    accountRepository: accountRepository,
    budgetPeriodRepository: budgetPeriodRepository,
    // Optional on the constructor, and supplied here. A caller without it
    // still ingests - resolution simply loses its first step and falls to the
    // account's own masked digits, the bank name, and finally review - which
    // is exactly the shape of an existing install, whose `cards` table is
    // empty. Wiring it is what lets a user with two cards at one bank be
    // routed correctly rather than flagged.
    cardRepository: ref.watch(cardRepositoryProvider),
    budgetCycle: ref.watch(budgetCycleServiceProvider),
    envelopeSpendSync: envelopeSpendSync,
    onSalaryDetected: ref.watch(notificationDispatcherProvider).salaryDetected,
  );
});

/// Repairs amounts that were imported before the currency fix.
///
/// A one-off correction pass rather than part of a scan: it re-reads the inbox
/// for messages already imported, which is work every scan would otherwise
/// repeat forever to find rows that, once fixed, stay fixed. See
/// [MisparsedAmountRepair].
final misparsedAmountRepairProvider = Provider<MisparsedAmountRepair>((ref) {
  return MisparsedAmountRepair(
    parserRegistry: ref.watch(messageParserRegistryProvider),
    transactionRepository: ref.watch(transactionRepositoryProvider),
    accountRepository: ref.watch(accountRepositoryProvider),
    envelopeSpendSync: ref.watch(envelopeSpendSyncProvider),
  );
});

/// Provider for SMS permission status.
final smsPermissionStatusProvider = FutureProvider<SmsPermissionStatus>((ref) async {
  final permissionService = ref.watch(smsPermissionServiceProvider);
  return permissionService.checkPermission();
});

/// Provider for checking if SMS is enabled.
final smsEnabledProvider = FutureProvider<bool>((ref) async {
  final reader = ref.watch(smsInboxReaderProvider);
  return reader.isEnabled;
});

/// State notifier for SMS scan operations.
class SmsScanNotifier extends StateNotifier<SmsScanState> {
  final SmsInboxReader _smsReader;
  final MessageIngestionService _ingestionService;

  /// Used for one thing: publishing the scan's writes once it has finished.
  ///
  /// [MessageIngestionService] writes transactions and account balances through
  /// the repositories, which no `FutureProvider` is watching, so before this the
  /// screens went on showing whatever they had cached before the scan. A salary
  /// message could be ingested, its transaction stored and the account balance
  /// updated, and Home would still show the old total - which is exactly what
  /// the user reported. See `refreshPersistedData`.
  ///
  /// Safe to hold, and safe to invalidate with: nothing this notifier's own
  /// provider watches - `smsInboxReaderProvider`,
  /// `messageIngestionServiceProvider`, and the repositories and dispatcher
  /// under it - appears in that list, so refreshing cannot dispose the notifier
  /// mid-scan.
  final Ref _ref;

  SmsScanNotifier({
    required SmsInboxReader smsReader,
    required MessageIngestionService ingestionService,
    required Ref ref,
  })  : _smsReader = smsReader,
        _ingestionService = ingestionService,
        _ref = ref,
        super(const SmsScanState.idle());

  /// Whether a scan has been claimed, as opposed to whether one is on screen.
  ///
  /// [SmsScanState] cannot answer this any more. Reading preferences puts an
  /// `await` between the guard and the first `scanning` state, so a second
  /// caller arriving in that gap would see `isScanning` false and start its
  /// own scan of the same inbox. Two concurrent scans both miss `findByHash`
  /// for every message and both insert: `source_reference_hash` carries a
  /// plain index and no UNIQUE constraint, so the result is duplicate rows in
  /// the user's ledger with nothing to reject them.
  ///
  /// Taken synchronously on the line after the guard, and released in a
  /// `finally`, so the claim is atomic even though the scan is not. The state
  /// remains the *display* - what the import screen renders - and this is the
  /// *claim*.
  bool _scanInFlight = false;

  /// Starts scanning SMS inbox for bank messages.
  ///
  /// [config] defaults to null rather than to `const SmsScanConfig()`: the
  /// window is the user's to choose, and a const default here would quietly
  /// ignore it. Read from preferences when not supplied. Both production
  /// callers - the import screen's button and Home's first-run scan - pass
  /// nothing, so this default *is* the manual scan's window.
  ///
  /// Throws whatever reading preferences throws. See the comment on that read.
  Future<void> startScan({SmsScanConfig? config}) async {
    if (_scanInFlight) return;
    _scanInFlight = true;

    try {
      // Before the try that maps failures onto `SmsScanState`, and before the
      // scanning state, on purpose. A preferences read that fails has not
      // scanned anything, and reporting it through `SmsScanState.error` would
      // present a storage fault as a failed scan and let the screen offer
      // "retry scan" for something a retry cannot fix.
      //
      // What happens instead: the exception escapes `startScan` uncaught, and
      // the state stays idle so the button is live again. The import screen
      // does not await the call, so there it becomes an unhandled async error
      // and the button simply looks inert; Home awaits it inside `_refresh`,
      // so there it surfaces through the `RefreshIndicator`.
      final SmsScanConfig effectiveConfig = config ??
          SmsScanConfig.fromPreferences(
            await _ref.read(userPreferencesProvider.future),
          );

      state = const SmsScanState.scanning(0, 0);

      try {
        final result = await _ingestionService.scanSmsInbox(
          _smsReader,
          config: effectiveConfig,
          onProgress: (processed, total) {
            state = SmsScanState.scanning(processed, total);
          },
        );

        state = SmsScanState.completed(result);
      } catch (e) {
        state = SmsScanState.error(e.toString());
      }

      // Outside the try, and after the state is set, on purpose. A scan that
      // threw part-way through has still ingested everything it got to, so
      // those rows must be published too; and the state is what the screen is
      // waiting for, so it should not sit behind a dozen invalidations.
      refreshPersistedData(_ref.invalidate);
    } finally {
      _scanInFlight = false;
    }
  }

  /// Resets the scan state.
  void reset() {
    state = const SmsScanState.idle();
  }
}

/// State for SMS scanning operations.
sealed class SmsScanState {
  const SmsScanState();

  const factory SmsScanState.idle() = SmsScanIdle;
  const factory SmsScanState.scanning(int processed, int total) = SmsScanScanning;
  const factory SmsScanState.completed(SmsScanResult result) = SmsScanCompleted;
  const factory SmsScanState.error(String message) = SmsScanError;

  bool get isScanning => this is SmsScanScanning;
  bool get isCompleted => this is SmsScanCompleted;
  bool get hasError => this is SmsScanError;
}

class SmsScanIdle extends SmsScanState {
  const SmsScanIdle();
}

class SmsScanScanning extends SmsScanState {
  final int processed;
  final int total;

  const SmsScanScanning(this.processed, this.total);

  double get progress => total > 0 ? processed / total : 0;
}

class SmsScanCompleted extends SmsScanState {
  final SmsScanResult result;

  const SmsScanCompleted(this.result);
}

class SmsScanError extends SmsScanState {
  final String message;

  const SmsScanError(this.message);
}

/// Provider for SMS scan notifier.
final smsScanNotifierProvider =
    StateNotifierProvider<SmsScanNotifier, SmsScanState>((ref) {
  final smsReader = ref.watch(smsInboxReaderProvider);
  final ingestionService = ref.watch(messageIngestionServiceProvider);

  return SmsScanNotifier(
    smsReader: smsReader,
    ingestionService: ingestionService,
    ref: ref,
  );
});

/// State for single message import.
sealed class MessageImportState {
  const MessageImportState();

  const factory MessageImportState.idle() = MessageImportIdle;
  const factory MessageImportState.processing() = MessageImportProcessing;
  const factory MessageImportState.success(IngestionResult result) =
      MessageImportSuccess;
  const factory MessageImportState.error(String message) = MessageImportError;
}

class MessageImportIdle extends MessageImportState {
  const MessageImportIdle();
}

class MessageImportProcessing extends MessageImportState {
  const MessageImportProcessing();
}

class MessageImportSuccess extends MessageImportState {
  final IngestionResult result;

  const MessageImportSuccess(this.result);
}

class MessageImportError extends MessageImportState {
  final String message;

  const MessageImportError(this.message);
}

/// State notifier for single message import operations.
class MessageImportNotifier extends StateNotifier<MessageImportState> {
  final MessageIngestionService _ingestionService;

  MessageImportNotifier({required MessageIngestionService ingestionService})
      : _ingestionService = ingestionService,
        super(const MessageImportState.idle());

  /// Imports a single message from text.
  Future<void> importText(String text) async {
    if (state is MessageImportProcessing) return;

    state = const MessageImportState.processing();

    try {
      final message = RawFinancialMessage.fromSharedText(text: text);
      final result = await _ingestionService.processMessage(message);
      state = MessageImportState.success(result);
    } catch (e) {
      state = MessageImportState.error(e.toString());
    }
  }

  /// Resets the import state.
  void reset() {
    state = const MessageImportState.idle();
  }
}

/// Provider for message import notifier.
final messageImportNotifierProvider =
    StateNotifierProvider<MessageImportNotifier, MessageImportState>((ref) {
  final ingestionService = ref.watch(messageIngestionServiceProvider);
  return MessageImportNotifier(ingestionService: ingestionService);
});
