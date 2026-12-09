import Foundation
import SwiftUI
import simd

@MainActor
final class ProjectStore: ObservableObject {
    @Published private(set) var projects: [ScanProject] = []
    @Published var folders: [String] = ["General", "Arquitectura", "Objetos 3D"]

    private let fileManager = FileManager.default
    private let encoder: JSONEncoder = {
        let e = JSONEncoder()
        e.outputFormatting = [.prettyPrinted, .sortedKeys]
        e.dateEncodingStrategy = .iso8601
        return e
    }()
    private let decoder: JSONDecoder = {
        let d = JSONDecoder()
        d.dateDecodingStrategy = .iso8601
        return d
    }()

    var documentsDirectory: URL {
        fileManager.urls(for: .documentDirectory, in: .userDomainMask)[0]
    }

    var scansRootDirectory: URL {
        documentsDirectory.appendingPathComponent("Scans", isDirectory: true)
    }

    var exportsRootDirectory: URL {
        documentsDirectory.appendingPathComponent("Exports", isDirectory: true)
    }

    private var indexFileURL: URL {
        scansRootDirectory.appendingPathComponent("library_index.json")
    }

    private var foldersFileURL: URL {
        scansRootDirectory.appendingPathComponent("folders.json")
    }

    init() {
        ensureDirectories()
        loadAll()
    }

    private func ensureDirectories() {
        try? fileManager.createDirectory(at: scansRootDirectory, withIntermediateDirectories: true)
        try? fileManager.createDirectory(at: exportsRootDirectory, withIntermediateDirectories: true)
    }

    func projectDirectory(for id: UUID) -> URL {
        let dir = scansRootDirectory.appendingPathComponent(id.uuidString, isDirectory: true)
        if !fileManager.fileExists(atPath: dir.path) {
            try? fileManager.createDirectory(at: dir, withIntermediateDirectories: true)
        }
        return dir
    }

    // MARK: - Persistence

    func loadAll() {
        if let fData = try? Data(contentsOf: foldersFileURL),
           let loadedFolders = try? decoder.decode([String].self, from: fData),
           !loadedFolders.isEmpty {
            self.folders = loadedFolders
        }

        if let data = try? Data(contentsOf: indexFileURL),
           let decoded = try? decoder.decode([ScanProject].self, from: data) {
            self.projects = decoded.sorted { $0.createdAt > $1.createdAt }
        }
    }

    private func saveIndex() {
        ensureDirectories()
        if let data = try? encoder.encode(projects) {
            try? data.write(to: indexFileURL, options: .atomic)
        }
        if let fData = try? encoder.encode(folders) {
            try? fData.write(to: foldersFileURL, options: .atomic)
        }
    }

    // MARK: - CRUD Operations

    var activeProjects: [ScanProject] {
        projects.filter { !$0.isDeleted }.sorted { $0.createdAt > $1.createdAt }
    }

    var recentlyDeletedProjects: [ScanProject] {
        projects.filter { $0.isDeleted }.sorted { $0.updatedAt > $1.updatedAt }
    }

    func addFolder(_ name: String) {
        let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, !folders.contains(trimmed) else { return }
        folders.append(trimmed)
        saveIndex()
    }

