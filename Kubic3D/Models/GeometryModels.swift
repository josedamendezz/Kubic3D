import Foundation
import simd

// MARK: - 3D Mesh & Colored Point Cloud Data Structures

struct TriangleFace: Codable, Equatable {
    var i0: UInt32
    var i1: UInt32
    var i2: UInt32
}

struct PointSample: Equatable {
    var position: SIMD3<Float>
    var normal: SIMD3<Float>
    var r: UInt8
    var g: UInt8
    var b: UInt8
}

struct VoxelKey: Hashable {
    let ix: Int32
    let iy: Int32
    let iz: Int32

    init(_ p: SIMD3<Float>, voxelSize: Float) {
        let inv = 1.0 / max(0.001, voxelSize)
        self.ix = Int32(floor(p.x * inv))
        self.iy = Int32(floor(p.y * inv))
        self.iz = Int32(floor(p.z * inv))
    }
}

// MARK: - Scanned Mesh Payload (Fast Binary Persistence + Voxel Decimation + Crop)

struct ScannedMeshPayload {
    var vertices: [SIMD3<Float>]
    var normals: [SIMD3<Float>]
    var colors: [SIMD3<Float>]
    var faces: [TriangleFace]

    init(
        vertices: [SIMD3<Float>] = [],
        normals: [SIMD3<Float>] = [],
        colors: [SIMD3<Float>] = [],
        faces: [TriangleFace] = []
    ) {
        self.vertices = vertices
        self.normals = normals
        self.colors = colors
        self.faces = faces
    }

    var isEmpty: Bool {
        vertices.isEmpty || faces.isEmpty
    }

    func computeBounds() -> CropBounds {
        guard let first = vertices.first else {
            return CropBounds()
        }
        var minV = first
        var maxV = first
        for v in vertices {
            minV = simd_min(minV, v)
            maxV = simd_max(maxV, v)
        }
        return CropBounds(
            isEnabled: false,
            minX: minV.x, maxX: maxV.x,
            minY: minV.y, maxY: maxV.y,
            minZ: minV.z, maxZ: maxV.z
        )
    }

