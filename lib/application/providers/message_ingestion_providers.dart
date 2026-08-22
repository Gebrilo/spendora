import 'budget_providers.dart';
import 'dart:io';

import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../domain/entities/raw_financial_message.dart';
import '../services/categorization/categorization_engine.dart';
import '../services/message_ingestion/message_ingestion.dart';
import '../services/parsing/message_parser_registry.dart';
import 'notification_providers.dart';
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
    budgetCycle: ref.watch(budgetCycleServiceProvider),
    envelopeSpendSync: envelopeSpendSync,
    onSalaryDetected: ref.watch(notificationDispatcherProvider).salaryDetected,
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

  SmsScanNotifier({
    required SmsInboxReader smsReader,
    required MessageIngestionService ingestionService,
  })  : _smsReader = smsReader,
        _ingestionService = ingestionService,
        super(const SmsScanState.idle());

  /// Starts scanning SMS inbox for bank messages.
  Future<void> startScan({SmsScanConfig config = const SmsScanConfig()}) async {
    if (state.isScanning) return;

    state = const SmsScanState.scanning(0, 0);

    try {
      final result = await _ingestionService.scanSmsInbox(
        _smsReader,
        config: config,
        onProgress: (processed, total) {
          state = SmsScanState.scanning(processed, total);
        },
      );

      state = SmsScanState.completed(result);
    } catch (e) {
      state = SmsScanState.error(e.toString());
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
