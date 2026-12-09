import Foundation
import simd
#if canImport(RoomPlan)
import RoomPlan
#endif

// MARK: - Portable Architectural & BIM Plan Schema (RoomPlan -> 2D CAD, DXF, IFC4, SketchUp, Spatial Report)

enum PlanElementCategory: String, Codable, CaseIterable {
    case wall
    case door
    case window
    case opening
    case floor
    case chair
    case table
    case sofa
    case bed
    case storage
    case sink
    case stove
    case refrigerator
    case toilet
    case bathtub
    case washerDryer
    case television
    case fireplace
    case stairs
    case other

    var spanishName: String {
        switch self {
        case .wall: return "Muro"
        case .door: return "Puerta"
        case .window: return "Ventana"
        case .opening: return "Vano / Abertura"
        case .floor: return "Losa / Piso"
        case .chair: return "Silla"
        case .table: return "Mesa"
        case .sofa: return "Sofá"
        case .bed: return "Cama"
        case .storage: return "Gabinete / Clóset"
        case .sink: return "Lavamanos / Fregadero"
        case .stove: return "Estufa / Cocina"
        case .refrigerator: return "Refrigerador"
        case .toilet: return "Inodoro"
        case .bathtub: return "Bañera / Ducha"
        case .washerDryer: return "Lavadora"
        case .television: return "TV"
        case .fireplace: return "Chimenea"
        case .stairs: return "Escalera"
        case .other: return "Mobiliario"
        }
    }

    var cadLayerName: String {
        switch self {
        case .wall: return "A-WALL"
        case .door: return "A-DOOR"
        case .window: return "A-GLAZ"
        case .opening: return "A-OPEN"
        case .floor: return "A-FLOR"
        case .stairs: return "A-STRS"
        default: return "A-FURN"
        }
    }
}

struct PlanSurfaceItem: Codable, Identifiable, Equatable {
    var id: UUID
    var parentId: UUID?
    var category: PlanElementCategory
    var label: String
    /// Dimensions in meters: (x: length/width, y: height, z: depth/thickness)
    var dimensions: SIMD3FloatCodable
    /// 16 floats in column-major order representing simd_float4x4
    var transformColumns: [Float]
    var confidence: String

    var transformMatrix: simd_float4x4 {
        guard transformColumns.count == 16 else {
            return matrix_identity_float4x4
        }
        return simd_float4x4(columns: (
            SIMD4<Float>(transformColumns[0], transformColumns[1], transformColumns[2], transformColumns[3]),
            SIMD4<Float>(transformColumns[4], transformColumns[5], transformColumns[6], transformColumns[7]),
            SIMD4<Float>(transformColumns[8], transformColumns[9], transformColumns[10], transformColumns[11]),
            SIMD4<Float>(transformColumns[12], transformColumns[13], transformColumns[14], transformColumns[15])
        ))
    }

    var center3D: SIMD3<Float> {
        let m = transformMatrix
        return SIMD3<Float>(m.columns.3.x, m.columns.3.y, m.columns.3.z)
    }

    /// Local X axis projected onto horizontal floor plane (X, Z in ARKit/RoomPlan where Y is Up)
    var axisX3D: SIMD3<Float> {
        let m = transformMatrix
        let v = SIMD3<Float>(m.columns.0.x, m.columns.0.y, m.columns.0.z)
        let len = simd_length(v)
        return len > 1e-5 ? (v / len) : SIMD3<Float>(1, 0, 0)
    }

    var axisZ3D: SIMD3<Float> {
        let m = transformMatrix
        let v = SIMD3<Float>(m.columns.2.x, m.columns.2.y, m.columns.2.z)
        let len = simd_length(v)
        return len > 1e-5 ? (v / len) : SIMD3<Float>(0, 0, 1)
    }

    /// 2D endpoints on horizontal floor plan (X, Z) in meters
    func endpoints2D(scale: Float = 1.0) -> (start: SIMD2<Float>, end: SIMD2<Float>) {
        let c = center3D * scale
        let halfLen = (dimensions.x * scale) * 0.5
        let dir = axisX3D
        let p0 = SIMD2<Float>(c.x - dir.x * halfLen, c.z - dir.z * halfLen)
        let p1 = SIMD2<Float>(c.x + dir.x * halfLen, c.z + dir.z * halfLen)
        return (p0, p1)
    }