    /// Applies Voxel Clustering, Simplification, Crop Box, Rotation, and Scale Factor
    func processed(
        voxelSizeMeters: Float?,
        simplificationRatio: Float = 0.0,
        crop: CropBounds? = nil,
        scaleFactor: Float = 1.0,
        rotationDegrees: SIMD3<Float> = .zero
    ) -> ScannedMeshPayload {
        guard !vertices.isEmpty else { return self }

        let rotMat = Self.eulerMatrix(degrees: rotationDegrees)
        let hasNormal = normals.count == vertices.count
        let hasColor = colors.count == vertices.count

        // Step 1: Transform & filter vertices by crop box
        var activeCrop = crop
        if let c = activeCrop, !c.isEnabled {
            activeCrop = nil
        }

        let targetVoxel: Float = {
            let base = voxelSizeMeters ?? 0.0
            if simplificationRatio > 0.01 {
                return max(base, 0.005 + simplificationRatio * 0.06)
            }
            return base
        }()

        // Fast path if no voxel welding and no crop
        if targetVoxel <= 0.0005 && activeCrop == nil {
            let newVerts = vertices.map { (rotMat * $0) * scaleFactor }
            let newNorms = hasNormal ? normals.map { simd_normalize(rotMat * $0) } : Self.computeVertexNormals(vertices: newVerts, faces: faces)
            let newColors = hasColor ? colors : Array(repeating: SIMD3<Float>(0.78, 0.80, 0.84), count: newVerts.count)
            return ScannedMeshPayload(vertices: newVerts, normals: newNorms, colors: newColors, faces: faces)
        }

        // Voxel clustering + Crop filtering
        struct Accumulator {
            var posSum: SIMD3<Float> = .zero
            var normSum: SIMD3<Float> = .zero
            var colSum: SIMD3<Float> = .zero
            var count: Float = 0
            var newIndex: UInt32 = 0
        }

        var oldToVoxel: [Int32] = Array(repeating: -1, count: vertices.count)
        var voxelMap: [VoxelKey: Int] = [:]
        var buckets: [Accumulator] = []
        buckets.reserveCapacity(vertices.count / 2)

        let effectiveCell = max(0.002, targetVoxel)

        for i in 0..<vertices.count {
            let rawPos = vertices[i]
            if let c = activeCrop, !c.contains(rawPos) {
                continue
            }
            let transformed = (rotMat * rawPos) * scaleFactor
            let key = VoxelKey(transformed, voxelSize: effectiveCell * scaleFactor)
            let n = hasNormal ? (rotMat * normals[i]) : SIMD3<Float>(0, 1, 0)
            let col = hasColor ? colors[i] : SIMD3<Float>(0.78, 0.80, 0.84)

            if let bucketIdx = voxelMap[key] {
                buckets[bucketIdx].posSum += transformed
                buckets[bucketIdx].normSum += n
                buckets[bucketIdx].colSum += col
                buckets[bucketIdx].count += 1
                oldToVoxel[i] = Int32(bucketIdx)
            } else {
                let idx = buckets.count
                voxelMap[key] = idx
                buckets.append(Accumulator(posSum: transformed, normSum: n, colSum: col, count: 1, newIndex: UInt32(idx)))
                oldToVoxel[i] = Int32(idx)
            }
        }

        var outVertices: [SIMD3<Float>] = []
        var outNormals: [SIMD3<Float>] = []
        var outColors: [SIMD3<Float>] = []
        outVertices.reserveCapacity(buckets.count)
        outNormals.reserveCapacity(buckets.count)
        outColors.reserveCapacity(buckets.count)

        for b in buckets {
            let inv = 1.0 / max(1.0, b.count)
            outVertices.append(b.posSum * inv)
            let len = simd_length(b.normSum)
            outNormals.append(len > 1e-5 ? (b.normSum / len) : SIMD3<Float>(0, 1, 0))
            outColors.append(b.colSum * inv)
        }

        var outFaces: [TriangleFace] = []
        outFaces.reserveCapacity(faces.count)
        var seenFaces = Set<UInt64>()

        for f in faces {
            guard Int(f.i0) < oldToVoxel.count,
                  Int(f.i1) < oldToVoxel.count,
                  Int(f.i2) < oldToVoxel.count else { continue }
            let a = oldToVoxel[Int(f.i0)]
            let b = oldToVoxel[Int(f.i1)]
            let c = oldToVoxel[Int(f.i2)]
            if a < 0 || b < 0 || c < 0 { continue }
            if a == b || b == c || a == c { continue }

            let ua = UInt32(a), ub = UInt32(b), uc = UInt32(c)
            // Deduplicate collapsed triangles
            let sorted = [ua, ub, uc].sorted()
            let hash = (UInt64(sorted[0]) << 42) ^ (UInt64(sorted[1]) << 21) ^ UInt64(sorted[2])
            if seenFaces.insert(hash).inserted {
                outFaces.append(TriangleFace(i0: ua, i1: ub, i2: uc))
            }
        }

        if !hasNormal && !outFaces.isEmpty {
            outNormals = Self.computeVertexNormals(vertices: outVertices, faces: outFaces)
        }

        return ScannedMeshPayload(vertices: outVertices, normals: outNormals, colors: outColors, faces: outFaces)
    }

    static func computeVertexNormals(vertices: [SIMD3<Float>], faces: [TriangleFace]) -> [SIMD3<Float>] {
        var norms = Array(repeating: SIMD3<Float>.zero, count: vertices.count)
        for f in faces {
            let i0 = Int(f.i0), i1 = Int(f.i1), i2 = Int(f.i2)
            guard i0 < vertices.count, i1 < vertices.count, i2 < vertices.count else { continue }
            let e1 = vertices[i1] - vertices[i0]
            let e2 = vertices[i2] - vertices[i0]
            let cr = simd_cross(e1, e2)
            norms[i0] += cr
            norms[i1] += cr
            norms[i2] += cr
        }
        return norms.map { n in
            let l = simd_length(n)
            return l > 1e-6 ? (n / l) : SIMD3<Float>(0, 1, 0)
        }
    }

