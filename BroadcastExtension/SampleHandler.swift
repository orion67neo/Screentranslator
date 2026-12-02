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

    private let minimumScanInterval: TimeInterval = 0.8
    private let recognitionLanguages = ["ja", "zh-Hans", "zh-Hant", "en"]

    override func broadcastStarted(withSetupInfo setupInfo: [String: NSObject]?) {
        resetState()
    }

    override func broadcastFinished() {
        resetState()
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

        let orientation = extractOrientation(from: sampleBuffer)
        let baseImage = CIImage(cvPixelBuffer: pixelBuffer)
        let ciImage = orientation == .up ? baseImage : baseImage.oriented(orientation)

        let bridge = SharedBridge.shared
        let cropX = min(max(bridge.cropX, 0.0), 1.0)
        let cropY = min(max(bridge.cropY, 0.0), 1.0)
        let cropWidth = min(max(bridge.cropWidth, 0.05), 1.0)
        let cropHeight = min(max(bridge.cropHeight, 0.05), 1.0)

        let extent = ciImage.extent
        let rectX = extent.origin.x + cropX * extent.width
        let rectY = extent.origin.y + (1.0 - cropY - cropHeight) * extent.height
        let rectWidth = cropWidth * extent.width
        let rectHeight = cropHeight * extent.height

        let cropRect = CGRect(x: rectX, y: rectY, width: rectWidth, height: rectHeight).intersection(extent)
        guard !cropRect.isNull, cropRect.width >= 8, cropRect.height >= 8 else { return }

        let croppedImage = ciImage.cropped(to: cropRect)
        let recognizedText = recognizeText(in: croppedImage)
        guard !recognizedText.isEmpty else { return }

        let targetLanguage = bridge.targetLanguage

        stateLock.lock()
        if isTranslating || (recognizedText == lastRecognizedText && targetLanguage == lastTargetLanguage) {
            stateLock.unlock()
            return
        }
        isTranslating = true
        lastRecognizedText = recognizedText
        lastTargetLanguage = targetLanguage
        stateLock.unlock()

        translateText(recognizedText, targetLanguage: targetLanguage)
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

    private func recognizeText(in image: CIImage) -> String {
        let request = VNRecognizeTextRequest()
        request.recognitionLevel = .accurate
        request.recognitionLanguages = recognitionLanguages
        request.usesLanguageCorrection = true

        let handler = VNImageRequestHandler(ciImage: image, options: [:])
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

    private func translateText(_ text: String, targetLanguage: String) {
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

            guard error == nil,
                  let httpResponse = response as? HTTPURLResponse,
                  (200..<300).contains(httpResponse.statusCode),
                  let data,
                  let root = try? JSONSerialization.jsonObject(with: data) as? [Any],
                  let sentences = root.first as? [[Any]] else {
                shouldClearCache = true
                return
            }

            let translated = sentences
                .compactMap { $0.first as? String }
                .joined()
                .trimmingCharacters(in: .whitespacesAndNewlines)

            guard !translated.isEmpty else { return }
            SharedBridge.shared.translatedText = translated
            SharedBridge.shared.postTranslationUpdated()
        }
        task.resume()
    }
}
