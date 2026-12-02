import AVFoundation
import CoreImage
import UIKit

/// Silent camera: frames come from AVCaptureVideoDataOutput only.
/// AVCapturePhotoOutput is never used, so no shutter sound is played
/// (on Japanese iPhones the photo-capture shutter sound cannot be muted;
/// video-frame capture is the standard silent route).
final class FrameStore: @unchecked Sendable {
    private let lock = NSLock()
    private var buffer: CMSampleBuffer?

    func store(_ sampleBuffer: CMSampleBuffer) {
        lock.lock()
        buffer = sampleBuffer
        lock.unlock()
    }

    func latest() -> CMSampleBuffer? {
        lock.lock()
        defer { lock.unlock() }
        return buffer
    }
}

@MainActor
final class CameraManager: NSObject, ObservableObject {
    @Published var isRunning = false
    @Published var errorMessage: String?

    let session = AVCaptureSession()
    private let videoOutput = AVCaptureVideoDataOutput()
    private let sessionQueue = DispatchQueue(label: "camera.session")
    private let frameStore = FrameStore()
    private var configured = false

    func start() {
        switch AVCaptureDevice.authorizationStatus(for: .video) {
        case .authorized:
            configureAndStart()
        case .notDetermined:
            AVCaptureDevice.requestAccess(for: .video) { [weak self] granted in
                Task { @MainActor in
                    if granted {
                        self?.configureAndStart()
                    } else {
                        self?.errorMessage = "カメラの許可が必要です。設定アプリで許可してください。"
                    }
                }
            }
        default:
            errorMessage = "カメラの許可が必要です。設定アプリで許可してください。"
        }
    }

    func stop() {
        sessionQueue.async { [session] in
            if session.isRunning { session.stopRunning() }
        }
        isRunning = false
    }

    private func configureAndStart() {
        if !configured {
            configured = true
            sessionQueue.async { [self] in
                configureSession()
            }
        }
        sessionQueue.async { [session] in
            if !session.isRunning { session.startRunning() }
        }
        isRunning = true
    }

    private func configureSession() {
        session.beginConfiguration()
        defer { session.commitConfiguration() }

        // Highest preset first: 4K frames when the device supports them.
        if session.canSetSessionPreset(.hd4K3840x2160) {
            session.sessionPreset = .hd4K3840x2160
        } else if session.canSetSessionPreset(.high) {
            session.sessionPreset = .high
        }

        guard let device = AVCaptureDevice.default(.builtInWideAngleCamera,
                                                   for: .video,
                                                   position: .back),
              let input = try? AVCaptureDeviceInput(device: device),
              session.canAddInput(input) else {
            Task { @MainActor in
                self.errorMessage = "カメラを初期化できませんでした。"
            }
            return
        }
        session.addInput(input)

        videoOutput.videoSettings = [
            kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_32BGRA
        ]
        videoOutput.alwaysDiscardsLateVideoFrames = true
        videoOutput.setSampleBufferDelegate(self, queue: DispatchQueue(label: "camera.frames"))
        guard session.canAddOutput(videoOutput) else { return }
        session.addOutput(videoOutput)

        // The app is portrait-locked; rotate frames to portrait.
        if let connection = videoOutput.connection(with: .video),
           connection.isVideoRotationAngleSupported(90) {
            connection.videoRotationAngle = 90
        }
    }

    /// Grab the latest video frame as a still image. Silent by design.
    func captureStill() -> UIImage? {
        guard let sampleBuffer = frameStore.latest(),
              let pixelBuffer = CMSampleBufferGetImageBuffer(sampleBuffer) else {
            return nil
        }
        let ciImage = CIImage(cvPixelBuffer: pixelBuffer)
        let context = CIContext()
        guard let cgImage = context.createCGImage(ciImage, from: ciImage.extent) else {
            return nil
        }
        return UIImage(cgImage: cgImage)
    }
}

extension CameraManager: AVCaptureVideoDataOutputSampleBufferDelegate {
    nonisolated func captureOutput(_ output: AVCaptureOutput,
                                   didOutput sampleBuffer: CMSampleBuffer,
                                   from connection: AVCaptureConnection) {
        frameStore.store(sampleBuffer)
    }
}

/// Live preview backed by the capture session.
struct CameraPreview: UIViewRepresentable {
    let session: AVCaptureSession

    func makeUIView(context: Context) -> PreviewView {
        let view = PreviewView()
        view.previewLayer.session = session
        view.previewLayer.videoGravity = .resizeAspectFill
        if let connection = view.previewLayer.connection,
           connection.isVideoRotationAngleSupported(90) {
            connection.videoRotationAngle = 90
        }
        return view
    }

    func updateUIView(_ uiView: PreviewView, context: Context) {}

    final class PreviewView: UIView {
        override class var layerClass: AnyClass { AVCaptureVideoPreviewLayer.self }
        var previewLayer: AVCaptureVideoPreviewLayer {
            layer as! AVCaptureVideoPreviewLayer
        }
    }
}
