import CoreGraphics
import CoreImage
import CoreMedia
import Foundation
import ImageIO
import ReplayKit
import Vision

final class SampleHandler: RPBroadcastSampleHandler {
    private let stateLock = NSLock()
    private var lastScanTime: TimeInterval = 0
    private var isTranslating = false
    private var lastRecognizedText = ""
    private var lastTargetLanguage = ""
    private var lastOrientationTag = ""

    private let minimumScanInterval: TimeInterval = 0.8
    private let recognitionLanguages = ["ja", "zh-Hans", "zh-Hant", "en"]

    override func broadcastStarted(withSetupInfo setupInfo: [String: NSObject]?) {
        resetState()
        SharedBridge.shared.updateBroadcastResult(
            diagnosticStatus: "ReplayKit đang chạy — chờ khung hình..."
        )
    }

    override func broadcastPaused() {
        SharedBridge.shared.updateBroadcastResult(
            diagnosticStatus: "ReplayKit đang tạm dừng"
        )
    }

    override func broadcastResumed() {
        SharedBridge.shared.updateBroadcastResult(
            diagnosticStatus: "ReplayKit đã tiếp tục"
        )
    }

    override func broadcastFinished() {
        resetState()
        SharedBridge.shared.updateBroadcastResult(
            diagnosticStatus: "ReplayKit đã dừng"
        )
    }

    override func processSampleBuffer(_ sampleBuffer: CMSampleBuffer, with sampleBufferType: RPSampleBufferType) {
        guard sampleBufferType == .video else { return }

        autoreleasepool {
            processVideoFrame(sampleBuffer)
        }
    }

    private func resetState() {
        stateLock.lock()
        lastScanTime = 0
        isTranslating = false
        lastRecognizedText = ""
        lastTargetLanguage = ""
        lastOrientationTag = ""
        stateLock.unlock()
    }

    private func resetTranslatingState(clearCache: Bool) {
        stateLock.lock()
        isTranslating = false
        if clearCache {
            lastRecognizedText = ""
        }
        stateLock.unlock()
    }

    private func processVideoFrame(_ sampleBuffer: CMSampleBuffer) {
        let now = CFAbsoluteTimeGetCurrent()

        stateLock.lock()
        if isTranslating || (now - lastScanTime) < minimumScanInterval {
            stateLock.unlock()
            return
        }
        lastScanTime = now
        stateLock.unlock()

        guard let pixelBuffer = CMSampleBufferGetImageBuffer(sampleBuffer) else { return }

        let bridge = SharedBridge.shared
        let sampleOrientation = extractOrientation(from: sampleBuffer)
        let baseImage = CIImage(cvPixelBuffer: pixelBuffer)
        let (ciImage, isLandscape) = orientImage(
            baseImage,
            sampleOrientation: sampleOrientation,
            mode: bridge.orientationMode
        )

        let orientationTag = isLandscape ? "Nằm ngang" : "Màn hình đứng"
        let crop = bridge.cropRect(forLandscape: isLandscape)

        let extent = ciImage.extent
        let rectX = extent.origin.x + crop.x * extent.width
        let rectY = extent.origin.y + (1.0 - crop.y - crop.height) * extent.height
        let rectWidth = crop.width * extent.width
        let rectHeight = crop.height * extent.height

        let cropRect = CGRect(x: rectX, y: rectY, width: rectWidth, height: rectHeight).intersection(extent)
        guard !cropRect.isNull, cropRect.width >= 8, cropRect.height >= 8 else { return }

        let croppedImage = ciImage
            .cropped(to: cropRect)
            .transformed(by: CGAffineTransform(translationX: -cropRect.origin.x, y: -cropRect.origin.y))

        let recognizedText = recognizeText(in: croppedImage)
        guard !recognizedText.isEmpty else {
            updateDiagnosticIfChanged("Đang quét (\(orientationTag)) — chưa thấy chữ trong vùng chọn")
            return
        }

        let targetLanguage = bridge.targetLanguage

        stateLock.lock()
        if isTranslating || (recognizedText == lastRecognizedText && targetLanguage == lastTargetLanguage && orientationTag == lastOrientationTag) {
            stateLock.unlock()
            return
        }
        isTranslating = true
        lastRecognizedText = recognizedText
        lastTargetLanguage = targetLanguage
        lastOrientationTag = orientationTag
        stateLock.unlock()

        bridge.updateBroadcastResult(
            recognizedText: recognizedText,
            diagnosticStatus: "Đã nhận diện chữ -> đang dịch (\(orientationTag))..."
        )

        TranslationService.shared.translate(
            text: recognizedText,
            targetLanguage: targetLanguage
        ) { [weak self] result in
            guard let self else { return }
            switch result {
            case .success(let translated):
                self.resetTranslatingState(clearCache: false)
                SharedBridge.shared.updateBroadcastResult(
                    recognizedText: recognizedText,
                    translatedText: translated,
                    diagnosticStatus: "Đã dịch xong (\(orientationTag))"
                )

            case .failure(let error):
                self.resetTranslatingState(clearCache: true)
                SharedBridge.shared.updateBroadcastResult(
                    recognizedText: recognizedText,
                    diagnosticStatus: "Lỗi dịch (\(orientationTag)): \(error.localizedDescription)"
                )
            }
        }
    }

