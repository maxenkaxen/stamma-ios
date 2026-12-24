import AVFoundation
import SwiftUI
import UIKit

/// En bild, dels så som den syntes på skärmen, dels rättvänd så att texten går att läsa.
struct Shot {
    let shown: UIImage
    let upright: UIImage

    init(shown: UIImage, upright: UIImage) {
        self.shown = shown
        self.upright = upright
    }

    init(_ image: UIImage) { self.init(shown: image, upright: image) }
}

@MainActor @Observable
final class Lens {
    enum Phase { case starting, ready, denied, missing }
    private(set) var phase = Phase.starting
    private(set) var lit = false
    @ObservationIgnored let core = LensCore()
    @ObservationIgnored private var wanted = false

    /// En simulator har ingen kamera. Då visas en ritad bild.
    static let sample: UIImage? = Bundle.main.path(forResource: DemoScenes.points ? "prov-meny" : "horisont-lov", ofType: "jpg").flatMap(UIImage.init(contentsOfFile:))

    func start() async {
        wanted = true
        #if targetEnvironment(simulator)
        phase = .missing
        #else
        guard await AVCaptureDevice.requestAccess(for: .video) else { return phase = .denied }
        guard wanted else { return }
        let works = await core.start()
        guard wanted else { return core.stop() }
        phase = works ? .ready : .missing
        #endif
    }

    func stop() {
        wanted = false
        lit = false
        core.stop()
    }

    func light() {
        lit.toggle()
        core.light(lit)
    }

    func shoot() async -> Shot? {
        guard phase == .ready else { return Self.sample.map { Shot($0) } }
        return await core.shoot()
    }
}

/// Allt som rör kameran körs på en egen kö, så att skärmen aldrig väntar på den.
final class LensCore: NSObject, AVCapturePhotoCaptureDelegate, @unchecked Sendable {
    let session = AVCaptureSession()
    private let queue = DispatchQueue(label: "se.stamma.kamera", qos: .userInitiated)
    private let output = AVCapturePhotoOutput()
    private var device: AVCaptureDevice?
    private var level: AVCaptureDevice.RotationCoordinator?
    private var waiting: CheckedContinuation<Shot?, Never>?
    private var result: Shot?
    private var angle: CGFloat = 90
    /// Vidvinkeln är med för närbilder. Vanligt zoom börjar där den tar slut.
    private var normal: CGFloat = 1
    private var zoomed: CGFloat = 1

    func start() async -> Bool {
        await withCheckedContinuation { done in
            queue.async { done.resume(returning: self.run()) }
        }
    }

    func stop() {
        queue.async {
            self.torch(false)
            if self.session.isRunning { self.session.stopRunning() }
            self.finish()
        }
    }

    private func run() -> Bool {
        if device == nil, !build() { return false }
        if !session.isRunning { session.startRunning() }
        set(zoom: 1)
        zoomed = 1
        return session.isRunning
    }

    private func build() -> Bool {
        let kinds: [AVCaptureDevice.DeviceType] = [.builtInTripleCamera, .builtInDualWideCamera, .builtInWideAngleCamera]
        let found = AVCaptureDevice.DiscoverySession(deviceTypes: kinds, mediaType: .video, position: .back).devices.first
        guard let found, let input = try? AVCaptureDeviceInput(device: found) else { return false }
        session.beginConfiguration()
        defer { session.commitConfiguration() }
        session.sessionPreset = .photo
        guard session.canAddInput(input), session.canAddOutput(output) else { return false }
        session.addInput(input)
        session.addOutput(output)
        device = found
        level = AVCaptureDevice.RotationCoordinator(device: found, previewLayer: nil)
        if let first = found.virtualDeviceSwitchOverVideoZoomFactors.first { normal = CGFloat(truncating: first) }
        return true
    }

    // MARK: Inställningar

    private func change(_ work: (AVCaptureDevice) -> Void) {
        guard let device, (try? device.lockForConfiguration()) != nil else { return }
        work(device)
        device.unlockForConfiguration()
    }

    private func set(zoom: CGFloat) {
        change { device in
            let most = min(device.activeFormat.videoMaxZoomFactor, normal * 8)
            device.videoZoomFactor = min(most, max(device.minAvailableVideoZoomFactor, normal * zoom))
        }
    }

