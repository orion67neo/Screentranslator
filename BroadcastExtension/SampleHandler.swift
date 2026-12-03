import CoreGraphics
import CoreImage
import CoreMedia
import Foundation
import ImageIO
import ReplayKit
import Speech
import Vision

final class SampleHandler: RPBroadcastSampleHandler {
    // MARK: - OCR State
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

    // MARK: - Speech Recognition (Livestream Audio) State
    private let speechLock = NSLock()
    private var speechRecognizer: SFSpeechRecognizer?
    private var recognitionRequest: SFSpeechAudioBufferRecognitionRequest?
    private var recognitionTask: SFSpeechRecognitionTask?
    private var activeSpeechLocale = ""
    private var speechSessionStartTime: TimeInterval = 0
    private var nextSpeechRestartTime: TimeInterval = 0
    private var speechSessionID: UInt64 = 0
    private var lastSpeechTranslateTime: TimeInterval = 0
    private var lastSpeechTranslatedSource = ""
    private var speechTranslateSeqID: UInt64 = 0

    private let speechAutoRestartInterval: TimeInterval = 40.0
    private let speechMinimumTranslateInterval: TimeInterval = 1.8
    private let speechRollingMaxLength = 150

    override func broadcastStarted(withSetupInfo setupInfo: [String: NSObject]?) {
        resetOCRState()
        stopSpeechRecognition(resetTranslateTracking: true)

        let mode = SharedBridge.shared.translationMode
        let status = (mode == "audio")
            ? "ReplayKit Audio đang chạy — chờ âm thanh..."
            : "ReplayKit đang chạy — chờ khung hình..."
        SharedBridge.shared.updateBroadcastResult(diagnosticStatus: status)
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
        stopSpeechRecognition(resetTranslateTracking: true)
        resetOCRState()
        SharedBridge.shared.updateBroadcastResult(
            diagnosticStatus: "ReplayKit đã dừng"
        )
    }

    override func processSampleBuffer(_ sampleBuffer: CMSampleBuffer, with sampleBufferType: RPSampleBufferType) {
        let mode = SharedBridge.shared.translationMode

        if mode == "audio" {
            guard sampleBufferType == .audioApp else { return }
            autoreleasepool {
                processAudioSampleBuffer(sampleBuffer)
            }
        } else {
            stopSpeechRecognitionIfRunning()
            guard sampleBufferType == .video else { return }
            autoreleasepool {
                processVideoFrame(sampleBuffer)
            }
        }
    }

    // MARK: - Speech Recognition Pipeline

    private func processAudioSampleBuffer(_ sampleBuffer: CMSampleBuffer) {
        guard SFSpeechRecognizer.authorizationStatus() == .authorized else {
            stopSpeechRecognitionIfRunning()
            updateDiagnosticIfChanged("Chưa cấp quyền Nhận diện giọng nói — hãy mở app và bấm Cấp quyền")
            return
        }

        let localeID = SharedBridge.shared.speechSourceLanguage
        let now = CFAbsoluteTimeGetCurrent()

        speechLock.lock()
        let needsLocaleSwitch = (activeSpeechLocale != localeID)
        let needsSession = (recognitionRequest == nil || recognitionTask == nil)
        let exceededMaxSession = (!needsSession && (now - speechSessionStartTime) >= speechAutoRestartInterval)

        if needsLocaleSwitch || exceededMaxSession || (needsSession && now >= nextSpeechRestartTime) {
            restartSpeechSessionLocked(localeIdentifier: localeID, now: now)
        }

        let activeRequest = recognitionRequest
        speechLock.unlock()

        activeRequest?.appendAudioSampleBuffer(sampleBuffer)
    }

    private func restartSpeechSessionLocked(localeIdentifier: String, now: TimeInterval) {
        stopSpeechRecognitionLocked(resetTranslateTracking: false)

        speechSessionID &+= 1
        let currentSessionID = speechSessionID
        activeSpeechLocale = localeIdentifier
        speechSessionStartTime = now
        nextSpeechRestartTime = 0

        if speechRecognizer == nil || speechRecognizer?.locale.identifier != localeIdentifier {
            speechRecognizer = SFSpeechRecognizer(locale: Locale(identifier: localeIdentifier))
        }

        guard let recognizer = speechRecognizer, recognizer.isAvailable else {
            nextSpeechRestartTime = now + 2.0
            SharedBridge.shared.updateBroadcastResult(
                diagnosticStatus: "Nhận diện giọng nói (\(localeIdentifier)) chưa sẵn sàng"
            )
            return
        }

        let request = SFSpeechAudioBufferRecognitionRequest()
        request.shouldReportPartialResults = true
        request.requiresOnDeviceRecognition = false
        self.recognitionRequest = request

        SharedBridge.shared.updateBroadcastResult(
            diagnosticStatus: "Đang nghe livestream (\(localeIdentifier))..."
        )

        self.recognitionTask = recognizer.recognitionTask(with: request) { [weak self] result, error in
            self?.handleSpeechResult(
                sessionID: currentSessionID,
                localeIdentifier: localeIdentifier,
                result: result,
                error: error
            )
        }
    }

