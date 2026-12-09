import Foundation
import simd

// MARK: - Capture Modes

enum ScanMode: String, Codable, CaseIterable, Identifiable {
    case space = "space"
    case floorplan = "floorplan"
    case object = "object"

    var id: String { rawValue }

    var title: String {
        switch self {
        case .space: return "Space"
        case .floorplan: return "Floorplan"
        case .object: return "Object"
        }
    }

    var badgeTitle: String {
        switch self {
        case .space: return "SPACE · LiDAR"
        case .floorplan: return "FLOORPLAN · BIM"
        case .object: return "OBJECT · PHOTO"
        }
    }

    var systemImage: String {
        switch self {
        case .space: return "cube.transparent.fill"
        case .floorplan: return "square.split.bottomrightquarter"
        case .object: return "viewfinder.circle.fill"
        }
    }

    var shortGuidance: String {
        switch self {
        case .space:
            return "Camina despacio junto al muro izquierdo apuntando al interior hasta cubrir la malla azul."
        case .floorplan:
            return "Apunta a una esquina inferior y recorre el perímetro hasta ver las líneas blancas de muros."
        case .object:
            return "Rodea el objeto con 70% de traslape en 3 anillos (base, medio y detalles superiores)."
        }
    }

    var preparationTips: [String] {
        switch self {
        case .space:
            return [
                "Abre todas las puertas antes de iniciar; no las muevas durante el escaneo.",
                "Enciende todas las luces o activa la linterna en esquinas oscuras.",
                "Gira todo tu cuerpo lentamente en vez de rotar bruscamente el iPhone.",
                "Evita espejos grandes y recorre cada zona una sola vez para evitar artefactos."
            ]
        case .floorplan:
            return [
                "Despeja las esquinas del suelo para que RoomPlan detecte los encuentros de muros.",
                "Inclina ligeramente hacia el techo y el piso para registrar la altura real del recinto.",
                "Espera a que aparezcan los contornos blancos antes de pasar a la siguiente pared.",
                "Genera automáticamente modelo 3D paramétrico, plano 2D acotado, DXF e IFC para Revit."
            ]
        case .object:
            return [
                "Deja 1 a 1.5 m libres alrededor del objeto con iluminación difusa sin sombras duras.",
                "Usa el Modo Guiado (iOS 17+) para ver la nube de puntos y el dial de cobertura en vivo.",
                "Haz al menos 3 órbitas a distintas alturas (nivel medio, picado superior y ángulo bajo).",
                "Revisa la galería antes de procesar y elimina únicamente fotos movidas o desenfocadas."
            ]
        }
    }
}

enum ShutterMode: String, Codable, CaseIterable, Identifiable {
    case auto = "Auto"
    case manual = "Manual"
    case guided = "Guiado"

    var id: String { rawValue }
}

// MARK: - Processing Settings (Default / Dense / Custom)

enum ProcessingPreset: String, Codable, CaseIterable, Identifiable {
    case standard = "Default"
    case dense = "Dense"
    case custom = "Custom"

    var id: String { rawValue }

    var subtitle: String {
        switch self {
        case .standard:
            return "Rápido · Voxel de 25 mm y simplificación moderada para espacios amplios."
        case .dense:
            return "Alta fidelidad · Voxel fino de 8 mm y mínima simplificación geométrica."
        case .custom:
            return "Control manual · Ajusta Rango LiDAR (m), Tamaño de Voxel (mm) y Simplificación (%)."
        }
    }
}

struct CustomProcessingConfig: Codable, Equatable {
    var preset: ProcessingPreset = .standard
    /// Max LiDAR depth range in meters (0.5m ... 5.0m)
    var maxDepthRangeMeters: Float = 4.5
    /// Minimum voxel grid size in millimeters (5mm ... 50mm)
    var voxelSizeMM: Float = 20.0
    /// Polygon decimation target percentage (0% ... 80%)
    var simplificationPercent: Float = 25.0
    /// Simultaneous architectural plan toggle in Space Mode
    var includeFloorplanInSpaceMode: Bool = true

    var effectiveVoxelMeters: Float {
        switch preset {
        case .standard: return 0.025
        case .dense: return 0.008
        case .custom: return max(0.004, voxelSizeMM / 1000.0)
        }
    }

    var effectiveSimplificationRatio: Float {
        switch preset {
        case .standard: return 0.30
        case .dense: return 0.05
        case .custom: return min(0.85, max(0.0, simplificationPercent / 100.0))
        }
    }
}

// MARK: - Viewer Display Modes

enum RenderDisplayMode: String, Codable, CaseIterable, Identifiable {
    case textured = "Color"
    case clay = "Arcilla"
    case wireframe = "Wireframe"
    case pointCloud = "Puntos"
    case blueprint = "Blueprint"

    var id: String { rawValue }

    var iconName: String {
        switch self {
        case .textured: return "paintbrush.pointed.fill"
        case .clay: return "cube.fill"
        case .wireframe: return "grid"
        case .pointCloud: return "aqi.medium"
        case .blueprint: return "ruler.fill"
        }
    }
}

// MARK: - Measurements, Annotations & Cropping

struct SIMD3FloatCodable: Codable, Equatable, Hashable {
    var x: Float
    var y: Float
    var z: Float

    init(_ x: Float, _ y: Float, _ z: Float) {
        self.x = x
        self.y = y
        self.z = z
    }

    init(_ simdVec: SIMD3<Float>) {
        self.x = simdVec.x
        self.y = simdVec.y
        self.z = simdVec.z
    }

    var simd: SIMD3<Float> {
        SIMD3<Float>(x, y, z)
    }
}