    @discardableResult
    func saveNewScan(
        name: String,
        mode: ScanMode,
        folderName: String = "General",
        processingConfig: CustomProcessingConfig = CustomProcessingConfig(),
        mesh: ScannedMeshPayload? = nil,
        pointCloud: ScannedPointCloudPayload? = nil,
        architecturalPlan: ArchitecturalPlanData? = nil,
        existingUSDZSourceURL: URL? = nil,
        nativeRoomPlanJSONData: Data? = nil,
        photoCount: Int = 0
    ) throws -> ScanProject {
        let id = UUID()
        let dir = projectDirectory(for: id)

        var usdzName: String? = nil
        if let src = existingUSDZSourceURL, fileManager.fileExists(atPath: src.path) {
            let dest = dir.appendingPathComponent("Model.usdz")
            if src.standardizedFileURL != dest.standardizedFileURL {
                try? fileManager.removeItem(at: dest)
                try fileManager.copyItem(at: src, to: dest)
            }
            usdzName = "Model.usdz"
        }

        // Resolve mesh (or synthesize parametric mesh from RoomPlan if nil)
        let resolvedMesh: ScannedMeshPayload? = {
            if let m = mesh, !m.isEmpty { return m }
            if let plan = architecturalPlan {
                let pm = plan.buildParametricMesh()
                return pm.isEmpty ? nil : pm
            }
            return nil
        }()

        var meshFile: String? = nil
        var computedBounds = CropBounds()
        if let m = resolvedMesh, !m.isEmpty {
            let mURL = dir.appendingPathComponent("mesh.psms")
            try m.saveBinary(to: mURL)
            meshFile = "mesh.psms"
            computedBounds = m.computeBounds()
        }

        let resolvedCloud: ScannedPointCloudPayload? = {
            if let pc = pointCloud, !pc.isEmpty { return pc }
            if let m = resolvedMesh, !m.isEmpty { return ScannedPointCloudPayload.fromMesh(m) }
            return nil
        }()

        var cloudFile: String? = nil
        if let pc = resolvedCloud, !pc.isEmpty {
            let pcURL = dir.appendingPathComponent("cloud.pspc")
            try pc.saveBinary(to: pcURL)
            cloudFile = "cloud.pspc"
        }

        var planFile: String? = nil
        var areaSqM: Float? = nil
        if let plan = architecturalPlan {
            let pURL = dir.appendingPathComponent("architectural_plan.json")
            let pData = try encoder.encode(plan)
            try pData.write(to: pURL, options: .atomic)
            planFile = "architectural_plan.json"
            let area = plan.estimatedFloorAreaSqM()
            if area > 0 { areaSqM = area }
        }

        var nativeRoomFile: String? = nil
        if let rawJSON = nativeRoomPlanJSONData {
            let nrURL = dir.appendingPathComponent("roomplan_native.json")
            try rawJSON.write(to: nrURL, options: .atomic)
            nativeRoomFile = "roomplan_native.json"
        }

        let project = ScanProject(
            id: id,
            name: name,
            folderName: folderName,
            mode: mode,
            vertexCount: resolvedMesh?.vertices.count ?? 0,
            faceCount: resolvedMesh?.faces.count ?? 0,
            pointCloudCount: resolvedCloud?.points.count ?? 0,
            photoCount: photoCount,
            floorAreaSqMeters: areaSqM,
            cropBounds: computedBounds,
            processingConfig: processingConfig,
            usdzFileName: usdzName,
            meshBinaryFileName: meshFile,
            pointCloudBinaryFileName: cloudFile,
            architecturalPlanFileName: planFile,
            nativeRoomPlanJSONFileName: nativeRoomFile
        )

        projects.insert(project, at: 0)
        saveIndex()
        return project
    }

    func update(_ project: ScanProject) {
        guard let idx = projects.firstIndex(where: { $0.id == project.id }) else { return }
        var copy = project
        copy.updatedAt = Date()
        projects[idx] = copy
        saveIndex()
    }

    func renameProject(id: UUID, newName: String) {
        let trimmed = newName.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty,
              let idx = projects.firstIndex(where: { $0.id == id }) else { return }
        projects[idx].name = trimmed
        projects[idx].updatedAt = Date()
        saveIndex()
    }

    func moveProject(id: UUID, toFolder folder: String) {
        guard let idx = projects.firstIndex(where: { $0.id == id }) else { return }
        projects[idx].folderName = folder
        projects[idx].updatedAt = Date()
        saveIndex()
    }

    func duplicateProject(_ source: ScanProject) {
        let newID = UUID()
        let srcDir = projectDirectory(for: source.id)
        let dstDir = scansRootDirectory.appendingPathComponent(newID.uuidString, isDirectory: true)
        try? fileManager.copyItem(at: srcDir, to: dstDir)

        var copy = source
        copy.id = newID
        copy.name = "\(source.name) (Copia)"
        copy.createdAt = Date()
        copy.updatedAt = Date()
        projects.insert(copy, at: 0)
        saveIndex()
    }

    func moveToTrash(id: UUID) {
        guard let idx = projects.firstIndex(where: { $0.id == id }) else { return }
        projects[idx].isDeleted = true
        projects[idx].updatedAt = Date()
        saveIndex()
    }

    func restoreFromTrash(id: UUID) {
        guard let idx = projects.firstIndex(where: { $0.id == id }) else { return }
        projects[idx].isDeleted = false
        projects[idx].updatedAt = Date()
        saveIndex()
    }

    func permanentlyDelete(id: UUID) {
        projects.removeAll { $0.id == id }
        let dir = scansRootDirectory.appendingPathComponent(id.uuidString, isDirectory: true)
        try? fileManager.removeItem(at: dir)
        saveIndex()
    }

    // MARK: - Payload Loaders

