import AVFoundation
import PhotosUI
import ReplayKit
import Speech
import SwiftUI

@main
struct ScreenTranslatorApp: App {
    var body: some Scene {
        WindowGroup {
            ContentView()
                .preferredColorScheme(.dark)
        }
    }
}

private enum RegionInteractionMode: String, CaseIterable, Identifiable {
    case adjust
    case draw

    var id: String { rawValue }

    var title: String {
        switch self {
        case .adjust:
            return "Chỉnh từng cạnh"
        case .draw:
            return "Vẽ lại khung"
        }
    }
}

// MARK: - Design System (Midnight Prism)

private enum AppTheme {
    static let canvasBg = Color(red: 0.035, green: 0.055, blue: 0.114)
    static let canvasGlow = Color(red: 0.106, green: 0.137, blue: 0.345)
    static let surfaceCard = Color(red: 0.071, green: 0.098, blue: 0.180)
    static let surfaceElevated = Color(red: 0.106, green: 0.145, blue: 0.255)
    static let surfaceWell = Color(red: 0.043, green: 0.063, blue: 0.129)

    static let accentCyan = Color(red: 0.133, green: 0.827, blue: 0.933)
    static let accentIndigo = Color(red: 0.388, green: 0.400, blue: 0.945)
    static let actionTeal = Color(red: 0.031, green: 0.569, blue: 0.698)
    static let actionIndigo = Color(red: 0.310, green: 0.275, blue: 0.898)

    static let statusGreen = Color(red: 0.204, green: 0.827, blue: 0.600)
    static let statusAmber = Color(red: 0.984, green: 0.749, blue: 0.141)
    static let statusRose = Color(red: 0.984, green: 0.443, blue: 0.522)

    static let textPrimary = Color(red: 0.973, green: 0.980, blue: 0.988)
    static let textSecondary = Color(red: 0.580, green: 0.639, blue: 0.722)
    static let textMuted = Color(red: 0.392, green: 0.455, blue: 0.545)

    static let hairline = Color.white.opacity(0.08)

    static let actionGradient = LinearGradient(
        colors: [actionTeal, actionIndigo],
        startPoint: .topLeading,
        endPoint: .bottomTrailing
    )

    static let activeCardBorder = LinearGradient(
        colors: [accentCyan.opacity(0.60), accentIndigo.opacity(0.35)],
        startPoint: .topLeading,
        endPoint: .bottomTrailing
    )

    static let subtleCardBorder = LinearGradient(
        colors: [Color.white.opacity(0.14), Color.white.opacity(0.04)],
        startPoint: .topLeading,
        endPoint: .bottomTrailing
    )
}

private struct AppCardModifier: ViewModifier {
    var padding: CGFloat
    var cornerRadius: CGFloat
    var isHighlighted: Bool

    func body(content: Content) -> some View {
        content
            .padding(padding)
            .background(
                RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
                    .fill(AppTheme.surfaceCard)
            )
            .overlay(
                RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
                    .strokeBorder(
                        isHighlighted ? AppTheme.activeCardBorder : AppTheme.subtleCardBorder,
                        lineWidth: isHighlighted ? 1.2 : 1
                    )
            )
    }
}

private extension View {
    func appCard(padding: CGFloat = 12, cornerRadius: CGFloat = 16, highlighted: Bool = false) -> some View {
        modifier(AppCardModifier(padding: padding, cornerRadius: cornerRadius, isHighlighted: highlighted))
    }
}

private struct StatusPill: View {
    let icon: String?
    let text: String
    let tint: Color
    var showDot: Bool = false

    var body: some View {
        HStack(spacing: 5) {
            if showDot {
                Circle()
                    .fill(tint)
                    .frame(width: 6, height: 6)
            } else if let icon {
                Image(systemName: icon)
                    .font(.system(size: 10, weight: .semibold))
            }
            Text(text)
                .font(.system(size: 11, weight: .semibold))
                .lineLimit(1)
        }
        .foregroundColor(tint)
        .padding(.horizontal, 8)
        .padding(.vertical, 4)
        .background(Capsule().fill(tint.opacity(0.14)))
        .overlay(Capsule().strokeBorder(tint.opacity(0.28), lineWidth: 0.75))
    }
}

private struct SettingRow<Control: View>: View {
    let icon: String
    let tint: Color
    let title: String
    var subtitle: String? = nil
    @ViewBuilder let control: () -> Control

    var body: some View {
        HStack(spacing: 10) {
            Image(systemName: icon)
                .font(.system(size: 13, weight: .semibold))
                .foregroundColor(tint)
                .frame(width: 28, height: 28)
                .background(
                    RoundedRectangle(cornerRadius: 8, style: .continuous)
                        .fill(tint.opacity(0.16))
                )

            VStack(alignment: .leading, spacing: 1) {
                Text(title)
                    .font(.subheadline.weight(.medium))
                    .foregroundColor(AppTheme.textPrimary)
                if let subtitle {
                    Text(subtitle)
                        .font(.caption2)
                        .foregroundColor(AppTheme.textSecondary)
                        .lineLimit(2)
                }
            }

            Spacer(minLength: 6)

            control()
        }
        .padding(.vertical, 3)
    }
}

private struct SegmentedPillOption<Value: Hashable>: Identifiable {
    let id: Value
    let title: String
    let icon: String?
}

private struct SegmentedPillBar<Value: Hashable>: View {
    @Binding var selection: Value
    let options: [SegmentedPillOption<Value>]
    var compact: Bool = false

    var body: some View {
        HStack(spacing: 4) {
            ForEach(options) { option in
                let isSelected = selection == option.id
                Button {
                    withAnimation(.easeInOut(duration: 0.18)) {
                        selection = option.id
                    }
                } label: {
                    HStack(spacing: 5) {
                        if let icon = option.icon {
                            Image(systemName: icon)
                                .font(.system(size: compact ? 11 : 12, weight: .semibold))
                        }
                        Text(option.title)
                            .font(.system(size: compact ? 12 : 13, weight: .semibold))
                            .lineLimit(1)
                    }
                    .frame(maxWidth: .infinity)
                    .padding(.vertical, compact ? 6 : 8)
                    .padding(.horizontal, 6)
                    .foregroundColor(isSelected ? .white : AppTheme.textSecondary)
                    .background(
                        RoundedRectangle(cornerRadius: compact ? 8 : 10, style: .continuous)
                            .fill(isSelected ? AnyShapeStyle(AppTheme.actionGradient) : AnyShapeStyle(Color.clear))
                    )
                }
                .buttonStyle(.plain)
            }
        }
        .padding(3)
        .background(
            RoundedRectangle(cornerRadius: compact ? 10 : 13, style: .continuous)
                .fill(AppTheme.surfaceWell)
                .overlay(
                    RoundedRectangle(cornerRadius: compact ? 10 : 13, style: .continuous)
                        .strokeBorder(AppTheme.hairline, lineWidth: 1)
                )
        )
    }
}

