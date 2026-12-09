import Foundation
import UIKit
import SceneKit
import ModelIO
import simd

// MARK: - Export Format Catalog

enum ExportFormatOption: String, CaseIterable, Identifiable {
    // 3D Mesh Formats
    case obj = "OBJ"
    case dae = "DAE (SketchUp)"
    case usdz = "USDZ"
    case stl = "STL"

    // Point Cloud Formats
    case ply = "PLY"
    case las = "LAS (LiDAR)"
    case xyz = "XYZ"
    case pts = "PTS (ReCap/Revit)"

    // CAD / BIM / Architecture Formats
    case ifc = "IFC (Revit / BIM)"
    case dxf = "DXF (AutoCAD / DWG)"
    case skpRuby = "SKP Script (.rb)"
    case pdfReport = "PDF Blueprint + Reporte"
    case svgPlan = "SVG Plano 2D"
    case csvTakeoff = "CSV Cómputos"
    case jsonBIM = "JSON RoomPlan"

    var id: String { rawValue }

    enum Category: String, CaseIterable {
        case mesh = "Mallas 3D (Blender, SketchUp, Motores)"
        case pointCloud = "Nubes de Puntos (CloudCompare, ReCap, Revit)"
        case architecture = "Arquitectura, CAD y BIM (Revit, AutoCAD, SketchUp)"
    }

    var category: Category {
        switch self {
        case .obj, .dae, .usdz, .stl:
            return .mesh
        case .ply, .las, .xyz, .pts:
            return .pointCloud
        case .ifc, .dxf, .skpRuby, .pdfReport, .svgPlan, .csvTakeoff, .jsonBIM:
            return .architecture
        }
    }

    var fileExtension: String {
        switch self {
        case .obj: return "obj"
        case .dae: return "dae"
        case .usdz: return "usdz"
        case .stl: return "stl"
        case .ply: return "ply"
        case .las: return "las"
        case .xyz: return "xyz"
        case .pts: return "pts"
        case .ifc: return "ifc"
        case .dxf: return "dxf"
        case .skpRuby: return "rb"
        case .pdfReport: return "pdf"
        case .svgPlan: return "svg"
        case .csvTakeoff: return "csv"
        case .jsonBIM: return "json"
        }
    }

    var subtitle: String {
        switch self {
        case .obj: return "Malla universal Wavefront (.obj + .mtl) con colores por vértice y normales."
        case .dae: return "COLLADA 1.4.1 en metros reales para SketchUp (.skp)."
        case .usdz: return "Formato nativo Apple AR Quick Look y RealityKit."
        case .stl: return "STL binario sólido para impresión 3D y software CAD."
        case .ply: return "Nube de puntos binaria con color RGB y normales (CloudCompare / Blender)."
        case .las: return "Estándar LiDAR ASPRS LAS 1.2 con color RGB para GIS, Civil 3D y Autodesk ReCap."
        case .xyz: return "Nube de puntos ASCII universal (X Y Z R G B)."
        case .pts: return "Formato Leica / Autodesk ReCap listo para vincular en Revit."
        case .ifc: return "Modelo openBIM IFC2x3 con muros, losas, puertas y ventanas reales para abrir en Revit (.rvt)."
        case .dxf: return "Plano CAD 2D + caras 3D por capas (A-WALL, A-DOOR, A-GLAZ, A-DIMS) para AutoCAD (.dwg)."
        case .skpRuby: return "Script Ruby nativo que construye muros, vanos y mobiliario directamente en SketchUp (.skp)."
        case .pdfReport: return "Plano técnico 2D acotado + Reporte Espacial de áreas, perímetros y vanos."
        case .svgPlan: return "Plano vectorial 2D escalable con cotas y etiquetas."
        case .csvTakeoff: return "Tabla de metrados y cómputos métricos para Excel."
        case .jsonBIM: return "Datos paramétricos completos del levantamiento para el conversor de Windows."
        }
    }

    var iconName: String {
        switch self {
        case .obj, .dae, .usdz, .stl: return "cube.fill"
        case .ply, .las, .xyz, .pts: return "aqi.medium"
        case .ifc, .dxf, .skpRuby: return "building.2.crop.circle.fill"
        case .pdfReport, .svgPlan, .csvTakeoff, .jsonBIM: return "doc.richtext.fill"
        }
    }
}