    private func torch(_ on: Bool) {
        change { device in
            guard device.hasTorch, device.isTorchModeSupported(on ? .on : .off) else { return }
            device.torchMode = on ? .on : .off
        }
    }

    func light(_ on: Bool) { queue.async { self.torch(on) } }

    /// `done` när fingrarna släpper, så att nästa nyp räknas därifrån.
    func pinch(_ scale: CGFloat, done: Bool) {
        queue.async {
            let next = min(8, max(0.5, self.zoomed * scale))
            self.set(zoom: next)
            if done { self.zoomed = next }
        }
    }

    func focus(_ point: CGPoint) {
        queue.async {
            self.change { device in
                if device.isFocusPointOfInterestSupported, device.isFocusModeSupported(.continuousAutoFocus) {
                    device.focusPointOfInterest = point
                    device.focusMode = .continuousAutoFocus
                }
                if device.isExposurePointOfInterestSupported, device.isExposureModeSupported(.continuousAutoExposure) {
                    device.exposurePointOfInterest = point
                    device.exposureMode = .continuousAutoExposure
                }
            }
        }
    }

    // MARK: Bilden

    func shoot() async -> Shot? {
        await withCheckedContinuation { done in
            queue.async {
                guard self.session.isRunning, self.waiting == nil else { return done.resume(returning: nil) }
                self.waiting = done
                self.result = nil
                self.angle = self.level?.videoRotationAngleForHorizonLevelCapture ?? 90
                let settings = AVCapturePhotoSettings(format: [AVVideoCodecKey: AVVideoCodecType.jpeg])
                // I bra ljus räcker en enda bildruta. I mörkret slår kameran ihop flera, så att en meny går att läsa.
                if let device = self.device, device.iso < device.activeFormat.minISO * 4 { settings.photoQualityPrioritization = .speed }
                self.output.capturePhoto(with: settings, delegate: self)
            }
        }
    }

    func photoOutput(_ output: AVCapturePhotoOutput, didFinishProcessingPhoto photo: AVCapturePhoto, error: Error?) {
        guard error == nil, let data = photo.fileDataRepresentation(), let raw = UIImage(data: data)?.cgImage else { return }
        queue.async {
            // Sensorn ligger på tvären. Skärmen är alltid stående, men telefonen kan ha hållits hur som helst.
            let way: UIImage.Orientation = self.angle == 0 ? .up : self.angle == 180 ? .down : self.angle == 270 ? .left : .right
            self.result = Shot(shown: UIImage(cgImage: raw, scale: 1, orientation: .right), upright: UIImage(cgImage: raw, scale: 1, orientation: way))
        }
    }

    /// Kommer alltid sist, även när något gick fel.
    func photoOutput(_ output: AVCapturePhotoOutput, didFinishCaptureFor resolvedSettings: AVCaptureResolvedPhotoSettings, error: Error?) {
        queue.async { self.finish() }
    }

    private func finish() {
        waiting?.resume(returning: result)
        waiting = nil
        result = nil
    }
}

/// Det kameran ser. Fryser direkt när man tar bilden, innan den riktiga bilden är klar.
struct Finder: UIViewRepresentable {
    let core: LensCore
    let frozen: Bool
    let touched: (CGPoint) -> Void

    final class Face: UIView {
        override static var layerClass: AnyClass { AVCaptureVideoPreviewLayer.self }
        var preview: AVCaptureVideoPreviewLayer? { layer as? AVCaptureVideoPreviewLayer }
        var touched: ((CGPoint, CGPoint) -> Void)?

        @objc func tap(_ gesture: UITapGestureRecognizer) {
            let place = gesture.location(in: self)
            guard let preview else { return }
            touched?(place, preview.captureDevicePointConverted(fromLayerPoint: place))
        }
    }

    func makeUIView(context: Context) -> Face {
        let view = Face()
        view.backgroundColor = .black
        view.preview?.session = core.session
        view.preview?.videoGravity = .resizeAspectFill
        view.addGestureRecognizer(UITapGestureRecognizer(target: view, action: #selector(Face.tap)))
        return view
    }

    func updateUIView(_ view: Face, context: Context) {
        view.touched = { place, point in
            core.focus(point)
            touched(place)
        }
        guard let link = view.preview?.connection else { return }
        if link.isVideoRotationAngleSupported(90), link.videoRotationAngle != 90 { link.videoRotationAngle = 90 }
        if link.isEnabled == frozen { link.isEnabled = !frozen }
    }
}
