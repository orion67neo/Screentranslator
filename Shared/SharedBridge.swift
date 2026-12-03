import Foundation

enum ScreenOrientationMode: String, CaseIterable, Identifiable, Codable {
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

enum TextReadingDirection: String, CaseIterable, Identifiable, Codable {
    case auto
    case horizontal
    case vertical

    var id: String { rawValue }

    var title: String {
        switch self {
        case .auto:
            return "Tự động"
        case .horizontal:
            return "Ngang"
        case .vertical:
            return "Dọc (Manga)"
        }
    }
}

struct NormalizedCropRect: Equatable, Codable {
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

private struct SharedStateFile: Codable {
    var targetLanguage: String
    var translationMode: String?
    var speechSourceLanguage: String?
    var orientationMode: String
    var readingDirection: String?
    var smartMergeLines: Bool?
    var portraitCrop: NormalizedCropRect
    var landscapeCrop: NormalizedCropRect
    var translatedText: String
    var lastRecognizedText: String
    var diagnosticStatus: String
    var updatedAt: TimeInterval
}

final class SharedBridge {
    static let shared = SharedBridge()
    static let translationUpdatedNotification = Notification.Name("ScreenTranslatorTranslationUpdated")
    private static let darwinNotificationName = "com.vibe.screentranslator.darwin.translationUpdated" as CFString

    private enum Keys {
        static let targetLanguage = "targetLanguage"
        static let translationMode = "translationMode"
        static let speechSourceLanguage = "speechSourceLanguage"
        static let cropX = "cropX"
        static let cropY = "cropY"
        static let cropWidth = "cropWidth"
        static let cropHeight = "cropHeight"
        static let landscapeCropX = "landscapeCropX"
        static let landscapeCropY = "landscapeCropY"
        static let landscapeCropWidth = "landscapeCropWidth"
        static let landscapeCropHeight = "landscapeCropHeight"
        static let orientationMode = "orientationMode"
        static let readingDirection = "readingDirection"
        static let smartMergeLines = "smartMergeLines"
        static let translatedText = "translatedText"
        static let lastRecognizedText = "lastRecognizedText"
        static let diagnosticStatus = "diagnosticStatus"
    }

    enum Defaults {
        static let targetLanguage = "vi"
        static let translationMode = "ocr"
        static let speechSourceLanguage = "ja-JP"
        static let cropX = 0.05
        static let cropY = 0.65
        static let cropWidth = 0.90
        static let cropHeight = 0.25
        static let landscapeCropX = 0.15
        static let landscapeCropY = 0.70
        static let landscapeCropWidth = 0.70
        static let landscapeCropHeight = 0.24
        static let orientationMode = ScreenOrientationMode.auto.rawValue
        static let readingDirection = TextReadingDirection.auto.rawValue
        static let smartMergeLines = true
        static let translatedText = "Sẵn sàng dịch màn hình..."
        static let diagnosticStatus = "Chưa bật ReplayKit"
    }

    let appGroupID: String
    private let defaults: UserDefaults
    private let containerURL: URL?
    private let stateFileURL: URL?
    private let stateLock = NSLock()
    private let observerLock = NSLock()
    private var isObservingDarwin = false

    private init() {
        let resolved = Self.resolveAppGroup()
        self.appGroupID = resolved.id
        self.containerURL = resolved.url
        self.stateFileURL = resolved.url?.appendingPathComponent("screentranslator_state.json")

        let suiteDefaults = UserDefaults(suiteName: resolved.id) ?? .standard
        suiteDefaults.register(defaults: [
            Keys.targetLanguage: Defaults.targetLanguage,
            Keys.translationMode: Defaults.translationMode,
            Keys.speechSourceLanguage: Defaults.speechSourceLanguage,
            Keys.cropX: Defaults.cropX,
            Keys.cropY: Defaults.cropY,
            Keys.cropWidth: Defaults.cropWidth,
            Keys.cropHeight: Defaults.cropHeight,
            Keys.landscapeCropX: Defaults.landscapeCropX,
            Keys.landscapeCropY: Defaults.landscapeCropY,
            Keys.landscapeCropWidth: Defaults.landscapeCropWidth,
            Keys.landscapeCropHeight: Defaults.landscapeCropHeight,
            Keys.orientationMode: Defaults.orientationMode,
            Keys.readingDirection: Defaults.readingDirection,
            Keys.smartMergeLines: Defaults.smartMergeLines,
            Keys.translatedText: Defaults.translatedText,
            Keys.lastRecognizedText: "",
            Keys.diagnosticStatus: Defaults.diagnosticStatus
        ])
        self.defaults = suiteDefaults
    }