// MARK: - Native Swift 3D Mesh & Point Cloud Exporters

enum MeshAndPointCloudExporter {

    // MARK: - Extract Mesh from USDZ (Bridges Object Capture & RoomPlan USDZ -> OBJ/DAE/STL/PLY/LAS)

    static func extractMeshFromUSDZ(url: URL) -> ScannedMeshPayload? {
        guard let scene = try? SCNScene(url: url, options: nil) else { return nil }

        var vertices: [SIMD3<Float>] = []
        var normals: [SIMD3<Float>] = []
        var colors: [SIMD3<Float>] = []
        var faces: [TriangleFace] = []

        func traverse(node: SCNNode, parentTransform: simd_float4x4) {
            let worldTransform = parentTransform * node.simdTransform

            if let geom = node.geometry,
               let vertSource = geom.sources(for: .vertex).first {
                let normSource = geom.sources(for: .normal).first
                let baseOffset = UInt32(vertices.count)

                let rot3 = simd_float3x3(
                    SIMD3<Float>(worldTransform.columns.0.x, worldTransform.columns.0.y, worldTransform.columns.0.z),
                    SIMD3<Float>(worldTransform.columns.1.x, worldTransform.columns.1.y, worldTransform.columns.1.z),
                    SIMD3<Float>(worldTransform.columns.2.x, worldTransform.columns.2.y, worldTransform.columns.2.z)
                )

                // Extract diffuse tint if available
                var matColor = SIMD3<Float>(0.82, 0.84, 0.88)
                if let uiColor = geom.firstMaterial?.diffuse.contents as? UIColor {
                    var r: CGFloat = 0.82, g: CGFloat = 0.84, b: CGFloat = 0.88, a: CGFloat = 1.0
                    if uiColor.getRed(&r, green: &g, blue: &b, alpha: &a) {
                        matColor = SIMD3<Float>(Float(r), Float(g), Float(b))
                    }
                }

                vertSource.data.withUnsafeBytes { rawV in
                    for i in 0..<vertSource.vectorCount {
                        let bytePos = vertSource.dataOffset + i * vertSource.dataStride
                        guard bytePos + 12 <= vertSource.data.count else { continue }
                        let vx = rawV.loadUnaligned(fromByteOffset: bytePos, as: Float.self)
                        let vy = rawV.loadUnaligned(fromByteOffset: bytePos + 4, as: Float.self)
                        let vz = rawV.loadUnaligned(fromByteOffset: bytePos + 8, as: Float.self)
                        let wp = worldTransform * SIMD4<Float>(vx, vy, vz, 1.0)
                        vertices.append(SIMD3<Float>(wp.x, wp.y, wp.z))
                        colors.append(matColor)
                    }
                }

                if let nSrc = normSource, nSrc.vectorCount == vertSource.vectorCount {
                    nSrc.data.withUnsafeBytes { rawN in
                        for i in 0..<nSrc.vectorCount {
                            let bytePos = nSrc.dataOffset + i * nSrc.dataStride
                            if bytePos + 12 <= nSrc.data.count {
                                let nx = rawN.loadUnaligned(fromByteOffset: bytePos, as: Float.self)
                                let ny = rawN.loadUnaligned(fromByteOffset: bytePos + 4, as: Float.self)
                                let nz = rawN.loadUnaligned(fromByteOffset: bytePos + 8, as: Float.self)
                                let wn = rot3 * SIMD3<Float>(nx, ny, nz)
                                let l = simd_length(wn)
                                normals.append(l > 1e-5 ? (wn / l) : SIMD3<Float>(0, 1, 0))
                            } else {
                                normals.append(SIMD3<Float>(0, 1, 0))
                            }
                        }
                    }
                } else {
                    normals.append(contentsOf: Array(repeating: SIMD3<Float>(0, 1, 0), count: vertSource.vectorCount))
                }

                for elem in geom.elements where elem.primitiveType == .triangles {
                    let bpi = elem.bytesPerIndex
                    elem.data.withUnsafeBytes { rawI in
                        for t in 0..<elem.primitiveCount {
                            let off = t * 3 * bpi
                            guard off + 3 * bpi <= elem.data.count else { continue }
                            let i0: UInt32
                            let i1: UInt32
                            let i2: UInt32
                            if bpi == 4 {
                                i0 = rawI.loadUnaligned(fromByteOffset: off, as: UInt32.self)
                                i1 = rawI.loadUnaligned(fromByteOffset: off + 4, as: UInt32.self)
                                i2 = rawI.loadUnaligned(fromByteOffset: off + 8, as: UInt32.self)
                            } else if bpi == 2 {
                                i0 = UInt32(rawI.loadUnaligned(fromByteOffset: off, as: UInt16.self))
                                i1 = UInt32(rawI.loadUnaligned(fromByteOffset: off + 2, as: UInt16.self))
                                i2 = UInt32(rawI.loadUnaligned(fromByteOffset: off + 4, as: UInt16.self))
                            } else if bpi == 1 {
                                i0 = UInt32(rawI.load(fromByteOffset: off, as: UInt8.self))
                                i1 = UInt32(rawI.load(fromByteOffset: off + 1, as: UInt8.self))
                                i2 = UInt32(rawI.load(fromByteOffset: off + 2, as: UInt8.self))
                            } else {
                                continue
                            }
                            faces.append(TriangleFace(i0: baseOffset + i0, i1: baseOffset + i1, i2: baseOffset + i2))
                        }
                    }
                }
            }

            for child in node.childNodes {
                traverse(node: child, parentTransform: worldTransform)
            }
        }

        traverse(node: scene.rootNode, parentTransform: matrix_identity_float4x4)
        guard !vertices.isEmpty, !faces.isEmpty else { return nil }
        return ScannedMeshPayload(vertices: vertices, normals: normals, colors: colors, faces: faces)
    }

