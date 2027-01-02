@preconcurrency import AVFoundation
import Foundation

/// Video-only camera capture that emits mouth crops for lip reading.
///
/// The caller must get camera access before `start`. Capture, Vision and cropping run on
/// background queues; `onFrame` runs on the main actor, in frame order. No audio is captured and
/// nothing is saved.
@MainActor
final class Camera {
    enum Failure: Error {
        case noCamera
        case cannotConfigure
        case didNotStart
    }

    private var pipeline: CapturePipeline?
    /// Changes on every start and stop, so frames from an old session never reach the caller.
    private var generation = 0
    private let side: Int

    init(side: Int = MouthFrame.side) { self.side = side }

    /// Starts capture. Emits nil when no usable face is visible, else one frame per camera frame.
    /// Calling `start` again replaces the running session. Throws `CancellationError` if `stop`
    /// is called before the start finishes.
    func start(onFrame: @escaping @MainActor @Sendable (MouthFrame?) -> Void) async throws {
        await stop()
        generation &+= 1
        let current = generation
        let pipeline = CapturePipeline(side: side) { [weak self] frame in
            DispatchQueue.main.async {
                MainActor.assumeIsolated {
                    guard let self, self.generation == current else { return }
                    onFrame(frame)
                }
            }
        }
        self.pipeline = pipeline
        do {
            try await pipeline.start()
        } catch {
            if self.pipeline === pipeline { self.pipeline = nil }
            await pipeline.stop()
            throw error
        }
        guard generation == current else {
            await pipeline.stop()
            throw CancellationError()
        }
    }

    /// Stops capture. No `onFrame` call happens after this returns. Safe to call at any time.
    func stop() async {
        generation &+= 1
        guard let pipeline else { return }
        self.pipeline = nil
        await pipeline.stop()
    }
}

/// Owns one capture session. Session work runs on `sessionQueue`, frames on `frameQueue`.
private nonisolated final class CapturePipeline: NSObject, AVCaptureVideoDataOutputSampleBufferDelegate,
    @unchecked Sendable
{
    private let session = AVCaptureSession()
    private let output = AVCaptureVideoDataOutput()
    private let sessionQueue = DispatchQueue(label: "Comilla.Camera.session")
    private let frameQueue = DispatchQueue(label: "Comilla.Camera.frames", qos: .userInitiated)
    /// Used only on `frameQueue`.
    private let tracker: MouthTracker
    private let deliver: @Sendable (MouthFrame?) -> Void

    init(side: Int, deliver: @escaping @Sendable (MouthFrame?) -> Void) {
        tracker = MouthTracker(side: side)
        self.deliver = deliver
    }

    func start() async throws {
        try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, Error>) in
            sessionQueue.async {
                do {
                    try self.configure()
                    self.session.startRunning()
                    guard self.session.isRunning else { throw Camera.Failure.didNotStart }
                    continuation.resume()
                } catch {
                    continuation.resume(throwing: error)
                }
            }
        }
    }

    func stop() async {
        await withCheckedContinuation { (continuation: CheckedContinuation<Void, Never>) in
            sessionQueue.async {
                self.output.setSampleBufferDelegate(nil, queue: nil)
                self.session.stopRunning()
                // Wait for the frame in progress, if any.
                self.frameQueue.sync {}
                continuation.resume()
            }
        }
    }

    private func configure() throws {
        guard let device = AVCaptureDevice.default(for: .video) else { throw Camera.Failure.noCamera }
        let input = try AVCaptureDeviceInput(device: device)

        session.beginConfiguration()
        defer { session.commitConfiguration() }
        // 720p keeps enough mouth detail at laptop distance; Vision stays fast.
        session.sessionPreset = session.canSetSessionPreset(.hd1280x720) ? .hd1280x720 : .high
        guard session.canAddInput(input) else { throw Camera.Failure.cannotConfigure }
        session.addInput(input)

        // Drop frames that arrive while Vision is busy, so latency never builds up.
        output.alwaysDiscardsLateVideoFrames = true
        output.setSampleBufferDelegate(self, queue: frameQueue)
        guard session.canAddOutput(output) else { throw Camera.Failure.cannotConfigure }
        session.addOutput(output)
        let formats = [kCVPixelFormatType_420YpCbCr8BiPlanarFullRange,
                       kCVPixelFormatType_420YpCbCr8BiPlanarVideoRange, kCVPixelFormatType_32BGRA]
        guard let format = formats.first(where: output.availableVideoPixelFormatTypes.contains)
        else { throw Camera.Failure.cannotConfigure }
        output.videoSettings = [kCVPixelBufferPixelFormatTypeKey as String: format]

        if let connection = output.connection(with: .video) {
            if connection.isVideoMirroringSupported {
                connection.automaticallyAdjustsVideoMirroring = false
                connection.isVideoMirrored = false
            }
            if connection.isVideoRotationAngleSupported(0) {
                connection.videoRotationAngle = 0
            }
        }
    }

    func captureOutput(_ output: AVCaptureOutput, didOutput sampleBuffer: CMSampleBuffer,
                       from connection: AVCaptureConnection) {
        guard let pixelBuffer = CMSampleBufferGetImageBuffer(sampleBuffer) else { return }
        let time = CMSampleBufferGetPresentationTimeStamp(sampleBuffer).seconds
        deliver(tracker.frame(pixelBuffer, time: time))
    }
}