struct ContentView: View {
    @StateObject private var pipManager = PiPManager()
    @Environment(\.scenePhase) private var scenePhase
    @Environment(\.openURL) private var openURL

    @State private var translationMode: String = SharedBridge.shared.translationMode
    @State private var speechSourceLanguage: String = SharedBridge.shared.speechSourceLanguage
    @State private var speechAuthorizationStatus: SFSpeechRecognizerAuthorizationStatus = SFSpeechRecognizer.authorizationStatus()
    @State private var targetLanguage: String = SharedBridge.shared.targetLanguage
    @State private var orientationMode: ScreenOrientationMode = SharedBridge.shared.orientationMode
    @State private var smartMergeLines: Bool = SharedBridge.shared.smartMergeLines
    @State private var editingLandscape: Bool = false
    @State private var cropRect: NormalizedCropRect = SharedBridge.shared.cropRect(forLandscape: false)
    @State private var interactionMode: RegionInteractionMode = .adjust
    @State private var showFullRegionEditor = false
    @State private var showDiagnosticsDetail = false
    @State private var showEdgeSliders = false

    @State private var selectedPhotoItem: PhotosPickerItem?
    @State private var referenceImage: UIImage?

    private var discoveredExtensionBundleID: String? {
        guard let plugInsURL = Bundle.main.builtInPlugInsURL,
              let contents = try? FileManager.default.contentsOfDirectory(
                  at: plugInsURL,
                  includingPropertiesForKeys: nil,
                  options: .skipsHiddenFiles
              ) else {
            return nil
        }

        for url in contents where url.pathExtension == "appex" {
            if let bundleID = Bundle(url: url)?.bundleIdentifier, !bundleID.isEmpty {
                return bundleID
            }
        }
        return nil
    }

    private var broadcastExtensionBundleID: String? {
        if let discovered = discoveredExtensionBundleID {
            return discovered
        }
        guard let mainID = Bundle.main.bundleIdentifier, !mainID.isEmpty else {
            return nil
        }
        return "\(mainID).BroadcastExtension"
    }

    private var isExtensionEmbedded: Bool {
        discoveredExtensionBundleID != nil
    }

    private var isAppGroupReady: Bool {
        SharedBridge.shared.isAppGroupContainerAvailable
    }

    var body: some View {
        NavigationStack {
            ZStack {
                AppTheme.canvasBg
                    .ignoresSafeArea()

                RadialGradient(
                    colors: [AppTheme.canvasGlow.opacity(0.45), Color.clear],
                    center: .top,
                    startRadius: 20,
                    endRadius: 360
                )
                .ignoresSafeArea()

                VStack(spacing: 0) {
                    pinnedControlDock
                        .padding(.horizontal, 14)
                        .padding(.top, 6)
                        .padding(.bottom, 10)

                    Rectangle()
                        .fill(AppTheme.hairline)
                        .frame(height: 1)

                    ScrollView(showsIndicators: false) {
                        VStack(spacing: 12) {
                            modeSelectionSection

                            if translationMode == "audio" {
                                audioSettingsSection
                            }

                            diagnosticsSection
                            settingsSection

                            if translationMode == "ocr" {
                                cropSection
                            }

                            quickGuideFooter
                        }
                        .padding(.horizontal, 14)
                        .padding(.vertical, 12)
                    }
                }
            }
            .navigationTitle("ScreenTranslator")
            .navigationBarTitleDisplayMode(.inline)
            .toolbarColorScheme(.dark, for: .navigationBar)
            .onAppear {
                syncFromBridge()
            }
            .onChange(of: scenePhase) { newPhase in
                if newPhase == .active {
                    speechAuthorizationStatus = SFSpeechRecognizer.authorizationStatus()
                    pipManager.refreshFromBridge()
                }
            }
            .onChange(of: selectedPhotoItem) { newItem in
                loadReferencePhoto(from: newItem)
            }
            .fullScreenCover(isPresented: $showFullRegionEditor) {
                FullScreenRegionEditorView(
                    editingLandscape: $editingLandscape,
                    cropRect: $cropRect,
                    interactionMode: $interactionMode,
                    referenceImage: referenceImage,
                    onCommit: saveActiveCropRect,
                    onReset: resetCurrentCropToDefaults
                )
                .preferredColorScheme(.dark)
            }
        }
        .tint(AppTheme.accentCyan)
        .preferredColorScheme(.dark)
    }