    var isAppGroupContainerAvailable: Bool {
        containerURL != nil
    }

    private static func resolveAppGroup() -> (id: String, url: URL?) {
        var candidates: [String] = []

        if let altGroups = Bundle.main.object(forInfoDictionaryKey: "ALTAppGroups") as? [String] {
            candidates.append(contentsOf: altGroups.filter { !$0.isEmpty })
        } else if let altGroup = Bundle.main.object(forInfoDictionaryKey: "ALTAppGroups") as? String, !altGroup.isEmpty {
            candidates.append(altGroup)
        }

        let extensionSuffix = ".BroadcastExtension"
        let bundleID = Bundle.main.bundleIdentifier ?? "com.vibe.screentranslator"
        let mainBundleID = bundleID.hasSuffix(extensionSuffix)
            ? String(bundleID.dropLast(extensionSuffix.count))
            : bundleID
        candidates.append("group.\(mainBundleID)")
        candidates.append("group.com.vibe.screentranslator")

        var seen = Set<String>()
        let uniqueCandidates = candidates.filter { seen.insert($0).inserted }

        for candidate in uniqueCandidates {
            if let url = FileManager.default.containerURL(forSecurityApplicationGroupIdentifier: candidate) {
                return (candidate, url)
            }
        }

        let fallback = uniqueCandidates.first ?? "group.com.vibe.screentranslator"
        return (fallback, nil)
    }

    var targetLanguage: String {
        get {
            stateLock.lock()
            defer { stateLock.unlock() }
            if let fileState = readStateFileLocked(), !fileState.targetLanguage.isEmpty {
                return fileState.targetLanguage
            }
            let value = defaults.string(forKey: Keys.targetLanguage)
            return (value?.isEmpty == false) ? value! : Defaults.targetLanguage
        }
        set {
            stateLock.lock()
            defer { stateLock.unlock() }
            defaults.set(newValue, forKey: Keys.targetLanguage)
            mutateStateFileLocked { $0.targetLanguage = newValue }
        }
    }

    var translationMode: String {
        get {
            stateLock.lock()
            defer { stateLock.unlock() }
            if let fileState = readStateFileLocked(),
               let mode = fileState.translationMode,
               mode == "ocr" || mode == "audio" {
                return mode
            }
            let value = defaults.string(forKey: Keys.translationMode)
            return (value == "audio") ? "audio" : Defaults.translationMode
        }
        set {
            let normalized = (newValue == "audio") ? "audio" : "ocr"
            stateLock.lock()
            defer { stateLock.unlock() }
            defaults.set(normalized, forKey: Keys.translationMode)
            mutateStateFileLocked { $0.translationMode = normalized }
        }
    }

    var speechSourceLanguage: String {
        get {
            stateLock.lock()
            defer { stateLock.unlock() }
            if let fileState = readStateFileLocked(),
               let lang = fileState.speechSourceLanguage,
               !lang.isEmpty {
                return lang
            }
            let value = defaults.string(forKey: Keys.speechSourceLanguage)
            return (value?.isEmpty == false) ? value! : Defaults.speechSourceLanguage
        }
        set {
            stateLock.lock()
            defer { stateLock.unlock() }
            defaults.set(newValue, forKey: Keys.speechSourceLanguage)
            mutateStateFileLocked { $0.speechSourceLanguage = newValue }
        }
    }

    var orientationMode: ScreenOrientationMode {
        get {
            stateLock.lock()
            defer { stateLock.unlock() }
            if let fileState = readStateFileLocked(),
               let mode = ScreenOrientationMode(rawValue: fileState.orientationMode) {
                return mode
            }
            let raw = defaults.string(forKey: Keys.orientationMode) ?? Defaults.orientationMode
            return ScreenOrientationMode(rawValue: raw) ?? .auto
        }
        set {
            stateLock.lock()
            defer { stateLock.unlock() }
            defaults.set(newValue.rawValue, forKey: Keys.orientationMode)
            mutateStateFileLocked { $0.orientationMode = newValue.rawValue }
        }
    }

    var readingDirection: TextReadingDirection {
        get {
            stateLock.lock()
            defer { stateLock.unlock() }
            if let fileState = readStateFileLocked(),
               let raw = fileState.readingDirection,
               let dir = TextReadingDirection(rawValue: raw) {
                return dir
            }
            let raw = defaults.string(forKey: Keys.readingDirection) ?? Defaults.readingDirection
            return TextReadingDirection(rawValue: raw) ?? .auto
        }
        set {
            stateLock.lock()
            defer { stateLock.unlock() }
            defaults.set(newValue.rawValue, forKey: Keys.readingDirection)
            mutateStateFileLocked { $0.readingDirection = newValue.rawValue }
        }
    }