    // MARK: - 1. Wavefront .OBJ + .MTL Writer

    static func exportOBJ(mesh: ScannedMeshPayload, baseName: String, directory: URL) throws -> [URL] {
        guard !mesh.isEmpty else {
            throw NSError(domain: "Kubic3D", code: 100, userInfo: [NSLocalizedDescriptionKey: "No hay geometría de malla disponible para exportar a OBJ."])
        }

        let safeName = sanitizeFileName(baseName)
        let objURL = directory.appendingPathComponent("\(safeName).obj")
        let mtlName = "\(safeName).mtl"
        let mtlURL = directory.appendingPathComponent(mtlName)

        let mtlText = """
        # Kubic 3D Material File
        newmtl KubicSurface
        Ka 0.2000 0.2000 0.2000
        Kd 0.8200 0.8400 0.8800
        Ks 0.1000 0.1000 0.1000
        Ns 32.0
        d 1.0
        illum 2
        """
        try mtlText.write(to: mtlURL, atomically: true, encoding: .utf8)

        var lines = String()
        lines.reserveCapacity(mesh.vertices.count * 64 + mesh.faces.count * 36)
        lines.append("# Kubic 3D Wavefront OBJ Export (Units: meters)\n")
        lines.append("mtllib \(mtlName)\n")
        lines.append("o \(safeName)\n")
        lines.append("usemtl KubicSurface\n")

        let hasColors = mesh.colors.count == mesh.vertices.count
        let safeNormals = mesh.normals.count == mesh.vertices.count
            ? mesh.normals
            : ScannedMeshPayload.computeVertexNormals(vertices: mesh.vertices, faces: mesh.faces)

        for i in 0..<mesh.vertices.count {
            let v = mesh.vertices[i]
            if hasColors {
                let c = mesh.colors[i]
                lines.append(String(format: "v %.5f %.5f %.5f %.4f %.4f %.4f\n", v.x, v.y, v.z, c.x, c.y, c.z))
            } else {
                lines.append(String(format: "v %.5f %.5f %.5f\n", v.x, v.y, v.z))
            }
        }

        for n in safeNormals {
            lines.append(String(format: "vn %.5f %.5f %.5f\n", n.x, n.y, n.z))
        }

        for f in mesh.faces {
            let a = f.i0 + 1
            let b = f.i1 + 1
            let c = f.i2 + 1
            lines.append("f \(a)//\(a) \(b)//\(b) \(c)//\(c)\n")
        }

        try lines.write(to: objURL, atomically: true, encoding: .utf8)
        return [objURL, mtlURL]
    }

    // MARK: - 2. COLLADA .DAE Writer (Direct SketchUp Import -> .SKP with Z_UP CAD Coordinate Conversion)