    private var pinnedControlDock: some View {
        VStack(spacing: 8) {
            HStack(spacing: 8) {
                StatusPill(
                    icon: nil,
                    text: pipManager.isPiPActive
                        ? "PiP đang nổi"
                        : (pipManager.isPiPPossible ? "PiP sẵn sàng" : "Khởi tạo PiP..."),
                    tint: pipManager.isPiPActive
                        ? AppTheme.statusGreen
                        : (pipManager.isPiPPossible ? AppTheme.accentCyan : AppTheme.statusAmber),
                    showDot: true
                )

                Spacer()

                Button {
                    pipManager.runTranslationSelfTest()
                } label: {
                    HStack(spacing: 5) {
                        if pipManager.isTestingTranslation {
                            ProgressView()
                                .scaleEffect(0.68)
                                .tint(AppTheme.accentCyan)
                        } else {
                            Image(systemName: "play.fill")
                                .font(.system(size: 10, weight: .bold))
                        }
                        Text("Dịch thử")
                            .font(.system(size: 11, weight: .semibold))
                    }
                    .foregroundColor(AppTheme.accentCyan)
                    .padding(.horizontal, 10)
                    .padding(.vertical, 5)
                    .background(Capsule().fill(AppTheme.accentCyan.opacity(0.14)))
                    .overlay(Capsule().strokeBorder(AppTheme.accentCyan.opacity(0.32), lineWidth: 0.75))
                }
                .buttonStyle(.plain)
                .disabled(pipManager.isTestingTranslation)
            }

            PiPDisplayView(
                displayLayer: pipManager.displayLayer,
                onAttach: {
                    pipManager.notifyDisplayLayerAttached()
                }
            )
            .aspectRatio(3.0, contentMode: .fit)
            .frame(maxHeight: 84)
            .background(AppTheme.surfaceWell)
            .clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
            .overlay(
                RoundedRectangle(cornerRadius: 12, style: .continuous)
                    .strokeBorder(
                        pipManager.isPiPActive ? AnyShapeStyle(AppTheme.activeCardBorder) : AnyShapeStyle(AppTheme.hairline),
                        lineWidth: pipManager.isPiPActive ? 1.5 : 1
                    )
            )

            HStack(spacing: 8) {
                Button {
                    pipManager.togglePiP()
                } label: {
                    HStack(spacing: 6) {
                        Image(systemName: pipManager.isPiPActive ? "pip.exit" : "pip.enter")
                            .font(.system(size: 13, weight: .semibold))
                        Text(pipManager.isPiPActive ? "Tắt PiP" : "Bật PiP")
                            .font(.system(size: 13, weight: .semibold))
                            .lineLimit(1)
                    }
                    .foregroundColor(pipManager.isPiPActive ? AppTheme.statusAmber : AppTheme.textPrimary)
                    .padding(.horizontal, 14)
                    .frame(height: 42)
                    .fixedSize(horizontal: true, vertical: false)
                    .background(
                        RoundedRectangle(cornerRadius: 12, style: .continuous)
                            .fill(pipManager.isPiPActive ? AppTheme.statusAmber.opacity(0.16) : AppTheme.surfaceElevated)
                    )
                    .overlay(
                        RoundedRectangle(cornerRadius: 12, style: .continuous)
                            .strokeBorder(
                                pipManager.isPiPActive ? AppTheme.statusAmber.opacity(0.45) : Color.white.opacity(0.14),
                                lineWidth: 1
                            )
                    )
                }
                .buttonStyle(.plain)
                .disabled(!pipManager.pipSupported)
                .opacity(pipManager.pipSupported ? 1.0 : 0.5)

                ZStack {
                    RoundedRectangle(cornerRadius: 12, style: .continuous)
                        .fill(isExtensionEmbedded ? AnyShapeStyle(AppTheme.actionGradient) : AnyShapeStyle(AppTheme.surfaceElevated))
                        .overlay(
                            RoundedRectangle(cornerRadius: 12, style: .continuous)
                                .strokeBorder(Color.white.opacity(isExtensionEmbedded ? 0.2 : 0.08), lineWidth: 1)
                        )
                        .frame(height: 42)
                        .overlay(
                            HStack(spacing: 7) {
                                Image(systemName: "record.circle.fill")
                                    .font(.system(size: 14, weight: .semibold))
                                Text("Bắt đầu / Dừng dịch")
                                    .font(.system(size: 13, weight: .semibold))
                                    .lineLimit(1)
                            }
                            .foregroundColor(isExtensionEmbedded ? .white : AppTheme.textSecondary)
                        )
                        .allowsHitTesting(false)

                    BroadcastPickerRepresentable(preferredExtension: broadcastExtensionBundleID)
                        .frame(maxWidth: .infinity)
                        .frame(height: 42)
                }
            }

            if !pipManager.pipSupported {
                Text("Thiết bị hoặc trình giả lập hiện tại không hỗ trợ Picture-in-Picture.")
                    .font(.caption2)
                    .foregroundColor(AppTheme.statusAmber)
                    .frame(maxWidth: .infinity, alignment: .leading)
            } else if !pipManager.pipErrorMessage.isEmpty {
                Text(pipManager.pipErrorMessage)
                    .font(.caption2)
                    .foregroundColor(AppTheme.statusRose)
                    .frame(maxWidth: .infinity, alignment: .leading)
            }
        }
        .appCard(padding: 10, cornerRadius: 16, highlighted: pipManager.isPiPActive)
    }

    private var modeSelectionSection: some View {
        SegmentedPillBar(
            selection: $translationMode,
            options: [
                SegmentedPillOption(id: "ocr", title: "Quét chữ (OCR)", icon: "doc.text.viewfinder"),
                SegmentedPillOption(id: "audio", title: "Nghe Audio", icon: "waveform")
            ]
        )
        .onChange(of: translationMode) { newMode in
            SharedBridge.shared.translationMode = newMode
            speechAuthorizationStatus = SFSpeechRecognizer.authorizationStatus()
        }
    }

