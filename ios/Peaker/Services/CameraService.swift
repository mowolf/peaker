import AVFoundation
import Foundation
import Observation
import PeakerKit

/// Back camera preview session and its field of view.
///
/// Switching the camera on should feel instant, so the session is configured ahead of time
/// (`prepare()`, at launch when access was already granted) and only started/stopped on toggle.
/// `isRunning` turns true when frames flow, so the UI can fade the preview in instead of showing black.
///
/// Concurrency: the observable state lives on the main actor; the capture session and device are only
/// touched on `Capture.queue` (configuration, start/stop and zoom block, so they must stay off the main thread).
@MainActor
@Observable
final class CameraService {
    /// AVFoundation objects confined to `queue`, Apple's recommended pattern for capture sessions.
    /// `@unchecked Sendable` because the confinement is by convention: every use goes through `queue`
    /// (except handing `session` to the preview layer, which AVFoundation allows from the main thread).
    private final class Capture: @unchecked Sendable {
        let session = AVCaptureSession()
        let queue = DispatchQueue(label: "peaker.camera")
        /// Set and used on `queue` only.
        var device: AVCaptureDevice?
        /// Still pictures of the finder's view (R-6); its delegate is kept here until the photo is done.
        var photoOutput: AVCapturePhotoOutput?
        var photoDelegate: PhotoDelegate?
        /// Single frames for `grayFrame`.
        let frames = FrameGrabber()
        var configured = false
    }

    /// Removes the notification observers when the service goes away (no main-actor deinit needed).
    private final class Observers: @unchecked Sendable {
        var tokens: [any NSObjectProtocol] = []
        deinit { tokens.forEach(NotificationCenter.default.removeObserver) }
    }

    @ObservationIgnored private let capture = Capture()
    @ObservationIgnored private let observers = Observers()
    /// Called once the real field of view and zoom range are known.
    @ObservationIgnored var onConfigured: (() -> Void)?
    @ObservationIgnored private var configurationRequested = false

    /// The preview layer's session.
    var session: AVCaptureSession { capture.session }
    /// Field of view at 1× across the sensor's long side (degrees), i.e. the screen height in portrait.
    var fieldOfView: Double { zoom.base }
    /// `zoom` is the real camera's.
    private(set) var isConfigured = false
    /// The back camera's lenses: zoom steps, range and angles.
    private(set) var zoom = CameraZoom(telephoto: nil, deviceMaximum: 1)
    private(set) var authorization = AVCaptureDevice.authorizationStatus(for: .video)
    /// True while the session delivers frames.
    private(set) var isRunning = false

    var isAuthorized: Bool { authorization == .authorized }
    var isDenied: Bool { authorization == .denied || authorization == .restricted }

    init() {
        let center = NotificationCenter.default
        for name in [AVCaptureSession.didStartRunningNotification, AVCaptureSession.didStopRunningNotification] {
            let started = name == AVCaptureSession.didStartRunningNotification
            observers.tokens.append(center.addObserver(forName: name, object: capture.session, queue: .main) { [weak self] _ in
                MainActor.assumeIsolated { self?.setRunning(started) }
            })
        }
    }

    private func setRunning(_ running: Bool) {
        if isRunning != running { isRunning = running }
    }

    #if DEBUG
    /// UI tests: the simulator has no camera. The finder's controls behave as if it ran; its image stays empty.
    func pretendToRun() {
        isPretending = true
        zoom = CameraZoom(telephoto: 4, deviceMaximum: 100)
        isRunning = true
    }
    @ObservationIgnored private var isPretending = false
    #endif

    /// Configure the session in the background without starting it (no camera indicator, no battery use).
    func prepare() {
        guard AVCaptureDevice.authorizationStatus(for: .video) == .authorized else { return }
        authorization = .authorized
        configureIfNeeded(thenStart: false)
    }

    func start() {
        #if DEBUG
        if isPretending { return }
        #endif
        switch AVCaptureDevice.authorizationStatus(for: .video) {
        case .authorized:
            authorization = .authorized
            configureIfNeeded(thenStart: true)
        case .notDetermined:
            Task {
                let granted = await AVCaptureDevice.requestAccess(for: .video)
                authorization = AVCaptureDevice.authorizationStatus(for: .video)
                if granted { configureIfNeeded(thenStart: true) }
            }
        default:
            authorization = AVCaptureDevice.authorizationStatus(for: .video)
        }
    }

    func stop() {
        let capture = capture
        capture.queue.async {
            if capture.session.isRunning { capture.session.stopRunning() }
            capture.frames.finish(nil)
        }
    }