    static func exportCOLLADA(mesh: ScannedMeshPayload, baseName: String, directory: URL) throws -> URL {
        guard !mesh.isEmpty else {
            throw NSError(domain: "Kubic3D", code: 101, userInfo: [NSLocalizedDescriptionKey: "No hay malla para exportar a COLLADA (.dae)."])
        }

        let safeName = sanitizeFileName(baseName)
        let daeURL = directory.appendingPathComponent("\(safeName).dae")

        let safeNormals = mesh.normals.count == mesh.vertices.count
            ? mesh.normals
            : ScannedMeshPayload.computeVertexNormals(vertices: mesh.vertices, faces: mesh.faces)

        var posFloats = String()
        posFloats.reserveCapacity(mesh.vertices.count * 26)
        var normFloats = String()
        normFloats.reserveCapacity(safeNormals.count * 24)

        // Convert ARKit Y_UP (x, y, z) -> SketchUp Z_UP (x, -z, y) in meters
        for v in mesh.vertices {
            posFloats.append(String(format: "%.5f %.5f %.5f ", v.x, -v.z, v.y))
        }
        for n in safeNormals {
            normFloats.append(String(format: "%.4f %.4f %.4f ", n.x, -n.z, n.y))
        }

        var indicesStr = String()
        indicesStr.reserveCapacity(mesh.faces.count * 24)
        for f in mesh.faces {
            indicesStr.append("\(f.i0) \(f.i0) \(f.i1) \(f.i1) \(f.i2) \(f.i2) ")
        }

        let vCount = mesh.vertices.count
        let floatCount = vCount * 3
        let triCount = mesh.faces.count
        let isoDate = ISO8601DateFormatter().string(from: Date())

        let xml = """
        <?xml version="1.0" encoding="utf-8"?>
        <COLLADA xmlns="http://www.collada.org/2005/11/COLLADASchema" version="1.4.1">
          <asset>
            <contributor>
              <authoring_tool>Kubic 3D iOS</authoring_tool>
            </contributor>
            <created>\(isoDate)</created>
            <modified>\(isoDate)</modified>
            <unit name="meter" meter="1.0"/>
            <up_axis>Z_UP</up_axis>
          </asset>
          <library_effects>
            <effect id="SurfaceEffect">
              <profile_COMMON>
                <technique sid="common">
                  <lambert>
                    <diffuse><color>0.82 0.84 0.88 1.0</color></diffuse>
                  </lambert>
                </technique>
              </profile_COMMON>
            </effect>
          </library_effects>
          <library_materials>
            <material id="SurfaceMaterial" name="KubicMaterial">
              <instance_effect url="#SurfaceEffect"/>
            </material>
          </library_materials>
          <library_geometries>
            <geometry id="ScanMeshGeom" name="\(safeName)">
              <mesh>
                <source id="ScanPositions">
                  <float_array id="ScanPositionsArray" count="\(floatCount)">\(posFloats)</float_array>
                  <technique_common>
                    <accessor source="#ScanPositionsArray" count="\(vCount)" stride="3">
                      <param name="X" type="float"/>
                      <param name="Y" type="float"/>
                      <param name="Z" type="float"/>
                    </accessor>
                  </technique_common>
                </source>
                <source id="ScanNormals">
                  <float_array id="ScanNormalsArray" count="\(floatCount)">\(normFloats)</float_array>
                  <technique_common>
                    <accessor source="#ScanNormalsArray" count="\(vCount)" stride="3">
                      <param name="X" type="float"/>
                      <param name="Y" type="float"/>
                      <param name="Z" type="float"/>
                    </accessor>
                  </technique_common>
                </source>
                <vertices id="ScanVertices">
                  <input semantic="POSITION" source="#ScanPositions"/>
                </vertices>
                <triangles material="SurfaceMaterialSymbol" count="\(triCount)">
                  <input semantic="VERTEX" source="#ScanVertices" offset="0"/>
                  <input semantic="NORMAL" source="#ScanNormals" offset="1"/>
                  <p>\(indicesStr)</p>
                </triangles>
              </mesh>
            </geometry>
          </library_geometries>
          <library_visual_scenes>
            <visual_scene id="Scene" name="Scene">
              <node id="ScanNode" name="\(safeName)" type="NODE">
                <instance_geometry url="#ScanMeshGeom">
                  <bind_material>
                    <technique_common>
                      <instance_material symbol="SurfaceMaterialSymbol" target="#SurfaceMaterial"/>
                    </technique_common>
                  </bind_material>
                </instance_geometry>
              </node>
            </visual_scene>
          </library_visual_scenes>
          <scene>
            <instance_visual_scene url="#Scene"/>
          </scene>
        </COLLADA>
        """

        try xml.write(to: daeURL, atomically: true, encoding: .utf8)
        return daeURL
    }

