import Foundation
import SwiftUI
import UIKit
import RoomPlan

// MARK: - Floorplan Mode Controller (Apple RoomPlan Native Parametric Capture)

@MainActor
final class FloorplanRoomController: ObservableObject {
    @Published var isScanning: Bool = false
    @Published var isProcessingRoom: Bool = false
    @Published var instructionText: String = "Apunta a la esquina inferior de un muro para iniciar"
    @Published var detectedWalls: Int = 0
    @Published var detectedOpenings: Int = 0
    @Published var detectedObjects: Int = 0
    @Published var completedRoom: CapturedRoom?
    @Published var lastError: String?

    var isSupported: Bool {
        RoomCaptureSession.isSupported
    }

    fileprivate weak var hostViewController: RoomCaptureHostViewController?

    func startSession() {
        completedRoom = nil
        lastError = nil
        detectedWalls = 0
        detectedOpenings = 0
        detectedObjects = 0
        isScanning = true
        hostViewController?.startRoomScan()
    }

    func stopSession() {
        guard isScanning else { return }
        isScanning = false
        isProcessingRoom = true
        instructionText = "Generando modelo BIM paramétrico y plano 2D..."
        hostViewController?.stopRoomScan()
    }

    /// Exports Apple USDZ + Native RoomPlan JSON + Portable ArchitecturalPlanData
    func exportCapturedArtifacts(roomName: String) throws -> (usdzURL: URL, rawJSON: Data, plan: ArchitecturalPlanData) {
        guard let room = completedRoom else {
            throw NSError(domain: "Kubic3D", code: 30, userInfo: [NSLocalizedDescriptionKey: "No hay habitación procesada disponible."])
        }

        let tempDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("RoomPlanExport_\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: tempDir, withIntermediateDirectories: true)

        // Note: Start filename with alphabetic char to avoid iOS 17 RoomPlan numeric prefix bug
        let usdzURL = tempDir.appendingPathComponent("RoomParametricModel.usdz")
        let metaURL = tempDir.appendingPathComponent("RoomMetadata.json")

        try room.export(
            to: usdzURL,
            metadataURL: metaURL,
            modelProvider: nil,
            exportOptions: .parametric
        )

        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted]
        let rawJSON = (try? encoder.encode(room)) ?? Data()
        let plan = ArchitecturalPlanData(from: room, roomName: roomName)

        return (usdzURL, rawJSON, plan)
    }
}

// MARK: - UIViewController Wrapper (Satisfies RoomCaptureViewDelegate : NSCoding safely)

final class RoomCaptureHostViewController: UIViewController, RoomCaptureViewDelegate, RoomCaptureSessionDelegate {
    private var roomCaptureView: RoomCaptureView?
    weak var controller: FloorplanRoomController?

    override func viewDidLoad() {
        super.viewDidLoad()
        view.backgroundColor = .black

        guard RoomCaptureSession.isSupported else { return }

        let captureView = RoomCaptureView(frame: view.bounds)
        captureView.translatesAutoresizingMaskIntoConstraints = false
        captureView.delegate = self
        captureView.captureSession.delegate = self
        view.addSubview(captureView)

        NSLayoutConstraint.activate([
            captureView.topAnchor.constraint(equalTo: view.topAnchor),
            captureView.bottomAnchor.constraint(equalTo: view.bottomAnchor),
            captureView.leadingAnchor.constraint(equalTo: view.leadingAnchor),
            captureView.trailingAnchor.constraint(equalTo: view.trailingAnchor)
        ])

        self.roomCaptureView = captureView
    }

    func startRoomScan() {
        guard RoomCaptureSession.isSupported else { return }
        let config = RoomCaptureSession.Configuration()
        roomCaptureView?.captureSession.run(configuration: config)
    }

    func stopRoomScan() {
        roomCaptureView?.captureSession.stop()
    }

    // MARK: - RoomCaptureViewDelegate

    func captureView(shouldPresent roomDataForProcessing: CapturedRoomData, error: (any Error)?) -> Bool {
        return true
    }

    func captureView(didPresent processedResult: CapturedRoom, error: (any Error)?) {
        Task { @MainActor in
            self.controller?.isProcessingRoom = false
            if let error = error {
                self.controller?.lastError = error.localizedDescription
            } else {
                self.controller?.completedRoom = processedResult
                self.controller?.instructionText = "Plano 3D completado · Pulsa Guardar en Biblioteca"
                UINotificationFeedbackGenerator().notificationOccurred(.success)
            }
        }
    }

    // MARK: - RoomCaptureSessionDelegate

    func captureSession(_ session: RoomCaptureSession, didUpdate room: CapturedRoom) {
        let wallCount = room.walls.count
        let openCount = room.doors.count + room.windows.count + room.openings.count
        let objCount = room.objects.count

        Task { @MainActor in
            self.controller?.detectedWalls = wallCount
            self.controller?.detectedOpenings = openCount
            self.controller?.detectedObjects = objCount
        }
    }

    func captureSession(_ session: RoomCaptureSession, didProvide instruction: RoomCaptureSession.Instruction) {
        let msg: String
        switch instruction {
        case .moveCloseToWall:
            msg = "Acércate un poco más a la pared"
        case .moveAwayFromWall:
            msg = "Aléjate ligeramente del muro para ampliar el campo visual"
        case .slowDown:
            msg = "Camina más despacio para evitar deriva del sensor LiDAR"
        case .turnOnLight:
            msg = "Iluminación baja · Enciende las luces del recinto"
        case .normal:
            msg = "Recorre el perímetro apuntando de piso a techo"
        case .lowTexture:
            msg = "Muro con poca textura · Incluye esquinas o marcos en el encuadre"
        @unknown default:
            msg = "Continúa recorriendo la habitación suavemente"
        }

        Task { @MainActor in
            self.controller?.instructionText = msg
        }
    }

    func captureSession(_ session: RoomCaptureSession, didEndWith data: CapturedRoomData, error: (any Error)?) {
        if let error = error {
            Task { @MainActor in
                self.controller?.isScanning = false
                self.controller?.isProcessingRoom = false
                self.controller?.lastError = error.localizedDescription
            }
        }
    }
}

struct FloorplanRoomViewRepresentable: UIViewControllerRepresentable {
    @ObservedObject var controller: FloorplanRoomController

    func makeUIViewController(context: Context) -> RoomCaptureHostViewController {
        let vc = RoomCaptureHostViewController()
        vc.controller = controller
        controller.hostViewController = vc
        return vc
    }

    func updateUIViewController(_ uiViewController: RoomCaptureHostViewController, context: Context) {
        uiViewController.controller = controller
    }
}
