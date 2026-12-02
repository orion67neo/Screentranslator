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
        SharedBridge.shared.diagnosticStatus = "ReplayKit đang chạy — chờ khung hình..."
        SharedBridge.shared.postTranslationUpdated()
    }

    override func broadcastPaused() {
        SharedBridge.shared.diagnosticStatus = "ReplayKit đang tạm dừng"
        SharedBridge.shared.postTranslationUpdated()
    }

    override func broadcastResumed() {
        SharedBridge.shared.diagnosticStatus = "ReplayKit đã tiếp tục"
        SharedBridge.shared.postTranslationUpdated()
    }

    override func broadcastFinished() {
        resetState()
        SharedBridge.shared.diagnosticStatus = "ReplayKit đã dừng"
        SharedBridge.shared.postTranslationUpdated()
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

        bridge.lastRecognizedText = recognizedText
        bridge.diagnosticStatus = "Đang dịch (\(orientationTag))..."
        bridge.postTranslationUpdated()

        translateText(recognizedText, targetLanguage: targetLanguage, orientationTag: orientationTag)
    }

    private func updateDiagnosticIfChanged(_ status: String) {
        let bridge = SharedBridge.shared
        if bridge.diagnosticStatus != status {
            bridge.diagnosticStatus = status
            bridge.postTranslationUpdated()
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

    private func translateText(_ text: String, targetLanguage: String, orientationTag: String) {
        var components = URLComponents(string: "https://translate.googleapis.com/translate_a/single")
        components?.queryItems = [
            URLQueryItem(name: "client", value: "gtx"),
            URLQueryItem(name: "sl", value: "auto"),
            URLQueryItem(name: "tl", value: targetLanguage),
            URLQueryItem(name: "dt", value: "t"),
            URLQueryItem(name: "q", value: text)
        ]
        if let encodedQuery = components?.percentEncodedQuery {
            components?.percentEncodedQuery = encodedQuery.replacingOccurrences(of: "+", with: "%2B")
        }

        guard let url = components?.url else {
            resetTranslatingState(clearCache: true)
            return
        }

        var request = URLRequest(url: url, cachePolicy: .reloadIgnoringLocalCacheData, timeoutInterval: 6)
        request.httpMethod = "GET"
        request.setValue("Mozilla/5.0", forHTTPHeaderField: "User-Agent")

        let task = URLSession.shared.dataTask(with: request) { [weak self] data, response, error in
            guard let self else { return }
            var shouldClearCache = false
            defer {
                self.resetTranslatingState(clearCache: shouldClearCache)
            }

            if let error {
                shouldClearCache = true
                SharedBridge.shared.diagnosticStatus = "Lỗi mạng (\(orientationTag)): \(error.localizedDescription)"
                SharedBridge.shared.postTranslationUpdated()
                return
            }

            guard let httpResponse = response as? HTTPURLResponse,
                  (200..<300).contains(httpResponse.statusCode) else {
                shouldClearCache = true
                let code = (response as? HTTPURLResponse)?.statusCode ?? -1
                SharedBridge.shared.diagnosticStatus = "Google Dịch trả về HTTP \(code)"
                SharedBridge.shared.postTranslationUpdated()
                return
            }

            guard let data,
                  let root = try? JSONSerialization.jsonObject(with: data) as? [Any],
                  let sentences = root.first as? [[Any]] else {
                shouldClearCache = true
                SharedBridge.shared.diagnosticStatus = "Không đọc được phản hồi từ Google Dịch"
                SharedBridge.shared.postTranslationUpdated()
                return
            }

            let translated = sentences
                .compactMap { $0.first as? String }
                .joined()
                .trimmingCharacters(in: .whitespacesAndNewlines)

            guard !translated.isEmpty else { return }
            let bridge = SharedBridge.shared
            bridge.translatedText = translated
            bridge.diagnosticStatus = "Đang hoạt động (\(orientationTag))"
            bridge.postTranslationUpdated()
        }
        task.resume()
    }
}