    var smartMergeLines: Bool {
        get {
            stateLock.lock()
            defer { stateLock.unlock() }
            if let fileState = readStateFileLocked(),
               let merge = fileState.smartMergeLines {
                return merge
            }
            return (defaults.object(forKey: Keys.smartMergeLines) as? NSNumber)?.boolValue ?? Defaults.smartMergeLines
        }
        set {
            stateLock.lock()
            defer { stateLock.unlock() }
            defaults.set(newValue, forKey: Keys.smartMergeLines)
            mutateStateFileLocked { $0.smartMergeLines = newValue }
        }
    }

    var cropX: Double {
        get { cropRect(forLandscape: false).x }
        set {
            var rect = cropRect(forLandscape: false)
            rect.x = newValue
            setCropRect(rect, forLandscape: false)
        }
    }

    var cropY: Double {
        get { cropRect(forLandscape: false).y }
        set {
            var rect = cropRect(forLandscape: false)
            rect.y = newValue
            setCropRect(rect, forLandscape: false)
        }
    }

    var cropWidth: Double {
        get { cropRect(forLandscape: false).width }
        set {
            var rect = cropRect(forLandscape: false)
            rect.width = newValue
            setCropRect(rect, forLandscape: false)
        }
    }

    var cropHeight: Double {
        get { cropRect(forLandscape: false).height }
        set {
            var rect = cropRect(forLandscape: false)
            rect.height = newValue
            setCropRect(rect, forLandscape: false)
        }
    }

    func cropRect(forLandscape isLandscape: Bool) -> NormalizedCropRect {
        stateLock.lock()
        defer { stateLock.unlock() }

        if let fileState = readStateFileLocked() {
            return (isLandscape ? fileState.landscapeCrop : fileState.portraitCrop).clamped()
        }

        return readCropFromDefaultsLocked(forLandscape: isLandscape)
    }

    func setCropRect(_ rect: NormalizedCropRect, forLandscape isLandscape: Bool) {
        let safe = rect.clamped()
        stateLock.lock()
        defer { stateLock.unlock() }

        if isLandscape {
            defaults.set(safe.x, forKey: Keys.landscapeCropX)
            defaults.set(safe.y, forKey: Keys.landscapeCropY)
            defaults.set(safe.width, forKey: Keys.landscapeCropWidth)
            defaults.set(safe.height, forKey: Keys.landscapeCropHeight)
            mutateStateFileLocked { $0.landscapeCrop = safe }
        } else {
            defaults.set(safe.x, forKey: Keys.cropX)
            defaults.set(safe.y, forKey: Keys.cropY)
            defaults.set(safe.width, forKey: Keys.cropWidth)
            defaults.set(safe.height, forKey: Keys.cropHeight)
            mutateStateFileLocked { $0.portraitCrop = safe }
        }
    }

    var translatedText: String {
        get {
            stateLock.lock()
            defer { stateLock.unlock() }
            if let fileState = readStateFileLocked() {
                return fileState.translatedText
            }
            return defaults.string(forKey: Keys.translatedText) ?? Defaults.translatedText
        }
        set {
            stateLock.lock()
            defer { stateLock.unlock() }
            defaults.set(newValue, forKey: Keys.translatedText)
            mutateStateFileLocked { $0.translatedText = newValue }
        }
    }

    var lastRecognizedText: String {
        get {
            stateLock.lock()
            defer { stateLock.unlock() }
            if let fileState = readStateFileLocked() {
                return fileState.lastRecognizedText
            }
            return defaults.string(forKey: Keys.lastRecognizedText) ?? ""
        }
        set {
            stateLock.lock()
            defer { stateLock.unlock() }
            defaults.set(newValue, forKey: Keys.lastRecognizedText)
            mutateStateFileLocked { $0.lastRecognizedText = newValue }
        }
    }

    var diagnosticStatus: String {
        get {
            stateLock.lock()
            defer { stateLock.unlock() }
            if let fileState = readStateFileLocked() {
                return fileState.diagnosticStatus
            }
            return defaults.string(forKey: Keys.diagnosticStatus) ?? Defaults.diagnosticStatus
        }
        set {
            stateLock.lock()
            defer { stateLock.unlock() }
            defaults.set(newValue, forKey: Keys.diagnosticStatus)
            mutateStateFileLocked { $0.diagnosticStatus = newValue }
        }
    }

