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
            return "Chỉnh từng cạnh / Kéo khung"
        case .draw:
            return "Vẽ lại từ đầu"
        }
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
    @State private var readingDirection: TextReadingDirection = SharedBridge.shared.readingDirection
    @State private var smartMergeLines: Bool = SharedBridge.shared.smartMergeLines
    @State private var editingLandscape: Bool = false
    @State private var cropRect: NormalizedCropRect = SharedBridge.shared.cropRect(forLandscape: false)
    @State private var interactionMode: RegionInteractionMode = .adjust
    @State private var showFullRegionEditor = false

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
            VStack(spacing: 0) {
                pinnedPiPHeader
                    .padding(.horizontal)
                    .padding(.top, 8)
                    .padding(.bottom, 10)
                    .background(Color(.systemBackground))

                Divider()

                ScrollView {
                    VStack(spacing: 16) {
                        modeSelectionSection
                        if translationMode == "audio" {
                            audioSettingsSection
                        }
                        controlSection
                        diagnosticsSection
                        settingsSection
                        if translationMode == "ocr" {
                            cropSection
                        }
                    }
                    .padding()
                }
            }
            .navigationTitle("ScreenTranslator")
            .navigationBarTitleDisplayMode(.inline)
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
            }
        }
    }

    private var pinnedPiPHeader: some View {
        VStack(spacing: 8) {
            PiPDisplayView(
                displayLayer: pipManager.displayLayer,
                onAttach: {
                    pipManager.notifyDisplayLayerAttached()
                }
            )
            .aspectRatio(3.0, contentMode: .fit)
            .frame(maxHeight: 112)
            .cornerRadius(10)
            .overlay(
                RoundedRectangle(cornerRadius: 10)
                    .stroke(pipManager.isPiPActive ? Color.blue : Color.gray.opacity(0.35), lineWidth: pipManager.isPiPActive ? 2 : 1)
            )

            HStack(spacing: 8) {
                Circle()
                    .fill(pipManager.isPiPActive ? Color.blue : (pipManager.isPiPPossible ? Color.green : Color.orange))
                    .frame(width: 8, height: 8)
                Text(pipManager.isPiPActive ? "PiP đang bật nổi" : (pipManager.isPiPPossible ? "PiP sẵn sàng" : "Đang chuẩn bị PiP..."))
                    .font(.caption.weight(.medium))
                    .foregroundColor(.secondary)
                Spacer()
                Button {
                    pipManager.runTranslationSelfTest()
                } label: {
                    HStack(spacing: 4) {
                        if pipManager.isTestingTranslation {
                            ProgressView()
                                .scaleEffect(0.7)
                        } else {
                            Image(systemName: "play.circle.fill")
                        }
                        Text("Dịch thử lên PiP")
                    }
                    .font(.caption.weight(.semibold))
                    .padding(.horizontal, 10)
                    .padding(.vertical, 5)
                    .background(Color.blue.opacity(0.14))
                    .cornerRadius(8)
                }
                .disabled(pipManager.isTestingTranslation)
            }
        }
    }

    private var modeSelectionSection: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text("Chế độ dịch")
                .font(.headline)

            Picker("Chế độ dịch", selection: $translationMode) {
                Text("Quét chữ (OCR)").tag("ocr")
                Text("Nghe Livestream (Audio)").tag("audio")
            }
            .pickerStyle(.segmented)
            .onChange(of: translationMode) { newMode in
                SharedBridge.shared.translationMode = newMode
                speechAuthorizationStatus = SFSpeechRecognizer.authorizationStatus()
            }
        }
        .padding()
        .background(Color(.secondarySystemBackground))
        .cornerRadius(12)
    }

    private var audioSettingsSection: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("Cài đặt Nghe Livestream (Audio)")
                .font(.headline)

            VStack(alignment: .leading, spacing: 6) {
                Text("Ngôn ngữ giọng nói nguồn")
                    .font(.subheadline.weight(.medium))

                Picker("Ngôn ngữ giọng nói nguồn", selection: $speechSourceLanguage) {
                    Text("Tiếng Nhật").tag("ja-JP")
                    Text("Tiếng Anh").tag("en-US")
                    Text("Tiếng Trung").tag("zh-CN")
                    Text("Tiếng Hàn").tag("ko-KR")
                }
                .pickerStyle(.segmented)
                .onChange(of: speechSourceLanguage) { newLocale in
                    SharedBridge.shared.speechSourceLanguage = newLocale
                }
            }

            HStack(spacing: 8) {
                Image(systemName: speechAuthorizationStatus == .authorized ? "checkmark.circle.fill" : "mic.slash.circle.fill")
                    .foregroundColor(speechAuthorizationStatus == .authorized ? .green : .orange)
                Text(speechStatusText)
                    .font(.caption.weight(.medium))
                    .foregroundColor(speechAuthorizationStatus == .denied ? .red : .secondary)
            }

            if speechAuthorizationStatus != .authorized {
                Button {
                    requestSpeechPermission()
                } label: {
                    HStack(spacing: 8) {
                        Image(systemName: "waveform.and.mic")
                        Text(speechAuthorizationStatus == .denied ? "Mở Cài đặt cấp quyền Giọng nói" : "Cấp quyền Nhận diện giọng nói")
                            .fontWeight(.semibold)
                    }
                    .frame(maxWidth: .infinity)
                    .padding(.vertical, 10)
                    .background(Color.indigo)
                    .foregroundColor(.white)
                    .cornerRadius(10)
                }
            }

            Text("Lưu ý: Vui lòng cấp quyền Nhận diện giọng nói tại đây trước khi bấm Broadcast, vì Broadcast Extension không tự hiện bảng xin quyền của iOS.")
                .font(.caption)
                .foregroundColor(.secondary)
        }
        .padding()
        .background(Color(.secondarySystemBackground))
        .cornerRadius(12)
    }

    private var speechStatusText: String {
        switch speechAuthorizationStatus {
        case .authorized:
            return "Quyền Nhận diện giọng nói: Đã cấp phép"
        case .denied:
            return "Quyền Nhận diện giọng nói: Đã bị từ chối"
        case .restricted:
            return "Quyền Nhận diện giọng nói: Bị hạn chế trên thiết bị"
        case .notDetermined:
            return "Quyền Nhận diện giọng nói: Chưa cấp quyền"
        @unknown default:
            return "Quyền Nhận diện giọng nói: Không xác định"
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

    private var controlSection: some View {
        VStack(spacing: 12) {
            Button {
                pipManager.togglePiP()
            } label: {
                HStack(spacing: 10) {
                    Image(systemName: pipManager.isPiPActive ? "pip.exit" : "pip.enter")
                    Text(pipManager.isPiPActive ? "Tắt cửa sổ nổi PiP" : "Bật cửa sổ nổi PiP")
                        .fontWeight(.semibold)
                }
                .frame(maxWidth: .infinity)
                .padding(.vertical, 14)
                .background(pipManager.isPiPActive ? Color.orange : Color.blue)
                .foregroundColor(.white)
                .cornerRadius(12)
            }
            .disabled(!pipManager.pipSupported)

            if !pipManager.pipSupported {
                Text("Thiết bị hoặc trình giả lập hiện tại không hỗ trợ Picture-in-Picture.")
                    .font(.caption)
                    .foregroundColor(.secondary)
            } else if !pipManager.pipErrorMessage.isEmpty {
                Text(pipManager.pipErrorMessage)
                    .font(.caption)
                    .foregroundColor(.red)
                    .frame(maxWidth: .infinity, alignment: .leading)
            }

            ZStack {
                RoundedRectangle(cornerRadius: 12)
                    .fill(isExtensionEmbedded ? Color.green : Color.gray)
                    .frame(height: 52)
                    .overlay(
                        HStack(spacing: 10) {
                            Image(systemName: "record.circle")
                            Text("Bắt đầu / Dừng quay màn hình (ReplayKit)")
                                .fontWeight(.semibold)
                        }
                        .foregroundColor(.white)
                    )

                BroadcastPickerRepresentable(preferredExtension: broadcastExtensionBundleID)
                    .frame(maxWidth: .infinity)
                    .frame(height: 52)
            }
        }
    }

    private var diagnosticsSection: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 6) {
                Image(systemName: (isExtensionEmbedded && isAppGroupReady) ? "checkmark.shield.fill" : "exclamationmark.triangle.fill")
                    .foregroundColor((isExtensionEmbedded && isAppGroupReady) ? .green : .orange)
                Text("Trạng thái & Kết quả dịch")
                    .font(.subheadline.weight(.semibold))
            }

            Text("• ReplayKit: \(pipManager.extensionStatus)")
                .font(.caption)
                .foregroundColor(.secondary)

            if !pipManager.lastRecognizedSource.isEmpty {
                Text("• Nội dung gốc: \(pipManager.lastRecognizedSource)")
                    .font(.caption)
                    .foregroundColor(.primary)
                    .textSelection(.enabled)
            }

            Text("• Bản dịch: \(pipManager.latestTranslation)")
                .font(.caption.weight(.medium))
                .foregroundColor(.blue)
                .textSelection(.enabled)

            if !isExtensionEmbedded {
                Text("• Cảnh báo: Không tìm thấy BroadcastExtension.appex! Nếu cài qua SideStore/AltStore, vui lòng KHÔNG chọn 'Remove App Extensions'.")
                    .font(.caption)
                    .foregroundColor(.red)
            }

            if !isAppGroupReady {
                Text("• Cảnh báo: App Group (\(SharedBridge.shared.appGroupID)) chưa được cấp quyền. Hãy cài bản IPA có nhúng entitlements mới nhất.")
                    .font(.caption)
                    .foregroundColor(.red)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(12)
        .background(Color(.secondarySystemBackground))
        .cornerRadius(12)
    }

    private var settingsSection: some View {
        VStack(alignment: .leading, spacing: 14) {
            VStack(alignment: .leading, spacing: 8) {
                Text("Ngôn ngữ đích")
                    .font(.headline)

                Picker("Ngôn ngữ đích", selection: $targetLanguage) {
                    Text("Tiếng Việt").tag("vi")
                    Text("English").tag("en")
                }
                .pickerStyle(.segmented)
                .onChange(of: targetLanguage) { newValue in
                    SharedBridge.shared.targetLanguage = newValue
                }
            }

            if translationMode == "ocr" {
                Divider()

                VStack(alignment: .leading, spacing: 8) {
                    Text("Chế độ xoay màn hình khi dịch")
                        .font(.headline)

                    Picker("Hướng màn hình", selection: $orientationMode) {
                        ForEach(ScreenOrientationMode.allCases) { mode in
                            Text(mode.title).tag(mode)
                        }
                    }
                    .pickerStyle(.menu)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(.horizontal, 12)
                    .padding(.vertical, 8)
                    .background(Color(.tertiarySystemBackground))
                    .cornerRadius(8)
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

                    Text("• Tự động: tự nhận biết điện thoại đang đứng hay nằm ngang và áp dụng đúng vùng cắt tương ứng. Chọn Ngang (Trái/Phải) nếu game khóa hướng xoay.")
                        .font(.caption)
                        .foregroundColor(.secondary)
                }

                Divider()

                VStack(alignment: .leading, spacing: 10) {
                    Text("Xử lý chữ OCR (kiểu LunaTranslator)")
                        .font(.headline)

                    Picker("Chiều đọc chữ", selection: $readingDirection) {
                        ForEach(TextReadingDirection.allCases) { dir in
                            Text(dir.title).tag(dir)
                        }
                    }
                    .pickerStyle(.segmented)
                    .onChange(of: readingDirection) { newDir in
                        SharedBridge.shared.readingDirection = newDir
                    }

                    Toggle("Ghép dòng thông minh thành câu", isOn: $smartMergeLines)
                        .font(.subheadline)
                        .onChange(of: smartMergeLines) { newValue in
                            SharedBridge.shared.smartMergeLines = newValue
                        }

                    Text("• Bật ghép dòng để nối các câu hội thoại bị xuống dòng thành 1 câu hoàn chỉnh trước khi dịch; chọn Dọc (Manga) nếu đọc truyện cột dọc từ phải sang trái.")
                        .font(.caption)
                        .foregroundColor(.secondary)
                }
            }
        }
        .padding()
        .background(Color(.secondarySystemBackground))
        .cornerRadius(12)
    }

    private var cropSection: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack {
                Text("Chọn vùng dịch (Bôi vùng)")
                    .font(.headline)
                Spacer()
                Button("Mặc định") {
                    resetCurrentCropToDefaults()
                }
                .font(.caption)
            }

            Picker("Cấu hình vùng theo hướng", selection: $editingLandscape) {
                Text("Vùng Màn hình Đứng").tag(false)
                Text("Vùng Màn hình Ngang").tag(true)
            }
            .pickerStyle(.segmented)
            .onChange(of: editingLandscape) { newIsLandscape in
                cropRect = SharedBridge.shared.cropRect(forLandscape: newIsLandscape)
            }

            Picker("Thao tác bôi vùng", selection: $interactionMode) {
                ForEach(RegionInteractionMode.allCases) { mode in
                    Text(mode.title).tag(mode)
                }
            }
            .pickerStyle(.segmented)

            HStack(spacing: 10) {
                PhotosPicker(selection: $selectedPhotoItem, matching: .images) {
                    Label(referenceImage == nil ? "Ảnh game/truyện mẫu" : "Đổi ảnh mẫu", systemImage: "photo")
                        .font(.caption.weight(.medium))
                        .padding(.horizontal, 10)
                        .padding(.vertical, 7)
                        .background(Color(.tertiarySystemBackground))
                        .cornerRadius(8)
                }

                if referenceImage != nil {
                    Button {
                        referenceImage = nil
                        selectedPhotoItem = nil
                    } label: {
                        Label("Xóa ảnh", systemImage: "xmark.circle")
                            .font(.caption)
                            .foregroundColor(.red)
                    }
                }

                Spacer()

                Button {
                    showFullRegionEditor = true
                } label: {
                    Label("Mở rộng", systemImage: "arrow.up.left.and.arrow.down.right")
                        .font(.caption.weight(.semibold))
                        .padding(.horizontal, 10)
                        .padding(.vertical, 7)
                        .background(Color.blue.opacity(0.15))
                        .cornerRadius(8)
                }
            }

            InteractiveCropCanvas(
                cropRect: $cropRect,
                isLandscape: editingLandscape,
                interactionMode: interactionMode,
                referenceImage: referenceImage,
                onCommit: saveActiveCropRect
            )
            .frame(maxWidth: .infinity)
            .frame(height: editingLandscape ? 190 : 320)

            Text("Kéo trực tiếp 4 thanh cạnh (trên, dưới, trái, phải) hoặc 4 góc để chỉnh từng cạnh; kéo ở giữa để dời khung (\(percentSummary)).")
                .font(.caption)
                .foregroundColor(.secondary)

            DisclosureGroup("Tinh chỉnh từng cạnh theo %") {
                VStack(spacing: 10) {
                    CropSliderRow(title: "Cạnh Trái", value: leftEdgeBinding, range: 0.0...0.95)
                    CropSliderRow(title: "Cạnh Phải", value: rightEdgeBinding, range: 0.05...1.0)
                    CropSliderRow(title: "Cạnh Trên", value: topEdgeBinding, range: 0.0...0.95)
                    CropSliderRow(title: "Cạnh Dưới", value: bottomEdgeBinding, range: 0.05...1.0)
                }
                .padding(.top, 8)
            }
            .font(.subheadline)
        }
        .padding()
        .background(Color(.secondarySystemBackground))
        .cornerRadius(12)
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
        readingDirection = bridge.readingDirection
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
                    colors: [Color(red: 0.12, green: 0.14, blue: 0.20), Color(red: 0.08, green: 0.09, blue: 0.13)],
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
            .fill(Color.black.opacity(0.45), style: FillStyle(eoFill: true))

            // Highlighted selection box
            Rectangle()
                .fill(Color.cyan.opacity(0.16))
                .overlay(
                    Rectangle()
                        .stroke(Color.cyan, lineWidth: 2)
                )
                .frame(width: max(8, boxW), height: max(8, boxH))
                .offset(x: boxX, y: boxY)

            // Corner handles
            ForEach(0..<4, id: \.self) { index in
                let pt = cornerPoint(index: index, x: boxX, y: boxY, w: boxW, h: boxH)
                Circle()
                    .fill(Color.white)
                    .overlay(Circle().stroke(Color.cyan, lineWidth: 2))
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
            .fill(isActive ? Color.yellow : Color.white)
            .overlay(Capsule().stroke(Color.cyan, lineWidth: 1.5))
            .frame(width: isHorizontal ? 34 : 7, height: isHorizontal ? 7 : 34)
            .shadow(color: .black.opacity(0.35), radius: 2)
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
            VStack(spacing: 12) {
                Picker("Hướng", selection: $editingLandscape) {
                    Text("Màn hình Đứng").tag(false)
                    Text("Màn hình Ngang").tag(true)
                }
                .pickerStyle(.segmented)
                .onChange(of: editingLandscape) { newIsLandscape in
                    cropRect = SharedBridge.shared.cropRect(forLandscape: newIsLandscape)
                }

                Picker("Thao tác", selection: $interactionMode) {
                    ForEach(RegionInteractionMode.allCases) { mode in
                        Text(mode.title).tag(mode)
                    }
                }
                .pickerStyle(.segmented)

                InteractiveCropCanvas(
                    cropRect: $cropRect,
                    isLandscape: editingLandscape,
                    interactionMode: interactionMode,
                    referenceImage: referenceImage,
                    onCommit: onCommit
                )
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            }
            .padding()
            .navigationTitle("Bôi vùng dịch")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .navigationBarLeading) {
                    Button("Mặc định") {
                        onReset()
                    }
                }
                ToolbarItem(placement: .navigationBarTrailing) {
                    Button("Xong") {
                        dismiss()
                    }
                    .fontWeight(.semibold)
                }
            }
        }
    }
}

private struct CropSliderRow: View {
    let title: String
    @Binding var value: Double
    let range: ClosedRange<Double>

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            HStack {
                Text(title)
                    .font(.subheadline)
                Spacer()
                Text("\(Int((value * 100).rounded()))%")
                    .font(.subheadline.monospacedDigit())
                    .foregroundColor(.secondary)
            }
            Slider(value: $value, in: range, step: 0.01)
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
