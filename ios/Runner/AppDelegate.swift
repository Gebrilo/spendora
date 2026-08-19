import Flutter
import UIKit

@main
@objc class AppDelegate: FlutterAppDelegate, FlutterImplicitEngineDelegate {

    private let iosMessagesChannel = "com.spendora/ios_messages"
    private let securityChannel = "com.spendora/security"
    private let appGroupId = "group.com.spendora.shared"
    private let pendingMessagesKey = "pendingBankMessages"

    private var methodChannel: FlutterMethodChannel?
    private var securityMethodChannel: FlutterMethodChannel?
    private var initialMessage: String?
    private var isSecureModeEnabled = false
    private var privacyView: UIView?

    override func application(
        _ application: UIApplication,
        didFinishLaunchingWithOptions launchOptions: [UIApplication.LaunchOptionsKey: Any]?
    ) -> Bool {
        // Register for Darwin notifications from Share Extension
        registerForShareExtensionNotifications()

        return super.application(application, didFinishLaunchingWithOptions: launchOptions)
    }

    func didInitializeImplicitFlutterEngine(_ engineBridge: FlutterImplicitEngineBridge) {
        GeneratedPluginRegistrant.register(with: engineBridge.pluginRegistry)

        // Set up method channel
        if let controller = window?.rootViewController as? FlutterViewController {
            methodChannel = FlutterMethodChannel(
                name: iosMessagesChannel,
                binaryMessenger: controller.binaryMessenger
            )

            methodChannel?.setMethodCallHandler { [weak self] (call, result) in
                self?.handleMethodCall(call, result: result)
            }

            securityMethodChannel = FlutterMethodChannel(
                name: securityChannel,
                binaryMessenger: controller.binaryMessenger
            )

            securityMethodChannel?.setMethodCallHandler { [weak self] (call, result) in
                self?.handleSecurityMethodCall(call, result: result)
            }
        }

        // Register for app lifecycle notifications
        NotificationCenter.default.addObserver(
            self,
            selector: #selector(applicationWillResignActive),
            name: UIApplication.willResignActiveNotification,
            object: nil
        )

        NotificationCenter.default.addObserver(
            self,
            selector: #selector(applicationDidBecomeActive),
            name: UIApplication.didBecomeActiveNotification,
            object: nil
        )
    }

    private func handleSecurityMethodCall(_ call: FlutterMethodCall, result: @escaping FlutterResult) {
        switch call.method {
        case "enableSecureMode":
            isSecureModeEnabled = true
            result(true)

        case "disableSecureMode":
            isSecureModeEnabled = false
            hidePrivacyView()
            result(true)

        case "isSecureModeEnabled":
            result(isSecureModeEnabled)

        default:
            result(FlutterMethodNotImplemented)
        }
    }

    @objc private func applicationWillResignActive() {
        if isSecureModeEnabled {
            showPrivacyView()
        }
    }

    @objc private func applicationDidBecomeActive() {
        hidePrivacyView()
    }

    private func showPrivacyView() {
        guard privacyView == nil, let window = window else { return }

        let blurEffect = UIBlurEffect(style: .systemUltraThinMaterial)
        let blurView = UIVisualEffectView(effect: blurEffect)
        blurView.frame = window.bounds
        blurView.autoresizingMask = [.flexibleWidth, .flexibleHeight]

        // Add app icon/logo in center
        let logoContainer = UIView()
        logoContainer.translatesAutoresizingMaskIntoConstraints = false

        let logoLabel = UILabel()
        logoLabel.text = "Spendora"
        logoLabel.font = UIFont.systemFont(ofSize: 24, weight: .semibold)
        logoLabel.textColor = .label
        logoLabel.translatesAutoresizingMaskIntoConstraints = false

        logoContainer.addSubview(logoLabel)
        blurView.contentView.addSubview(logoContainer)

        NSLayoutConstraint.activate([
            logoLabel.centerXAnchor.constraint(equalTo: logoContainer.centerXAnchor),
            logoLabel.centerYAnchor.constraint(equalTo: logoContainer.centerYAnchor),
            logoContainer.centerXAnchor.constraint(equalTo: blurView.centerXAnchor),
            logoContainer.centerYAnchor.constraint(equalTo: blurView.centerYAnchor),
        ])

        window.addSubview(blurView)
        privacyView = blurView
    }

