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
    private let speechTimerQueue = DispatchQueue(label: "com.vibe.screentranslator.speechPause", qos: .userInitiated)
    private var speechRecognizer: SFSpeechRecognizer?
    private var recognitionRequest: SFSpeechAudioBufferRecognitionRequest?
    private var recognitionTask: SFSpeechRecognitionTask?
    private var activeSpeechLocale = ""
    private var speechSessionStartTime: TimeInterval = 0
    private var nextSpeechRestartTime: TimeInterval = 0
    private var speechSessionID: UInt64 = 0
    private var lastSpeechTranslateTime: TimeInterval = 0
    private var committedSegmentCount: Int = 0
    private var pauseTimer: DispatchWorkItem?
    private var pauseTimerID: UInt64 = 0
    private var translationGeneration: Int = 0
    private var lastSentUtterance: String = ""

    private let speechAutoRestartInterval: TimeInterval = 45.0
    private let speechSilencePauseInterval: TimeInterval = 1.1
    private let speechMinimumTranslateInterval: TimeInterval = 1.2
    private let speechMaxUtteranceLength: Int = 85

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
        committedSegmentCount = 0
        lastSentUtterance = ""
        lastSpeechTranslateTime = 0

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
        var currentGen: Int = 0
        var isCommitStatus = false
        var shouldRestartAfterFinal = false
        var shouldResetOnError = false

        if let result {
            let segments = result.bestTranscription.segments
            if segments.count < committedSegmentCount {
                committedSegmentCount = 0
            }

            let activeSegments = segments.dropFirst(committedSegmentCount)
            let joiner = (localeIdentifier.hasPrefix("ja") || localeIdentifier.hasPrefix("zh")) ? "" : " "
            let currentUtterance = activeSegments
                .map(\.substring)
                .joined(separator: joiner)
                .trimmingCharacters(in: .whitespacesAndNewlines)

            pauseTimer?.cancel()
            pauseTimer = nil
            pauseTimerID &+= 1

            let now = CFAbsoluteTimeGetCurrent()

            if currentUtterance.count > speechMaxUtteranceLength {
                committedSegmentCount = segments.count
                lastSentUtterance = ""
                lastSpeechTranslateTime = now
                translationGeneration += 1
                currentGen = translationGeneration
                textToTranslate = currentUtterance
                isCommitStatus = true
            } else if result.isFinal {
                if !currentUtterance.isEmpty {
                    committedSegmentCount = segments.count
                    lastSentUtterance = ""
                    lastSpeechTranslateTime = now
                    translationGeneration += 1
                    currentGen = translationGeneration
                    textToTranslate = currentUtterance
                    isCommitStatus = true
                }
                shouldRestartAfterFinal = true
                stopSpeechRecognitionLocked(resetTranslateTracking: false)
                nextSpeechRestartTime = 0
            } else if !currentUtterance.isEmpty {
                let totalSegmentsCount = segments.count
                let scheduledTimerID = pauseTimerID
                let workItem = DispatchWorkItem { [weak self] in
                    self?.commitPausedUtterance(
                        sessionID: sessionID,
                        timerID: scheduledTimerID,
                        localeIdentifier: localeIdentifier,
                        utterance: currentUtterance,
                        segmentCount: totalSegmentsCount
                    )
                }
                pauseTimer = workItem
                speechTimerQueue.asyncAfter(deadline: .now() + speechSilencePauseInterval, execute: workItem)

                let isNewUtteranceStart = lastSentUtterance.isEmpty
                let isDue = (now - lastSpeechTranslateTime) >= speechMinimumTranslateInterval
                if currentUtterance != lastSentUtterance && (isNewUtteranceStart || isDue) {
                    lastSentUtterance = currentUtterance
                    lastSpeechTranslateTime = now
                    translationGeneration += 1
                    currentGen = translationGeneration
                    textToTranslate = currentUtterance
                }
            }
        } else if error != nil {
            shouldResetOnError = true
            stopSpeechRecognitionLocked(resetTranslateTracking: false)
            nextSpeechRestartTime = CFAbsoluteTimeGetCurrent() + 1.0
        }

        speechLock.unlock()

        if let textToTranslate {
            dispatchSpeechTranslation(
                utterance: textToTranslate,
                generation: currentGen,
                localeIdentifier: localeIdentifier,
                isCommit: isCommitStatus
            )
        } else if shouldRestartAfterFinal {
            updateDiagnosticIfChanged("Đang nghe livestream (\(localeIdentifier))...")
        } else if shouldResetOnError {
            updateDiagnosticIfChanged("Đang chờ âm thanh livestream (\(localeIdentifier))...")
        }
    }

    private func commitPausedUtterance(
        sessionID: UInt64,
        timerID: UInt64,
        localeIdentifier: String,
        utterance: String,
        segmentCount: Int
    ) {
        speechLock.lock()
        guard sessionID == speechSessionID,
              timerID == pauseTimerID,
              let activeTimer = pauseTimer,
              !activeTimer.isCancelled else {
            speechLock.unlock()
            return
        }

        pauseTimer = nil
        pauseTimerID &+= 1
        committedSegmentCount = segmentCount
        lastSentUtterance = ""

        let trimmed = utterance.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else {
            speechLock.unlock()
            return
        }

        lastSpeechTranslateTime = CFAbsoluteTimeGetCurrent()
        translationGeneration += 1
        let currentGen = translationGeneration
        speechLock.unlock()

        dispatchSpeechTranslation(
            utterance: trimmed,
            generation: currentGen,
            localeIdentifier: localeIdentifier,
            isCommit: true
        )
    }

    private func dispatchSpeechTranslation(
        utterance: String,
        generation currentGen: Int,
        localeIdentifier: String,
        isCommit: Bool
    ) {
        let targetLanguage = SharedBridge.shared.targetLanguage
        SharedBridge.shared.updateBroadcastResult(
            recognizedText: utterance,
            diagnosticStatus: isCommit
                ? "Đã chốt câu (\(localeIdentifier)) -> đang dịch..."
                : "Đang nghe (\(localeIdentifier)) -> đang dịch..."
        )

        TranslationService.shared.translate(
            text: utterance,
            targetLanguage: targetLanguage
        ) { [weak self] translationResult in
            guard let self else { return }

            self.speechLock.lock()
            let isLatestGen = (currentGen == self.translationGeneration)
            if case .failure = translationResult, isLatestGen {
                self.lastSentUtterance = ""
            }
            self.speechLock.unlock()

            guard isLatestGen else { return }

            switch translationResult {
            case .success(let translated):
                SharedBridge.shared.updateBroadcastResult(
                    recognizedText: utterance,
                    translatedText: translated,
                    diagnosticStatus: "Đang nghe livestream (\(localeIdentifier))"
                )
            case .failure(let transError):
                SharedBridge.shared.updateBroadcastResult(
                    recognizedText: utterance,
                    diagnosticStatus: "Lỗi dịch audio (\(localeIdentifier)): \(transError.localizedDescription)"
                )
            }
        }
    }

    private func stopSpeechRecognitionIfRunning() {
        speechLock.lock()
        let hasActive = (recognitionRequest != nil || recognitionTask != nil || pauseTimer != nil)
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
        pauseTimer?.cancel()
        pauseTimer = nil
        pauseTimerID &+= 1
        recognitionRequest?.endAudio()
        recognitionTask?.cancel()
        recognitionRequest = nil
        recognitionTask = nil
        speechSessionStartTime = 0
        committedSegmentCount = 0
        lastSentUtterance = ""
        if resetTranslateTracking {
            activeSpeechLocale = ""
            nextSpeechRestartTime = 0
            lastSpeechTranslateTime = 0
            translationGeneration += 1
        }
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