    func updateBroadcastResult(
        recognizedText: String? = nil,
        translatedText: String? = nil,
        diagnosticStatus: String? = nil
    ) {
        stateLock.lock()
        if let recognizedText {
            defaults.set(recognizedText, forKey: Keys.lastRecognizedText)
        }
        if let translatedText {
            defaults.set(translatedText, forKey: Keys.translatedText)
        }
        if let diagnosticStatus {
            defaults.set(diagnosticStatus, forKey: Keys.diagnosticStatus)
        }
        mutateStateFileLocked { state in
            if let recognizedText { state.lastRecognizedText = recognizedText }
            if let translatedText { state.translatedText = translatedText }
            if let diagnosticStatus { state.diagnosticStatus = diagnosticStatus }
        }
        stateLock.unlock()

        postTranslationUpdated()
    }

    func postTranslationUpdated() {
        CFNotificationCenterPostNotification(
            CFNotificationCenterGetDarwinNotifyCenter(),
            CFNotificationName(Self.darwinNotificationName),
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
            Self.darwinNotificationName,
            nil,
            .deliverImmediately
        )
    }

    private func readCropFromDefaultsLocked(forLandscape isLandscape: Bool) -> NormalizedCropRect {
        if isLandscape {
            return NormalizedCropRect(
                x: (defaults.object(forKey: Keys.landscapeCropX) as? NSNumber)?.doubleValue ?? Defaults.landscapeCropX,
                y: (defaults.object(forKey: Keys.landscapeCropY) as? NSNumber)?.doubleValue ?? Defaults.landscapeCropY,
                width: (defaults.object(forKey: Keys.landscapeCropWidth) as? NSNumber)?.doubleValue ?? Defaults.landscapeCropWidth,
                height: (defaults.object(forKey: Keys.landscapeCropHeight) as? NSNumber)?.doubleValue ?? Defaults.landscapeCropHeight
            ).clamped()
        }
        return NormalizedCropRect(
            x: (defaults.object(forKey: Keys.cropX) as? NSNumber)?.doubleValue ?? Defaults.cropX,
            y: (defaults.object(forKey: Keys.cropY) as? NSNumber)?.doubleValue ?? Defaults.cropY,
            width: (defaults.object(forKey: Keys.cropWidth) as? NSNumber)?.doubleValue ?? Defaults.cropWidth,
            height: (defaults.object(forKey: Keys.cropHeight) as? NSNumber)?.doubleValue ?? Defaults.cropHeight
        ).clamped()
    }

    private func readStateFileLocked() -> SharedStateFile? {
        guard let url = stateFileURL,
              let data = try? Data(contentsOf: url),
              let state = try? JSONDecoder().decode(SharedStateFile.self, from: data) else {
            return nil
        }
        return state
    }

    private func mutateStateFileLocked(_ transform: (inout SharedStateFile) -> Void) {
        guard let url = stateFileURL else { return }

        var state = readStateFileLocked() ?? SharedStateFile(
            targetLanguage: defaults.string(forKey: Keys.targetLanguage) ?? Defaults.targetLanguage,
            translationMode: defaults.string(forKey: Keys.translationMode) ?? Defaults.translationMode,
            speechSourceLanguage: defaults.string(forKey: Keys.speechSourceLanguage) ?? Defaults.speechSourceLanguage,
            orientationMode: defaults.string(forKey: Keys.orientationMode) ?? Defaults.orientationMode,
            readingDirection: defaults.string(forKey: Keys.readingDirection) ?? Defaults.readingDirection,
            smartMergeLines: (defaults.object(forKey: Keys.smartMergeLines) as? NSNumber)?.boolValue ?? Defaults.smartMergeLines,
            portraitCrop: readCropFromDefaultsLocked(forLandscape: false),
            landscapeCrop: readCropFromDefaultsLocked(forLandscape: true),
            translatedText: defaults.string(forKey: Keys.translatedText) ?? Defaults.translatedText,
            lastRecognizedText: defaults.string(forKey: Keys.lastRecognizedText) ?? "",
            diagnosticStatus: defaults.string(forKey: Keys.diagnosticStatus) ?? Defaults.diagnosticStatus,
            updatedAt: Date().timeIntervalSince1970
        )

        transform(&state)
        state.updatedAt = Date().timeIntervalSince1970

        if let encoded = try? JSONEncoder().encode(state) {
            try? encoded.write(to: url, options: .atomic)
        }
    }
}