    /// Four 2D corners on horizontal floor plan (X, Z) in meters for furniture / thick walls
    func footprintCorners2D(scale: Float = 1.0, defaultThickness: Float = 0.15) -> [SIMD2<Float>] {
        let c = center3D * scale
        let hx = max(0.05, dimensions.x * scale) * 0.5
        let hz = max(defaultThickness * scale, dimensions.z * scale) * 0.5
        let ax = axisX3D
        let az = axisZ3D

        let c0 = c - ax * hx - az * hz
        let c1 = c + ax * hx - az * hz
        let c2 = c + ax * hx + az * hz
        let c3 = c - ax * hx + az * hz
        return [
            SIMD2<Float>(c0.x, c0.z),
            SIMD2<Float>(c1.x, c1.z),
            SIMD2<Float>(c2.x, c2.z),
            SIMD2<Float>(c3.x, c3.z)
        ]
    }

    static func flattenMatrix(_ m: simd_float4x4) -> [Float] {
        [
            m.columns.0.x, m.columns.0.y, m.columns.0.z, m.columns.0.w,
            m.columns.1.x, m.columns.1.y, m.columns.1.z, m.columns.1.w,
            m.columns.2.x, m.columns.2.y, m.columns.2.z, m.columns.2.w,
            m.columns.3.x, m.columns.3.y, m.columns.3.z, m.columns.3.w
        ]
    }
}

struct ArchitecturalPlanData: Codable, Equatable {
    var schemaVersion: Int = 1
    var roomName: String
    var capturedAt: Date
    var defaultWallThicknessMeters: Float = 0.15
    var walls: [PlanSurfaceItem]
    var doors: [PlanSurfaceItem]
    var windows: [PlanSurfaceItem]
    var openings: [PlanSurfaceItem]
    var floors: [PlanSurfaceItem]
    var objects: [PlanSurfaceItem]

    init(
        schemaVersion: Int = 1,
        roomName: String,
        capturedAt: Date = Date(),
        defaultWallThicknessMeters: Float = 0.15,
        walls: [PlanSurfaceItem],
        doors: [PlanSurfaceItem],
        windows: [PlanSurfaceItem],
        openings: [PlanSurfaceItem],
        floors: [PlanSurfaceItem],
        objects: [PlanSurfaceItem]
    ) {
        self.schemaVersion = schemaVersion
        self.roomName = roomName
        self.capturedAt = capturedAt
        self.defaultWallThicknessMeters = defaultWallThicknessMeters
        self.walls = walls
        self.doors = doors
        self.windows = windows
        self.openings = openings
        self.floors = floors
        self.objects = objects
    }

    // MARK: - Spatial Report Metrics

    func totalPerimeterMeters(scale: Float = 1.0) -> Float {
        walls.reduce(0.0) { $0 + ($1.dimensions.x * scale) }
    }

    func averageCeilingHeightMeters(scale: Float = 1.0) -> Float {
        guard !walls.isEmpty else { return 2.6 * scale }
        let sum = walls.reduce(0.0) { $0 + ($1.dimensions.y * scale) }
        return sum / Float(walls.count)
    }

    func grossWallAreaSqM(scale: Float = 1.0) -> Float {
        let s2 = scale * scale
        return walls.reduce(0.0) { $0 + ($1.dimensions.x * $1.dimensions.y * s2) }
    }

    func openingsAreaSqM(scale: Float = 1.0) -> Float {
        let s2 = scale * scale
        let doorArea = doors.reduce(0.0) { $0 + ($1.dimensions.x * $1.dimensions.y * s2) }
        let winArea = windows.reduce(0.0) { $0 + ($1.dimensions.x * $1.dimensions.y * s2) }
        let opArea = openings.reduce(0.0) { $0 + ($1.dimensions.x * $1.dimensions.y * s2) }
        return doorArea + winArea + opArea
    }

    func netWallAreaSqM(scale: Float = 1.0) -> Float {
        max(0.0, grossWallAreaSqM(scale: scale) - openingsAreaSqM(scale: scale))
    }

    /// Computes floor area in m² from detected floors or convex/ordered wall polygon
    func estimatedFloorAreaSqM(scale: Float = 1.0) -> Float {
        let s2 = scale * scale
        if !floors.isEmpty {
            let floorSum = floors.reduce(0.0) { acc, fl in
                acc + max(0.1, fl.dimensions.x * max(0.1, fl.dimensions.z > 0.05 ? fl.dimensions.z : fl.dimensions.y))
            }
            if floorSum > 0.5 {
                return floorSum * s2
            }
        }

        // Fallback: angularly sorted polygon area (Shoelace formula) from wall endpoints
        var pts: [SIMD2<Float>] = []
        for w in walls {
            let ep = w.endpoints2D(scale: scale)
            pts.append(ep.start)
            pts.append(ep.end)
        }
        guard pts.count >= 3 else { return 0 }

        var centroid = SIMD2<Float>.zero
        for p in pts { centroid += p }
        centroid /= Float(pts.count)

        let hull = Self.convexHull2D(points: pts)
        guard hull.count >= 3 else { return 0 }

        var area2: Float = 0
        for i in 0..<hull.count {
            let p1 = hull[i]
            let p2 = hull[(i + 1) % hull.count]
            area2 += (p1.x * p2.y - p2.x * p1.y)
        }
        return abs(area2) * 0.5
    }

