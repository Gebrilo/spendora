# Spendora Privacy Model

## Core Principle

**Financial data never leaves the device.**

Spendora is designed from the ground up as a local-only application. There is no server component, no cloud synchronization, and no external data transmission.

## Data Storage

### Encrypted Database

All financial data is stored in an encrypted SQLite database using SQLCipher.

- **Algorithm**: AES-256 encryption
- **Key Storage**: Platform secure storage (Android Keystore / iOS Keychain)
- **Key Generation**: Cryptographically secure random generation

### Stored Data

| Data Type | Storage | Encryption |
|-----------|---------|------------|
| Transactions | SQLite | Yes (SQLCipher) |
| Accounts | SQLite | Yes (SQLCipher) |
| Envelopes | SQLite | Yes (SQLCipher) |
| Merchant Rules | SQLite | Yes (SQLCipher) |
| Encryption Key | Keystore/Keychain | Platform protected |
| User Preferences | SQLite | Yes |

## Data NOT Stored

- Raw SMS message bodies (parsed then discarded)
- User's real name (optional local profile only)
- Email address
- Phone number
- Location data
- Device identifiers

## Network Behavior

### No Network Required

The application functions normally with:
- Airplane mode enabled
- No WiFi or mobile data
- Network permissions revoked

### No Outbound Connections

The application does not:
- Connect to any Anthropic servers
- Connect to any bank servers
- Connect to analytics services
- Connect to advertising networks
- Make any HTTP/HTTPS requests

### Permissions

**Android Manifest**:
- No INTERNET permission (not requested)
- SMS permission optional (for automatic message reading)

**iOS**:
- No network entitlements required

## Backup Protection

### Android

```xml
<!-- AndroidManifest.xml -->
<application
    android:allowBackup="false"
    android:fullBackupContent="@xml/backup_rules"
    android:dataExtractionRules="@xml/data_extraction_rules">
```

**Excluded from backup**:
- Encrypted database files
- Secure storage preferences
- App data directory

### iOS

Database files are marked with:
```swift
FileManager.setExcludedFromBackup(true)
```

## SMS Message Handling

### Android

1. SMS is read locally (when permitted)
2. Message is classified (CIB vs other, financial vs promotional)
3. Financial data is extracted (amount, merchant, date)
4. Structured transaction is created
5. **Original SMS text is NOT stored**
6. Only a hash is kept for deduplication

### Privacy-Preserving Deduplication

```
Hash = SHA256(
    bank_id +
    amount +
    date_truncated_to_day +
    message_length
)
```

The hash cannot be reversed to recover the original message.

## User Controls

### View Stored Data
Users can see exactly what is stored via the Settings screen.

### Export Data
Users can export an encrypted backup to a file of their choosing.

### Delete All Data
Complete data erasure available:
- All transactions
- All accounts
- All rules
- Encryption keys

After deletion, no recovery is possible without a user-created backup.

## No Account Requirement

- No email registration
- No phone verification
- No social login
- No user ID creation
- App opens directly to local data

## Third-Party Dependencies

All dependencies are evaluated for privacy:

| Dependency | Purpose | Network? |
|------------|---------|----------|
| sqflite_sqlcipher | Database | No |
| flutter_secure_storage | Key storage | No |
| equatable | Value objects | No |
| uuid | ID generation | No |
| go_router | Navigation | No |
| flutter_riverpod | State management | No |

**No analytics, crash reporting, or telemetry SDKs are included.**

## Security Considerations

### App Lock
- Optional biometric/PIN protection
- App becomes inaccessible without authentication

### Screenshot Protection
- Hide sensitive data in app switcher (Android)
- Secure window flags applied

### Debug Logging
- Production builds do not log financial data
- SMS bodies never logged
- Amounts not logged in production

## Limitations

### Device Migration
Due to strict backup exclusion, data is NOT transferred when:
- Setting up a new phone from backup
- Restoring from iCloud/Google backup

Users must use the in-app export/import feature for migration.

### Device Loss
If the device is lost without an exported backup, data cannot be recovered.

## Future Considerations

### Optional Encrypted Sync (Not Implemented)

If ever implemented, sync would be:
- Opt-in only
- End-to-end encrypted with user-held keys
- Zero-knowledge to any server
- Self-hostable option

This is NOT currently planned or implemented.