    static func eulerMatrix(degrees: SIMD3<Float>) -> simd_float3x3 {
        let rx = degrees.x * .pi / 180.0
        let ry = degrees.y * .pi / 180.0
        let rz = degrees.z * .pi / 180.0

        let cx = cos(rx), sx = sin(rx)
        let cy = cos(ry), sy = sin(ry)
        let cz = cos(rz), sz = sin(rz)

        let mx = simd_float3x3(rows: [
            SIMD3<Float>(1, 0, 0),
            SIMD3<Float>(0, cx, -sx),
            SIMD3<Float>(0, sx, cx)
        ])
        let my = simd_float3x3(rows: [
            SIMD3<Float>(cy, 0, sy),
            SIMD3<Float>(0, 1, 0),
            SIMD3<Float>(-sy, 0, cy)
        ])
        let mz = simd_float3x3(rows: [
            SIMD3<Float>(cz, -sz, 0),
            SIMD3<Float>(sz, cz, 0),
            SIMD3<Float>(0, 0, 1)
        ])
        return mz * my * mx
    }

    // MARK: - High-speed Binary Serialization (PSMS v1)

    func saveBinary(to url: URL) throws {
        var data = Data()
        let magic: [UInt8] = [0x50, 0x53, 0x4D, 0x53] // "PSMS"
        data.append(contentsOf: magic)

        var vCount = UInt32(vertices.count).littleEndian
        var fCount = UInt32(faces.count).littleEndian
        withUnsafeBytes(of: &vCount) { data.append(contentsOf: $0) }
        withUnsafeBytes(of: &fCount) { data.append(contentsOf: $0) }

        let safeNormals = normals.count == vertices.count ? normals : Self.computeVertexNormals(vertices: vertices, faces: faces)
        let safeColors = colors.count == vertices.count ? colors : Array(repeating: SIMD3<Float>(0.78, 0.80, 0.84), count: vertices.count)

        for i in 0..<vertices.count {
            let v = vertices[i]
            let n = safeNormals[i]
            let c = safeColors[i]
            var record: [Float] = [v.x, v.y, v.z, n.x, n.y, n.z, c.x, c.y, c.z]
            record.withUnsafeBufferPointer { buf in
                data.append(UnsafeBufferPointer(start: UnsafeRawPointer(buf.baseAddress!)
                    .assumingMemoryBound(to: UInt8.self), count: 9 * MemoryLayout<Float>.size))
            }
        }

        for f in faces {
            var indices: [UInt32] = [f.i0.littleEndian, f.i1.littleEndian, f.i2.littleEndian]
            indices.withUnsafeBufferPointer { buf in
                data.append(UnsafeBufferPointer(start: UnsafeRawPointer(buf.baseAddress!)
                    .assumingMemoryBound(to: UInt8.self), count: 3 * MemoryLayout<UInt32>.size))
            }
        }

        try data.write(to: url, options: .atomic)
    }