    func usdzURL(for project: ScanProject) -> URL? {
        guard let name = project.usdzFileName else { return nil }
        let url = projectDirectory(for: project.id).appendingPathComponent(name)
        return fileManager.fileExists(atPath: url.path) ? url : nil
    }

    func loadMesh(for project: ScanProject) -> ScannedMeshPayload? {
        guard let name = project.meshBinaryFileName else { return nil }
        let url = projectDirectory(for: project.id).appendingPathComponent(name)
        return try? ScannedMeshPayload.loadBinary(from: url)
    }

    func loadPointCloud(for project: ScanProject) -> ScannedPointCloudPayload? {
        guard let name = project.pointCloudBinaryFileName else { return nil }
        let url = projectDirectory(for: project.id).appendingPathComponent(name)
        return try? ScannedPointCloudPayload.loadBinary(from: url)
    }

    func loadArchitecturalPlan(for project: ScanProject) -> ArchitecturalPlanData? {
        guard let name = project.architecturalPlanFileName else { return nil }
        let url = projectDirectory(for: project.id).appendingPathComponent(name)
        guard let data = try? Data(contentsOf: url) else { return nil }
        return try? decoder.decode(ArchitecturalPlanData.self, from: data)
    }

    func saveArchitecturalPlan(_ plan: ArchitecturalPlanData, for project: ScanProject) {
        let dir = projectDirectory(for: project.id)
        let url = dir.appendingPathComponent("architectural_plan.json")
        if let data = try? encoder.encode(plan) {
            try? data.write(to: url, options: .atomic)
        }
        var updated = project
        updated.architecturalPlanFileName = "architectural_plan.json"
        updated.floorAreaSqMeters = plan.estimatedFloorAreaSqM()
        update(updated)
    }

    // MARK: - Built-in Architectural Sample Generator (Immediate Offline Testing of Viewer, Ruler & Exports)

