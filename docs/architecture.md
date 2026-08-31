# Spendora Architecture

## Overview

Spendora is a local-only, offline-first personal finance application built with Flutter. It uses the envelope budgeting system to help users manage their finances without sending any data to external servers.

## Architecture Principles

1. **Privacy First** - All data stays on device, encrypted at rest
2. **Offline Normal** - Full functionality without network
3. **Clean Architecture** - Strict layer separation
4. **Financial Precision** - Integer arithmetic for money
5. **Testability** - All business logic unit testable

## Layer Architecture

```mermaid
graph TB
    subgraph Presentation
        UI[Screens & Widgets]
        Nav[Navigation]
        Theme[Design System]
    end

    subgraph Application
        Providers[Riverpod Providers]
        Services[Business Services]
    end

    subgraph Domain
        Entities[Domain Entities]
        Repos[Repository Interfaces]
        VOs[Value Objects]
    end

    subgraph Data
        RepoImpl[Repository Implementations]
        Models[Database Models]
        DB[(Encrypted SQLite)]
    end

    UI --> Providers
    Providers --> Services
    Providers --> Repos
    Services --> Repos
    Repos --> RepoImpl
    RepoImpl --> Models
    Models --> DB
```

## Data Flow - Transaction Ingestion

```mermaid
sequenceDiagram
    participant SMS as SMS/Share Intent
    participant Source as MessageSource
    participant Registry as ParserRegistry
    participant Parser as BankParser (pluggable adapters)
    participant Cat as CategorizationEngine
    participant Repo as TransactionRepository
    participant DB as Database

    SMS->>Source: Raw message
    Source->>Registry: RawFinancialMessage
    Registry->>Parser: Find appropriate parser
    Parser->>Parser: Classify message
    Parser->>Parser: Parse transaction
    Parser-->>Registry: ParsedTransaction
    Registry->>Cat: Categorize
    Cat->>Cat: Apply rules
    Cat-->>Registry: EnvelopeId + confidence
    Registry->>Repo: Create Transaction
    Repo->>DB: Insert
```

## Key Components

### Domain Layer

| Component | Description |
|-----------|-------------|
| `Money` | Immutable value object for monetary amounts (integer minor units) |
| `Account` | Bank account, card, or cash wallet |
| `Envelope` | Budget category with allocation and spending tracking |
| `Transaction` | Financial transaction record |
| `BudgetPeriod` | Monthly budget period for tracking |
| `SavingsGoal` | Long-term savings target |
| `MerchantRule` | Categorization rule for merchants |

### Application Layer

| Service | Description |
|---------|-------------|
| `MessageParserRegistry` | Routes messages to appropriate bank parsers |
| `BankMessageParser` | Parses bank message formats (pluggable per-bank adapters) |
| `CategorizationEngine` | Auto-categorizes transactions |
| `MerchantNormalizer` | Normalizes merchant names |

### Data Layer

| Component | Description |
|-----------|-------------|
| `DatabaseProvider` | Encrypted SQLite database access |
| `AccountRepository` | CRUD for accounts |
| `EnvelopeRepository` | CRUD for envelopes |
| `TransactionRepository` | CRUD for transactions |

## Security Architecture

```mermaid
graph LR
    subgraph Device
        App[Spendora App]
        Keystore[Android Keystore / iOS Keychain]
        DB[(Encrypted Database)]
    end

    App -->|Store encryption key| Keystore
    App -->|Read/Write| DB
    Keystore -->|Provide key| App

    style Keystore fill:#f9f,stroke:#333
    style DB fill:#bbf,stroke:#333
```

### Privacy Controls

- Database encrypted with SQLCipher
- Encryption keys stored in platform secure storage
- No network permissions required
- Backup exclusion rules configured
- App switcher screenshot protection

## Folder Structure

```
lib/
├── main.dart              # Entry point
├── app.dart               # App widget
├── core/
│   ├── theme/            # Design tokens, colors, typography
│   └── utils/            # Shared utilities
├── domain/
│   ├── entities/         # Business entities
│   ├── enums/           # Domain enumerations
│   ├── repositories/    # Repository interfaces
│   └── value_objects/   # Money, IDs, etc.
├── data/
│   ├── datasources/     # Database provider
│   ├── models/          # Database models
│   └── repositories/    # Repository implementations
├── application/
│   ├── providers/       # Riverpod providers
│   └── services/        # Business logic services
│       ├── parsing/     # Bank message parsers
│       └── categorization/
└── presentation/
    ├── navigation/      # Router configuration
    ├── screens/         # Screen widgets
    ├── widgets/         # Reusable widgets
    └── design_system/   # UI components
```

## State Management

Using Riverpod for:
- Dependency injection
- Reactive state
- Provider composition
- Auto-dispose of resources

```dart
// Repository provider
final accountRepositoryProvider = Provider<AccountRepository>((ref) {
  return AccountRepositoryImpl();
});

// Data provider
final accountsProvider = FutureProvider<List<Account>>((ref) async {
  final repo = ref.watch(accountRepositoryProvider);
  return repo.getAll();
});

// Computed provider
final totalBalanceProvider = Provider<Money>((ref) {
  final accounts = ref.watch(accountsProvider).valueOrNull ?? [];
  return accounts.map((a) => a.currentBalance).sum();
});
```

## Database Schema

```mermaid
erDiagram
    accounts ||--o{ transactions : has
    envelopes ||--o{ transactions : categorizes
    budget_periods ||--o{ envelopes : contains
    transactions ||--o{ transaction_splits : splits_into
    envelopes ||--o{ merchant_rules : targets

    accounts {
        text id PK
        text name
        text type
        int current_balance_minor
        text currency
    }

    envelopes {
        text id PK
        text name
        text budget_period_id FK
        int allocated_amount_minor
        int spent_amount_minor
    }

    transactions {
        text id PK
        text account_id FK
        text envelope_id FK
        text transaction_type
        int amount_minor
        text merchant_raw
    }
```

## Testing Strategy

### Unit Tests
- Money arithmetic
- Entity behavior
- Parser logic
- Categorization rules

### Widget Tests
- Screen rendering
- User interactions
- State changes

### Integration Tests
- Full transaction flow
- Database operations
- Cross-feature scenarios
