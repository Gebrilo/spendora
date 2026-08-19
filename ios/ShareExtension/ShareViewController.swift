import UIKit
import Social
import MobileCoreServices
import UniformTypeIdentifiers

/// Share Extension for receiving bank SMS messages.
///
/// When a user shares text from Messages or another app, this extension
/// saves the text to App Group storage for the main app to process.
class ShareViewController: SLComposeServiceViewController {

    private let appGroupId = "group.com.spendora.shared"
    private let pendingMessagesKey = "pendingBankMessages"

    override func isContentValid() -> Bool {
        // Accept any text content
        return contentText != nil && !contentText!.isEmpty
    }

    override func didSelectPost() {
        // Save the shared text to App Group for main app to process
        guard let text = contentText else {
            extensionContext?.completeRequest(returningItems: [], completionHandler: nil)
            return
        }

        saveMessageToAppGroup(text)

        // Signal the main app if it's running
        notifyMainApp()

        extensionContext?.completeRequest(returningItems: [], completionHandler: nil)
    }

    override func configurationItems() -> [Any]! {
        // No additional configuration needed
        return []
    }

    override func viewDidLoad() {
        super.viewDidLoad()

        // Customize the compose view
        title = "Import to Spendora"
        placeholder = "Bank message will be imported..."

        // Extract text from the share input
        extractSharedText()
    }

    private func extractSharedText() {
        guard let extensionItems = extensionContext?.inputItems as? [NSExtensionItem] else {
            return
        }

        for item in extensionItems {
            guard let attachments = item.attachments else { continue }

            for provider in attachments {
                if provider.hasItemConformingToTypeIdentifier(UTType.plainText.identifier) {
                    provider.loadItem(forTypeIdentifier: UTType.plainText.identifier, options: nil) { [weak self] (data, error) in
                        if let text = data as? String {
                            DispatchQueue.main.async {
                                self?.textView.text = text
                            }
                        }
                    }
                    return
                }
            }
        }
    }

    private func saveMessageToAppGroup(_ text: String) {
        guard let userDefaults = UserDefaults(suiteName: appGroupId) else {
            print("ShareExtension: Could not access App Group")
            return
        }

        // Get existing pending messages
        var messages = userDefaults.stringArray(forKey: pendingMessagesKey) ?? []

        // Add new message with timestamp
        let timestampedMessage = "\(Date().timeIntervalSince1970)|\(text)"
        messages.append(timestampedMessage)

        // Keep only the last 50 messages to prevent storage bloat
        if messages.count > 50 {
            messages = Array(messages.suffix(50))
        }

        userDefaults.set(messages, forKey: pendingMessagesKey)
        userDefaults.synchronize()

        print("ShareExtension: Saved message to App Group")
    }

    private func notifyMainApp() {
        // Post a Darwin notification that the main app can listen for
        let notificationName = CFNotificationName("com.spendora.newMessage" as CFString)
        CFNotificationCenterPostNotification(
            CFNotificationCenterGetDarwinNotifyCenter(),
            notificationName,
            nil,
            nil,
            true
        )
    }
}
