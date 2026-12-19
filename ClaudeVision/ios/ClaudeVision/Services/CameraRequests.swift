import AVFoundation
import UIKit

/// Photos and videos the assistant asks for (the server's camera tool). The user has already approved the request on
/// this phone or the watch before it gets here. The file goes back to the server, which tells the assistant where it is.
@MainActor
enum CameraRequests {
    struct Result { var ok: Bool; var message: String; var file: Data? = nil; var ext: String = "jpg" }

    static func perform(_ request: [String: Any], config: ClaudeConfig, glasses: RayBanManager, phoneCamera: CameraManager) async -> Result {
        let kind = request["kind"] as? String ?? "photo"
        let seconds = min(60, max(2, request["seconds"] as? Int ?? 10))
        let name = (request["camera"] as? String) ?? ""
        switch request["source"] as? String {
        case "glasses":
            return kind == "photo" ? await glassesPhoto(glasses) : await glassesVideo(glasses, seconds: seconds, keepOn: config.filmingMode)
        case "phone":
            guard UIApplication.shared.applicationState == .active else {
                return Result(ok: false, message: "The phone camera only works while the app is open on screen.")
            }
            if phoneCamera.isRunning { return await phoneFrames(phoneCamera, kind: kind, seconds: seconds) }
            return await PhoneCapture.run(kind: kind, seconds: seconds)
        case "home":
            return await HomeCamera.capture(config: config, name: name, kind: kind, seconds: seconds)
        default:
            return Result(ok: false, message: "That camera is not handled by the phone.")
        }
    }

    // MARK: Glasses

    private static func glassesPhoto(_ glasses: RayBanManager) async -> Result {
        guard let jpeg = await glasses.captureFrame(timeout: 10, allowStale: false) else {
            return Result(ok: false, message: "The glasses camera did not send a picture. Check they are on and connected.")
        }
        return Result(ok: true, message: "photo", file: jpeg)
    }

    private static func glassesVideo(_ glasses: RayBanManager, seconds: Int, keepOn: Bool) async -> Result {
        guard await glasses.captureFrame(timeout: 10, allowStale: false) != nil else {
            return Result(ok: false, message: "The glasses camera did not start. Check they are on and connected.")
        }
        glasses.keepCameraOn = true
        defer { glasses.keepCameraOn = keepOn }
        return await recordFrames(seconds: seconds) { glasses.latestImage }
    }

    // MARK: Phone frames (when the app's own phone camera is already running)

    private static func phoneFrames(_ camera: CameraManager, kind: String, seconds: Int) async -> Result {
        if kind == "photo" {
            guard let jpeg = camera.latestImage?.jpegData(compressionQuality: 0.9) else { return Result(ok: false, message: "The phone camera has no picture yet.") }
            return Result(ok: true, message: "photo", file: jpeg)
        }
        return await recordFrames(seconds: seconds) { camera.latestImage }
    }

    /// Writes whatever the stream shows, about ten pictures a second, into an mp4.
    private static func recordFrames(seconds: Int, frame: @escaping () -> UIImage?) async -> Result {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("capture-\(UUID().uuidString).mp4")
        guard let first = frame(), let writer = FrameVideoWriter(url: url, size: first.size, scale: first.scale) else {
            return Result(ok: false, message: "No picture to record yet.")
        }
        let start = Date()
        var count = 0
        while Date().timeIntervalSince(start) < Double(seconds) {
            if let image = frame() { writer.append(image, at: Date().timeIntervalSince(start)); count += 1 }
            try? await Task.sleep(for: .milliseconds(100))
        }
        let ok = await writer.finish()
        defer { try? FileManager.default.removeItem(at: url) }
        guard ok, count > 0, let data = try? Data(contentsOf: url) else { return Result(ok: false, message: "The video could not be saved.") }
        return Result(ok: true, message: "video", file: data, ext: "mp4")
    }
}

// MARK: - mp4 from still frames

final class FrameVideoWriter {
    private let writer: AVAssetWriter
    private let input: AVAssetWriterInput
    private let adaptor: AVAssetWriterInputPixelBufferAdaptor
    private let size: CGSize
    private var lastTime: Double = -1

