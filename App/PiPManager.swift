import AVFoundation
import AVKit
import CoreMedia
import CoreVideo
import Foundation
import UIKit

final class PiPManager: NSObject, ObservableObject {
    @Published private(set) var isPiPActive = false
    @Published private(set) var isPiPPossible = false
    @Published private(set) var latestTranslation: String = SharedBridge.shared.translatedText
    @Published private(set) var lastRecognizedSource: String = SharedBridge.shared.lastRecognizedText
    @Published private(set) var extensionStatus: String = SharedBridge.shared.diagnosticStatus
    @Published private(set) var pipErrorMessage: String = ""
    @Published private(set) var pipSupported = AVPictureInPictureController.isPictureInPictureSupported()

    let displayLayer = AVSampleBufferDisplayLayer()

    private let frameSize = CGSize(width: 720, height: 240)
    private var controlTimebase: CMTimebase?
    private var pipController: AVPictureInPictureController?
    private var heartbeatTimer: Timer?
    private var cachedPixelBuffer: CVPixelBuffer?
    private var cachedText: String = ""
    private var kvoObservations: [NSKeyValueObservation] = []
    private var notificationObserver: NSObjectProtocol?

    override init() {
        super.init()

        displayLayer.videoGravity = .resizeAspect
        displayLayer.backgroundColor = UIColor(red: 0.08, green: 0.09, blue: 0.12, alpha: 1.0).cgColor
        setupControlTimebase()

        configureAudioSession()
        setupPiPController()
        startObservingTranslationUpdates()

        renderText(latestTranslation, forceRedraw: true)
        pipController?.invalidatePlaybackState()
        startHeartbeatTimer()
    }

    deinit {
        heartbeatTimer?.invalidate()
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
            pipController.stopPictureInPicture()
            return
        }

        configureAudioSession()
        if let controlTimebase {
            CMTimebaseSetRate(controlTimebase, rate: 1.0)
        }
        renderText(latestTranslation, forceRedraw: false)
        pipController.invalidatePlaybackState()

        if pipController.isPictureInPicturePossible {
            pipController.startPictureInPicture()
        } else {
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.15) { [weak self] in
                guard let self, let controller = self.pipController else { return }
                self.renderText(self.latestTranslation, forceRedraw: false)
                controller.invalidatePlaybackState()
                if controller.isPictureInPicturePossible {
                    controller.startPictureInPicture()
                } else {
                    self.pipErrorMessage = "PiP chưa sẵn sàng. Hãy thử lại sau 1 giây hoặc kiểm tra mục Settings > Picture in Picture trên iPhone."
                }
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
        controller.canStartPictureInPictureAutomaticallyFromInline = true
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
            UIColor(red: 0.08, green: 0.09, blue: 0.12, alpha: 1.0).setFill()
            context.fill(fullRect)

            let displayString = text.trimmingCharacters(in: .whitespacesAndNewlines)
            let content = displayString.isEmpty ? SharedBridge.Defaults.translatedText : displayString

            let paragraphStyle = NSMutableParagraphStyle()
            paragraphStyle.alignment = .center
            paragraphStyle.lineBreakMode = .byWordWrapping

            let attributes: [NSAttributedString.Key: Any] = [
                .font: UIFont.systemFont(ofSize: 30, weight: .semibold),
                .foregroundColor: UIColor.white,
                .paragraphStyle: paragraphStyle
            ]

            let horizontalPadding: CGFloat = 28
            let verticalPadding: CGFloat = 16
            let maxTextWidth = frameSize.width - horizontalPadding * 2
            let maxTextHeight = frameSize.height - verticalPadding * 2

            let attributedText = NSAttributedString(string: content, attributes: attributes)
            let bounding = attributedText.boundingRect(
                with: CGSize(width: maxTextWidth, height: maxTextHeight),
                options: [.usesLineFragmentOrigin, .usesFontLeading],
                context: nil
            )

            let drawnHeight = min(ceil(bounding.height), maxTextHeight)
            let originY = verticalPadding + max(0, (maxTextHeight - drawnHeight) / 2.0)
            let drawRect = CGRect(x: horizontalPadding, y: originY, width: maxTextWidth, height: drawnHeight)

            attributedText.draw(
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

        var timingInfo = CMSampleTimingInfo(
            duration: CMTime(value: 1, timescale: 1),
            presentationTimeStamp: CMClockGetTime(CMClockGetHostTimeClock()),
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
        }
    }

    func pictureInPictureControllerDidStopPictureInPicture(_ pictureInPictureController: AVPictureInPictureController) {
        DispatchQueue.main.async {
            self.isPiPActive = false
        }
    }

    func pictureInPictureController(
        _ pictureInPictureController: AVPictureInPictureController,
        failedToStartPictureInPictureWithError error: Error
    ) {
        DispatchQueue.main.async {
            self.isPiPActive = false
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