    // MARK: - 3. Binary .STL Writer

    static func exportSTL(mesh: ScannedMeshPayload, baseName: String, directory: URL) throws -> URL {
        guard !mesh.isEmpty else {
            throw NSError(domain: "Kubic3D", code: 102, userInfo: [NSLocalizedDescriptionKey: "No hay malla disponible para exportar a STL."])
        }

        let safeName = sanitizeFileName(baseName)
        let stlURL = directory.appendingPathComponent("\(safeName).stl")

        var data = Data(count: 80) // 80-byte header
        let headerStr = "Kubic 3D Binary STL (meters)"
        if let hBytes = headerStr.data(using: .ascii) {
            data.replaceSubrange(0..<min(80, hBytes.count), with: hBytes)
        }

        var triCount = UInt32(mesh.faces.count).littleEndian
        withUnsafeBytes(of: &triCount) { data.append(contentsOf: $0) }

        for f in mesh.faces {
            let i0 = Int(f.i0), i1 = Int(f.i1), i2 = Int(f.i2)
            guard i0 < mesh.vertices.count, i1 < mesh.vertices.count, i2 < mesh.vertices.count else { continue }
            // Convert Y-up to CAD Z-up
            let a = SIMD3<Float>(mesh.vertices[i0].x, -mesh.vertices[i0].z, mesh.vertices[i0].y)
            let b = SIMD3<Float>(mesh.vertices[i1].x, -mesh.vertices[i1].z, mesh.vertices[i1].y)
            let c = SIMD3<Float>(mesh.vertices[i2].x, -mesh.vertices[i2].z, mesh.vertices[i2].y)

            let crossN = simd_cross(b - a, c - a)
            let len = simd_length(crossN)
            let n = len > 1e-6 ? (crossN / len) : SIMD3<Float>(0, 0, 1)

            var floats: [Float] = [n.x, n.y, n.z, a.x, a.y, a.z, b.x, b.y, b.z, c.x, c.y, c.z]
            floats.withUnsafeBufferPointer { buf in
                data.append(UnsafeBufferPointer(start: UnsafeRawPointer(buf.baseAddress!)
                    .assumingMemoryBound(to: UInt8.self), count: 12 * 4))
            }
            let attr: [UInt8] = [0, 0]
            data.append(contentsOf: attr)
        }

        try data.write(to: stlURL, options: .atomic)
        return stlURL
    }

    // MARK: - 4. .USDZ Writer (Copies Native USDZ or Synthesizes via SceneKit)

    static func exportUSDZ(existingUSDZ: URL?, mesh: ScannedMeshPayload?, baseName: String, directory: URL) throws -> URL {
        let safeName = sanitizeFileName(baseName)
        let dstURL = directory.appendingPathComponent("\(safeName).usdz")
        try? FileManager.default.removeItem(at: dstURL)

        if let existing = existingUSDZ, FileManager.default.fileExists(atPath: existing.path) {
            try FileManager.default.copyItem(at: existing, to: dstURL)
            return dstURL
        }

        guard let mesh = mesh, !mesh.isEmpty else {
            throw NSError(domain: "Kubic3D", code: 103, userInfo: [NSLocalizedDescriptionKey: "No hay geometría para exportar a USDZ."])
        }

        let scene = SCNScene()
        let node = SCNNode(geometry: buildSCNGeometry(from: mesh))
        scene.rootNode.addChildNode(node)
        scene.write(to: dstURL, options: nil, delegate: nil, progressHandler: nil)
        return dstURL
    }

    // MARK: - 5. Point Cloud Binary .PLY Writer (RGB + Normals)