    private var audioSettingsSection: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 8) {
                Text("Nghe Livestream (Audio)")
                    .font(.subheadline.weight(.semibold))
                    .foregroundColor(AppTheme.textPrimary)
                Spacer()
                StatusPill(
                    icon: speechAuthorizationStatus == .authorized ? "checkmark.circle.fill" : "mic.slash.fill",
                    text: speechShortBadgeText,
                    tint: speechStatusColor
                )
            }

            VStack(alignment: .leading, spacing: 6) {
                Text("Giọng nói nguồn")
                    .font(.caption.weight(.medium))
                    .foregroundColor(AppTheme.textSecondary)

                SegmentedPillBar(
                    selection: $speechSourceLanguage,
                    options: [
                        SegmentedPillOption(id: "ja-JP", title: "Nhật", icon: nil),
                        SegmentedPillOption(id: "en-US", title: "Anh", icon: nil),
                        SegmentedPillOption(id: "zh-CN", title: "Trung", icon: nil),
                        SegmentedPillOption(id: "ko-KR", title: "Hàn", icon: nil)
                    ],
                    compact: true
                )
                .onChange(of: speechSourceLanguage) { newLocale in
                    SharedBridge.shared.speechSourceLanguage = newLocale
                }
            }

            if speechAuthorizationStatus != .authorized {
                Button {
                    requestSpeechPermission()
                } label: {
                    HStack(spacing: 6) {
                        Image(systemName: "waveform.and.mic")
                            .font(.system(size: 13, weight: .semibold))
                        Text(speechAuthorizationStatus == .denied ? "Mở Cài đặt cấp quyền Giọng nói" : "Cấp quyền Nhận diện giọng nói")
                            .font(.system(size: 13, weight: .semibold))
                    }
                    .frame(maxWidth: .infinity)
                    .padding(.vertical, 9)
                    .background(AppTheme.actionGradient)
                    .foregroundColor(.white)
                    .clipShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
                }
                .buttonStyle(.plain)

                Text("Cấp quyền tại đây trước khi Broadcast (Extension không tự hiện hộp thoại xin quyền).")
                    .font(.caption2)
                    .foregroundColor(AppTheme.textSecondary)
            }
        }
        .appCard(padding: 12)
    }

    private var speechShortBadgeText: String {
        switch speechAuthorizationStatus {
        case .authorized:
            return "Đã cấp quyền"
        case .denied:
            return "Bị từ chối"
        case .restricted:
            return "Bị hạn chế"
        case .notDetermined:
            return "Chưa cấp quyền"
        @unknown default:
            return "Chưa rõ"
        }
    }

    private var speechStatusColor: Color {
        switch speechAuthorizationStatus {
        case .authorized:
            return AppTheme.statusGreen
        case .denied:
            return AppTheme.statusRose
        default:
            return AppTheme.statusAmber
        }
    }

    private func requestSpeechPermission() {
        if speechAuthorizationStatus == .denied,
           let settingsURL = URL(string: UIApplication.openSettingsURLString) {
            openURL(settingsURL)
            return
        }

        SFSpeechRecognizer.requestAuthorization { status in
            DispatchQueue.main.async {
                speechAuthorizationStatus = status
            }
        }
    }

    private var diagnosticsSection: some View {
        let systemHealthy = isExtensionEmbedded && isAppGroupReady
        return VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 8) {
                Text("Bản dịch trực tiếp")
                    .font(.subheadline.weight(.semibold))
                    .foregroundColor(AppTheme.textPrimary)

                Spacer()

                StatusPill(
                    icon: systemHealthy ? "checkmark.shield.fill" : "exclamationmark.triangle.fill",
                    text: systemHealthy ? "Hệ thống sẵn sàng" : "Thiếu quyền/Extension",
                    tint: systemHealthy ? AppTheme.statusGreen : AppTheme.statusAmber
                )

                Button {
                    withAnimation(.easeInOut(duration: 0.2)) {
                        showDiagnosticsDetail.toggle()
                    }
                } label: {
                    Image(systemName: showDiagnosticsDetail ? "chevron.up" : "chevron.down")
                        .font(.system(size: 11, weight: .bold))
                        .foregroundColor(AppTheme.textSecondary)
                        .frame(width: 24, height: 24)
                        .background(Circle().fill(AppTheme.surfaceWell))
                }
                .buttonStyle(.plain)
            }

            VStack(alignment: .leading, spacing: 5) {
                if !pipManager.lastRecognizedSource.isEmpty {
                    Text(pipManager.lastRecognizedSource)
                        .font(.caption)
                        .foregroundColor(AppTheme.textSecondary)
                        .lineLimit(2)
                        .textSelection(.enabled)

                    Rectangle()
                        .fill(AppTheme.hairline)
                        .frame(height: 1)
                }

                HStack(alignment: .top, spacing: 8) {
                    RoundedRectangle(cornerRadius: 2)
                        .fill(AppTheme.accentCyan)
                        .frame(width: 3)
                        .padding(.vertical, 2)

                    Text(pipManager.latestTranslation)
                        .font(.subheadline.weight(.medium))
                        .foregroundColor(AppTheme.textPrimary)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .textSelection(.enabled)
                }
            }
            .padding(10)
            .background(
                RoundedRectangle(cornerRadius: 10, style: .continuous)
                    .fill(AppTheme.surfaceWell)
                    .overlay(
                        RoundedRectangle(cornerRadius: 10, style: .continuous)
                            .strokeBorder(AppTheme.hairline, lineWidth: 1)
                    )
            )

            if showDiagnosticsDetail || !systemHealthy {
                VStack(alignment: .leading, spacing: 4) {
                    Text("• ReplayKit: \(pipManager.extensionStatus)")
                        .font(.caption2)
                        .foregroundColor(AppTheme.textSecondary)

                    if !isExtensionEmbedded {
                        Text("• Thiếu BroadcastExtension.appex! Nếu cài qua SideStore/AltStore, KHÔNG chọn 'Remove App Extensions'.")
                            .font(.caption2)
                            .foregroundColor(AppTheme.statusRose)
                    }

                    if !isAppGroupReady {
                        Text("• App Group (\(SharedBridge.shared.appGroupID)) chưa hoạt động. Hãy cài IPA đã nhúng entitlements mới nhất.")
                            .font(.caption2)
                            .foregroundColor(AppTheme.statusRose)
                    }
                }
                .padding(.top, 2)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .appCard(padding: 12)
    }

    private var settingsSection: some View {
        VStack(alignment: .leading, spacing: 8) {
            SettingRow(icon: "globe", tint: AppTheme.accentCyan, title: "Ngôn ngữ đích") {
                SegmentedPillBar(
                    selection: $targetLanguage,
                    options: [
                        SegmentedPillOption(id: "vi", title: "Tiếng Việt", icon: nil),
                        SegmentedPillOption(id: "en", title: "English", icon: nil)
                    ],
                    compact: true
                )
                .frame(width: 164)
                .onChange(of: targetLanguage) { newValue in
                    SharedBridge.shared.targetLanguage = newValue
                }
            }

            if translationMode == "ocr" {
                Rectangle().fill(AppTheme.hairline).frame(height: 1)

                SettingRow(
                    icon: "iphone",
                    tint: AppTheme.accentIndigo,
                    title: "Hướng màn hình",
                    subtitle: "Chọn Ngang nếu game khóa xoay"
                ) {
                    Menu {
                        ForEach(ScreenOrientationMode.allCases) { mode in
                            Button {
                                orientationMode = mode
                            } label: {
                                if orientationMode == mode {
                                    Label(mode.title, systemImage: "checkmark")
                                } else {
                                    Text(mode.title)
                                }
                            }
                        }
                    } label: {
                        HStack(spacing: 4) {
                            Text(orientationMode.title)
                                .font(.caption.weight(.semibold))
                                .lineLimit(1)
                            Image(systemName: "chevron.up.chevron.down")
                                .font(.system(size: 10, weight: .semibold))
                        }
                        .foregroundColor(AppTheme.accentCyan)
                        .padding(.horizontal, 10)
                        .padding(.vertical, 6)
                        .background(
                            RoundedRectangle(cornerRadius: 8, style: .continuous)
                                .fill(AppTheme.surfaceWell)
                        )
                        .overlay(
                            RoundedRectangle(cornerRadius: 8, style: .continuous)
                                .strokeBorder(AppTheme.hairline, lineWidth: 1)
                        )
                    }
                    .onChange(of: orientationMode) { newMode in
                        SharedBridge.shared.orientationMode = newMode
                        switch newMode {
                        case .portrait:
                            switchEditingOrientation(landscape: false)
                        case .landscapeLeft, .landscapeRight:
                            switchEditingOrientation(landscape: true)
                        case .auto:
                            break
                        }
                    }
                }

                Rectangle().fill(AppTheme.hairline).frame(height: 1)

                SettingRow(
                    icon: "text.alignleft",
                    tint: AppTheme.statusGreen,
                    title: "Ghép dòng thông minh",
                    subtitle: "Nối dòng liền mạch theo thứ tự đọc"
                ) {
                    Toggle("", isOn: $smartMergeLines)
                        .labelsHidden()
                        .tint(AppTheme.accentCyan)
                        .onChange(of: smartMergeLines) { newValue in
                            SharedBridge.shared.smartMergeLines = newValue
                        }
                }
            }
        }
        .appCard(padding: 12)
    }

    private var cropSection: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 8) {
                Text("Vùng quét OCR")
                    .font(.subheadline.weight(.semibold))
                    .foregroundColor(AppTheme.textPrimary)

                Text(percentSummary)
                    .font(.system(size: 10, weight: .semibold, design: .monospaced))
                    .foregroundColor(AppTheme.accentCyan)
                    .padding(.horizontal, 7)
                    .padding(.vertical, 3)
                    .background(Capsule().fill(AppTheme.accentCyan.opacity(0.12)))

                Spacer()

                Button {
                    resetCurrentCropToDefaults()
                } label: {
                    Text("Mặc định")
                        .font(.caption.weight(.semibold))
                        .foregroundColor(AppTheme.textSecondary)
                }
                .buttonStyle(.plain)
            }

            HStack(spacing: 6) {
                SegmentedPillBar(
                    selection: $editingLandscape,
                    options: [
                        SegmentedPillOption(id: false, title: "Đứng", icon: "iphone"),
                        SegmentedPillOption(id: true, title: "Ngang", icon: "iphone.landscape")
                    ],
                    compact: true
                )
                .frame(width: 136)
                .onChange(of: editingLandscape) { newIsLandscape in
                    cropRect = SharedBridge.shared.cropRect(forLandscape: newIsLandscape)
                }

                Spacer(minLength: 4)

                PhotosPicker(selection: $selectedPhotoItem, matching: .images) {
                    HStack(spacing: 4) {
                        Image(systemName: "photo")
                        Text(referenceImage == nil ? "Ảnh mẫu" : "Đổi ảnh")
                    }
                    .font(.caption.weight(.medium))
                    .foregroundColor(AppTheme.textPrimary)
                    .padding(.horizontal, 9)
                    .padding(.vertical, 6)
                    .background(
                        RoundedRectangle(cornerRadius: 8, style: .continuous)
                            .fill(AppTheme.surfaceWell)
                    )
                    .overlay(
                        RoundedRectangle(cornerRadius: 8, style: .continuous)
                            .strokeBorder(AppTheme.hairline, lineWidth: 1)
                    )
                }

                if referenceImage != nil {
                    Button {
                        referenceImage = nil
                        selectedPhotoItem = nil
                    } label: {
                        Image(systemName: "xmark.circle.fill")
                            .font(.system(size: 16))
                            .foregroundColor(AppTheme.statusRose)
                    }
                    .buttonStyle(.plain)
                }

                Button {
                    showFullRegionEditor = true
                } label: {
                    HStack(spacing: 4) {
                        Image(systemName: "arrow.up.left.and.arrow.down.right")
                        Text("Mở rộng")
                    }
                    .font(.caption.weight(.semibold))
                    .foregroundColor(AppTheme.accentCyan)
                    .padding(.horizontal, 9)
                    .padding(.vertical, 6)
                    .background(
                        RoundedRectangle(cornerRadius: 8, style: .continuous)
                            .fill(AppTheme.accentCyan.opacity(0.14))
                    )
                    .overlay(
                        RoundedRectangle(cornerRadius: 8, style: .continuous)
                            .strokeBorder(AppTheme.accentCyan.opacity(0.28), lineWidth: 0.75)
                    )
                }
                .buttonStyle(.plain)
            }

            InteractiveCropCanvas(
                cropRect: $cropRect,
                isLandscape: editingLandscape,
                interactionMode: interactionMode,
                referenceImage: referenceImage,
                onCommit: saveActiveCropRect
            )
            .frame(maxWidth: .infinity)
            .frame(height: editingLandscape ? 184 : 292)

            SegmentedPillBar(
                selection: $interactionMode,
                options: RegionInteractionMode.allCases.map {
                    SegmentedPillOption(id: $0, title: $0.title, icon: $0 == .adjust ? "slider.horizontal.3" : "pencil.and.outline")
                },
                compact: true
            )

            Button {
                withAnimation(.easeInOut(duration: 0.2)) {
                    showEdgeSliders.toggle()
                }
            } label: {
                HStack {
                    Text("Tinh chỉnh % từng cạnh")
                        .font(.caption.weight(.semibold))
                        .foregroundColor(AppTheme.textSecondary)
                    Spacer()
                    Image(systemName: showEdgeSliders ? "chevron.up" : "chevron.down")
                        .font(.system(size: 11, weight: .semibold))
                        .foregroundColor(AppTheme.textMuted)
                }
                .padding(.top, 2)
            }
            .buttonStyle(.plain)

            if showEdgeSliders {
                VStack(spacing: 8) {
                    CropSliderRow(title: "Cạnh Trái", value: leftEdgeBinding, range: 0.0...0.95)
                    CropSliderRow(title: "Cạnh Phải", value: rightEdgeBinding, range: 0.05...1.0)
                    CropSliderRow(title: "Cạnh Trên", value: topEdgeBinding, range: 0.0...0.95)
                    CropSliderRow(title: "Cạnh Dưới", value: bottomEdgeBinding, range: 0.05...1.0)
                }
                .padding(10)
                .background(
                    RoundedRectangle(cornerRadius: 10, style: .continuous)
                        .fill(AppTheme.surfaceWell)
                )
            }
        }
        .appCard(padding: 12)
    }

    private var quickGuideFooter: some View {
        HStack(spacing: 0) {
            guideStep(number: "1", text: "Bật PiP")
            Spacer(minLength: 4)
            Image(systemName: "chevron.right")
                .font(.system(size: 9, weight: .bold))
                .foregroundColor(AppTheme.textMuted)
            Spacer(minLength: 4)
            guideStep(number: "2", text: translationMode == "ocr" ? "Chọn vùng" : "Cấp quyền Mic")
            Spacer(minLength: 4)
            Image(systemName: "chevron.right")
                .font(.system(size: 9, weight: .bold))
                .foregroundColor(AppTheme.textMuted)
            Spacer(minLength: 4)
            guideStep(number: "3", text: "Bắt đầu dịch")
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 9)
        .background(
            RoundedRectangle(cornerRadius: 12, style: .continuous)
                .fill(AppTheme.surfaceCard.opacity(0.65))
                .overlay(
                    RoundedRectangle(cornerRadius: 12, style: .continuous)
                        .strokeBorder(AppTheme.hairline, lineWidth: 1)
                )
        )
    }

    private func guideStep(number: String, text: String) -> some View {
        HStack(spacing: 5) {
            Text(number)
                .font(.system(size: 10, weight: .bold))
                .foregroundColor(AppTheme.canvasBg)
                .frame(width: 16, height: 16)
                .background(Circle().fill(AppTheme.accentCyan))
            Text(text)
                .font(.caption2.weight(.medium))
                .foregroundColor(AppTheme.textSecondary)
                .lineLimit(1)
        }
    }

    private var percentSummary: String {
        let safe = cropRect.clamped()
        let x = Int((safe.x * 100).rounded())
        let y = Int((safe.y * 100).rounded())
        let w = Int((safe.width * 100).rounded())
        let h = Int((safe.height * 100).rounded())
        return "X:\(x)% Y:\(y)% R:\(w)% C:\(h)%"
    }

    private var leftEdgeBinding: Binding<Double> {
        Binding(
            get: { cropRect.x },
            set: { newLeft in
                let right = cropRect.x + cropRect.width
                let clampedLeft = min(max(newLeft, 0.0), right - 0.05)
                var updated = cropRect
                updated.x = clampedLeft
                updated.width = right - clampedLeft
                cropRect = updated.clamped()
                saveActiveCropRect(cropRect)
            }
        )
    }

    private var rightEdgeBinding: Binding<Double> {
        Binding(
            get: { cropRect.x + cropRect.width },
            set: { newRight in
                let clampedRight = max(min(newRight, 1.0), cropRect.x + 0.05)
                var updated = cropRect
                updated.width = clampedRight - cropRect.x
                cropRect = updated.clamped()
                saveActiveCropRect(cropRect)
            }
        )
    }

    private var topEdgeBinding: Binding<Double> {
        Binding(
            get: { cropRect.y },
            set: { newTop in
                let bottom = cropRect.y + cropRect.height
                let clampedTop = min(max(newTop, 0.0), bottom - 0.05)
                var updated = cropRect
                updated.y = clampedTop
                updated.height = bottom - clampedTop
                cropRect = updated.clamped()
                saveActiveCropRect(cropRect)
            }
        )
    }

    private var bottomEdgeBinding: Binding<Double> {
        Binding(
            get: { cropRect.y + cropRect.height },
            set: { newBottom in
                let clampedBottom = max(min(newBottom, 1.0), cropRect.y + 0.05)
                var updated = cropRect
                updated.height = clampedBottom - cropRect.y
                cropRect = updated.clamped()
                saveActiveCropRect(cropRect)
            }
        )
    }

    private func syncFromBridge() {
        let bridge = SharedBridge.shared
        translationMode = bridge.translationMode
        speechSourceLanguage = bridge.speechSourceLanguage
        speechAuthorizationStatus = SFSpeechRecognizer.authorizationStatus()
        targetLanguage = bridge.targetLanguage
        orientationMode = bridge.orientationMode
        smartMergeLines = bridge.smartMergeLines
        cropRect = bridge.cropRect(forLandscape: editingLandscape)
        pipManager.refreshFromBridge()
    }

    private func switchEditingOrientation(landscape: Bool) {
        editingLandscape = landscape
        cropRect = SharedBridge.shared.cropRect(forLandscape: landscape)
    }

    private func saveActiveCropRect(_ rect: NormalizedCropRect) {
        SharedBridge.shared.setCropRect(rect, forLandscape: editingLandscape)
    }

    private func resetCurrentCropToDefaults() {
        let defaultRect: NormalizedCropRect = editingLandscape ? .landscapeDefault : .portraitDefault
        cropRect = defaultRect
        saveActiveCropRect(defaultRect)
    }

    private func loadReferencePhoto(from item: PhotosPickerItem?) {
        guard let item else { return }
        Task {
            guard let data = try? await item.loadTransferable(type: Data.self),
                  let image = UIImage(data: data) else {
                return
            }
            await MainActor.run {
                referenceImage = image
                let imageIsLandscape = image.size.width > image.size.height
                if imageIsLandscape != editingLandscape {
                    switchEditingOrientation(landscape: imageIsLandscape)
                }
            }
        }
    }
}