    init?(url: URL, size pointSize: CGSize, scale: CGFloat) {
        // H.264 wants even dimensions.
        let w = max(2, Int(pointSize.width * scale) / 2 * 2), h = max(2, Int(pointSize.height * scale) / 2 * 2)
        size = CGSize(width: w, height: h)
        guard let writer = try? AVAssetWriter(outputURL: url, fileType: .mp4) else { return nil }
        let input = AVAssetWriterInput(mediaType: .video, outputSettings: [
            AVVideoCodecKey: AVVideoCodecType.h264, AVVideoWidthKey: w, AVVideoHeightKey: h,
        ])
        input.expectsMediaDataInRealTime = true
        let adaptor = AVAssetWriterInputPixelBufferAdaptor(assetWriterInput: input, sourcePixelBufferAttributes: [
            kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_32ARGB, kCVPixelBufferWidthKey as String: w, kCVPixelBufferHeightKey as String: h,
        ])
        guard writer.canAdd(input) else { return nil }
        writer.add(input)
        guard writer.startWriting() else { return nil }
        writer.startSession(atSourceTime: .zero)
        self.writer = writer; self.input = input; self.adaptor = adaptor
    }

    func append(_ image: UIImage, at seconds: Double) {
        guard input.isReadyForMoreMediaData, seconds > lastTime, let cg = image.cgImage, let pool = adaptor.pixelBufferPool else { return }
        var buffer: CVPixelBuffer?
        CVPixelBufferPoolCreatePixelBuffer(nil, pool, &buffer)
        guard let pb = buffer else { return }
        CVPixelBufferLockBaseAddress(pb, [])
        defer { CVPixelBufferUnlockBaseAddress(pb, []) }
        guard let ctx = CGContext(data: CVPixelBufferGetBaseAddress(pb), width: Int(size.width), height: Int(size.height), bitsPerComponent: 8,
                                  bytesPerRow: CVPixelBufferGetBytesPerRow(pb), space: CGColorSpaceCreateDeviceRGB(),
                                  bitmapInfo: CGImageAlphaInfo.noneSkipFirst.rawValue) else { return }
        ctx.draw(cg, in: CGRect(origin: .zero, size: size))
        if adaptor.append(pb, withPresentationTime: CMTime(seconds: seconds, preferredTimescale: 600)) { lastTime = seconds }
    }

    func finish() async -> Bool {
        input.markAsFinished()
        await writer.finishWriting()
        return writer.status == .completed
    }
}

// MARK: - The phone's own camera, for one photo or video

/// A short-lived capture session, used when the app's live phone camera is not already running.
final class PhoneCapture: NSObject, AVCapturePhotoCaptureDelegate, AVCaptureFileOutputRecordingDelegate {
    private let session = AVCaptureSession()
    private let photoOutput = AVCapturePhotoOutput()
    private let movieOutput = AVCaptureMovieFileOutput()
    private var photoContinuation: CheckedContinuation<Data?, Never>?
    private var movieContinuation: CheckedContinuation<URL?, Never>?

    @MainActor
    static func run(kind: String, seconds: Int) async -> CameraRequests.Result {
        guard await AVCaptureDevice.requestAccess(for: .video) else {
            return .init(ok: false, message: "Camera access is off for this app (Settings > Privacy > Camera).")
        }
        let capture = PhoneCapture()
        return await capture.go(kind: kind, seconds: seconds)
    }

    private func go(kind: String, seconds: Int) async -> CameraRequests.Result {
        guard let device = AVCaptureDevice.default(.builtInWideAngleCamera, for: .video, position: .back),
              let input = try? AVCaptureDeviceInput(device: device) else { return .init(ok: false, message: "This phone has no usable camera.") }
        // Adding a microphone must not let this session take over the shared audio route (the glasses' Bluetooth mic).
        session.automaticallyConfiguresApplicationAudioSession = false
        session.beginConfiguration()
        session.sessionPreset = kind == "photo" ? .photo : .high
        if session.canAddInput(input) { session.addInput(input) }
        if kind == "video", AVCaptureDevice.authorizationStatus(for: .audio) == .authorized,
           let mic = AVCaptureDevice.default(for: .audio), let micInput = try? AVCaptureDeviceInput(device: mic), session.canAddInput(micInput) {
            session.addInput(micInput)
        }
        if kind == "photo", session.canAddOutput(photoOutput) { session.addOutput(photoOutput) }
        if kind == "video", session.canAddOutput(movieOutput) { session.addOutput(movieOutput) }
        session.commitConfiguration()
        await Task.detached { [session] in session.startRunning() }.value
        defer { session.stopRunning() }
        try? await Task.sleep(for: .milliseconds(900))  // let exposure settle

        guard (kind == "photo" ? photoOutput.connection(with: .video) : movieOutput.connection(with: .video))?.isActive == true else {
            return .init(ok: false, message: "The phone camera is not available right now (another app may be using it).")
        }
        if kind == "photo" {
            let data: Data? = await withCheckedContinuation { c in
                photoContinuation = c
                photoOutput.capturePhoto(with: AVCapturePhotoSettings(), delegate: self)
            }
            guard let data else { return .init(ok: false, message: "The phone could not take the photo.") }
            return .init(ok: true, message: "photo", file: data)
        }
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("capture-\(UUID().uuidString).mov")
        let done: URL? = await withCheckedContinuation { c in
            movieContinuation = c
            movieOutput.startRecording(to: url, recordingDelegate: self)
            Task { try? await Task.sleep(for: .seconds(seconds)); self.movieOutput.stopRecording() }
        }
        defer { if let done { try? FileManager.default.removeItem(at: done) } }
        guard let done, let data = try? Data(contentsOf: done) else { return .init(ok: false, message: "The phone could not record the video.") }
        return .init(ok: true, message: "video", file: data, ext: "mov")
    }