    /// Zoom of the preview (1 = the main lens). The overlay uses the same factor.
    func setZoom(_ factor: Double) {
        let clamped = CGFloat(zoom.deviceFactor(factor))
        let capture = capture
        capture.queue.async {
            guard let device = capture.device, (try? device.lockForConfiguration()) != nil else { return }
            device.videoZoomFactor = clamped
            device.unlockForConfiguration()
        }
    }

    /// A photo of what the preview shows (JPEG or HEIC data, turned like the preview); nil while the camera isn't
    /// running.
    func capturePhoto(rotationAngle: CGFloat) async -> Data? {
        let capture = capture
        return await withCheckedContinuation { continuation in
            capture.queue.async {
                guard let output = capture.photoOutput, capture.session.isRunning, capture.photoDelegate == nil else {
                    return continuation.resume(returning: nil)
                }
                if let connection = output.connection(with: .video), connection.isVideoRotationAngleSupported(rotationAngle) {
                    connection.videoRotationAngle = rotationAngle
                }
                let delegate = PhotoDelegate { data in
                    capture.queue.async { capture.photoDelegate = nil }
                    continuation.resume(returning: data)
                }
                capture.photoDelegate = delegate
                output.capturePhoto(with: AVCapturePhotoSettings(), delegate: delegate)
            }
        }
    }

    /// The current camera image, small, grey and upright, for finding the skyline in it; nil while the camera isn't
    /// running. Its long side spans the current field of view, as the preview's does.
    func grayFrame(rotationAngle: CGFloat, maxSide: Int = 480) async -> GrayImage? {
        let capture = capture
        return await withCheckedContinuation { continuation in
            capture.queue.async {
                guard capture.session.isRunning, capture.frames.isIdle else { return continuation.resume(returning: nil) }
                let id = capture.frames.request(rotation: Int(rotationAngle), maxSide: maxSide) {
                    continuation.resume(returning: $0)
                }
                // No frame (another app took the camera): don't wait for ever.
                capture.queue.asyncAfter(deadline: .now() + 1) {
                    if capture.frames.count == id { capture.frames.finish(nil) }
                }
            }
        }
    }

    /// Picks single frames out of the video stream; the others pass by unread. Used on the capture queue only.
    final class FrameGrabber: NSObject, AVCaptureVideoDataOutputSampleBufferDelegate, @unchecked Sendable {
        /// Requests so far: the number of the current one.
        private(set) var count = 0
        private var rotation = 0
        private var maxSide = 480
        private var done: ((GrayImage?) -> Void)?

        var isIdle: Bool { done == nil }

        func request(rotation: Int, maxSide: Int, done: @escaping (GrayImage?) -> Void) -> Int {
            count += 1
            self.rotation = rotation
            self.maxSide = maxSide
            self.done = done
            return count
        }

        func finish(_ image: GrayImage?) {
            done?(image)
            done = nil
        }

        func captureOutput(_ output: AVCaptureOutput, didOutput sampleBuffer: CMSampleBuffer,
                           from connection: AVCaptureConnection) {
            guard done != nil, let buffer = CMSampleBufferGetImageBuffer(sampleBuffer) else { return }
            CVPixelBufferLockBaseAddress(buffer, .readOnly)
            defer { CVPixelBufferUnlockBaseAddress(buffer, .readOnly) }
            // Plane 0 of the 4:2:0 formats is the brightness.
            guard let base = CVPixelBufferGetBaseAddressOfPlane(buffer, 0) else { return finish(nil) }
            finish(GrayImage(luma: base.assumingMemoryBound(to: UInt8.self),
                             width: CVPixelBufferGetWidthOfPlane(buffer, 0),
                             height: CVPixelBufferGetHeightOfPlane(buffer, 0),
                             bytesPerRow: CVPixelBufferGetBytesPerRowOfPlane(buffer, 0),
                             rotation: rotation, maxSide: maxSide))
        }
    }

    /// Hands the finished photo's data over once.
    final class PhotoDelegate: NSObject, AVCapturePhotoCaptureDelegate, @unchecked Sendable {
        private var done: (@Sendable (Data?) -> Void)?

        init(done: @escaping @Sendable (Data?) -> Void) { self.done = done }

        func photoOutput(_ output: AVCapturePhotoOutput, didFinishProcessingPhoto photo: AVCapturePhoto, error: Error?) {
            done?(error == nil ? photo.fileDataRepresentation() : nil)
            done = nil
        }

        func photoOutput(_ output: AVCapturePhotoOutput,
                         didFinishCaptureFor resolvedSettings: AVCaptureResolvedPhotoSettings, error: Error?) {
            // No photo at all (an error before processing): still answer.
            done?(nil)
            done = nil
        }
    }

