import Foundation

final class SharedBridge {
    static let shared = SharedBridge()
    static let translationUpdatedNotification = Notification.Name("ScreenTranslatorTranslationUpdated")

    private enum Keys {
        static let targetLanguage = "targetLanguage"
        static let cropX = "cropX"
        static let cropY = "cropY"
        static let cropWidth = "cropWidth"
        static let cropHeight = "cropHeight"
        static let translatedText = "translatedText"
    }

    enum Defaults {
        static let targetLanguage = "vi"
        static let cropX = 0.05
        static let cropY = 0.65
        static let cropWidth = 0.90
        static let cropHeight = 0.25
        static let translatedText = "Sẵn sàng dịch màn hình..."
    }

    let appGroupID: String
    private let defaults: UserDefaults
    private let observerLock = NSLock()
    private var isObservingDarwin = false

    private init() {
        let groupID = Self.resolveAppGroupID()
        self.appGroupID = groupID
        let suiteDefaults = UserDefaults(suiteName: groupID) ?? .standard
        suiteDefaults.register(defaults: [
            Keys.targetLanguage: Defaults.targetLanguage,
            Keys.cropX: Defaults.cropX,
            Keys.cropY: Defaults.cropY,
            Keys.cropWidth: Defaults.cropWidth,
            Keys.cropHeight: Defaults.cropHeight,
            Keys.translatedText: Defaults.translatedText
        ])
        self.defaults = suiteDefaults
    }

    private static func resolveAppGroupID() -> String {
        if let altGroups = Bundle.main.object(forInfoDictionaryKey: "ALTAppGroups") as? [String],
           let firstGroup = altGroups.first,
           !firstGroup.isEmpty {
            return firstGroup
        }

        if let altGroup = Bundle.main.object(forInfoDictionaryKey: "ALTAppGroups") as? String,
           !altGroup.isEmpty {
            return altGroup
        }

        let extensionSuffix = ".BroadcastExtension"
        let bundleID = Bundle.main.bundleIdentifier ?? "com.vibe.screentranslator"
        let mainBundleID = bundleID.hasSuffix(extensionSuffix)
            ? String(bundleID.dropLast(extensionSuffix.count))
            : bundleID

        return "group.\(mainBundleID)"
    }

    private var darwinNotificationName: CFString {
        "\(appGroupID).translationUpdated" as CFString
    }

    var targetLanguage: String {
        get {
            let value = defaults.string(forKey: Keys.targetLanguage)
            return (value?.isEmpty == false) ? value! : Defaults.targetLanguage
        }
        set {
            defaults.set(newValue, forKey: Keys.targetLanguage)
        }
    }

    var cropX: Double {
        get { (defaults.object(forKey: Keys.cropX) as? NSNumber)?.doubleValue ?? Defaults.cropX }
        set { defaults.set(newValue, forKey: Keys.cropX) }
    }

    var cropY: Double {
        get { (defaults.object(forKey: Keys.cropY) as? NSNumber)?.doubleValue ?? Defaults.cropY }
        set { defaults.set(newValue, forKey: Keys.cropY) }
    }

    var cropWidth: Double {
        get { (defaults.object(forKey: Keys.cropWidth) as? NSNumber)?.doubleValue ?? Defaults.cropWidth }
        set { defaults.set(newValue, forKey: Keys.cropWidth) }
    }

    var cropHeight: Double {
        get { (defaults.object(forKey: Keys.cropHeight) as? NSNumber)?.doubleValue ?? Defaults.cropHeight }
        set { defaults.set(newValue, forKey: Keys.cropHeight) }
    }

    var translatedText: String {
        get { defaults.string(forKey: Keys.translatedText) ?? Defaults.translatedText }
        set { defaults.set(newValue, forKey: Keys.translatedText) }
    }

    func postTranslationUpdated() {
        CFNotificationCenterPostNotification(
            CFNotificationCenterGetDarwinNotifyCenter(),
            CFNotificationName(darwinNotificationName),
            nil,
            nil,
            true
        )
    }

    func startObservingTranslationUpdates() {
        observerLock.lock()
        defer { observerLock.unlock() }
        guard !isObservingDarwin else { return }
        isObservingDarwin = true

        CFNotificationCenterAddObserver(
            CFNotificationCenterGetDarwinNotifyCenter(),
            Unmanaged.passUnretained(self).toOpaque(),
            { _, _, _, _, _ in
                DispatchQueue.main.async {
                    NotificationCenter.default.post(
                        name: SharedBridge.translationUpdatedNotification,
                        object: nil
                    )
                }
            },
            darwinNotificationName,
            nil,
            .deliverImmediately
        )
    }
}