    private func hidePrivacyView() {
        privacyView?.removeFromSuperview()
        privacyView = nil
    }

    private func handleMethodCall(_ call: FlutterMethodCall, result: @escaping FlutterResult) {
        switch call.method {
        case "getInitialMessage":
            let message = initialMessage
            initialMessage = nil
            result(message)

        case "getPendingMessages":
            let messages = getPendingMessagesFromAppGroup()
            result(messages)

        case "clearPendingMessages":
            clearPendingMessagesFromAppGroup()
            result(nil)

        case "openShortcutsApp":
            openShortcutsApp()
            result(nil)

        default:
            result(FlutterMethodNotImplemented)
        }
    }

    private func getPendingMessagesFromAppGroup() -> [String] {
        guard let userDefaults = UserDefaults(suiteName: appGroupId) else {
            return []
        }

        guard let storedMessages = userDefaults.stringArray(forKey: pendingMessagesKey) else {
            return []
        }

        // Extract just the text content (format: "timestamp|text")
        return storedMessages.compactMap { stored in
            let parts = stored.split(separator: "|", maxSplits: 1)
            if parts.count == 2 {
                return String(parts[1])
            }
            return stored
        }
    }

    private func clearPendingMessagesFromAppGroup() {
        guard let userDefaults = UserDefaults(suiteName: appGroupId) else {
            return
        }

        userDefaults.removeObject(forKey: pendingMessagesKey)
        userDefaults.synchronize()
    }

    private func registerForShareExtensionNotifications() {
        // Listen for Darwin notifications from Share Extension
        let notificationName = "com.spendora.newMessage" as CFString
        CFNotificationCenterAddObserver(
            CFNotificationCenterGetDarwinNotifyCenter(),
            Unmanaged.passUnretained(self).toOpaque(),
            { (center, observer, name, object, userInfo) in
                guard let observer = observer else { return }
                let appDelegate = Unmanaged<AppDelegate>.fromOpaque(observer).takeUnretainedValue()
                appDelegate.handleShareExtensionNotification()
            },
            notificationName,
            nil,
            .deliverImmediately
        )
    }

    private func handleShareExtensionNotification() {
        // Notify Flutter that new messages are available
        DispatchQueue.main.async { [weak self] in
            let messages = self?.getPendingMessagesFromAppGroup() ?? []
            if !messages.isEmpty {
                self?.methodChannel?.invokeMethod("onMessageReceived", arguments: messages.first)
            }
        }
    }

    private func openShortcutsApp() {
        if let url = URL(string: "shortcuts://") {
            if UIApplication.shared.canOpenURL(url) {
                UIApplication.shared.open(url)
            }
        }
    }

    // Handle URL schemes (for Shortcuts integration)
    override func application(
        _ app: UIApplication,
        open url: URL,
        options: [UIApplication.OpenURLOptionsKey : Any] = [:]
    ) -> Bool {
        // Handle spendora:// URL scheme from Shortcuts
        if url.scheme == "spendora" {
            if url.host == "import" {
                // Extract message from URL query parameters
                if let components = URLComponents(url: url, resolvingAgainstBaseURL: false),
                   let queryItems = components.queryItems,
                   let messageItem = queryItems.first(where: { $0.name == "message" }),
                   let message = messageItem.value {
                    initialMessage = message
                    methodChannel?.invokeMethod("onMessageReceived", arguments: message)
                }
            }
            return true
        }

        return super.application(app, open: url, options: options)
    }
}