    static func loadBinary(from url: URL) throws -> ScannedMeshPayload {
        let data = try Data(contentsOf: url)
        guard data.count >= 12 else {
            throw NSError(domain: "Kubic3D", code: 10, userInfo: [NSLocalizedDescriptionKey: "Archivo de malla corrupto."])
        }

        let vCount: Int = data.withUnsafeBytes { raw in
            Int(UInt32(littleEndian: raw.load(fromByteOffset: 4, as: UInt32.self)))
        }
        let fCount: Int = data.withUnsafeBytes { raw in
            Int(UInt32(littleEndian: raw.load(fromByteOffset: 8, as: UInt32.self)))
        }

        let vertBytes = vCount * 9 * 4
        let faceBytes = fCount * 3 * 4
        guard data.count >= 12 + vertBytes + faceBytes else {
            throw NSError(domain: "Kubic3D", code: 11, userInfo: [NSLocalizedDescriptionKey: "Tamaño binario de malla incompleto."])
        }

        var vertices: [SIMD3<Float>] = []
        var normals: [SIMD3<Float>] = []
        var colors: [SIMD3<Float>] = []
        vertices.reserveCapacity(vCount)
        normals.reserveCapacity(vCount)
        colors.reserveCapacity(vCount)

        data.withUnsafeBytes { raw in
            var offset = 12
            for _ in 0..<vCount {
                let vx = raw.load(fromByteOffset: offset, as: Float.self)
                let vy = raw.load(fromByteOffset: offset + 4, as: Float.self)
                let vz = raw.load(fromByteOffset: offset + 8, as: Float.self)
                let nx = raw.load(fromByteOffset: offset + 12, as: Float.self)
                let ny = raw.load(fromByteOffset: offset + 16, as: Float.self)
                let nz = raw.load(fromByteOffset: offset + 20, as: Float.self)
                let cx = raw.load(fromByteOffset: offset + 24, as: Float.self)
                let cy = raw.load(fromByteOffset: offset + 28, as: Float.self)
                let cz = raw.load(fromByteOffset: offset + 32, as: Float.self)
                vertices.append(SIMD3<Float>(vx, vy, vz))
                normals.append(SIMD3<Float>(nx, ny, nz))
                colors.append(SIMD3<Float>(cx, cy, cz))
                offset += 36
            }
        }

        var faces: [TriangleFace] = []
        faces.reserveCapacity(fCount)
        data.withUnsafeBytes { raw in
            var offset = 12 + vertBytes
            for _ in 0..<fCount {
                let i0 = UInt32(littleEndian: raw.load(fromByteOffset: offset, as: UInt32.self))
                let i1 = UInt32(littleEndian: raw.load(fromByteOffset: offset + 4, as: UInt32.self))
                let i2 = UInt32(littleEndian: raw.load(fromByteOffset: offset + 8, as: UInt32.self))
                faces.append(TriangleFace(i0: i0, i1: i1, i2: i2))
                offset += 12
            }
        }

        return ScannedMeshPayload(vertices: vertices, normals: normals, colors: colors, faces: faces)
    }
}

// MARK: - Scanned Point Cloud Payload (Fast Binary Persistence + Voxel Filtering)

struct ScannedPointCloudPayload {
    var points: [PointSample]

    init(points: [PointSample] = []) {
        self.points = points
    }

    var isEmpty: Bool { points.isEmpty }

    func processed(
        voxelSizeMeters: Float?,
        crop: CropBounds? = nil,
        scaleFactor: Float = 1.0,
        rotationDegrees: SIMD3<Float> = .zero
    ) -> ScannedPointCloudPayload {
        guard !points.isEmpty else { return self }

        let rotMat = ScannedMeshPayload.eulerMatrix(degrees: rotationDegrees)
        var activeCrop = crop
        if let c = activeCrop, !c.isEnabled { activeCrop = nil }

        let cell = voxelSizeMeters ?? 0.0
        if cell <= 0.001 && activeCrop == nil {
            let mapped = points.map { p in
                PointSample(
                    position: (rotMat * p.position) * scaleFactor,
                    normal: simd_normalize(rotMat * p.normal),
                    r: p.r, g: p.g, b: p.b
                )
            }
            return ScannedPointCloudPayload(points: mapped)
        }

        var map: [VoxelKey: (pos: SIMD3<Float>, norm: SIMD3<Float>, r: Float, g: Float, b: Float, count: Float)] = [:]
        let effectiveCell = max(0.003, cell)

        for p in points {
            if let c = activeCrop, !c.contains(p.position) {
                continue
            }
            let pos = (rotMat * p.position) * scaleFactor
            let norm = rotMat * p.normal
            let key = VoxelKey(pos, voxelSize: effectiveCell * scaleFactor)
            if var cur = map[key] {
                cur.pos += pos
                cur.norm += norm
                cur.r += Float(p.r)
                cur.g += Float(p.g)
                cur.b += Float(p.b)
                cur.count += 1
                map[key] = cur
            } else {
                map[key] = (pos, norm, Float(p.r), Float(p.g), Float(p.b), 1.0)
            }
        }

        var out: [PointSample] = []
        out.reserveCapacity(map.count)
        for (_, v) in map {
            let inv = 1.0 / v.count
            let nLen = simd_length(v.norm)
            let norm = nLen > 1e-5 ? (v.norm / nLen) : SIMD3<Float>(0, 1, 0)
            out.append(PointSample(
                position: v.pos * inv,
                normal: norm,
                r: UInt8(clamping: Int(v.r * inv)),
                g: UInt8(clamping: Int(v.g * inv)),
                b: UInt8(clamping: Int(v.b * inv))
            ))
        }
        return ScannedPointCloudPayload(points: out)
    }