    static func exportPLY(cloud: ScannedPointCloudPayload, baseName: String, directory: URL) throws -> URL {
        guard !cloud.isEmpty else {
            throw NSError(domain: "Kubic3D", code: 104, userInfo: [NSLocalizedDescriptionKey: "No hay nube de puntos disponible para exportar a PLY."])
        }

        let safeName = sanitizeFileName(baseName)
        let plyURL = directory.appendingPathComponent("\(safeName).ply")

        let header = """
        ply
        format binary_little_endian 1.0
        comment Generated by Kubic 3D iOS (Z-up CAD coordinates in meters)
        element vertex \(cloud.points.count)
        property float x
        property float y
        property float z
        property float nx
        property float ny
        property float nz
        property uchar red
        property uchar green
        property uchar blue
        end_header\n
        """

        var data = Data(header.utf8)
        data.reserveCapacity(data.count + cloud.points.count * 27)

        for p in cloud.points {
            // Export in CAD Z-up (x, -z, y) so CloudCompare, ReCap & Blender align floor horizontally
            var floats: [Float] = [
                p.position.x, -p.position.z, p.position.y,
                p.normal.x, -p.normal.z, p.normal.y
            ]
            floats.withUnsafeBufferPointer { buf in
                data.append(UnsafeBufferPointer(start: UnsafeRawPointer(buf.baseAddress!)
                    .assumingMemoryBound(to: UInt8.self), count: 24))
            }
            data.append(contentsOf: [p.r, p.g, p.b])
        }

        try data.write(to: plyURL, options: .atomic)
        return plyURL
    }

    // MARK: - 6. ASPRS .LAS 1.2 Binary LiDAR Point Cloud Writer (Point Record Format 2 with 16-bit RGB)

