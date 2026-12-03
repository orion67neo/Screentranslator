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
    private var requestSequenceID: UInt64 = 0
    private var lastRecognizedText = ""
    private var lastTargetLanguage = ""
    private var lastOrientationTag = ""
    private var lastConfigSignature = ""
    private var lastLumaFingerprint: [UInt8]?

    private let minimumScanInterval: TimeInterval = 0.6
    private let fingerprintWidth = 32
    private let fingerprintHeight = 16
    private let pixelChangeThreshold = 1.8
    private let recognitionLanguages = ["ja", "zh-Hans", "zh-Hant", "en"]

    private lazy var fingerprintContext = CIContext(options: [
        .workingColorSpace: NSNull(),
        .outputColorSpace: NSNull(),
        .useSoftwareRenderer: false
    ])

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
        requestSequenceID &+= 1
        lastRecognizedText = ""
        lastTargetLanguage = ""
        lastOrientationTag = ""
        lastConfigSignature = ""
        lastLumaFingerprint = nil
        stateLock.unlock()
    }

    private func finishTranslation(sequenceID: UInt64, clearCache: Bool) -> Bool {
        stateLock.lock()
        defer { stateLock.unlock() }
        let isLatest = (sequenceID == requestSequenceID)
        if isLatest {
            isTranslating = false
        }
        if clearCache && isLatest {
            lastRecognizedText = ""
        }
        return isLatest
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
        let targetLanguage = bridge.targetLanguage
        let readingDirection = bridge.readingDirection
        let smartMerge = bridge.smartMergeLines

        let configSignature = [
            targetLanguage,
            orientationTag,
            readingDirection.rawValue,
            String(smartMerge),
            String(format: "%.3f,%.3f,%.3f,%.3f", crop.x, crop.y, crop.width, crop.height)
        ].joined(separator: "|")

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

        let fingerprint = computeLumaFingerprint(for: croppedImage, size: cropRect.size)

        stateLock.lock()
        let configChanged = (configSignature != lastConfigSignature)
        if !configChanged, let fingerprint, let previous = lastLumaFingerprint {
            let diff = meanAbsoluteDifference(fingerprint, previous)
            if diff < pixelChangeThreshold {
                stateLock.unlock()
                return
            }
        }
        lastConfigSignature = configSignature
        if let fingerprint {
            lastLumaFingerprint = fingerprint
        }
        stateLock.unlock()

        let recognizedText = recognizeText(
            in: croppedImage,
            direction: readingDirection,
            smartMerge: smartMerge
        )
        guard !recognizedText.isEmpty else {
            updateDiagnosticIfChanged("Đang quét (\(orientationTag)) — chưa thấy chữ trong vùng chọn")
            return
        }

        stateLock.lock()
        if isTranslating {
            stateLock.unlock()
            return
        }
        if !configChanged && OCRTextProcessor.isFuzzyDuplicate(recognizedText, lastRecognizedText) {
            stateLock.unlock()
            return
        }

        isTranslating = true
        requestSequenceID &+= 1
        let activeSeq = requestSequenceID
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
                guard self.finishTranslation(sequenceID: activeSeq, clearCache: false) else { return }
                SharedBridge.shared.updateBroadcastResult(
                    recognizedText: recognizedText,
                    translatedText: translated,
                    diagnosticStatus: "Đã dịch xong (\(orientationTag))"
                )

            case .failure(let error):
                guard self.finishTranslation(sequenceID: activeSeq, clearCache: true) else { return }
                SharedBridge.shared.updateBroadcastResult(
                    recognizedText: recognizedText,
                    diagnosticStatus: "Lỗi dịch (\(orientationTag)): \(error.localizedDescription)"
                )
            }
        }
    }

    private func computeLumaFingerprint(for image: CIImage, size: CGSize) -> [UInt8]? {
        guard size.width > 0, size.height > 0 else { return nil }
        let scaleX = CGFloat(fingerprintWidth) / size.width
        let scaleY = CGFloat(fingerprintHeight) / size.height
        let scaled = image.transformed(by: CGAffineTransform(scaleX: scaleX, y: scaleY))

        var buffer = [UInt8](repeating: 0, count: fingerprintWidth * fingerprintHeight)
        fingerprintContext.render(
            scaled,
            toBitmap: &buffer,
            rowBytes: fingerprintWidth,
            bounds: CGRect(x: 0, y: 0, width: fingerprintWidth, height: fingerprintHeight),
            format: .L8,
            colorSpace: nil
        )
        return buffer
    }

    private func meanAbsoluteDifference(_ lhs: [UInt8], _ rhs: [UInt8]) -> Double {
        guard lhs.count == rhs.count, !lhs.isEmpty else { return 255.0 }
        var total = 0
        for idx in lhs.indices {
            total += abs(Int(lhs[idx]) - Int(rhs[idx]))
        }
        return Double(total) / Double(lhs.count)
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

    private func recognizeText(
        in image: CIImage,
        direction: TextReadingDirection,
        smartMerge: Bool
    ) -> String {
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
        let boxes: [RecognizedLineBox] = observations.compactMap { obs in
            guard let text = obs.topCandidates(1).first?.string else { return nil }
            return RecognizedLineBox(text: text, visionBoundingBox: obs.boundingBox)
        }

        return OCRTextProcessor.processObservations(
            boxes,
            direction: direction,
            smartMerge: smartMerge
        )
    }
}
