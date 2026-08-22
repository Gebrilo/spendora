import 'package:flutter_test/flutter_test.dart';
import 'package:spendora/application/services/insights/insights_service.dart';
import 'package:spendora/domain/entities/transaction.dart';
import 'package:spendora/domain/repositories/envelope_repository.dart';
import 'package:spendora/domain/repositories/transaction_repository.dart';

void main() {
  late _RecordingTransactions transactions;
  late InsightsService service;

  setUp(() {
    transactions = _RecordingTransactions();
    service = InsightsService(
      transactionRepository: transactions,
      envelopeRepository: _UnusedEnvelopes(),
    );
  });

  group('getMonthlyTrend', () {
    test('a calendar cycle asks for calendar months', () async {
      await service.getMonthlyTrend(monthsBack: 3);

      final windows = transactions.ranges;
      expect(windows.length, 3);
      // Oldest first, and each starts on the 1st.
      for (final window in windows) {
        expect(window.start.day, 1);
      }
    });

    test('a salary cycle asks for salary months', () async {
      await service.getMonthlyTrend(monthsBack: 3, firstDayOfMonth: 26);

      final windows = transactions.ranges;
      expect(windows.length, 3);
      for (final window in windows) {
        expect(window.start.day, 26,
            reason: 'a month here must be the span the envelopes budget over');
      }
    });

    test('the windows are contiguous, with no day counted twice or missed',
        () async {
      await service.getMonthlyTrend(monthsBack: 6, firstDayOfMonth: 26);

      final windows = transactions.ranges;
      for (var i = 1; i < windows.length; i++) {
        final previousEnd = windows[i - 1].end;
        final nextStart = windows[i].start;
        // The previous window ends at 23:59:59 on its last day, so the next
        // begins the following midnight.
        expect(
          DateTime(nextStart.year, nextStart.month, nextStart.day),
          DateTime(previousEnd.year, previousEnd.month, previousEnd.day)
              .add(const Duration(days: 1)),
          reason: 'gap or overlap between window ${i - 1} and $i: '
              '$previousEnd then $nextStart',
        );
      }
    });

    test('the last window contains today', () async {
      await service.getMonthlyTrend(monthsBack: 3, firstDayOfMonth: 26);

      final now = DateTime.now();
      final latest = transactions.ranges.last;
      expect(latest.start.isAfter(now), isFalse);
      expect(latest.end.isBefore(now), isFalse);
    });

    test('a window ends late enough to include its last day', () async {
      await service.getMonthlyTrend(monthsBack: 1, firstDayOfMonth: 26);

      // A charge at 20:40 on the 25th belongs to the cycle ending that day; an
      // end stamped at midnight would drop the whole final day.
      final window = transactions.ranges.single;
      expect(window.end.hour, 23);
      expect(window.end.minute, 59);
    });
  });
}

class _Range {
  final DateTime start;
  final DateTime end;
  _Range(this.start, this.end);
}

class _RecordingTransactions implements TransactionRepository {
  final List<_Range> ranges = [];

  @override
  Future<List<Transaction>> getByDateRange(DateTime start, DateTime end) async {
    ranges.add(_Range(start, end));
    return const [];
  }

  @override
  dynamic noSuchMethod(Invocation invocation) =>
      throw UnsupportedError('${invocation.memberName} not used by this test');
}

class _UnusedEnvelopes implements EnvelopeRepository {
  @override
  dynamic noSuchMethod(Invocation invocation) =>
      throw UnsupportedError('${invocation.memberName} not used by this test');
}
