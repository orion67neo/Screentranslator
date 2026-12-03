import AVFoundation
import AVKit
import CoreMedia
import CoreVideo
import Foundation
import UIKit

final class PiPManager: NSObject, ObservableObject {
    @Published private(set) var isPiPActive = false
    @Published private(set) var isPiPPossible = false
    @Published private(set) var isTestingTranslation = false
    @Published private(set) var latestTranslation: String = SharedBridge.shared.translatedText
    @Published private(set) var lastRecognizedSource: String = SharedBridge.shared.lastRecognizedText
    @Published private(set) var extensionStatus: String = SharedBridge.shared.diagnosticStatus
    @Published private(set) var pipErrorMessage: String = ""
    @Published private(set) var pipSupported = AVPictureInPictureController.isPictureInPictureSupported()

    let displayLayer = AVSampleBufferDisplayLayer()

    private let frameSize = CGSize(width: 720, height: 240)
    private var controlTimebase: CMTimebase?
    private var lastPresentationTime: CMTime = .invalid
    private var pipController: AVPictureInPictureController?
    private var silentAudioPlayer: AVAudioPlayer?
    private var heartbeatTimer: Timer?
    private var cachedPixelBuffer: CVPixelBuffer?
    private var cachedText: String = ""
    private var kvoObservations: [NSKeyValueObservation] = []
    private var notificationObserver: NSObjectProtocol?

    override init() {
        super.init()

        displayLayer.videoGravity = .resizeAspect
        displayLayer.backgroundColor = UIColor(red: 0.043, green: 0.063, blue: 0.129, alpha: 1.0).cgColor
        setupControlTimebase()

        configureAudioSession()
        prepareSilentKeepaliveAudio()
        setupPiPController()
        startObservingTranslationUpdates()

        renderText(latestTranslation, forceRedraw: true)
        pipController?.invalidatePlaybackState()
        startHeartbeatTimer()
    }

    deinit {
        heartbeatTimer?.invalidate()
        silentAudioPlayer?.stop()
        kvoObservations.forEach { $0.invalidate() }
        if let notificationObserver {
            NotificationCenter.default.removeObserver(notificationObserver)
        }
    }

    func notifyDisplayLayerAttached() {
        DispatchQueue.main.async { [weak self] in
            guard let self else { return }
            self.configureAudioSession()
            self.renderText(self.latestTranslation, forceRedraw: false)
            self.pipController?.invalidatePlaybackState()
        }
    }