    static func exportLAS12(cloud: ScannedPointCloudPayload, baseName: String, directory: URL) throws -> URL {
        guard !cloud.isEmpty else {
            throw NSError(domain: "Kubic3D", code: 105, userInfo: [NSLocalizedDescriptionKey: "No hay nube de puntos disponible para exportar a LAS."])
        }

        let safeName = sanitizeFileName(baseName)
        let lasURL = directory.appendingPathComponent("\(safeName).las")

        // Compute CAD Z-up bounding box
        var minX = Double.greatestFiniteMagnitude, maxX = -Double.greatestFiniteMagnitude
        var minY = Double.greatestFiniteMagnitude, maxY = -Double.greatestFiniteMagnitude
        var minZ = Double.greatestFiniteMagnitude, maxZ = -Double.greatestFiniteMagnitude

        for p in cloud.points {
            let x = Double(p.position.x)
            let y = Double(-p.position.z)
            let z = Double(p.position.y)
            minX = min(minX, x); maxX = max(maxX, x)
            minY = min(minY, y); maxY = max(maxY, y)
            minZ = min(minZ, z); maxZ = max(maxZ, z)
        }

        let scale: Double = 0.0001 // 0.1 mm precision
        let offsetX = floor(minX)
        let offsetY = floor(minY)
        let offsetZ = floor(minZ)

        // Build exact 227-byte LAS 1.2 Public Header Block
        var header = Data(count: 227)
        func writeBytes(_ bytes: [UInt8], at offset: Int) {
            header.replaceSubrange(offset..<(offset + bytes.count), with: bytes)
        }
        func writeASCII(_ str: String, at offset: Int, maxLen: Int) {
            let bytes = Array(str.utf8.prefix(maxLen))
            writeBytes(bytes, at: offset)
        }
        func writeU16(_ val: UInt16, at offset: Int) {
            var le = val.littleEndian
            withUnsafeBytes(of: &le) { header.replaceSubrange(offset..<(offset + 2), with: $0) }
        }
        func writeU32(_ val: UInt32, at offset: Int) {
            var le = val.littleEndian
            withUnsafeBytes(of: &le) { header.replaceSubrange(offset..<(offset + 4), with: $0) }
        }
        func writeF64(_ val: Double, at offset: Int) {
            var bits = val.bitPattern.littleEndian
            withUnsafeBytes(of: &bits) { header.replaceSubrange(offset..<(offset + 8), with: $0) }
        }

        writeASCII("LASF", at: 0, maxLen: 4)                     // File Signature
        writeU16(0, at: 4)                                       // File Source ID
        writeU16(0, at: 6)                                       // Global Encoding
        // GUID bytes 8..23 left 0
        writeBytes([1, 2], at: 24)                               // Version Major 1, Minor 2
        writeASCII("APPLE LIDAR IOS", at: 26, maxLen: 32)        // System Identifier
        writeASCII("Kubic 3D 1.0", at: 58, maxLen: 32)           // Generating Software

        let cal = Calendar(identifier: .gregorian)
        let dayOfYear = UInt16(cal.ordinality(of: .day, in: .year, for: Date()) ?? 1)
        let year = UInt16(cal.component(.year, from: Date()))
        writeU16(dayOfYear, at: 90)
        writeU16(year, at: 92)
        writeU16(227, at: 94)                                    // Header Size = 227
        writeU32(227, at: 96)                                    // Offset to point data = 227 (0 VLRs)
        writeU32(0, at: 100)                                     // Number of Variable Length Records
        writeBytes([2], at: 104)                                 // Point Data Format ID = 2 (XYZ + RGB)
        writeU16(26, at: 105)                                    // Point Data Record Length = 26 bytes

        let ptCount = UInt32(min(Int(UInt32.max), cloud.points.count))
        writeU32(ptCount, at: 107)                               // Number of point records
        writeU32(ptCount, at: 111)                               // Number of points by return 1
        // Returns 2..5 (115..130) = 0

        writeF64(scale, at: 131)                                 // X scale factor
        writeF64(scale, at: 139)                                 // Y scale factor
        writeF64(scale, at: 147)                                 // Z scale factor
        writeF64(offsetX, at: 155)                               // X offset
        writeF64(offsetY, at: 163)                               // Y offset
        writeF64(offsetZ, at: 171)                               // Z offset

        writeF64(maxX, at: 179)                                  // Max X
        writeF64(minX, at: 187)                                  // Min X
        writeF64(maxY, at: 195)                                  // Max Y
        writeF64(minY, at: 203)                                  // Min Y
        writeF64(maxZ, at: 211)                                  // Max Z
        writeF64(minZ, at: 219)                                  // Min Z

        var fileData = Data()
        fileData.reserveCapacity(227 + Int(ptCount) * 26)
        fileData.append(header)

        for i in 0..<Int(ptCount) {
            let p = cloud.points[i]
            let x = Double(p.position.x)
            let y = Double(-p.position.z)
            let z = Double(p.position.y)

            var ix = Int32(clamping: Int((x - offsetX) / scale)).littleEndian
            var iy = Int32(clamping: Int((y - offsetY) / scale)).littleEndian
            var iz = Int32(clamping: Int((z - offsetZ) / scale)).littleEndian
            var intensity = UInt16(32768).littleEndian
            let returnByte: UInt8 = 0b00001001 // Return 1 of 1
            let classification: UInt8 = 1      // Unclassified
            let scanAngle: Int8 = 0
            let userData: UInt8 = 0
            var ptSourceID = UInt16(1).littleEndian
            // LAS 1.2 RGB channels are normalized to 16-bit (0..65535)
            var r16 = (UInt16(p.r) * 257).littleEndian
            var g16 = (UInt16(p.g) * 257).littleEndian
            var b16 = (UInt16(p.b) * 257).littleEndian

            withUnsafeBytes(of: &ix) { fileData.append(contentsOf: $0) }
            withUnsafeBytes(of: &iy) { fileData.append(contentsOf: $0) }
            withUnsafeBytes(of: &iz) { fileData.append(contentsOf: $0) }
            withUnsafeBytes(of: &intensity) { fileData.append(contentsOf: $0) }
            fileData.append(contentsOf: [returnByte, classification, UInt8(bitPattern: scanAngle), userData])
            withUnsafeBytes(of: &ptSourceID) { fileData.append(contentsOf: $0) }
            withUnsafeBytes(of: &r16) { fileData.append(contentsOf: $0) }
            withUnsafeBytes(of: &g16) { fileData.append(contentsOf: $0) }
            withUnsafeBytes(of: &b16) { fileData.append(contentsOf: $0) }
        }

        try fileData.write(to: lasURL, options: .atomic)
        return lasURL
    }

    // MARK: - 7. .XYZ & .PTS ASCII Point Cloud Writers (Autodesk ReCap -> Revit)

