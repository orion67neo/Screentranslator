import Foundation

enum ScreenOrientationMode: String, CaseIterable, Identifiable {
    case auto
    case portrait
    case landscapeLeft
    case landscapeRight

    var id: String { rawValue }

    var title: String {
        switch self {
        case .auto:
            return "Tự động"
        case .portrait:
            return "Đứng"
        case .landscapeLeft:
            return "Ngang (Trái)"
        case .landscapeRight:
            return "Ngang (Phải)"
        }
    }
}

struct NormalizedCropRect: Equatable {
    var x: Double
    var y: Double
    var width: Double
    var height: Double

    static let portraitDefault = NormalizedCropRect(
        x: SharedBridge.Defaults.cropX,
        y: SharedBridge.Defaults.cropY,
        width: SharedBridge.Defaults.cropWidth,
        height: SharedBridge.Defaults.cropHeight
    )

    static let landscapeDefault = NormalizedCropRect(
        x: SharedBridge.Defaults.landscapeCropX,
        y: SharedBridge.Defaults.landscapeCropY,
        width: SharedBridge.Defaults.landscapeCropWidth,
        height: SharedBridge.Defaults.landscapeCropHeight
    )

    func clamped() -> NormalizedCropRect {
        let safeWidth = min(max(width, 0.05), 1.0)
        let safeHeight = min(max(height, 0.05), 1.0)
        let safeX = min(max(x, 0.0), 1.0 - safeWidth)
        let safeY = min(max(y, 0.0), 1.0 - safeHeight)
        return NormalizedCropRect(x: safeX, y: safeY, width: safeWidth, height: safeHeight)
    }
}

final class SharedBridge {
    static let shared = SharedBridge()
    static let translationUpdatedNotification = Notification.Name("ScreenTranslatorTranslationUpdated")

    private enum Keys {
        static let targetLanguage = "targetLanguage"
        static let cropX = "cropX"
        static let cropY = "cropY"
        static let cropWidth = "cropWidth"
        static let cropHeight = "cropHeight"
        static let landscapeCropX = "landscapeCropX"
        static let landscapeCropY = "landscapeCropY"
        static let landscapeCropWidth = "landscapeCropWidth"
        static let landscapeCropHeight = "landscapeCropHeight"
        static let orientationMode = "orientationMode"
        static let translatedText = "translatedText"
        static let lastRecognizedText = "lastRecognizedText"
        static let diagnosticStatus = "diagnosticStatus"
    }

    enum Defaults {
        static let targetLanguage = "vi"
        static let cropX = 0.05
        static let cropY = 0.65
        static let cropWidth = 0.90
        static let cropHeight = 0.25
        static let landscapeCropX = 0.15
        static let landscapeCropY = 0.70
        static let landscapeCropWidth = 0.70
        static let landscapeCropHeight = 0.24
        static let orientationMode = ScreenOrientationMode.auto.rawValue
        static let translatedText = "Sẵn sàng dịch màn hình..."
        static let diagnosticStatus = "Chưa bật ReplayKit"
    }

    let appGroupID: String
    private let defaults: UserDefaults
    private let isUsingAppGroupSuite: Bool
    private let observerLock = NSLock()
    private var isObservingDarwin = false

    private init() {
        let groupID = Self.resolveAppGroupID()
        self.appGroupID = groupID

        if let suiteDefaults = UserDefaults(suiteName: groupID) {
            self.defaults = suiteDefaults
            self.isUsingAppGroupSuite = true
        } else {
            self.defaults = .standard
            self.isUsingAppGroupSuite = false
        }

        defaults.register(defaults: [
            Keys.targetLanguage: Defaults.targetLanguage,
            Keys.cropX: Defaults.cropX,
            Keys.cropY: Defaults.cropY,
            Keys.cropWidth: Defaults.cropWidth,
            Keys.cropHeight: Defaults.cropHeight,
            Keys.landscapeCropX: Defaults.landscapeCropX,
            Keys.landscapeCropY: Defaults.landscapeCropY,
            Keys.landscapeCropWidth: Defaults.landscapeCropWidth,
            Keys.landscapeCropHeight: Defaults.landscapeCropHeight,
            Keys.orientationMode: Defaults.orientationMode,
            Keys.translatedText: Defaults.translatedText,
            Keys.lastRecognizedText: "",
            Keys.diagnosticStatus: Defaults.diagnosticStatus
        ])
    }

    var isAppGroupContainerAvailable: Bool {
        isUsingAppGroupSuite &&
        FileManager.default.containerURL(forSecurityApplicationGroupIdentifier: appGroupID) != nil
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

    var orientationMode: ScreenOrientationMode {
        get {
            let raw = defaults.string(forKey: Keys.orientationMode) ?? Defaults.orientationMode
            return ScreenOrientationMode(rawValue: raw) ?? .auto
        }
        set {
            defaults.set(newValue.rawValue, forKey: Keys.orientationMode)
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

    var landscapeCropX: Double {
        get { (defaults.object(forKey: Keys.landscapeCropX) as? NSNumber)?.doubleValue ?? Defaults.landscapeCropX }
        set { defaults.set(newValue, forKey: Keys.landscapeCropX) }
    }

    var landscapeCropY: Double {
        get { (defaults.object(forKey: Keys.landscapeCropY) as? NSNumber)?.doubleValue ?? Defaults.landscapeCropY }
        set { defaults.set(newValue, forKey: Keys.landscapeCropY) }
    }

    var landscapeCropWidth: Double {
        get { (defaults.object(forKey: Keys.landscapeCropWidth) as? NSNumber)?.doubleValue ?? Defaults.landscapeCropWidth }
        set { defaults.set(newValue, forKey: Keys.landscapeCropWidth) }
    }

    var landscapeCropHeight: Double {
        get { (defaults.object(forKey: Keys.landscapeCropHeight) as? NSNumber)?.doubleValue ?? Defaults.landscapeCropHeight }
        set { defaults.set(newValue, forKey: Keys.landscapeCropHeight) }
    }

    func cropRect(forLandscape isLandscape: Bool) -> NormalizedCropRect {
        if isLandscape {
            return NormalizedCropRect(
                x: landscapeCropX,
                y: landscapeCropY,
                width: landscapeCropWidth,
                height: landscapeCropHeight
            ).clamped()
        }
        return NormalizedCropRect(
            x: cropX,
            y: cropY,
            width: cropWidth,
            height: cropHeight
        ).clamped()
    }

    func setCropRect(_ rect: NormalizedCropRect, forLandscape isLandscape: Bool) {
        let safe = rect.clamped()
        if isLandscape {
            landscapeCropX = safe.x
            landscapeCropY = safe.y
            landscapeCropWidth = safe.width
            landscapeCropHeight = safe.height
        } else {
            cropX = safe.x
            cropY = safe.y
            cropWidth = safe.width
            cropHeight = safe.height
        }
    }

    var translatedText: String {
        get { defaults.string(forKey: Keys.translatedText) ?? Defaults.translatedText }
        set { defaults.set(newValue, forKey: Keys.translatedText) }
    }

    var lastRecognizedText: String {
        get { defaults.string(forKey: Keys.lastRecognizedText) ?? "" }
        set { defaults.set(newValue, forKey: Keys.lastRecognizedText) }
    }

    var diagnosticStatus: String {
        get { defaults.string(forKey: Keys.diagnosticStatus) ?? Defaults.diagnosticStatus }
        set { defaults.set(newValue, forKey: Keys.diagnosticStatus) }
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
