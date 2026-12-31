import CoreImage
import CoreMedia
import Foundation
import ScreenCaptureKit

/// Captures one window and hands it to the host as JPEG.
///
/// ScreenCaptureKit (rather than the deprecated CGWindowListCreateImage) is the
/// supported path and the one that keeps working on current macOS. It requires
/// the user to grant Screen Recording once; `RemoteHost` surfaces that.
final class AppStreamer: NSObject, SCStreamOutput, SCStreamDelegate, @unchecked Sendable {

    private var stream: SCStream?
    private let context = CIContext(options: [.cacheIntermediates: false])
    private let queue = DispatchQueue(label: "io.droidmac.remote.stream")
    private let lock = NSLock()
    private var sending = false

    private(set) var isCapturing = false
    var onFrame: ((Data) -> Void)?

    func start(windowID: CGWindowID, width: CGFloat, height: CGFloat) async {
        do {
            let content = try await SCShareableContent.excludingDesktopWindows(
                true, onScreenWindowsOnly: true)
            guard let window = content.windows.first(where: { $0.windowID == windowID }) else {
                return
            }
            let filter = SCContentFilter(desktopIndependentWindow: window)

            let configuration = SCStreamConfiguration()
            // Half-width is plenty for a phone, and it is what keeps a frame
            // inside the wire cap even for a full-screen game window.
            let scale = min(1.0, 1280.0 / max(width, 1))
            configuration.width = max(2, Int(width * scale))
            configuration.height = max(2, Int(height * scale))
            configuration.minimumFrameInterval = CMTime(value: 1, timescale: 12)
            configuration.pixelFormat = kCVPixelFormatType_32BGRA
            configuration.showsCursor = true

            let stream = SCStream(filter: filter, configuration: configuration, delegate: self)
            try stream.addStreamOutput(self, type: .screen, sampleHandlerQueue: queue)
            try await stream.startCapture()
            self.stream = stream
            isCapturing = true
        } catch {
            NSLog("[DroidMac] window capture failed: %@", String(describing: error))
            isCapturing = false
        }
    }

    func stop() {
        isCapturing = false
        guard let stream else { return }
        self.stream = nil
        Task { try? await stream.stopCapture() }
    }

    func stream(_ stream: SCStream, didOutputSampleBuffer sampleBuffer: CMSampleBuffer,
                of type: SCStreamOutputType) {
        guard type == .screen, sampleBuffer.isValid,
              let pixelBuffer = CMSampleBufferGetImageBuffer(sampleBuffer) else { return }

        lock.lock()
        let busy = sending
        lock.unlock()
        guard !busy else { return }

        let image = CIImage(cvPixelBuffer: pixelBuffer)
        guard let jpeg = context.jpegRepresentation(
            of: image,
            colorSpace: CGColorSpaceCreateDeviceRGB(),
            options: [CIImageRepresentationOption(
                rawValue: kCGImageDestinationLossyCompressionQuality as String): 0.5]) else { return }

        lock.lock()
        sending = true
        lock.unlock()
        onFrame?(jpeg)

        // The network write is asynchronous and owned by the session; a fixed
        // cooldown is enough to keep the queue bounded without coupling the
        // capture clock to the socket.
        queue.asyncAfter(deadline: .now() + 0.08) { [weak self] in
            guard let self else { return }
            self.lock.lock()
            self.sending = false
            self.lock.unlock()
        }
    }
}
