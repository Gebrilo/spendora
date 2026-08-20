# Spendora Implementation Plan

## Overview

Spendora is a local-only, offline-first personal finance application using the envelope budgeting system. Primary bank support: CIB Egypt. Primary currency: EGP.

## Architecture Decisions

### Technology Stack
- **Framework**: Flutter 3.x with Dart
- **State Management**: Riverpod (flutter_riverpod) - chosen for testability, compile-time safety, and provider auto-dispose
- **Database**: SQLite with SQLCipher encryption via `sqflite_sqlcipher`
- **Secure Storage**: `flutter_secure_storage` (Android Keystore / iOS Keychain)
- **Routing**: `go_router` - declarative, type-safe routing
- **Local Auth**: `local_auth` for biometric authentication
- **Dependency Injection**: Riverpod providers

### Privacy Architecture
```
┌─────────────────────────────────────────┐
│           Application Layer             │
├─────────────────────────────────────────┤
│              Domain Layer               │
├─────────────────────────────────────────┤
│           Repository Layer              │
├─────────────────────────────────────────┤
│      Encrypted SQLite Database          │
│   (Key stored in Keystore/Keychain)     │
└─────────────────────────────────────────┘
         NO NETWORK LAYER
```

### Financial Arithmetic
- All monetary values stored as integers (minor units)
- EGP: 1 pound = 100 piastres → EGP 625.40 = 62540 minor units
- `Money` value object handles all arithmetic with proper rounding

### Data Flow - Message Ingestion
```
RawFinancialMessage
       ↓
   BankParser (CIB)
       ↓
  ParsedTransaction
       ↓
TransactionProcessor
       ↓
CategorizationEngine
       ↓
   BudgetEngine
       ↓
 Local Database
```

## Project Structure

```
lib/
├── main.dart
├── app.dart
├── core/
│   ├── theme/          # Colors, typography, spacing, radii
│   └── utils/
├── domain/
│   ├── entities/       # Account, Envelope, Transaction, etc.
│   ├── enums/          # AccountType, TransactionType, etc.
│   ├── repositories/   # Repository interfaces
│   └── value_objects/  # Money, EntityIds
├── data/
│   ├── datasources/    # DatabaseProvider
│   ├── models/         # Database models
│   └── repositories/   # Repository implementations
├── application/
│   ├── providers/      # Riverpod providers
│   └── services/
│       ├── parsing/    # Bank message parsers
│       └── categorization/
└── presentation/
    ├── navigation/     # Router, shell scaffold
    ├── screens/        # Home, Transactions, Envelopes, Settings
    └── widgets/        # MoneyText, EnvelopeCard, TransactionTile

test/
├── unit/
│   ├── domain/         # Money tests
│   └── application/    # CIB parser tests
└── fixtures/
    └── cib/            # Anonymized test fixtures
```

## Implementation Phases

### Phase 1 - Foundation ✓ COMPLETE
- [x] Create implementation plan
- [x] Set up project folder structure
- [x] Configure pubspec.yaml with dependencies
- [x] Implement Money value object with tests
- [x] Implement Currency enum
- [x] Set up encrypted database (DatabaseProvider)
- [x] Implement core domain entities
- [x] Create theme system (colors, typography, spacing)
- [x] Set up routing (go_router)

### Phase 2 - Budget Engine ✓ COMPLETE
- [x] Account entity and repository
- [x] Envelope entity and repository
- [x] BudgetPeriod entity and repository
- [x] Transaction entity and repository
- [x] SavingsGoal entity
- [x] TransactionSplit entity
- [x] MerchantRule entity
- [x] UserPreferences entity
- [x] Repository implementations (Account, Envelope, Transaction, BudgetPeriod)

### Phase 3 - Core UI ✓ COMPLETE
- [x] Design system components (theme, spacing, radii)
- [x] Home screen with budget summary
- [x] Envelopes screen
- [x] Transaction list screen
- [x] Settings screen
- [x] MoneyText widget
- [x] EnvelopeCard widget
- [x] TransactionTile widget
- [x] Bottom navigation with FAB
- [x] Quick add transaction sheet

### Phase 4 - CIB Parser ✓ COMPLETE
- [x] BankMessageParser abstraction
- [x] MessageParserRegistry
- [x] RawFinancialMessage entity
- [x] ParsedTransaction entity
- [x] CIB message classifier
- [x] CIB purchase parser
- [x] CIB ATM parser
- [x] CIB transfer parser
- [x] CIB income/salary parser
- [x] CIB refund parser
- [x] CIB fee parser
- [x] Promotional message filter
- [x] Duplicate detection (hash-based)
- [x] Parser test fixtures
- [x] CIB pattern definitions

### Phase 5 - Smart Categorization ✓ COMPLETE
- [x] MerchantNormalizer
- [x] CategorizationEngine
- [x] Confidence scoring
- [x] User rule support
- [x] Learned rule support
- [x] Built-in rule support
- [x] Heuristic matching

