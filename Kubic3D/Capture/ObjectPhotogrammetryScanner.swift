import Foundation
import SwiftUI
import RealityKit
import UIKit
import ImageIO

// MARK: - Object Mode (Guided ObjectCaptureSession + Photo Review Gallery + On-Device PhotogrammetrySession)

@MainActor
final class ObjectCaptureManager: ObservableObject {
    enum Phase: Equatable {
        case capturing
        case reviewingPhotos
        case reconstructing(progress: Double)
        case completed(usdzURL: URL, photoCount: Int)
        case failed(message: String)
    }

    @Published var phase: Phase = .capturing
    @Published var capturedImageURLs: [URL] = []

    #if !targetEnvironment(simulator)
    @Published var session: ObjectCaptureSession?
    #endif

    let workingRootURL: URL
    var imagesDirectory: URL { workingRootURL.appendingPathComponent("Images", isDirectory: true) }
    var checkpointDirectory: URL { workingRootURL.appendingPathComponent("Checkpoints", isDirectory: true) }
    var outputUSDZURL: URL { workingRootURL.appendingPathComponent("ObjectReconstructed.usdz") }

    var isSupportedOnDevice: Bool {
        #if !targetEnvironment(simulator)
        return ObjectCaptureSession.isSupported
        #else
        return false
        #endif
    }

    init() {
        self.workingRootURL = FileManager.default.temporaryDirectory
            .appendingPathComponent("ObjectCapture_\(UUID().uuidString)", isDirectory: true)
    }

    func startNewSession() {
        resetDirectories()
        #if !targetEnvironment(simulator)
        guard ObjectCaptureSession.isSupported else {
            phase = .failed(message: "Object Capture requiere un iPhone Pro / iPad Pro con sensor LiDAR e iOS 17+.")
            return
        }
        let newSession = ObjectCaptureSession()
        var config = ObjectCaptureSession.Configuration()
        config.checkpointDirectory = checkpointDirectory
        config.isOverCaptureEnabled = true

        // Note: start(imagesDirectory:configuration:) is non-throwing on iOS 17+
        newSession.start(imagesDirectory: imagesDirectory, configuration: config)
        self.session = newSession
        self.phase = .capturing
        #else
        self.phase = .failed(message: "Object Capture no está disponible en el simulador; instálalo en tu iPhone.")
        #endif
    }

    func cancelAndCleanup() {
        #if !targetEnvironment(simulator)
        session?.cancel()
        session = nil
        #endif
        try? FileManager.default.removeItem(at: workingRootURL)
    }

    // MARK: - Photo Review Before Processing

    func loadCapturedPhotosForReview() {
        let fm = FileManager.default
        let contents = (try? fm.contentsOfDirectory(
            at: imagesDirectory,
            includingPropertiesForKeys: nil,
            options: [.skipsHiddenFiles]
        )) ?? []

        let validExts = Set(["heic", "jpg", "jpeg", "png"])
        self.capturedImageURLs = contents
            .filter { validExts.contains($0.pathExtension.lowercased()) }
            .sorted { $0.lastPathComponent < $1.lastPathComponent }

        self.phase = .reviewingPhotos
    }

    func deletePhotoFromBatch(_ url: URL) {
        try? FileManager.default.removeItem(at: url)
        capturedImageURLs.removeAll { $0 == url }
    }

    // MARK: - On-Device Photogrammetry Reconstruction (.reduced detail level for iOS 17+)

    func startOnDeviceReconstruction() {
        guard capturedImageURLs.count >= 10 else {
            phase = .failed(message: "Se recomiendan al menos 20 fotos (mínimo 10) con 70% de traslape para reconstruir el modelo.")
            return
        }

        #if !targetEnvironment(simulator)
        let photoTotal = capturedImageURLs.count
        phase = .reconstructing(progress: 0.02)

        let imgsDir = self.imagesDirectory
        let chkDir = self.checkpointDirectory
        let outURL = self.outputUSDZURL

        Task {
            do {
                var config = PhotogrammetrySession.Configuration()
                config.checkpointDirectory = chkDir

                let pgSession = try PhotogrammetrySession(input: imgsDir, configuration: config)
                // iOS 17+ supports .reduced detail level for local mobile reconstruction
                let request = PhotogrammetrySession.Request.modelFile(url: outURL, detail: .reduced)
                try pgSession.process(requests: [request])

                for try await output in pgSession.outputs {
                    switch output {
                    case .requestProgress(_, let fractionComplete):
                        await MainActor.run {
                            self.phase = .reconstructing(progress: max(0.03, min(0.99, fractionComplete)))
                        }
                    case .requestComplete(_, _):
                        break
                    case .processingComplete:
                        await MainActor.run {
                            UINotificationFeedbackGenerator().notificationOccurred(.success)
                            self.phase = .completed(usdzURL: outURL, photoCount: photoTotal)
                        }
                        return
                    case .requestError(_, let err):
                        await MainActor.run {
                            self.phase = .failed(message: err.localizedDescription)
                        }
                        return
                    case .processingCancelled:
                        await MainActor.run {
                            self.phase = .failed(message: "Reconstrucción cancelada.")
                        }
                        return
                    default:
                        break
                    }
                }
            } catch {
                await MainActor.run {
                    self.phase = .failed(message: error.localizedDescription)
                }
            }
        }
        #endif
    }