    func togglePiP() {
        guard let pipController else {
            pipErrorMessage = "Thiết bị không hỗ trợ Picture-in-Picture."
            return
        }

        pipErrorMessage = ""

        if pipController.isPictureInPictureActive {
            pipController.canStartPictureInPictureAutomaticallyFromInline = false
            pipController.stopPictureInPicture()
            stopSilentKeepaliveAudio()
            deactivateAudioSession()
            return
        }

        configureAudioSession()
        startSilentKeepaliveAudio()
        pipController.canStartPictureInPictureAutomaticallyFromInline = false

        if let controlTimebase {
            CMTimebaseSetRate(controlTimebase, rate: 1.0)
        }
        renderText(latestTranslation, forceRedraw: true)
        pipController.invalidatePlaybackState()

        if pipController.isPictureInPicturePossible {
            pipController.startPictureInPicture()
        } else {
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.25) { [weak self] in
                guard let self, let controller = self.pipController else { return }
                self.renderText(self.latestTranslation, forceRedraw: true)
                controller.invalidatePlaybackState()
                if controller.isPictureInPicturePossible {
                    controller.startPictureInPicture()
                } else {
                    self.stopSilentKeepaliveAudio()
                    self.deactivateAudioSession()
                    self.pipErrorMessage = "PiP chưa sẵn sàng (isPictureInPicturePossible = false). Hãy đảm bảo khung xem trước PiP đang hiển thị trên màn hình và thiết bị đang không chạy trên Simulator."
                }
            }
        }
    }

    func runTranslationSelfTest(sampleText: String = "こんにちは世界\nScreenTranslator is working!") {
        guard !isTestingTranslation else { return }
        isTestingTranslation = true
        pipErrorMessage = ""

        let targetLang = SharedBridge.shared.targetLanguage
        SharedBridge.shared.updateBroadcastResult(
            recognizedText: sampleText,
            diagnosticStatus: "Đang kiểm tra dịch sang \(targetLang)..."
        )
        refreshFromBridge()

        TranslationService.shared.translate(text: sampleText, targetLanguage: targetLang) { [weak self] result in
            DispatchQueue.main.async {
                guard let self else { return }
                self.isTestingTranslation = false

                switch result {
                case .success(let translated):
                    SharedBridge.shared.updateBroadcastResult(
                        recognizedText: sampleText,
                        translatedText: translated,
                        diagnosticStatus: "Kiểm tra dịch + PiP thành công"
                    )
                case .failure(let error):
                    SharedBridge.shared.updateBroadcastResult(
                        recognizedText: sampleText,
                        diagnosticStatus: "Lỗi kiểm tra dịch: \(error.localizedDescription)"
                    )
                }
                self.refreshFromBridge()
            }
        }
    }

    func refreshFromBridge() {
        let bridge = SharedBridge.shared
        let updatedTranslation = bridge.translatedText
        let updatedSource = bridge.lastRecognizedText
        let updatedStatus = bridge.diagnosticStatus

        if updatedTranslation != latestTranslation {
            latestTranslation = updatedTranslation
        }
        if updatedSource != lastRecognizedSource {
            lastRecognizedSource = updatedSource
        }
        if updatedStatus != extensionStatus {
            extensionStatus = updatedStatus
        }

        renderText(updatedTranslation, forceRedraw: updatedTranslation != cachedText)
        pipController?.invalidatePlaybackState()
    }

    private func setupControlTimebase() {
        var timebase: CMTimebase?
        let status = CMTimebaseCreateWithSourceClock(
            allocator: kCFAllocatorDefault,
            sourceClock: CMClockGetHostTimeClock(),
            timebaseOut: &timebase
        )

        guard status == noErr, let timebase else { return }
        controlTimebase = timebase
        displayLayer.controlTimebase = timebase
        CMTimebaseSetTime(timebase, time: .zero)
        CMTimebaseSetRate(timebase, rate: 1.0)
    }

    private func configureAudioSession() {
        let session = AVAudioSession.sharedInstance()
        do {
            try session.setCategory(.playback, mode: .moviePlayback, options: [.mixWithOthers])
            try session.setActive(true)
        } catch {
            // Keep running even on simulator where audio hardware may reject activation
        }
    }

    private func deactivateAudioSession() {
        try? AVAudioSession.sharedInstance().setActive(false, options: .notifyOthersOnDeactivation)
    }

    private func prepareSilentKeepaliveAudio() {
        let wavData = Self.makeSilentWavData()
        if let player = try? AVAudioPlayer(data: wavData) {
            player.volume = 0.0
            player.numberOfLoops = -1
            player.prepareToPlay()
            silentAudioPlayer = player
        }
    }

    private func startSilentKeepaliveAudio() {
        if silentAudioPlayer == nil {
            prepareSilentKeepaliveAudio()
        }
        if silentAudioPlayer?.isPlaying == false {
            silentAudioPlayer?.play()
        }
    }

    private func stopSilentKeepaliveAudio() {
        if silentAudioPlayer?.isPlaying == true {
            silentAudioPlayer?.pause()
        }
    }

    private static func makeSilentWavData() -> Data {
        let sampleRate: UInt32 = 8000
        let sampleCount: UInt32 = 8000
        let byteRate: UInt32 = sampleRate
        let totalSize: UInt32 = 36 + sampleCount

        var data = Data()
        data.append(contentsOf: "RIFF".utf8)
        appendLittleEndian(totalSize, to: &data)
        data.append(contentsOf: "WAVEfmt ".utf8)
        appendLittleEndian(UInt32(16), to: &data)
        appendLittleEndian(UInt16(1), to: &data)
        appendLittleEndian(UInt16(1), to: &data)
        appendLittleEndian(sampleRate, to: &data)
        appendLittleEndian(byteRate, to: &data)
        appendLittleEndian(UInt16(1), to: &data)
        appendLittleEndian(UInt16(8), to: &data)
        data.append(contentsOf: "data".utf8)
        appendLittleEndian(sampleCount, to: &data)
        data.append(Data(repeating: 0x80, count: Int(sampleCount)))
        return data
    }

    private static func appendLittleEndian<T: FixedWidthInteger>(_ value: T, to data: inout Data) {
        var le = value.littleEndian
        withUnsafeBytes(of: &le) { data.append(contentsOf: $0) }
    }

    private func setupPiPController() {
        guard AVPictureInPictureController.isPictureInPictureSupported() else {
            pipSupported = false
            return
        }

        let contentSource = AVPictureInPictureController.ContentSource(
            sampleBufferDisplayLayer: displayLayer,
            playbackDelegate: self
        )
        let controller = AVPictureInPictureController(contentSource: contentSource)
        controller.delegate = self
        controller.canStartPictureInPictureAutomaticallyFromInline = false
        controller.requiresLinearPlayback = true

        let activeObs = controller.observe(\.isPictureInPictureActive, options: [.initial, .new]) { [weak self] ctrl, _ in
            DispatchQueue.main.async {
                self?.isPiPActive = ctrl.isPictureInPictureActive
            }
        }
        let possibleObs = controller.observe(\.isPictureInPicturePossible, options: [.initial, .new]) { [weak self] ctrl, _ in
            DispatchQueue.main.async {
                self?.isPiPPossible = ctrl.isPictureInPicturePossible
            }
        }

        kvoObservations = [activeObs, possibleObs]
        pipController = controller
    }

    private func startObservingTranslationUpdates() {
        SharedBridge.shared.startObservingTranslationUpdates()
        notificationObserver = NotificationCenter.default.addObserver(
            forName: SharedBridge.translationUpdatedNotification,
            object: nil,
            queue: .main
        ) { [weak self] _ in
            self?.refreshFromBridge()
        }
    }

    private func startHeartbeatTimer() {
        heartbeatTimer?.invalidate()
        let timer = Timer(timeInterval: 1.0, repeats: true) { [weak self] _ in
            self?.refreshFromBridge()
        }
        RunLoop.main.add(timer, forMode: .common)
        heartbeatTimer = timer
    }

    private func renderText(_ text: String, forceRedraw: Bool) {
        let pixelBuffer: CVPixelBuffer?
        if !forceRedraw, text == cachedText, let existing = cachedPixelBuffer {
            pixelBuffer = existing
        } else {
            let image = drawTextImage(text)
            pixelBuffer = makePixelBuffer(from: image)
            if let pixelBuffer {
                cachedPixelBuffer = pixelBuffer
                cachedText = text
            }
        }

        guard let buffer = pixelBuffer,
              let sampleBuffer = makeSampleBuffer(from: buffer) else {
            return
        }

        enqueueSampleBuffer(sampleBuffer)
    }

    private func drawTextImage(_ text: String) -> UIImage {
        let format = UIGraphicsImageRendererFormat()
        format.scale = 1.0
        format.opaque = true

        let renderer = UIGraphicsImageRenderer(size: frameSize, format: format)
        return renderer.image { context in
            let fullRect = CGRect(origin: .zero, size: frameSize)
            UIColor(red: 0.043, green: 0.063, blue: 0.129, alpha: 1.0).setFill()
            context.fill(fullRect)

            let displayString = text.trimmingCharacters(in: .whitespacesAndNewlines)
            let content = displayString.isEmpty ? SharedBridge.Defaults.translatedText : displayString

            let paragraphStyle = NSMutableParagraphStyle()
            paragraphStyle.alignment = .center
            paragraphStyle.lineBreakMode = .byWordWrapping

            let horizontalPadding: CGFloat = 28
            let verticalPadding: CGFloat = 16
            let maxTextWidth = frameSize.width - horizontalPadding * 2
            let maxTextHeight = frameSize.height - verticalPadding * 2

            let candidateSizes: [CGFloat] = content.count > 90
                ? [24, 21, 18, 16]
                : [30, 26, 22, 18, 16]
            var chosenAttributes: [NSAttributedString.Key: Any] = [:]
            var chosenBounding = CGRect.zero

            for fontSize in candidateSizes {
                let attrs: [NSAttributedString.Key: Any] = [
                    .font: UIFont.systemFont(ofSize: fontSize, weight: .semibold),
                    .foregroundColor: UIColor.white,
                    .paragraphStyle: paragraphStyle
                ]
                let bounding = NSAttributedString(string: content, attributes: attrs).boundingRect(
                    with: CGSize(width: maxTextWidth, height: CGFloat.greatestFiniteMagnitude),
                    options: [.usesLineFragmentOrigin, .usesFontLeading],
                    context: nil
                )
                chosenAttributes = attrs
                chosenBounding = bounding
                if ceil(bounding.height) <= maxTextHeight {
                    break
                }
            }

            let drawnHeight = min(ceil(chosenBounding.height), maxTextHeight)
            let originY = verticalPadding + max(0, (maxTextHeight - drawnHeight) / 2.0)
            let drawRect = CGRect(x: horizontalPadding, y: originY, width: maxTextWidth, height: drawnHeight)

            NSAttributedString(string: content, attributes: chosenAttributes).draw(
                with: drawRect,
                options: [.usesLineFragmentOrigin, .usesFontLeading, .truncatesLastVisibleLine],
                context: nil
            )
        }
    }

    private func makePixelBuffer(from image: UIImage) -> CVPixelBuffer? {
        let width = Int(frameSize.width)
        let height = Int(frameSize.height)

        let attributes: [CFString: Any] = [
            kCVPixelBufferCGImageCompatibilityKey: true,
            kCVPixelBufferCGBitmapContextCompatibilityKey: true,
            kCVPixelBufferIOSurfacePropertiesKey: [:]
        ]

        var pixelBuffer: CVPixelBuffer?
        let status = CVPixelBufferCreate(
            kCFAllocatorDefault,
            width,
            height,
            kCVPixelFormatType_32BGRA,
            attributes as CFDictionary,
            &pixelBuffer
        )

        guard status == kCVReturnSuccess, let pb = pixelBuffer else {
            return nil
        }

        CVPixelBufferLockBaseAddress(pb, [])
        defer { CVPixelBufferUnlockBaseAddress(pb, []) }

        guard let baseAddress = CVPixelBufferGetBaseAddress(pb) else {
            return nil
        }

        let bytesPerRow = CVPixelBufferGetBytesPerRow(pb)
        let colorSpace = CGColorSpaceCreateDeviceRGB()
        let bitmapInfo = CGImageAlphaInfo.premultipliedFirst.rawValue | CGBitmapInfo.byteOrder32Little.rawValue

        guard let cgContext = CGContext(
            data: baseAddress,
            width: width,
            height: height,
            bitsPerComponent: 8,
            bytesPerRow: bytesPerRow,
            space: colorSpace,
            bitmapInfo: bitmapInfo
        ) else {
            return nil
        }

        cgContext.translateBy(x: 0, y: CGFloat(height))
        cgContext.scaleBy(x: 1.0, y: -1.0)

        UIGraphicsPushContext(cgContext)
        image.draw(in: CGRect(x: 0, y: 0, width: width, height: height))
        UIGraphicsPopContext()

        return pb
    }

    private func makeSampleBuffer(from pixelBuffer: CVPixelBuffer) -> CMSampleBuffer? {
        var formatDescription: CMVideoFormatDescription?
        let formatStatus = CMVideoFormatDescriptionCreateForImageBuffer(
            allocator: kCFAllocatorDefault,
            imageBuffer: pixelBuffer,
            formatDescriptionOut: &formatDescription
        )

        guard formatStatus == noErr, let formatDescription else {
            return nil
        }

        var pts = controlTimebase.map { CMTimebaseGetTime($0) } ?? .zero
        if !pts.isValid || pts.isIndefinite {
            pts = .zero
        }
        if lastPresentationTime.isValid && CMTimeCompare(pts, lastPresentationTime) <= 0 {
            pts = CMTimeAdd(lastPresentationTime, CMTime(value: 1, timescale: 1000))
        }
        lastPresentationTime = pts

        var timingInfo = CMSampleTimingInfo(
            duration: CMTime(value: 1, timescale: 30),
            presentationTimeStamp: pts,
            decodeTimeStamp: .invalid
        )

        var sampleBuffer: CMSampleBuffer?
        let sampleStatus = CMSampleBufferCreateReadyWithImageBuffer(
            allocator: kCFAllocatorDefault,
            imageBuffer: pixelBuffer,
            formatDescription: formatDescription,
            sampleTiming: &timingInfo,
            sampleBufferOut: &sampleBuffer
        )

        guard sampleStatus == noErr, let buffer = sampleBuffer else {
            return nil
        }

        if let attachments = CMSampleBufferGetSampleAttachmentsArray(buffer, createIfNecessary: true) {
            let dict = unsafeBitCast(CFArrayGetValueAtIndex(attachments, 0), to: CFMutableDictionary.self)
            CFDictionarySetValue(
                dict,
                Unmanaged.passUnretained(kCMSampleAttachmentKey_DisplayImmediately).toOpaque(),
                Unmanaged.passUnretained(kCFBooleanTrue).toOpaque()
            )
        }

        return buffer
    }

    private func enqueueSampleBuffer(_ sampleBuffer: CMSampleBuffer) {
        if displayLayer.status == .failed {
            displayLayer.flush()
            lastPresentationTime = .invalid
        }

        if displayLayer.isReadyForMoreMediaData {
            displayLayer.enqueue(sampleBuffer)
        }
    }
}