    static func exportXYZ(cloud: ScannedPointCloudPayload, baseName: String, directory: URL, asPTS: Bool = false) throws -> URL {
        guard !cloud.isEmpty else {
            throw NSError(domain: "Kubic3D", code: 106, userInfo: [NSLocalizedDescriptionKey: "No hay nube de puntos disponible."])
        }

        let safeName = sanitizeFileName(baseName)
        let ext = asPTS ? "pts" : "xyz"
        let outURL = directory.appendingPathComponent("\(safeName).\(ext)")

        var text = String()
        text.reserveCapacity(cloud.points.count * 38 + 32)
        if asPTS {
            text.append("\(cloud.points.count)\n")
        }

        for p in cloud.points {
            let x = p.position.x
            let y = -p.position.z
            let z = p.position.y
            if asPTS {
                text.append(String(format: "%.5f %.5f %.5f 128 %d %d %d\n", x, y, z, p.r, p.g, p.b))
            } else {
                text.append(String(format: "%.5f %.5f %.5f %d %d %d\n", x, y, z, p.r, p.g, p.b))
            }
        }

        try text.write(to: outURL, atomically: true, encoding: .utf8)
        return outURL
    }

    // MARK: - SceneKit Helper

    static func buildSCNGeometry(from mesh: ScannedMeshPayload) -> SCNGeometry {
        let safeNormals = mesh.normals.count == mesh.vertices.count
            ? mesh.normals
            : ScannedMeshPayload.computeVertexNormals(vertices: mesh.vertices, faces: mesh.faces)
        let safeColors = mesh.colors.count == mesh.vertices.count
            ? mesh.colors
            : Array(repeating: SIMD3<Float>(0.80, 0.83, 0.88), count: mesh.vertices.count)

        var vData = Data(capacity: mesh.vertices.count * 12)
        var nData = Data(capacity: safeNormals.count * 12)
        var cData = Data(capacity: safeColors.count * 12)

        for i in 0..<mesh.vertices.count {
            var v = [mesh.vertices[i].x, mesh.vertices[i].y, mesh.vertices[i].z]
            var n = [safeNormals[i].x, safeNormals[i].y, safeNormals[i].z]
            var c = [safeColors[i].x, safeColors[i].y, safeColors[i].z]
            v.withUnsafeBytes { vData.append(contentsOf: $0) }
            n.withUnsafeBytes { nData.append(contentsOf: $0) }
            c.withUnsafeBytes { cData.append(contentsOf: $0) }
        }

        let vSrc = SCNGeometrySource(
            data: vData, semantic: .vertex, vectorCount: mesh.vertices.count,
            usesFloatComponents: true, componentsPerVector: 3,
            bytesPerComponent: 4, dataOffset: 0, dataStride: 12
        )
        let nSrc = SCNGeometrySource(
            data: nData, semantic: .normal, vectorCount: safeNormals.count,
            usesFloatComponents: true, componentsPerVector: 3,
            bytesPerComponent: 4, dataOffset: 0, dataStride: 12
        )
        let cSrc = SCNGeometrySource(
            data: cData, semantic: .color, vectorCount: safeColors.count,
            usesFloatComponents: true, componentsPerVector: 3,
            bytesPerComponent: 4, dataOffset: 0, dataStride: 12
        )

        var iData = Data(capacity: mesh.faces.count * 12)
        for f in mesh.faces {
            var tri = [f.i0, f.i1, f.i2]
            tri.withUnsafeBytes { iData.append(contentsOf: $0) }
        }

        let elem = SCNGeometryElement(
            data: iData, primitiveType: .triangles,
            primitiveCount: mesh.faces.count, bytesPerIndex: 4
        )

        let geom = SCNGeometry(sources: [vSrc, nSrc, cSrc], elements: [elem])
        let mat = SCNMaterial()
        mat.lightingModel = .physicallyBased
        mat.diffuse.contents = UIColor.white
        mat.roughness.contents = 0.72
        mat.isDoubleSided = true
        geom.materials = [mat]
        return geom
    }

    static func sanitizeFileName(_ raw: String) -> String {
        let invalid = CharacterSet(charactersIn: "/\\?%*|\"<>:")
        let cleaned = raw.components(separatedBy: invalid).joined(separator: "_")
            .trimmingCharacters(in: .whitespacesAndNewlines)
        return cleaned.isEmpty ? "Kubic3D_Export" : cleaned
    }
}