    private func resetDirectories() {
        let fm = FileManager.default
        try? fm.removeItem(at: workingRootURL)
        try? fm.createDirectory(at: imagesDirectory, withIntermediateDirectories: true)
        try? fm.createDirectory(at: checkpointDirectory, withIntermediateDirectories: true)
    }
}

// MARK: - SwiftUI Object Capture & Photo Review View

struct ObjectPhotogrammetryScannerView: View {
    @ObservedObject var manager: ObjectCaptureManager
    var onFinishedModel: (URL, Int) -> Void

    private let gridCols = [GridItem(.adaptive(minimum: 96), spacing: 8)]

    var body: some View {
        ZStack {
            Color.black.ignoresSafeArea()

            switch manager.phase {
            case .capturing:
                #if !targetEnvironment(simulator)
                if let session = manager.session {
                    ActiveObjectCaptureSessionView(session: session, manager: manager)
                } else {
                    ProgressView("Inicializando cámara de fotogrametría...")
                        .tint(.cyan)
                        .foregroundStyle(.white)
                }
                #else
                unsupportedNotice(text: "Object Capture requiere un iPhone físico con LiDAR.")
                #endif

            case .reviewingPhotos:
                photoReviewGalleryView

            case .reconstructing(let progress):
                VStack(spacing: 20) {
                    ProgressView(value: progress, total: 1.0)
                        .progressViewStyle(.linear)
                        .tint(.cyan)
                        .frame(maxWidth: 280)

                    Text("Reconstruyendo Malla 3D Texturizada · \(Int(progress * 100))%")
                        .font(.headline)
                        .foregroundStyle(.white)

                    Text("Reconstruyendo geometría 3D en el dispositivo.")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .multilineTextAlignment(.center)
                        .padding(.horizontal, 32)
                }

            case .completed(let usdzURL, let count):
                VStack(spacing: 18) {
                    Image(systemName: "checkmark.seal.fill")
                        .font(.system(size: 56))
                        .foregroundStyle(.green)

                    Text("Objeto 3D Reconstruido")
                        .font(.title3.bold())
                        .foregroundStyle(.white)

                    Text("\(count) fotografías procesadas con éxito.")
                        .font(.subheadline)
                        .foregroundStyle(.secondary)

                    Button {
                        onFinishedModel(usdzURL, count)
                    } label: {
                        Label("Guardar y Abrir en Editor 3D", systemImage: "cube.transparent.fill")
                            .font(.headline)
                            .padding(.horizontal, 24)
                            .padding(.vertical, 14)
                    }
                    .buttonStyle(.borderedProminent)
                    .tint(.cyan)
                }

            case .failed(let message):
                unsupportedNotice(text: message)
            }
        }
        .onAppear {
            if case .capturing = manager.phase {
                #if !targetEnvironment(simulator)
                if manager.session == nil {
                    manager.startNewSession()
                }
                #endif
            }
        }
    }

    // MARK: - Photo Review Gallery