extension PiPManager: AVPictureInPictureControllerDelegate {
    func pictureInPictureControllerWillStartPictureInPicture(_ pictureInPictureController: AVPictureInPictureController) {
        DispatchQueue.main.async {
            self.pipErrorMessage = ""
            self.isPiPActive = true
            self.startSilentKeepaliveAudio()
        }
    }

    func pictureInPictureControllerDidStopPictureInPicture(_ pictureInPictureController: AVPictureInPictureController) {
        DispatchQueue.main.async {
            pictureInPictureController.canStartPictureInPictureAutomaticallyFromInline = false
            self.isPiPActive = false
            self.stopSilentKeepaliveAudio()
            self.deactivateAudioSession()
        }
    }

    func pictureInPictureController(
        _ pictureInPictureController: AVPictureInPictureController,
        failedToStartPictureInPictureWithError error: Error
    ) {
        DispatchQueue.main.async {
            pictureInPictureController.canStartPictureInPictureAutomaticallyFromInline = false
            self.isPiPActive = false
            self.stopSilentKeepaliveAudio()
            self.deactivateAudioSession()
            self.pipErrorMessage = "Không thể mở PiP: \(error.localizedDescription)"
        }
    }
}

extension PiPManager: AVPictureInPictureSampleBufferPlaybackDelegate {
    func pictureInPictureController(
        _ pictureInPictureController: AVPictureInPictureController,
        setPlaying playing: Bool
    ) {
        if let controlTimebase {
            CMTimebaseSetRate(controlTimebase, rate: playing ? 1.0 : 0.0)
        }
        if playing {
            renderText(latestTranslation, forceRedraw: false)
        }
    }

    func pictureInPictureControllerTimeRangeForPlayback(
        _ pictureInPictureController: AVPictureInPictureController
    ) -> CMTimeRange {
        CMTimeRange(start: .zero, duration: .positiveInfinity)
    }

    func pictureInPictureControllerIsPlaybackPaused(
        _ pictureInPictureController: AVPictureInPictureController
    ) -> Bool {
        false
    }

    func pictureInPictureController(
        _ pictureInPictureController: AVPictureInPictureController,
        didTransitionToRenderSize newRenderSize: CMVideoDimensions
    ) {
        renderText(latestTranslation, forceRedraw: false)
    }

    func pictureInPictureController(
        _ pictureInPictureController: AVPictureInPictureController,
        skipByInterval skipInterval: CMTime,
        completion completionHandler: @escaping () -> Void
    ) {
        completionHandler()
    }
}