    func photoOutput(_ output: AVCapturePhotoOutput, didFinishProcessingPhoto photo: AVCapturePhoto, error: Error?) {
        photoContinuation?.resume(returning: error == nil ? photo.fileDataRepresentation() : nil)
        photoContinuation = nil
    }

    func fileOutput(_ output: AVCaptureFileOutput, didFinishRecordingTo outputFileURL: URL, from connections: [AVCaptureConnection], error: Error?) {
        let usable = error == nil || (error as NSError?)?.userInfo[AVErrorRecordingSuccessfullyFinishedKey] as? Bool == true
        movieContinuation?.resume(returning: usable ? outputFileURL : nil)
        movieContinuation = nil
    }
}

// MARK: - Home Assistant cameras

enum HomeCamera {
    @MainActor
    static func capture(config: ClaudeConfig, name: String, kind: String, seconds: Int) async -> CameraRequests.Result {
        guard let base = config.homeAssistantBaseURL else { return .init(ok: false, message: "Home Assistant is not set up in this app.") }
        let token = HomeAssistantToken.load()
        guard !token.isEmpty else { return .init(ok: false, message: "No Home Assistant token is saved in this app.") }
        func request(_ path: String) -> URLRequest {
            var r = URLRequest(url: base.appendingPathComponent(path))
            r.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization")
            r.timeoutInterval = 15
            return r
        }
        // Find the camera by name.
        guard let (data, response) = try? await URLSession.shared.data(for: request("api/states")),
              (response as? HTTPURLResponse)?.statusCode == 200,
              let states = try? JSONSerialization.jsonObject(with: data) as? [[String: Any]] else {
            return .init(ok: false, message: "Could not reach Home Assistant.")
        }
        let cameras: [(id: String, name: String)] = states.compactMap { s in
            guard let id = s["entity_id"] as? String, id.hasPrefix("camera.") else { return nil }
            let friendly = (s["attributes"] as? [String: Any])?["friendly_name"] as? String ?? id
            return (id, friendly)
        }
        guard !cameras.isEmpty else { return .init(ok: false, message: "Home Assistant has no cameras.") }
        let want = name.lowercased()
        let match = want.isEmpty ? (cameras.count == 1 ? cameras[0] : nil)
            : cameras.first { $0.name.lowercased().contains(want) || $0.id.contains(want.replacingOccurrences(of: " ", with: "_")) }
        guard let cam = match else {
            let list = cameras.map(\.name).sorted().joined(separator: ", ")
            return .init(ok: false, message: want.isEmpty ? "Which camera? Home Assistant has: \(list)." : "No Home Assistant camera matches \"\(name)\". It has: \(list).")
        }
        if kind == "photo" {
            guard let (img, resp) = try? await URLSession.shared.data(for: request("api/camera_proxy/\(cam.id)")),
                  (resp as? HTTPURLResponse)?.statusCode == 200, !img.isEmpty else { return .init(ok: false, message: "\(cam.name) did not give a picture.") }
            return .init(ok: true, message: "photo", file: img)
        }
        // Video: read the camera's motion-JPEG stream for the requested time; the server turns it into an mp4.
        var streamRequest = request("api/camera_proxy_stream/\(cam.id)")
        streamRequest.timeoutInterval = Double(seconds) + 20
        guard let (bytes, resp) = try? await URLSession.shared.bytes(for: streamRequest), (resp as? HTTPURLResponse)?.statusCode == 200 else {
            return .init(ok: false, message: "\(cam.name) did not start a video stream.")
        }
        let reader = Task { () -> Data in
            var d = Data()
            do { for try await byte in bytes { d.append(byte); if Task.isCancelled || d.count > 150_000_000 { break } } } catch { /* a dropped stream keeps what arrived */ }
            return d
        }
        try? await Task.sleep(for: .seconds(seconds))
        reader.cancel()
        let collected = await reader.value
        guard collected.count > 10_000 else { return .init(ok: false, message: "\(cam.name) sent no video.") }
        return .init(ok: true, message: "video", file: collected, ext: "mjpeg")
    }
}