    func estimatedFloorAreaSqFt(scale: Float = 1.0) -> Float {
        estimatedFloorAreaSqM(scale: scale) * 10.7639104
    }

    func estimatedVolumeCubicM(scale: Float = 1.0) -> Float {
        estimatedFloorAreaSqM(scale: scale) * averageCeilingHeightMeters(scale: scale)
    }

    /// Synthesizes a clean 3D architectural mesh from parametric walls/openings/floors/furniture (for .OBJ / .DAE / 3D Viewer)
    func buildParametricMesh(scale: Float = 1.0) -> ScannedMeshPayload {
        var vertices: [SIMD3<Float>] = []
        var normals: [SIMD3<Float>] = []
        var colors: [SIMD3<Float>] = []
        var faces: [TriangleFace] = []

        func appendBox(size: SIMD3<Float>, transform: simd_float4x4, color: SIMD3<Float>) {
            let hx = max(0.02, size.x) * 0.5
            let hy = max(0.02, size.y) * 0.5
            let hz = max(0.02, size.z) * 0.5

            let localCorners: [SIMD3<Float>] = [
                SIMD3<Float>(-hx, -hy,  hz), SIMD3<Float>( hx, -hy,  hz), SIMD3<Float>( hx,  hy,  hz), SIMD3<Float>(-hx,  hy,  hz), // Front +Z
                SIMD3<Float>( hx, -hy, -hz), SIMD3<Float>(-hx, -hy, -hz), SIMD3<Float>(-hx,  hy, -hz), SIMD3<Float>( hx,  hy, -hz), // Back -Z
                SIMD3<Float>(-hx, -hy, -hz), SIMD3<Float>(-hx, -hy,  hz), SIMD3<Float>(-hx,  hy,  hz), SIMD3<Float>(-hx,  hy, -hz), // Left -X
                SIMD3<Float>( hx, -hy,  hz), SIMD3<Float>( hx, -hy, -hz), SIMD3<Float>( hx,  hy, -hz), SIMD3<Float>( hx,  hy,  hz), // Right +X
                SIMD3<Float>(-hx,  hy,  hz), SIMD3<Float>( hx,  hy,  hz), SIMD3<Float>( hx,  hy, -hz), SIMD3<Float>(-hx,  hy, -hz), // Top +Y
                SIMD3<Float>(-hx, -hy, -hz), SIMD3<Float>( hx, -hy, -hz), SIMD3<Float>( hx, -hy,  hz), SIMD3<Float>(-hx, -hy,  hz)  // Bottom -Y
            ]
            let localNormals: [SIMD3<Float>] = [
                SIMD3<Float>(0, 0, 1), SIMD3<Float>(0, 0, -1),
                SIMD3<Float>(-1, 0, 0), SIMD3<Float>(1, 0, 0),
                SIMD3<Float>(0, 1, 0), SIMD3<Float>(0, -1, 0)
            ]

            let rot = simd_float3x3(
                SIMD3<Float>(transform.columns.0.x, transform.columns.0.y, transform.columns.0.z),
                SIMD3<Float>(transform.columns.1.x, transform.columns.1.y, transform.columns.1.z),
                SIMD3<Float>(transform.columns.2.x, transform.columns.2.y, transform.columns.2.z)
            )
            let trans = SIMD3<Float>(transform.columns.3.x, transform.columns.3.y, transform.columns.3.z)

            for faceIdx in 0..<6 {
                let base = UInt32(vertices.count)
                let worldNorm = simd_normalize(rot * localNormals[faceIdx])
                for k in 0..<4 {
                    let lc = localCorners[faceIdx * 4 + k]
                    let wc = ((rot * lc) + trans) * scale
                    vertices.append(wc)
                    normals.append(worldNorm)
                    colors.append(color)
                }
                faces.append(TriangleFace(i0: base, i1: base + 1, i2: base + 2))
                faces.append(TriangleFace(i0: base, i1: base + 2, i2: base + 3))
            }
        }

        for w in walls {
            let sz = SIMD3<Float>(w.dimensions.x, w.dimensions.y, max(defaultWallThicknessMeters, w.dimensions.z))
            appendBox(size: sz, transform: w.transformMatrix, color: SIMD3<Float>(0.86, 0.87, 0.90))
        }
        for d in doors {
            let sz = SIMD3<Float>(d.dimensions.x, d.dimensions.y, 0.06)
            appendBox(size: sz, transform: d.transformMatrix, color: SIMD3<Float>(0.68, 0.48, 0.30))
        }
        for win in windows {
            let sz = SIMD3<Float>(win.dimensions.x, win.dimensions.y, 0.05)
            appendBox(size: sz, transform: win.transformMatrix, color: SIMD3<Float>(0.42, 0.76, 0.96))
        }
        for obj in objects {
            let sz = SIMD3<Float>(max(0.15, obj.dimensions.x), max(0.15, obj.dimensions.y), max(0.15, obj.dimensions.z))
            appendBox(size: sz, transform: obj.transformMatrix, color: SIMD3<Float>(0.55, 0.63, 0.74))
        }

        return ScannedMeshPayload(vertices: vertices, normals: normals, colors: colors, faces: faces)
    }