private struct InteractiveCropCanvas: View {
    @Binding var cropRect: NormalizedCropRect
    let isLandscape: Bool
    let interactionMode: RegionInteractionMode
    let referenceImage: UIImage?
    let onCommit: (NormalizedCropRect) -> Void

    @State private var dragStartRect: NormalizedCropRect?
    @State private var activeHandle: DragHandle?

    private enum DragHandle: Equatable {
        case drawNew
        case move
        case topEdge
        case bottomEdge
        case leftEdge
        case rightEdge
        case topLeft
        case topRight
        case bottomLeft
        case bottomRight
    }

    private var canvasAspectRatio: CGFloat {
        if let referenceImage, referenceImage.size.height > 0 {
            return referenceImage.size.width / referenceImage.size.height
        }
        return isLandscape ? (19.5 / 9.0) : (9.0 / 19.5)
    }

    var body: some View {
        GeometryReader { outer in
            let fitted = fittedSize(in: outer.size, aspectRatio: canvasAspectRatio)

            ZStack {
                canvasContent(size: fitted)
                    .frame(width: fitted.width, height: fitted.height)
            }
            .frame(width: outer.size.width, height: outer.size.height)
        }
    }

    @ViewBuilder
    private func canvasContent(size: CGSize) -> some View {
        let safe = cropRect.clamped()
        let boxX = CGFloat(safe.x) * size.width
        let boxY = CGFloat(safe.y) * size.height
        let boxW = CGFloat(safe.width) * size.width
        let boxH = CGFloat(safe.height) * size.height

        ZStack(alignment: .topLeading) {
            if let referenceImage {
                Image(uiImage: referenceImage)
                    .resizable()
                    .scaledToFill()
                    .frame(width: size.width, height: size.height)
                    .clipped()
            } else {
                LinearGradient(
                    colors: [AppTheme.surfaceElevated, AppTheme.surfaceWell],
                    startPoint: .top,
                    endPoint: .bottom
                )
                mockupGrid(size: size)
            }

            // Dim outside selected region
            Path { path in
                path.addRect(CGRect(origin: .zero, size: size))
                path.addRect(CGRect(x: boxX, y: boxY, width: boxW, height: boxH))
            }
            .fill(Color.black.opacity(0.52), style: FillStyle(eoFill: true))

            // Highlighted selection box
            Rectangle()
                .fill(AppTheme.accentCyan.opacity(0.14))
                .overlay(
                    Rectangle()
                        .stroke(AppTheme.accentCyan, lineWidth: 2)
                )
                .frame(width: max(8, boxW), height: max(8, boxH))
                .offset(x: boxX, y: boxY)

            // Corner handles
            ForEach(0..<4, id: \.self) { index in
                let pt = cornerPoint(index: index, x: boxX, y: boxY, w: boxW, h: boxH)
                Circle()
                    .fill(Color.white)
                    .overlay(Circle().stroke(AppTheme.accentCyan, lineWidth: 2))
                    .frame(width: 14, height: 14)
                    .position(pt)
            }

            // Edge handles (Top, Bottom, Left, Right)
            edgeHandleView(isHorizontal: true, isActive: activeHandle == .topEdge)
                .position(x: boxX + boxW / 2, y: boxY)
            edgeHandleView(isHorizontal: true, isActive: activeHandle == .bottomEdge)
                .position(x: boxX + boxW / 2, y: boxY + boxH)
            edgeHandleView(isHorizontal: false, isActive: activeHandle == .leftEdge)
                .position(x: boxX, y: boxY + boxH / 2)
            edgeHandleView(isHorizontal: false, isActive: activeHandle == .rightEdge)
                .position(x: boxX + boxW, y: boxY + boxH / 2)
        }
        .frame(width: size.width, height: size.height)
        .clipShape(RoundedRectangle(cornerRadius: 10))
        .overlay(
            RoundedRectangle(cornerRadius: 10)
                .stroke(Color.white.opacity(0.25), lineWidth: 1)
        )
        .contentShape(Rectangle())
        .highPriorityGesture(
            DragGesture(minimumDistance: 0, coordinateSpace: .local)
                .onChanged { value in
                    handleDragChanged(value, in: size)
                }
                .onEnded { _ in
                    dragStartRect = nil
                    activeHandle = nil
                    onCommit(cropRect)
                }
        )
    }