    private func updateDiagnosticIfChanged(_ status: String) {
        let bridge = SharedBridge.shared
        if bridge.diagnosticStatus != status {
            bridge.updateBroadcastResult(diagnosticStatus: status)
        }
    }

    private func extractOrientation(from sampleBuffer: CMSampleBuffer) -> CGImagePropertyOrientation {
        guard let rawValue = CMGetAttachment(
            sampleBuffer,
            key: RPVideoSampleOrientationKey as CFString,
            attachmentModeOut: nil
        ) as? NSNumber,
              let orientation = CGImagePropertyOrientation(rawValue: rawValue.uint32Value) else {
            return .up
        }
        return orientation
    }

    private func orientImage(
        _ baseImage: CIImage,
        sampleOrientation: CGImagePropertyOrientation,
        mode: ScreenOrientationMode
    ) -> (image: CIImage, isLandscape: Bool) {
        switch mode {
        case .auto:
            let oriented = sampleOrientation == .up ? baseImage : baseImage.oriented(sampleOrientation)
            let isLandscape = oriented.extent.width > oriented.extent.height
            return (oriented, isLandscape)

        case .portrait:
            let oriented = sampleOrientation == .up ? baseImage : baseImage.oriented(sampleOrientation)
            if oriented.extent.width <= oriented.extent.height {
                return (oriented, false)
            }
            let forcedPortrait = baseImage.extent.width <= baseImage.extent.height
                ? baseImage
                : baseImage.oriented(.right)
            return (forcedPortrait, false)

        case .landscapeLeft:
            let oriented = sampleOrientation == .up ? baseImage : baseImage.oriented(sampleOrientation)
            if oriented.extent.width > oriented.extent.height && sampleOrientation != .up {
                return (oriented, true)
            }
            if baseImage.extent.width > baseImage.extent.height {
                return (baseImage, true)
            }
            return (baseImage.oriented(.left), true)

        case .landscapeRight:
            let oriented = sampleOrientation == .up ? baseImage : baseImage.oriented(sampleOrientation)
            if oriented.extent.width > oriented.extent.height && sampleOrientation != .up {
                return (oriented, true)
            }
            if baseImage.extent.width > baseImage.extent.height {
                return (baseImage, true)
            }
            return (baseImage.oriented(.right), true)
        }
    }

    private func recognizeText(in image: CIImage) -> String {
        let request = VNRecognizeTextRequest()
        request.recognitionLevel = .accurate
        request.recognitionLanguages = recognitionLanguages
        request.usesLanguageCorrection = true

        let handler = VNImageRequestHandler(ciImage: image, orientation: .up, options: [:])
        do {
            try handler.perform([request])
        } catch {
            return ""
        }

        guard let observations = request.results else { return "" }
        return observations
            .compactMap { $0.topCandidates(1).first?.string }
            .joined(separator: "\n")
            .trimmingCharacters(in: .whitespacesAndNewlines)
    }
}