    /// Synthesize colored point cloud from mesh vertices + triangle centroids when needed
    static func fromMesh(_ mesh: ScannedMeshPayload) -> ScannedPointCloudPayload {
        var samples: [PointSample] = []
        samples.reserveCapacity(mesh.vertices.count + mesh.faces.count)
        let hasNorm = mesh.normals.count == mesh.vertices.count
        let hasCol = mesh.colors.count == mesh.vertices.count

        for i in 0..<mesh.vertices.count {
            let c = hasCol ? mesh.colors[i] : SIMD3<Float>(0.78, 0.82, 0.88)
            let n = hasNorm ? mesh.normals[i] : SIMD3<Float>(0, 1, 0)
            samples.append(PointSample(
                position: mesh.vertices[i],
                normal: n,
                r: UInt8(clamping: Int(c.x * 255.0)),
                g: UInt8(clamping: Int(c.y * 255.0)),
                b: UInt8(clamping: Int(c.z * 255.0))
            ))
        }
        return ScannedPointCloudPayload(points: samples)
    }

    // MARK: - Binary Serialization (PSPC v1)

    func saveBinary(to url: URL) throws {
        var data = Data()
        let magic: [UInt8] = [0x50, 0x53, 0x50, 0x43] // "PSPC"
        data.append(contentsOf: magic)

        var count = UInt32(points.count).littleEndian
        withUnsafeBytes(of: &count) { data.append(contentsOf: $0) }

        for p in points {
            var floats: [Float] = [p.position.x, p.position.y, p.position.z, p.normal.x, p.normal.y, p.normal.z]
            floats.withUnsafeBufferPointer { buf in
                data.append(UnsafeBufferPointer(start: UnsafeRawPointer(buf.baseAddress!)
                    .assumingMemoryBound(to: UInt8.self), count: 6 * 4))
            }
            data.append(contentsOf: [p.r, p.g, p.b, 255])
        }

        try data.write(to: url, options: .atomic)
    }

    static func loadBinary(from url: URL) throws -> ScannedPointCloudPayload {
        let data = try Data(contentsOf: url)
        guard data.count >= 8 else {
            throw NSError(domain: "Kubic3D", code: 20, userInfo: [NSLocalizedDescriptionKey: "Archivo de nube de puntos corrupto."])
        }
        let count: Int = data.withUnsafeBytes { raw in
            Int(UInt32(littleEndian: raw.load(fromByteOffset: 4, as: UInt32.self)))
        }
        let stride = 28 // 6 floats (24) + 4 bytes RGBA
        guard data.count >= 8 + count * stride else {
            throw NSError(domain: "Kubic3D", code: 21, userInfo: [NSLocalizedDescriptionKey: "Datos incompletos en nube de puntos."])
        }

        var pts: [PointSample] = []
        pts.reserveCapacity(count)
        data.withUnsafeBytes { raw in
            var offset = 8
            for _ in 0..<count {
                let px = raw.load(fromByteOffset: offset, as: Float.self)
                let py = raw.load(fromByteOffset: offset + 4, as: Float.self)
                let pz = raw.load(fromByteOffset: offset + 8, as: Float.self)
                let nx = raw.load(fromByteOffset: offset + 12, as: Float.self)
                let ny = raw.load(fromByteOffset: offset + 16, as: Float.self)
                let nz = raw.load(fromByteOffset: offset + 20, as: Float.self)
                let r = raw.load(fromByteOffset: offset + 24, as: UInt8.self)
                let g = raw.load(fromByteOffset: offset + 25, as: UInt8.self)
                let b = raw.load(fromByteOffset: offset + 26, as: UInt8.self)
                pts.append(PointSample(
                    position: SIMD3<Float>(px, py, pz),
                    normal: SIMD3<Float>(nx, ny, nz),
                    r: r, g: g, b: b
                ))
                offset += stride
            }
        }
        return ScannedPointCloudPayload(points: pts)
    }
}