    private func mockupGrid(size: CGSize) -> some View {
        ZStack {
            VStack(spacing: 6) {
                Image(systemName: isLandscape ? "iphone.landscape" : "iphone")
                    .font(.title2)
                    .foregroundColor(.white.opacity(0.35))
                Text(isLandscape ? "Màn hình Nằm ngang" : "Màn hình Đứng")
                    .font(.caption.weight(.medium))
                    .foregroundColor(.white.opacity(0.45))
            }
        }
        .frame(width: size.width, height: size.height)
    }

    private func edgeHandleView(isHorizontal: Bool, isActive: Bool) -> some View {
        Capsule()
            .fill(isActive ? AppTheme.statusAmber : Color.white)
            .overlay(Capsule().stroke(AppTheme.accentCyan, lineWidth: 1.5))
            .frame(width: isHorizontal ? 34 : 7, height: isHorizontal ? 7 : 34)
            .shadow(color: .black.opacity(0.45), radius: 2)
    }

    private func cornerPoint(index: Int, x: CGFloat, y: CGFloat, w: CGFloat, h: CGFloat) -> CGPoint {
        switch index {
        case 0: return CGPoint(x: x, y: y)
        case 1: return CGPoint(x: x + w, y: y)
        case 2: return CGPoint(x: x, y: y + h)
        default: return CGPoint(x: x + w, y: y + h)
        }
    }