    private static func convexHull2D(points: [SIMD2<Float>]) -> [SIMD2<Float>] {
        let sorted = points.sorted { a, b in
            if abs(a.x - b.x) > 1e-5 { return a.x < b.x }
            return a.y < b.y
        }
        guard sorted.count >= 3 else { return sorted }

        func cross(_ o: SIMD2<Float>, _ a: SIMD2<Float>, _ b: SIMD2<Float>) -> Float {
            (a.x - o.x) * (b.y - o.y) - (a.y - o.y) * (b.x - o.x)
        }

        var lower: [SIMD2<Float>] = []
        for p in sorted {
            while lower.count >= 2 && cross(lower[lower.count - 2], lower[lower.count - 1], p) <= 0 {
                lower.removeLast()
            }
            lower.append(p)
        }
        var upper: [SIMD2<Float>] = []
        for p in sorted.reversed() {
            while upper.count >= 2 && cross(upper[upper.count - 2], upper[upper.count - 1], p) <= 0 {
                upper.removeLast()
            }
            upper.append(p)
        }
        lower.removeLast()
        upper.removeLast()
        return lower + upper
    }

    #if canImport(RoomPlan)
    init(from capturedRoom: CapturedRoom, roomName: String = "Habitación Escaneada") {
        self.roomName = roomName
        self.capturedAt = Date()

        func mapSurface(_ s: CapturedRoom.Surface, category: PlanElementCategory, index: Int) -> PlanSurfaceItem {
            let conf: String = {
                switch s.confidence {
                case .high: return "high"
                case .medium: return "medium"
                case .low: return "low"
                @unknown default: return "medium"
                }
            }()
            var dims = s.dimensions
            if category == .wall && dims.z < 0.05 {
                dims.z = 0.15
            }
            return PlanSurfaceItem(
                id: s.identifier,
                parentId: s.parentIdentifier,
                category: category,
                label: "\(category.spanishName) \(index + 1)",
                dimensions: SIMD3FloatCodable(dims),
                transformColumns: PlanSurfaceItem.flattenMatrix(s.transform),
                confidence: conf
            )
        }

        self.walls = capturedRoom.walls.enumerated().map { mapSurface($1, category: .wall, index: $0) }
        self.doors = capturedRoom.doors.enumerated().map { mapSurface($1, category: .door, index: $0) }
        self.windows = capturedRoom.windows.enumerated().map { mapSurface($1, category: .window, index: $0) }
        self.openings = capturedRoom.openings.enumerated().map { mapSurface($1, category: .opening, index: $0) }
        self.floors = capturedRoom.floors.enumerated().map { mapSurface($1, category: .floor, index: $0) }

        self.objects = capturedRoom.objects.enumerated().map { idx, obj in
            let cat = Self.mapObjectCategory(obj.category)
            let conf: String = {
                switch obj.confidence {
                case .high: return "high"
                case .medium: return "medium"
                case .low: return "low"
                @unknown default: return "medium"
                }
            }()
            return PlanSurfaceItem(
                id: obj.identifier,
                parentId: obj.parentIdentifier,
                category: cat,
                label: "\(cat.spanishName) \(idx + 1)",
                dimensions: SIMD3FloatCodable(obj.dimensions),
                transformColumns: PlanSurfaceItem.flattenMatrix(obj.transform),
                confidence: conf
            )
        }
    }

    private static func mapObjectCategory(_ c: CapturedRoom.Object.Category) -> PlanElementCategory {
        switch c {
        case .chair: return .chair
        case .table: return .table
        case .sofa: return .sofa
        case .bed: return .bed
        case .storage: return .storage
        case .sink: return .sink
        case .stove, .oven, .dishwasher: return .stove
        case .refrigerator: return .refrigerator
        case .toilet: return .toilet
        case .bathtub: return .bathtub
        case .washerDryer: return .washerDryer
        case .television: return .television
        case .fireplace: return .fireplace
        case .stairs: return .stairs
        @unknown default: return .other
        }
    }
    #endif
}