struct MeasurementRecord: Codable, Identifiable, Equatable {
    var id: UUID = UUID()
    var label: String
    var startPoint: SIMD3FloatCodable
    var endPoint: SIMD3FloatCodable
    var createdAt: Date = Date()

    func distanceMeters(scaleFactor: Float = 1.0) -> Float {
        simd_distance(startPoint.simd, endPoint.simd) * scaleFactor
    }

    func formattedMetric(scaleFactor: Float = 1.0) -> String {
        let d = distanceMeters(scaleFactor: scaleFactor)
        if d < 1.0 {
            return String(format: "%.1f cm", d * 100.0)
        }
        return String(format: "%.2f m", d)
    }

    func formattedImperial(scaleFactor: Float = 1.0) -> String {
        let totalInches = Double(distanceMeters(scaleFactor: scaleFactor)) * 39.3700787
        let feet = Int(totalInches / 12.0)
        let inches = totalInches.truncatingRemainder(dividingBy: 12.0)
        return String(format: "%d' %.1f\"", feet, inches)
    }
}

struct SpatialAnnotation: Codable, Identifiable, Equatable {
    var id: UUID = UUID()
    var title: String
    var note: String
    var position: SIMD3FloatCodable
    var createdAt: Date = Date()
}

struct CropBounds: Codable, Equatable {
    var isEnabled: Bool = false
    var minX: Float = -5.0
    var maxX: Float = 5.0
    var minY: Float = -2.0
    var maxY: Float = 4.0
    var minZ: Float = -5.0
    var maxZ: Float = 5.0

    func contains(_ p: SIMD3<Float>) -> Bool {
        guard isEnabled else { return true }
        return p.x >= minX && p.x <= maxX &&
               p.y >= minY && p.y <= maxY &&
               p.z >= minZ && p.z <= maxZ
    }
}

// MARK: - Project Record (Stored in Library)

struct ScanProject: Codable, Identifiable, Equatable {
    var id: UUID
    var name: String
    var folderName: String
    var mode: ScanMode
    var createdAt: Date
    var updatedAt: Date
    var isDeleted: Bool

    // Statistics
    var vertexCount: Int
    var faceCount: Int
    var pointCloudCount: Int
    var photoCount: Int
    var floorAreaSqMeters: Float?

    // Non-destructive transforms & edits
    var scaleFactor: Float
    var rotationDegrees: SIMD3FloatCodable
    var cropBounds: CropBounds
    var processingConfig: CustomProcessingConfig

    // Attached user tools
    var measurements: [MeasurementRecord]
    var annotations: [SpatialAnnotation]

    // Stored payload flags inside Documents/Scans/<id>/
    var usdzFileName: String?
    var meshBinaryFileName: String?
    var pointCloudBinaryFileName: String?
    var architecturalPlanFileName: String?
    var nativeRoomPlanJSONFileName: String?

    init(
        id: UUID = UUID(),
        name: String,
        folderName: String = "General",
        mode: ScanMode,
        createdAt: Date = Date(),
        updatedAt: Date = Date(),
        isDeleted: Bool = false,
        vertexCount: Int = 0,
        faceCount: Int = 0,
        pointCloudCount: Int = 0,
        photoCount: Int = 0,
        floorAreaSqMeters: Float? = nil,
        scaleFactor: Float = 1.0,
        rotationDegrees: SIMD3FloatCodable = SIMD3FloatCodable(0, 0, 0),
        cropBounds: CropBounds = CropBounds(),
        processingConfig: CustomProcessingConfig = CustomProcessingConfig(),
        measurements: [MeasurementRecord] = [],
        annotations: [SpatialAnnotation] = [],
        usdzFileName: String? = nil,
        meshBinaryFileName: String? = nil,
        pointCloudBinaryFileName: String? = nil,
        architecturalPlanFileName: String? = nil,
        nativeRoomPlanJSONFileName: String? = nil
    ) {
        self.id = id
        self.name = name
        self.folderName = folderName
        self.mode = mode
        self.createdAt = createdAt
        self.updatedAt = updatedAt
        self.isDeleted = isDeleted
        self.vertexCount = vertexCount
        self.faceCount = faceCount
        self.pointCloudCount = pointCloudCount
        self.photoCount = photoCount
        self.floorAreaSqMeters = floorAreaSqMeters
        self.scaleFactor = scaleFactor
        self.rotationDegrees = rotationDegrees
        self.cropBounds = cropBounds
        self.processingConfig = processingConfig
        self.measurements = measurements
        self.annotations = annotations
        self.usdzFileName = usdzFileName
        self.meshBinaryFileName = meshBinaryFileName
        self.pointCloudBinaryFileName = pointCloudBinaryFileName
        self.architecturalPlanFileName = architecturalPlanFileName
        self.nativeRoomPlanJSONFileName = nativeRoomPlanJSONFileName
    }

    var statsSummary: String {
        var parts: [String] = []
        if faceCount > 0 {
            parts.append("\(Self.compactCount(faceCount)) caras")
        }
        if pointCloudCount > 0 {
            parts.append("\(Self.compactCount(pointCloudCount)) pts")
        }
        if let area = floorAreaSqMeters, area > 0 {
            parts.append(String(format: "%.1f m²", area * scaleFactor * scaleFactor))
        }
        if photoCount > 0 && faceCount == 0 {
            parts.append("\(photoCount) fotos")
        }
        return parts.isEmpty ? "Listo" : parts.joined(separator: " · ")
    }

    static func compactCount(_ value: Int) -> String {
        if value >= 1_000_000 {
            return String(format: "%.1fM", Double(value) / 1_000_000.0)
        } else if value >= 1_000 {
            return String(format: "%.1fk", Double(value) / 1_000.0)
        }
        return "\(value)"
    }
}