    private func handleDragChanged(_ value: DragGesture.Value, in size: CGSize) {
        guard size.width > 1, size.height > 1 else { return }

        if dragStartRect == nil {
            let current = cropRect.clamped()
            dragStartRect = current
            activeHandle = resolveHandle(at: value.startLocation, rect: current, size: size)
        }

        guard let startRect = dragStartRect, let handle = activeHandle else { return }

        let startNorm = normalize(point: value.startLocation, in: size)
        let curNorm = normalize(point: value.location, in: size)
        let dx = curNorm.x - startNorm.x
        let dy = curNorm.y - startNorm.y
        let minSize = 0.05

        var next = startRect

        switch handle {
        case .drawNew:
            let minX = min(startNorm.x, curNorm.x)
            let minY = min(startNorm.y, curNorm.y)
            let maxX = max(startNorm.x, curNorm.x)
            let maxY = max(startNorm.y, curNorm.y)
            next = NormalizedCropRect(
                x: minX,
                y: minY,
                width: max(minSize, maxX - minX),
                height: max(minSize, maxY - minY)
            )

        case .move:
            next.x = min(max(startRect.x + dx, 0.0), 1.0 - startRect.width)
            next.y = min(max(startRect.y + dy, 0.0), 1.0 - startRect.height)

        case .topEdge:
            let bottom = startRect.y + startRect.height
            let newY = min(max(startRect.y + dy, 0.0), bottom - minSize)
            next = NormalizedCropRect(x: startRect.x, y: newY, width: startRect.width, height: bottom - newY)

        case .bottomEdge:
            let newBottom = max(min(startRect.y + startRect.height + dy, 1.0), startRect.y + minSize)
            next = NormalizedCropRect(x: startRect.x, y: startRect.y, width: startRect.width, height: newBottom - startRect.y)

        case .leftEdge:
            let right = startRect.x + startRect.width
            let newX = min(max(startRect.x + dx, 0.0), right - minSize)
            next = NormalizedCropRect(x: newX, y: startRect.y, width: right - newX, height: startRect.height)

        case .rightEdge:
            let newRight = max(min(startRect.x + startRect.width + dx, 1.0), startRect.x + minSize)
            next = NormalizedCropRect(x: startRect.x, y: startRect.y, width: newRight - startRect.x, height: startRect.height)

        case .topLeft:
            let right = startRect.x + startRect.width
            let bottom = startRect.y + startRect.height
            let newX = min(max(startRect.x + dx, 0.0), right - minSize)
            let newY = min(max(startRect.y + dy, 0.0), bottom - minSize)
            next = NormalizedCropRect(x: newX, y: newY, width: right - newX, height: bottom - newY)

        case .topRight:
            let bottom = startRect.y + startRect.height
            let newRight = max(min(startRect.x + startRect.width + dx, 1.0), startRect.x + minSize)
            let newY = min(max(startRect.y + dy, 0.0), bottom - minSize)
            next = NormalizedCropRect(x: startRect.x, y: newY, width: newRight - startRect.x, height: bottom - newY)

        case .bottomLeft:
            let right = startRect.x + startRect.width
            let newX = min(max(startRect.x + dx, 0.0), right - minSize)
            let newBottom = max(min(startRect.y + startRect.height + dy, 1.0), startRect.y + minSize)
            next = NormalizedCropRect(x: newX, y: startRect.y, width: right - newX, height: newBottom - startRect.y)

        case .bottomRight:
            let newRight = max(min(startRect.x + startRect.width + dx, 1.0), startRect.x + minSize)
            let newBottom = max(min(startRect.y + startRect.height + dy, 1.0), startRect.y + minSize)
            next = NormalizedCropRect(x: startRect.x, y: startRect.y, width: newRight - startRect.x, height: newBottom - startRect.y)
        }

        let clamped = next.clamped()
        cropRect = clamped
        onCommit(clamped)
    }

    private func resolveHandle(at point: CGPoint, rect: NormalizedCropRect, size: CGSize) -> DragHandle? {
        if interactionMode == .draw {
            return .drawNew
        }

        let boxX = CGFloat(rect.x) * size.width
        let boxY = CGFloat(rect.y) * size.height
        let boxW = CGFloat(rect.width) * size.width
        let boxH = CGFloat(rect.height) * size.height

        let cornerThreshold = min(22.0, max(10.0, min(boxW, boxH) * 0.28))
        let corners: [(DragHandle, CGPoint)] = [
            (.topLeft, CGPoint(x: boxX, y: boxY)),
            (.topRight, CGPoint(x: boxX + boxW, y: boxY)),
            (.bottomLeft, CGPoint(x: boxX, y: boxY + boxH)),
            (.bottomRight, CGPoint(x: boxX + boxW, y: boxY + boxH))
        ]

        var bestCorner: (handle: DragHandle, distance: CGFloat)?
        for (handle, corner) in corners {
            let d = hypot(point.x - corner.x, point.y - corner.y)
            if d <= cornerThreshold, bestCorner == nil || d < bestCorner!.distance {
                bestCorner = (handle, d)
            }
        }
        if let bestCorner {
            return bestCorner.handle
        }

        let edgeTolerance: CGFloat = 28
        var edgeCandidates: [(DragHandle, CGFloat)] = []

        if point.x >= boxX - edgeTolerance && point.x <= boxX + boxW + edgeTolerance {
            let topDist = abs(point.y - boxY)
            if topDist <= edgeTolerance {
                edgeCandidates.append((.topEdge, topDist))
            }
            let bottomDist = abs(point.y - (boxY + boxH))
            if bottomDist <= edgeTolerance {
                edgeCandidates.append((.bottomEdge, bottomDist))
            }
        }

        if point.y >= boxY - edgeTolerance && point.y <= boxY + boxH + edgeTolerance {
            let leftDist = abs(point.x - boxX)
            if leftDist <= edgeTolerance {
                edgeCandidates.append((.leftEdge, leftDist))
            }
            let rightDist = abs(point.x - (boxX + boxW))
            if rightDist <= edgeTolerance {
                edgeCandidates.append((.rightEdge, rightDist))
            }
        }

        if let closestEdge = edgeCandidates.min(by: { $0.1 < $1.1 }) {
            return closestEdge.0
        }

        let boxRect = CGRect(x: boxX, y: boxY, width: boxW, height: boxH)
        if boxRect.contains(point) {
            return .move
        }

        return nil
    }