    private var photoReviewGalleryView: some View {
        VStack(spacing: 14) {
            VStack(spacing: 4) {
                Text("Revisión de Fotografías (\(manager.capturedImageURLs.count))")
                    .font(.headline)
                    .foregroundStyle(.white)
                Text("Elimina solo fotos borrosas o accidentales antes de reconstruir la malla.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
            .padding(.top, 64)

            ScrollView {
                LazyVGrid(columns: gridCols, spacing: 8) {
                    ForEach(manager.capturedImageURLs, id: \.self) { url in
                        ZStack(alignment: .topTrailing) {
                            PhotoThumbnailCell(url: url)
                                .frame(height: 96)
                                .clipShape(RoundedRectangle(cornerRadius: 10))

                            Button {
                                manager.deletePhotoFromBatch(url)
                            } label: {
                                Image(systemName: "xmark.circle.fill")
                                    .font(.title3)
                                    .foregroundStyle(.white, .red)
                                    .padding(4)
                            }
                        }
                    }
                }
                .padding(.horizontal, 14)
            }

            HStack(spacing: 12) {
                Button("Repetir Captura") {
                    manager.startNewSession()
                }
                .buttonStyle(.bordered)
                .tint(.white)

                Button {
                    manager.startOnDeviceReconstruction()
                } label: {
                    Label("Procesar Fotogrametría", systemImage: "sparkles")
                        .font(.headline)
                        .frame(maxWidth: .infinity)
                        .padding(.vertical, 6)
                }
                .buttonStyle(.borderedProminent)
                .tint(.cyan)
            }
            .padding(.horizontal, 16)
            .padding(.bottom, 100)
        }
    }

    private func unsupportedNotice(text: String) -> some View {
        VStack(spacing: 16) {
            Image(systemName: "exclamationmark.triangle.fill")
                .font(.system(size: 46))
                .foregroundStyle(.yellow)
            Text(text)
                .font(.subheadline)
                .foregroundStyle(.white)
                .multilineTextAlignment(.center)
                .padding(.horizontal, 28)
            Button("Reintentar") {
                manager.startNewSession()
            }
            .buttonStyle(.borderedProminent)
            .tint(.cyan)
        }
    }
}

private struct PhotoThumbnailCell: View {
    let url: URL
    @State private var thumbnail: UIImage?

    var body: some View {
        ZStack {
            Color(white: 0.14)
            if let img = thumbnail {
                Image(uiImage: img)
                    .resizable()
                    .scaledToFill()
            } else {
                ProgressView()
                    .scaleEffect(0.7)
            }
        }
        .task(id: url) {
            thumbnail = Self.downsampleImage(at: url, maxPixel: 220)
        }
    }

    private static func downsampleImage(at url: URL, maxPixel: CGFloat) -> UIImage? {
        let srcOpts = [kCGImageSourceShouldCache: false] as CFDictionary
        guard let src = CGImageSourceCreateWithURL(url as CFURL, srcOpts) else { return nil }
        let thumbOpts = [
            kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceShouldCacheImmediately: true,
            kCGImageSourceCreateThumbnailWithTransform: true,
            kCGImageSourceThumbnailMaxPixelSize: maxPixel
        ] as CFDictionary
        guard let cgImg = CGImageSourceCreateThumbnailAtIndex(src, 0, thumbOpts) else { return nil }
        return UIImage(cgImage: cgImg)
    }
}

#if !targetEnvironment(simulator)
private struct ActiveObjectCaptureSessionView: View {
    var session: ObjectCaptureSession
    @ObservedObject var manager: ObjectCaptureManager

    var body: some View {
        ZStack(alignment: .bottom) {
            ObjectCaptureView(session: session)
                .ignoresSafeArea()

            stateControls
                .padding(.bottom, 108)
        }
        .onChange(of: session.state) { _, newState in
            if case .completed = newState {
                manager.loadCapturedPhotosForReview()
            } else if case .failed(let error) = newState {
                manager.phase = .failed(message: error.localizedDescription)
            }
        }
    }

    @ViewBuilder
    private var stateControls: some View {
        VStack(spacing: 10) {
            switch session.state {
            case .initializing:
                Text("Preparando sensores...")
                    .font(.subheadline)
                    .padding(.horizontal, 16)
                    .padding(.vertical, 8)
                    .background(.ultraThinMaterial, in: Capsule())

            case .ready:
                Button {
                    _ = session.startDetecting()
                } label: {
                    Label("Detectar Caja del Objeto", systemImage: "viewfinder")
                        .font(.headline)
                        .padding(.horizontal, 22)
                        .padding(.vertical, 12)
                }
                .buttonStyle(.borderedProminent)
                .tint(.cyan)

            case .detecting:
                HStack(spacing: 12) {
                    Button {
                        session.resetDetection()
                    } label: {
                        Label("Reajustar", systemImage: "arrow.counterclockwise")
                            .padding(.horizontal, 14)
                            .padding(.vertical, 11)
                    }
                    .buttonStyle(.bordered)
                    .tint(.white)

                    Button {
                        session.startCapturing()
                    } label: {
                        Label("Iniciar Captura Guiada", systemImage: "camera.aperture")
                            .font(.headline)
                            .padding(.horizontal, 20)
                            .padding(.vertical, 11)
                    }
                    .buttonStyle(.borderedProminent)
                    .tint(.cyan)
                }

            case .capturing:
                VStack(spacing: 8) {
                    if session.userCompletedScanPass {
                        Text("Órbita completada · Puedes hacer un anillo más alto o finalizar")
                            .font(.caption.bold())
                            .foregroundStyle(.green)
                            .padding(.horizontal, 12)
                            .padding(.vertical, 6)
                            .background(.black.opacity(0.65), in: Capsule())
                    }
                    Button {
                        session.finish()
                    } label: {
                        Label("Finalizar y Revisar Fotos", systemImage: "photo.stack.fill")
                            .font(.headline)
                            .padding(.horizontal, 22)
                            .padding(.vertical, 12)
                    }
                    .buttonStyle(.borderedProminent)
                    .tint(.green)
                }

            case .finishing:
                ProgressView("Guardando ráfaga de imágenes...")
                    .padding(12)
                    .background(.ultraThinMaterial, in: RoundedRectangle(cornerRadius: 12))

            default:
                EmptyView()
            }
        }
    }
}
#endif