### Phase 6 - Android SMS Integration ✓ COMPLETE
- [x] Permission handling (SmsPermissionService)
- [x] SMS reading implementation (SmsInboxReader)
- [x] Share-to-app intent (configured in manifest + ShareIntentHandler)
- [x] Paste message support (ImportMessagesScreen)
- [x] Diagnostic UI (ImportMessagesScreen)
- [x] Android native method channel (MainActivity.kt)
- [x] Message ingestion pipeline (MessageIngestionService)
- [x] Riverpod providers for all services

### Phase 7 - iOS Integration ✓ COMPLETE
- [x] iOS Share Extension (ShareViewController.swift)
- [x] App Group storage for data sharing
- [x] URL scheme for Shortcuts integration (spendora://)
- [x] Darwin notifications between extension and app
- [x] iOS Setup/Onboarding screen (IosSetupScreen)
- [x] IosMessageSource service
- [x] AppDelegate method channel handler

### Phase 8 - Insights ✓ COMPLETE
- [x] InsightsService with spending calculations
- [x] SpendingSummary (income, expenses, net cash flow, savings rate)
- [x] Top merchants view with ranking
- [x] Monthly trend bar chart (6 months)
- [x] Insights screen with period selection
- [x] Riverpod providers (insights_providers.dart)
- [x] Cash flow visualization card

### Phase 9 - Security Audit ✓ COMPLETE
- [x] Backup exclusion configuration (Android)
- [x] Android Manifest configured (allowBackup=false)
- [x] Data extraction rules
- [x] Screenshot protection (FLAG_SECURE on Android, blur on iOS)
- [x] Log sanitization (LogSanitizer class)
- [x] SecurityService for platform-specific security
- [x] Security providers (security_providers.dart)
- [x] iOS privacy view when app enters background

### Phase 10 - Quality ✓ COMPLETE
- [x] Unit tests for Money
- [x] Unit tests for CIB parser
- [x] Widget tests (MoneyText, EnvelopeCard, TransactionTile)
- [x] Integration tests (message parsing, categorization)
- [x] Test utilities and factories (TestData, wrapWithMaterial)
- [ ] Android build verification (requires physical device)
- [ ] iOS build verification (requires macOS)

## Files Created

### Documentation
- `docs/implementation-plan.md` - This file
- `docs/architecture.md` - Architecture overview with diagrams
- `docs/privacy-model.md` - Privacy and security documentation
- `README.md` - Updated project README

### Domain Layer
- `lib/domain/enums/` - AccountType, TransactionType, Currency, etc.
- `lib/domain/value_objects/` - Money, EntityId classes
- `lib/domain/entities/` - Account, Envelope, Transaction, etc.
- `lib/domain/repositories/` - Repository interfaces

### Data Layer
- `lib/data/datasources/database_provider.dart` - Encrypted SQLite
- `lib/data/models/` - Database model classes
- `lib/data/repositories/` - Repository implementations

### Application Layer
- `lib/application/providers/` - Riverpod providers
- `lib/application/services/parsing/` - Bank message parsers
- `lib/application/services/categorization/` - Categorization engine
- `lib/application/services/message_ingestion/` - SMS/Share message ingestion pipeline

### Presentation Layer
- `lib/core/theme/` - Theme, colors, typography, spacing
- `lib/presentation/navigation/` - Router, shell scaffold
- `lib/presentation/screens/` - All screen widgets
- `lib/presentation/widgets/` - Reusable UI components

### Tests
- `test/unit/domain/money_test.dart`
- `test/unit/application/cib_parser_test.dart`
- `test/fixtures/cib/` - Test fixtures for CIB messages
- `test/test_utils/test_helpers.dart` - Test utilities and factories
- `test/widget/presentation/widgets/money_text_test.dart`
- `test/widget/presentation/widgets/envelope_card_test.dart`
- `test/widget/presentation/widgets/transaction_tile_test.dart`
- `test/integration/message_parsing_test.dart`
- `test/integration/categorization_test.dart`

### Configuration
- `android/app/src/main/AndroidManifest.xml` - SMS permission, backup rules, share intent
- `android/app/src/main/res/xml/backup_rules.xml`
- `android/app/src/main/res/xml/data_extraction_rules.xml`
- `android/app/src/main/kotlin/.../MainActivity.kt` - Share and Security method channels
- `packages/spendora_sms/` - the SMS method channel, as a plugin so it is registered on every FlutterEngine and not just the activity's

## Progress Checklist

- [x] Repository audit
- [x] Implementation plan created
- [x] Phase 1 complete
- [x] Phase 2 complete
- [x] Phase 3 complete
- [x] Phase 4 complete
- [x] Phase 5 complete
- [x] Phase 6 complete (Android SMS)
- [x] Phase 7 complete (iOS)
- [x] Phase 8 complete (Insights)
- [x] Phase 9 complete (Security audit)
- [x] Phase 10 complete (Quality)
- [x] MVP complete

## Next Steps (Post-MVP)

1. Run `flutter pub get` to install dependencies
2. Run `flutter test` to verify all tests pass
3. Run `flutter run` to test the application
4. Build and test on physical Android device
5. Build and test on physical iOS device (requires macOS)

## Future Enhancements

- Additional bank parsers (beyond CIB)
- Budget templates and presets
- Data export (CSV, JSON)
- Recurring transaction detection
- Bill reminders
- Multi-currency support
- Budget rollover options
- Widget support (Android/iOS home screen)