    private func normalize(point: CGPoint, in size: CGSize) -> (x: Double, y: Double) {
        (
            x: min(max(Double(point.x / size.width), 0.0), 1.0),
            y: min(max(Double(point.y / size.height), 0.0), 1.0)
        )
    }

    private func fittedSize(in available: CGSize, aspectRatio: CGFloat) -> CGSize {
        guard available.width > 0, available.height > 0, aspectRatio > 0 else {
            return available
        }
        let availableRatio = available.width / available.height
        if availableRatio > aspectRatio {
            let height = available.height
            return CGSize(width: height * aspectRatio, height: height)
        } else {
            let width = available.width
            return CGSize(width: width, height: width / aspectRatio)
        }
    }
}

private struct FullScreenRegionEditorView: View {
    @Environment(\.dismiss) private var dismiss
    @Binding var editingLandscape: Bool
    @Binding var cropRect: NormalizedCropRect
    @Binding var interactionMode: RegionInteractionMode
    let referenceImage: UIImage?
    let onCommit: (NormalizedCropRect) -> Void
    let onReset: () -> Void

    var body: some View {
        NavigationStack {
            ZStack {
                AppTheme.canvasBg
                    .ignoresSafeArea()

                VStack(spacing: 10) {
                    HStack(spacing: 8) {
                        SegmentedPillBar(
                            selection: $editingLandscape,
                            options: [
                                SegmentedPillOption(id: false, title: "Đứng", icon: "iphone"),
                                SegmentedPillOption(id: true, title: "Ngang", icon: "iphone.landscape")
                            ],
                            compact: true
                        )
                        .frame(width: 148)
                        .onChange(of: editingLandscape) { newIsLandscape in
                            cropRect = SharedBridge.shared.cropRect(forLandscape: newIsLandscape)
                        }

                        SegmentedPillBar(
                            selection: $interactionMode,
                            options: RegionInteractionMode.allCases.map {
                                SegmentedPillOption(
                                    id: $0,
                                    title: $0 == .adjust ? "Từng cạnh" : "Vẽ mới",
                                    icon: $0 == .adjust ? "slider.horizontal.3" : "pencil.and.outline"
                                )
                            },
                            compact: true
                        )
                    }

                    InteractiveCropCanvas(
                        cropRect: $cropRect,
                        isLandscape: editingLandscape,
                        interactionMode: interactionMode,
                        referenceImage: referenceImage,
                        onCommit: onCommit
                    )
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                }
                .padding(14)
            }
            .navigationTitle("Chọn vùng dịch")
            .navigationBarTitleDisplayMode(.inline)
            .toolbarColorScheme(.dark, for: .navigationBar)
            .toolbar {
                ToolbarItem(placement: .navigationBarLeading) {
                    Button("Mặc định") {
                        onReset()
                    }
                    .foregroundColor(AppTheme.textSecondary)
                }
                ToolbarItem(placement: .navigationBarTrailing) {
                    Button("Xong") {
                        dismiss()
                    }
                    .fontWeight(.semibold)
                    .foregroundColor(AppTheme.accentCyan)
                }
            }
        }
        .tint(AppTheme.accentCyan)
        .preferredColorScheme(.dark)
    }
}

private struct CropSliderRow: View {
    let title: String
    @Binding var value: Double
    let range: ClosedRange<Double>

    var body: some View {
        VStack(alignment: .leading, spacing: 3) {
            HStack {
                Text(title)
                    .font(.caption.weight(.medium))
                    .foregroundColor(AppTheme.textPrimary)
                Spacer()
                Text("\(Int((value * 100).rounded()))%")
                    .font(.caption.monospacedDigit().weight(.semibold))
                    .foregroundColor(AppTheme.accentCyan)
            }
            Slider(value: $value, in: range, step: 0.01)
                .tint(AppTheme.accentCyan)
        }
    }
}

private struct PiPDisplayView: UIViewRepresentable {
    let displayLayer: AVSampleBufferDisplayLayer
    let onAttach: () -> Void

    func makeUIView(context: Context) -> LayerHostView {
        LayerHostView(displayLayer: displayLayer, onAttach: onAttach)
    }

    func updateUIView(_ uiView: LayerHostView, context: Context) {
        uiView.setNeedsLayout()
    }

    final class LayerHostView: UIView {
        private let displayLayer: AVSampleBufferDisplayLayer
        private let onAttach: () -> Void
        private var didNotifyOnLayout = false

        init(displayLayer: AVSampleBufferDisplayLayer, onAttach: @escaping () -> Void) {
            self.displayLayer = displayLayer
            self.onAttach = onAttach
            super.init(frame: .zero)
            layer.addSublayer(displayLayer)
        }

        required init?(coder: NSCoder) {
            fatalError("init(coder:) has not been implemented")
        }

        override func didMoveToWindow() {
            super.didMoveToWindow()
            if window != nil {
                onAttach()
            }
        }

        override func layoutSubviews() {
            super.layoutSubviews()
            displayLayer.frame = bounds
            if window != nil && bounds.width > 0 && bounds.height > 0 && !didNotifyOnLayout {
                didNotifyOnLayout = true
                onAttach()
            }
        }
    }
}

private struct BroadcastPickerRepresentable: UIViewRepresentable {
    let preferredExtension: String?

    func makeUIView(context: Context) -> PickerHostView {
        PickerHostView(preferredExtension: preferredExtension)
    }

    func updateUIView(_ uiView: PickerHostView, context: Context) {
        uiView.picker.preferredExtension = preferredExtension
        uiView.setNeedsLayout()
    }

    final class PickerHostView: UIView {
        let picker = RPSystemBroadcastPickerView(frame: .zero)

        init(preferredExtension: String?) {
            super.init(frame: .zero)
            picker.preferredExtension = preferredExtension
            picker.showsMicrophoneButton = false
            picker.backgroundColor = .clear
            addSubview(picker)
        }

        required init?(coder: NSCoder) {
            fatalError("init(coder:) has not been implemented")
        }

        override func layoutSubviews() {
            super.layoutSubviews()
            picker.frame = bounds
            for subview in picker.subviews {
                if let button = subview as? UIButton {
                    button.frame = picker.bounds
                    button.autoresizingMask = [.flexibleWidth, .flexibleHeight]
                    button.setImage(UIImage(), for: .normal)
                    button.setImage(UIImage(), for: .highlighted)
                    button.setTitle(nil, for: .normal)
                    button.tintColor = .clear
                    button.backgroundColor = .clear
                }
            }
        }
    }
}