    private func handleSpeechResult(
        sessionID: UInt64,
        localeIdentifier: String,
        result: SFSpeechRecognitionResult?,
        error: Error?
    ) {
        speechLock.lock()
        guard sessionID == speechSessionID else {
            speechLock.unlock()
            return
        }

        var textToTranslate: String?
        var activeSeq: UInt64 = 0
        var shouldRestartAfterFinal = false
        var shouldResetOnError = false

        if let result {
            let rawText = result.bestTranscription.formattedString.trimmingCharacters(in: .whitespacesAndNewlines)
            let clippedText = Self.rollingTail(of: rawText, maxLength: speechRollingMaxLength)
            let now = CFAbsoluteTimeGetCurrent()

            if !clippedText.isEmpty {
                let isDue = (now - lastSpeechTranslateTime) >= speechMinimumTranslateInterval
                let changed = (clippedText != lastSpeechTranslatedSource)
                if (result.isFinal && changed) || (isDue && changed) {
                    lastSpeechTranslateTime = now
                    lastSpeechTranslatedSource = clippedText
                    speechTranslateSeqID &+= 1
                    activeSeq = speechTranslateSeqID
                    textToTranslate = clippedText
                }
            }

            if result.isFinal {
                shouldRestartAfterFinal = true
                stopSpeechRecognitionLocked(resetTranslateTracking: false)
                nextSpeechRestartTime = 0
            }
        } else if error != nil {
            shouldResetOnError = true
            stopSpeechRecognitionLocked(resetTranslateTracking: false)
            nextSpeechRestartTime = CFAbsoluteTimeGetCurrent() + 1.0
        }

        speechLock.unlock()

        if let textToTranslate {
            let targetLanguage = SharedBridge.shared.targetLanguage
            SharedBridge.shared.updateBroadcastResult(
                recognizedText: textToTranslate,
                diagnosticStatus: "Đang nghe (\(localeIdentifier)) -> đang dịch..."
            )

            TranslationService.shared.translate(
                text: textToTranslate,
                targetLanguage: targetLanguage
            ) { [weak self] translationResult in
                guard let self else { return }

                self.speechLock.lock()
                let isLatest = (activeSeq == self.speechTranslateSeqID)
                if case .failure = translationResult, isLatest {
                    self.lastSpeechTranslatedSource = ""
                }
                self.speechLock.unlock()

                guard isLatest else { return }

                switch translationResult {
                case .success(let translated):
                    SharedBridge.shared.updateBroadcastResult(
                        recognizedText: textToTranslate,
                        translatedText: translated,
                        diagnosticStatus: "Đang nghe livestream (\(localeIdentifier))"
                    )
                case .failure(let transError):
                    SharedBridge.shared.updateBroadcastResult(
                        recognizedText: textToTranslate,
                        diagnosticStatus: "Lỗi dịch audio (\(localeIdentifier)): \(transError.localizedDescription)"
                    )
                }
            }
        } else if shouldRestartAfterFinal {
            updateDiagnosticIfChanged("Đang nghe livestream (\(localeIdentifier))...")
        } else if shouldResetOnError {
            updateDiagnosticIfChanged("Đang chờ âm thanh livestream (\(localeIdentifier))...")
        }
    }

    private func stopSpeechRecognitionIfRunning() {
        speechLock.lock()
        let hasActive = (recognitionRequest != nil || recognitionTask != nil)
        if hasActive {
            stopSpeechRecognitionLocked(resetTranslateTracking: true)
        }
        speechLock.unlock()
    }

    private func stopSpeechRecognition(resetTranslateTracking: Bool) {
        speechLock.lock()
        stopSpeechRecognitionLocked(resetTranslateTracking: resetTranslateTracking)
        if resetTranslateTracking {
            speechRecognizer = nil
        }
        speechLock.unlock()
    }

    private func stopSpeechRecognitionLocked(resetTranslateTracking: Bool) {
        speechSessionID &+= 1
        recognitionRequest?.endAudio()
        recognitionTask?.cancel()
        recognitionRequest = nil
        recognitionTask = nil
        speechSessionStartTime = 0
        if resetTranslateTracking {
            activeSpeechLocale = ""
            nextSpeechRestartTime = 0
            lastSpeechTranslateTime = 0
            lastSpeechTranslatedSource = ""
            speechTranslateSeqID &+= 1
        }
    }

    private static func rollingTail(of text: String, maxLength: Int) -> String {
        guard text.count > maxLength else { return text }
        let startIdx = text.index(text.endIndex, offsetBy: -maxLength)
        let suffix = String(text[startIdx...])
        let separators = CharacterSet(charactersIn: " 。、，.,!?！？\n")
        let scanLimit = min(25, suffix.count)
        for (offset, ch) in suffix.prefix(scanLimit).enumerated() {
            if let scalar = ch.unicodeScalars.first, ch.unicodeScalars.count == 1, separators.contains(scalar) {
                let nextIdx = suffix.index(suffix.startIndex, offsetBy: offset + 1)
                let trimmed = String(suffix[nextIdx...]).trimmingCharacters(in: .whitespacesAndNewlines)
                if !trimmed.isEmpty {
                    return trimmed
                }
            }
        }
        return suffix.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    // MARK: - OCR Pipeline

    private func resetOCRState() {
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
        let readingDirection = TextReadingDirection.auto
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
