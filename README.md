# Spendora

A local-only, privacy-first personal finance application using the envelope budgeting system.

## Features

- **Envelope Budgeting** - Allocate money to spending categories
- **Bank Message Parsing** - Automatically parse bank transaction messages
- **Offline First** - Works without internet connection
- **Encrypted Storage** - All data encrypted at rest
- **No Account Required** - Start using immediately
- **Privacy Focused** - No data ever leaves your device

## Privacy

**Your financial data stays on your device.**

- No cloud sync
- No analytics
- No advertising
- No telemetry
- No account required
- Encrypted local database

See [Privacy Model](docs/privacy-model.md) for details.

## Architecture

Built with Flutter using clean architecture principles:

- **Domain Layer** - Entities, value objects, repository interfaces
- **Data Layer** - SQLite database, repository implementations
- **Application Layer** - Riverpod providers, business services
- **Presentation Layer** - Screens, widgets, design system

See [Architecture](docs/architecture.md) for details.

## Supported Banks

Spendora is designed to parse transaction messages from any bank. The parser is built around a pluggable bank-adapter architecture, so new banks can be added without modifying the core budgeting engine.

## Getting Started

### Prerequisites

- Flutter SDK 3.13+
- Android Studio / Xcode

### Installation

```bash
# Clone the repository
git clone https://github.com/your-org/spendora.git
cd spendora

# Install dependencies
flutter pub get

# Run the app
flutter run
```

### Development

```bash
# Run tests
flutter test

# Run analyzer
flutter analyze

# Build for release
flutter build apk --release
```

## Project Structure

```
lib/
├── core/           # Theme, constants, utilities
├── domain/         # Entities, enums, repositories
├── data/           # Database, models, implementations
├── application/    # Providers, services
└── presentation/   # Screens, widgets, navigation
```

## Technology Stack

- **Framework**: Flutter
- **State Management**: Riverpod
- **Database**: SQLCipher (encrypted SQLite)
- **Navigation**: go_router
- **Key Storage**: flutter_secure_storage

## Contributing

1. Fork the repository
2. Create a feature branch
3. Make your changes
4. Run tests and analyzer
5. Submit a pull request

## License

[MIT License](LICENSE)

## Acknowledgments

- Built with Flutter
- Envelope budgeting inspired by YNAB principles
- Privacy-first design inspired by local-first software movement
