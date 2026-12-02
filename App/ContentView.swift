import AVFoundation
import ReplayKit
import SwiftUI

@main
struct ScreenTranslatorApp: App {
    var body: some Scene {
        WindowGroup {
            ContentView()
        }
    }
}

struct ContentView: View {
    @StateObject private var pipManager = PiPManager()
    @Environment(\.scenePhase) private var scenePhase

    @State private var targetLanguage: String = SharedBridge.shared.targetLanguage
    @State private var cropX: Double = SharedBridge.shared.cropX
    @State private var cropY: Double = SharedBridge.shared.cropY
    @State private var cropWidth: Double = SharedBridge.shared.cropWidth
    @State private var cropHeight: Double = SharedBridge.shared.cropHeight

    private var broadcastExtensionBundleID: String? {
        guard let mainID = Bundle.main.bundleIdentifier, !mainID.isEmpty else {
            return nil
        }
        return "\(mainID).BroadcastExtension"
    }

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(spacing: 18) {
                    controlSection
                    languageSection
                    cropSection
                    previewSection
                }
                .padding()
            }
            .navigationTitle("ScreenTranslator")
            .onAppear {
                syncFromBridge()
            }
            .onChange(of: scenePhase) { newPhase in
                if newPhase == .active {
                    pipManager.refreshTranslation()
                }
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
            }

            ZStack {
                RoundedRectangle(cornerRadius: 12)
                    .fill(Color.green)
                    .frame(height: 50)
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
                    .frame(height: 50)
                    .opacity(0.02)
            }
        }
    }

    private var languageSection: some View {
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
        .padding()
        .background(Color(.secondarySystemBackground))
        .cornerRadius(12)
    }

    private var cropSection: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack {
                Text("Vùng quét OCR trên màn hình")
                    .font(.headline)
                Spacer()
                Button("Mặc định") {
                    resetCropToDefaults()
                }
                .font(.caption)
            }

            CropSliderRow(title: "Vị trí X", value: $cropX, range: 0.0...0.95) {
                SharedBridge.shared.cropX = $0
            }
            CropSliderRow(title: "Vị trí Y", value: $cropY, range: 0.0...0.95) {
                SharedBridge.shared.cropY = $0
            }
            CropSliderRow(title: "Chiều rộng", value: $cropWidth, range: 0.05...1.0) {
                SharedBridge.shared.cropWidth = $0
            }
            CropSliderRow(title: "Chiều cao", value: $cropHeight, range: 0.05...1.0) {
                SharedBridge.shared.cropHeight = $0
            }

            GeometryReader { geo in
                let clampedWidth = min(cropWidth, 1.0 - cropX)
                let clampedHeight = min(cropHeight, 1.0 - cropY)
                ZStack(alignment: .topLeading) {
                    RoundedRectangle(cornerRadius: 8)
                        .fill(Color.black.opacity(0.12))
                    RoundedRectangle(cornerRadius: 4)
                        .stroke(Color.blue, lineWidth: 2)
                        .background(Color.blue.opacity(0.2))
                        .frame(
                            width: max(8, geo.size.width * clampedWidth),
                            height: max(8, geo.size.height * clampedHeight)
                        )
                        .offset(
                            x: geo.size.width * cropX,
                            y: geo.size.height * cropY
                        )
                }
            }
            .frame(height: 110)
            .cornerRadius(8)
        }
        .padding()
        .background(Color(.secondarySystemBackground))
        .cornerRadius(12)
    }

    private var previewSection: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text("Bản dịch gần nhất (Xem trước PiP)")
                .font(.headline)

            PiPDisplayView(displayLayer: pipManager.displayLayer)
                .aspectRatio(3.0, contentMode: .fit)
                .cornerRadius(10)
                .overlay(
                    RoundedRectangle(cornerRadius: 10)
                        .stroke(Color.gray.opacity(0.3), lineWidth: 1)
                )

            Text(pipManager.latestTranslation)
                .font(.body)
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(10)
                .background(Color(.tertiarySystemBackground))
                .cornerRadius(8)
                .textSelection(.enabled)
        }
        .padding()
        .background(Color(.secondarySystemBackground))
        .cornerRadius(12)
    }

    private func syncFromBridge() {
        targetLanguage = SharedBridge.shared.targetLanguage
        cropX = SharedBridge.shared.cropX
        cropY = SharedBridge.shared.cropY
        cropWidth = SharedBridge.shared.cropWidth
        cropHeight = SharedBridge.shared.cropHeight
        pipManager.refreshTranslation()
    }

    private func resetCropToDefaults() {
        cropX = SharedBridge.Defaults.cropX
        cropY = SharedBridge.Defaults.cropY
        cropWidth = SharedBridge.Defaults.cropWidth
        cropHeight = SharedBridge.Defaults.cropHeight

        SharedBridge.shared.cropX = cropX
        SharedBridge.shared.cropY = cropY
        SharedBridge.shared.cropWidth = cropWidth
        SharedBridge.shared.cropHeight = cropHeight
    }
}

private struct CropSliderRow: View {
    let title: String
    @Binding var value: Double
    let range: ClosedRange<Double>
    let onCommit: (Double) -> Void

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
                .onChange(of: value) { newValue in
                    onCommit(newValue)
                }
        }
    }
}

private struct PiPDisplayView: UIViewRepresentable {
    let displayLayer: AVSampleBufferDisplayLayer

    func makeUIView(context: Context) -> LayerHostView {
        LayerHostView(displayLayer: displayLayer)
    }

    func updateUIView(_ uiView: LayerHostView, context: Context) {
        uiView.setNeedsLayout()
    }

    final class LayerHostView: UIView {
        private let displayLayer: AVSampleBufferDisplayLayer

        init(displayLayer: AVSampleBufferDisplayLayer) {
            self.displayLayer = displayLayer
            super.init(frame: .zero)
            layer.addSublayer(displayLayer)
        }

        required init?(coder: NSCoder) {
            fatalError("init(coder:) has not been implemented")
        }

        override func layoutSubviews() {
            super.layoutSubviews()
            displayLayer.frame = bounds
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
                }
            }
        }
    }
}