    private func configureIfNeeded(thenStart start: Bool) {
        let needsConfig = !configurationRequested
        configurationRequested = true
        let capture = capture
        capture.queue.async { [weak self] in
            if needsConfig, !capture.configured {
                capture.configured = true
                let zoom = Self.configure(capture)
                Task { @MainActor in self?.didConfigure(zoom) }
            }
            if start, !capture.session.isRunning { capture.session.startRunning() }
        }
    }

    /// The back camera's lenses as one device, with as many of them as there are (iOS changes lenses as the zoom
    /// passes the next one's).
    nonisolated private static func backCamera() -> AVCaptureDevice? {
        let types: [AVCaptureDevice.DeviceType] = [.builtInTripleCamera, .builtInDualWideCamera, .builtInDualCamera,
                                                   .builtInWideAngleCamera]
        return types.lazy.compactMap { AVCaptureDevice.default($0, for: .video, position: .back) }.first
    }

    /// Add the back camera to the session, at 1×. Runs on the capture queue.
    nonisolated private static func configure(_ capture: Capture) -> CameraZoom? {
        guard let device = addCamera(to: capture) else { return nil }
        // Read once the session is set up, as that chooses the format.
        let zoom = Self.zoom(of: device)
        if (try? device.lockForConfiguration()) != nil {
            device.videoZoomFactor = CGFloat(zoom.deviceFactor(1))  // its own 1 is the ultra-wide lens
            device.unlockForConfiguration()
        }
        return zoom
    }

    nonisolated private static func addCamera(to capture: Capture) -> AVCaptureDevice? {
        let session = capture.session
        session.beginConfiguration()
        defer { session.commitConfiguration() }
        session.sessionPreset = .high
        guard let device = backCamera(),
              let input = try? AVCaptureDeviceInput(device: device), session.canAddInput(input) else { return nil }
        session.addInput(input)
        capture.device = device
        let photo = AVCapturePhotoOutput()
        if session.canAddOutput(photo) {
            session.addOutput(photo)
            capture.photoOutput = photo
        }
        let video = AVCaptureVideoDataOutput()
        video.videoSettings = [kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_420YpCbCr8BiPlanarFullRange]
        video.alwaysDiscardsLateVideoFrames = true
        if session.canAddOutput(video) {
            session.addOutput(video)
            video.setSampleBufferDelegate(capture.frames, queue: capture.queue)
            // As the sensor has it: `GrayImage` turns the few frames that are used.
            if let connection = video.connection(with: .video), connection.isVideoRotationAngleSupported(0) {
                connection.videoRotationAngle = 0
            }
        }
        return device
    }

    /// The lenses' angles and where the zoom changes from one to the next.
    nonisolated private static func zoom(of device: AVCaptureDevice) -> CameraZoom {
        let format = device.activeFormat
        let maximum = Double(device.maxAvailableVideoZoomFactor)
        var changes = device.virtualDeviceSwitchOverVideoZoomFactors.map { Double(truncating: $0) }
        let lenses = device.constituentDevices
        guard let ultraWide = lenses.first(where: { $0.deviceType == .builtInUltraWideCamera }), !changes.isEmpty else {
            let angle = Double(format.videoFieldOfView)
            return CameraZoom(base: angle > 10 ? angle : 65, telephoto: changes.last, deviceMaximum: maximum)
        }
        let wideFactor = changes.removeFirst()
        // iOS straightens the ultra-wide's picture, which changes its angle a little.
        let straightened = device.isGeometricDistortionCorrectionEnabled || ultraWide.isGeometricDistortionCorrectionEnabled
        let corrected = Double(format.geometricDistortionCorrectedVideoFieldOfView)
        let widest = straightened && corrected > 10 ? corrected : Double(format.videoFieldOfView)
        // The main lens's own angle in the same kind of picture; else as the factor says.
        let size = CMVideoFormatDescriptionGetDimensions(format.formatDescription)
        let expected = CameraZoom(base: widest > 10 ? widest : 106, telephoto: nil, deviceMaximum: 10)
            .fieldOfView(factor: wideFactor)
        let own = lenses.first { $0.deviceType == .builtInWideAngleCamera }?.formats.first {
            let other = CMVideoFormatDescriptionGetDimensions($0.formatDescription)
            return other.width == size.width && other.height == size.height
                && abs(Double($0.videoFieldOfView) - expected) < 8
        }
        return CameraZoom(base: own.map { Double($0.videoFieldOfView) } ?? expected, ultraWide: widest,
                          wideFactor: wideFactor, telephoto: changes.last, deviceMaximum: maximum)
    }

    private func didConfigure(_ zoom: CameraZoom?) {
        if let zoom { self.zoom = zoom }
        isConfigured = true
        onConfigured?()
    }
}