    @discardableResult
    func createSampleArchitecturalProject() throws -> ScanProject {
        func makeTransform(tx: Float, ty: Float, tz: Float, yawDeg: Float = 0) -> [Float] {
            let r = yawDeg * .pi / 180.0
            let c = cos(r), s = sin(r)
            let m = simd_float4x4(columns: (
                SIMD4<Float>( c, 0, s, 0),
                SIMD4<Float>( 0, 1, 0, 0),
                SIMD4<Float>(-s, 0, c, 0),
                SIMD4<Float>(tx, ty, tz, 1)
            ))
            return PlanSurfaceItem.flattenMatrix(m)
        }

        // 5.2m x 4.0m Living/Studio Room with Door, 2 Windows & Furniture
        let h: Float = 2.70
        let halfH = h * 0.5
        let wNorth = PlanSurfaceItem(
            id: UUID(), parentId: nil, category: .wall, label: "Muro Norte",
            dimensions: SIMD3FloatCodable(5.20, h, 0.15),
            transformColumns: makeTransform(tx: 0, ty: halfH, tz: -2.0, yawDeg: 0), confidence: "high"
        )
        let wSouth = PlanSurfaceItem(
            id: UUID(), parentId: nil, category: .wall, label: "Muro Sur",
            dimensions: SIMD3FloatCodable(5.20, h, 0.15),
            transformColumns: makeTransform(tx: 0, ty: halfH, tz: 2.0, yawDeg: 0), confidence: "high"
        )
        let wWest = PlanSurfaceItem(
            id: UUID(), parentId: nil, category: .wall, label: "Muro Oeste",
            dimensions: SIMD3FloatCodable(4.00, h, 0.15),
            transformColumns: makeTransform(tx: -2.60, ty: halfH, tz: 0, yawDeg: 90), confidence: "high"
        )
        let wEast = PlanSurfaceItem(
            id: UUID(), parentId: nil, category: .wall, label: "Muro Este",
            dimensions: SIMD3FloatCodable(4.00, h, 0.15),
            transformColumns: makeTransform(tx: 2.60, ty: halfH, tz: 0, yawDeg: 90), confidence: "high"
        )

        let door1 = PlanSurfaceItem(
            id: UUID(), parentId: wSouth.id, category: .door, label: "Puerta Acceso",
            dimensions: SIMD3FloatCodable(0.92, 2.10, 0.08),
            transformColumns: makeTransform(tx: -1.40, ty: 1.05, tz: 2.0, yawDeg: 0), confidence: "high"
        )
        let win1 = PlanSurfaceItem(
            id: UUID(), parentId: wNorth.id, category: .window, label: "Ventanal Norte",
            dimensions: SIMD3FloatCodable(2.20, 1.40, 0.06),
            transformColumns: makeTransform(tx: 0.30, ty: 1.55, tz: -2.0, yawDeg: 0), confidence: "high"
        )
        let win2 = PlanSurfaceItem(
            id: UUID(), parentId: wEast.id, category: .window, label: "Ventana Este",
            dimensions: SIMD3FloatCodable(1.30, 1.25, 0.06),
            transformColumns: makeTransform(tx: 2.60, ty: 1.55, tz: -0.40, yawDeg: 90), confidence: "high"
        )
        let floor = PlanSurfaceItem(
            id: UUID(), parentId: nil, category: .floor, label: "Losa Nivel +0.00",
            dimensions: SIMD3FloatCodable(5.20, 0.05, 4.00),
            transformColumns: makeTransform(tx: 0, ty: 0.0, tz: 0, yawDeg: 0), confidence: "high"
        )
        let table = PlanSurfaceItem(
            id: UUID(), parentId: nil, category: .table, label: "Mesa Estudio",
            dimensions: SIMD3FloatCodable(1.60, 0.75, 0.85),
            transformColumns: makeTransform(tx: 0.60, ty: 0.375, tz: -0.65, yawDeg: 0), confidence: "high"
        )
        let sofa = PlanSurfaceItem(
            id: UUID(), parentId: nil, category: .sofa, label: "Sofá Principal",
            dimensions: SIMD3FloatCodable(2.10, 0.82, 0.90),
            transformColumns: makeTransform(tx: -0.80, ty: 0.41, tz: 0.40, yawDeg: 0), confidence: "high"
        )

        let plan = ArchitecturalPlanData(
            roomName: "Estudio Arquitectónico Demo",
            capturedAt: Date(),
            walls: [wNorth, wSouth, wWest, wEast],
            doors: [door1],
            windows: [win1, win2],
            openings: [],
            floors: [floor],
            objects: [table, sofa]
        )

        let mesh = plan.buildParametricMesh()

        // Generate dense synthetic LiDAR RGB point cloud along floor, walls & furniture
        var samples: [PointSample] = []
        samples.reserveCapacity(12000)
        for ix in stride(from: -2.55 as Float, through: 2.55, by: 0.12) {
            for iz in stride(from: -1.95 as Float, through: 1.95, by: 0.12) {
                samples.append(PointSample(
                    position: SIMD3<Float>(ix, 0.0, iz),
                    normal: SIMD3<Float>(0, 1, 0),
                    r: 175, g: 166, b: 152
                ))
            }
        }
        for ix in stride(from: -2.55 as Float, through: 2.55, by: 0.14) {
            for iy in stride(from: 0.05 as Float, through: h, by: 0.14) {
                samples.append(PointSample(position: SIMD3<Float>(ix, iy, -2.0), normal: SIMD3<Float>(0, 0, 1), r: 226, g: 230, b: 236))
                samples.append(PointSample(position: SIMD3<Float>(ix, iy, 2.0), normal: SIMD3<Float>(0, 0, -1), r: 222, g: 226, b: 232))
            }
        }
        for iz in stride(from: -1.95 as Float, through: 1.95, by: 0.14) {
            for iy in stride(from: 0.05 as Float, through: h, by: 0.14) {
                samples.append(PointSample(position: SIMD3<Float>(-2.6, iy, iz), normal: SIMD3<Float>(1, 0, 0), r: 218, g: 222, b: 230))
                samples.append(PointSample(position: SIMD3<Float>(2.6, iy, iz), normal: SIMD3<Float>(-1, 0, 0), r: 218, g: 222, b: 230))
            }
        }

        var created = try saveNewScan(
            name: "Estudio Demo 5.2×4.0m",
            mode: .space,
            folderName: "Arquitectura",
            mesh: mesh,
            pointCloud: ScannedPointCloudPayload(points: samples),
            architecturalPlan: plan
        )
        created.measurements = [
            MeasurementRecord(
                label: "Largo Interior",
                startPoint: SIMD3FloatCodable(-2.60, 0.1, -2.0),
                endPoint: SIMD3FloatCodable(2.60, 0.1, -2.0)
            ),
            MeasurementRecord(
                label: "Ancho Libre",
                startPoint: SIMD3FloatCodable(-2.60, 0.1, -2.0),
                endPoint: SIMD3FloatCodable(-2.60, 0.1, 2.0)
            )
        ]
        update(created)
        return created
    }
}
