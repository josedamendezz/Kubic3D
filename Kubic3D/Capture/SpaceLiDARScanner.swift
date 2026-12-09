import Foundation
import SwiftUI
import UIKit
import ARKit
import SceneKit
import AVFoundation
import simd

// MARK: - Space Mode Controller (ARKit LiDAR Mesh + RGB SceneDepth Point Cloud + Auto Architectural Planes)

@MainActor
final class SpaceLiDARController: NSObject, ObservableObject {
    @Published var isRecording: Bool = false
    @Published var shutterMode: ShutterMode = .auto
    @Published var processingConfig = CustomProcessingConfig()
    @Published var liveFaceCount: Int = 0
    @Published var livePointCount: Int = 0
    @Published var trackingMessage: String = "Listo para escanear con LiDAR"
    @Published var isTorchOn: Bool = false
    @Published var isLiDARSupported: Bool = false

    fileprivate weak var sceneView: ARSCNView?
    private var meshAnchors: [UUID: ARMeshAnchor] = [:]
    private var pointVoxelMap: [VoxelKey: PointSample] = [:]
    private var vertexColorCache: [VoxelKey: SIMD3<Float>] = [:]
    private var lastSampleTimestamp: TimeInterval = 0
    private let maxLivePoints = 250_000

    override init() {
        super.init()
        self.isLiDARSupported = ARWorldTrackingConfiguration.supportsSceneReconstruction(.mesh)
    }

    func attach(view: ARSCNView) {
        self.sceneView = view
        view.delegate = self
        view.session.delegate = self
        view.automaticallyUpdatesLighting = true
        view.rendersCameraGrain = false
        startPreviewSession()
    }

    func startPreviewSession() {
        guard let view = sceneView else { return }
        let config = ARWorldTrackingConfiguration()
        config.planeDetection = [.horizontal, .vertical]
        config.environmentTexturing = .automatic

        if ARWorldTrackingConfiguration.supportsSceneReconstruction(.meshWithClassification) {
            config.sceneReconstruction = .meshWithClassification
        } else if ARWorldTrackingConfiguration.supportsSceneReconstruction(.mesh) {
            config.sceneReconstruction = .mesh
        }

        if ARWorldTrackingConfiguration.supportsFrameSemantics(.smoothedSceneDepth) {
            config.frameSemantics.insert(.smoothedSceneDepth)
        } else if ARWorldTrackingConfiguration.supportsFrameSemantics(.sceneDepth) {
            config.frameSemantics.insert(.sceneDepth)
        }

        view.session.run(config, options: [.resetTracking, .removeExistingAnchors])
    }

    func startRecording() {
        meshAnchors.removeAll()
        pointVoxelMap.removeAll()
        vertexColorCache.removeAll()
        liveFaceCount = 0
        livePointCount = 0
        startPreviewSession()
        isRecording = true
        UIImpactFeedbackGenerator(style: .medium).impactOccurred()
    }

    func stopRecording() {
        isRecording = false
        sceneView?.session.pause()
        setTorch(false)
        UINotificationFeedbackGenerator().notificationOccurred(.success)
    }

    func captureManualKeyframe() {
        guard let frame = sceneView?.session.currentFrame else { return }
        sampleDepthPointCloud(from: frame, force: true)
        UIImpactFeedbackGenerator(style: .light).impactOccurred()
    }

    func toggleTorch() {
        setTorch(!isTorchOn)
    }

    func setTorch(_ enabled: Bool) {
        guard let device = AVCaptureDevice.default(for: .video), device.hasTorch else { return }
        do {
            try device.lockForConfiguration()
            device.torchMode = enabled ? .on : .off
            device.unlockForConfiguration()
            isTorchOn = enabled
        } catch {
            isTorchOn = false
        }
    }

    func pauseAll() {
        setTorch(false)
        sceneView?.session.pause()
    }

    // MARK: - Build Final Processed Mesh, Point Cloud & Optional Space Floorplan

    func finalizeCapture(roomName: String) -> (mesh: ScannedMeshPayload, cloud: ScannedPointCloudPayload, plan: ArchitecturalPlanData?) {
        var allVertices: [SIMD3<Float>] = []
        var allNormals: [SIMD3<Float>] = []
        var allColors: [SIMD3<Float>] = []
        var allFaces: [TriangleFace] = []

        // Wall classification accumulator for optional Space Mode Floorplan synthesis
        var wallPoints: [SIMD3<Float>] = []
        var floorYValues: [Float] = []
        var ceilingYValues: [Float] = []

        let colorVoxelSize: Float = 0.03

        for (_, anchor) in meshAnchors {
            let geom = anchor.geometry
            let vSource = geom.vertices
            let nSource = geom.normals
            let fElem = geom.faces
            let classSource = geom.classification

            let baseVertexOffset = UInt32(allVertices.count)
            let worldMat = anchor.transform
            let rotMat = simd_float3x3(
                SIMD3<Float>(worldMat.columns.0.x, worldMat.columns.0.y, worldMat.columns.0.z),
                SIMD3<Float>(worldMat.columns.1.x, worldMat.columns.1.y, worldMat.columns.1.z),
                SIMD3<Float>(worldMat.columns.2.x, worldMat.columns.2.y, worldMat.columns.2.z)
            )

            // Read 12-byte stride vertices safely via Float pointer (never misaligned SIMD3 pointer)
            let vRaw = vSource.buffer.contents()
            let nRaw = nSource.buffer.contents()

            for vIdx in 0..<vSource.count {
                let vPtr = vRaw.advanced(by: vSource.offset + vSource.stride * vIdx).assumingMemoryBound(to: Float.self)
                let localPos = SIMD4<Float>(vPtr[0], vPtr[1], vPtr[2], 1.0)
                let worldPos4 = worldMat * localPos
                let worldPos = SIMD3<Float>(worldPos4.x, worldPos4.y, worldPos4.z)

                var worldNorm = SIMD3<Float>(0, 1, 0)
                if vIdx < nSource.count {
                    let nPtr = nRaw.advanced(by: nSource.offset + nSource.stride * vIdx).assumingMemoryBound(to: Float.self)
                    let ln = SIMD3<Float>(nPtr[0], nPtr[1], nPtr[2])
                    let wn = rotMat * ln
                    let len = simd_length(wn)
                    if len > 1e-5 { worldNorm = wn / len }
                }

                let cKey = VoxelKey(worldPos, voxelSize: colorVoxelSize)
                let sampledColor = vertexColorCache[cKey] ?? SIMD3<Float>(0.80, 0.83, 0.88)

                allVertices.append(worldPos)
                allNormals.append(worldNorm)
                allColors.append(sampledColor)
            }

            let fRaw = fElem.buffer.contents()
            let bpi = fElem.bytesPerIndex
            let indexPerFace = fElem.indexCountPerPrimitive // 3 for triangles

            for fIdx in 0..<fElem.count {
                guard indexPerFace == 3 else { continue }
                let byteOffset = fIdx * indexPerFace * bpi
                let i0: UInt32
                let i1: UInt32
                let i2: UInt32

                if bpi == 4 {
                    let p = fRaw.advanced(by: byteOffset).assumingMemoryBound(to: UInt32.self)
                    i0 = p[0]; i1 = p[1]; i2 = p[2]
                } else if bpi == 2 {
                    let p = fRaw.advanced(by: byteOffset).assumingMemoryBound(to: UInt16.self)
                    i0 = UInt32(p[0]); i1 = UInt32(p[1]); i2 = UInt32(p[2])
                } else {
                    continue
                }

                let gi0 = baseVertexOffset + i0
                let gi1 = baseVertexOffset + i1
                let gi2 = baseVertexOffset + i2
                allFaces.append(TriangleFace(i0: gi0, i1: gi1, i2: gi2))

                // Inspect semantic classification for architectural floorplan synthesis
                if processingConfig.includeFloorplanInSpaceMode,
                   let cSrc = classSource, fIdx < cSrc.count {
                    let cByte = cSrc.buffer.contents()
                        .advanced(by: cSrc.offset + cSrc.stride * fIdx)
                        .assumingMemoryBound(to: UInt8.self).pointee
                    if let cls = ARMeshClassification(rawValue: Int(cByte)),
                       Int(gi0) < allVertices.count {
                        let p = allVertices[Int(gi0)]
                        switch cls {
                        case .wall:
                            wallPoints.append(p)
                        case .floor:
                            floorYValues.append(p.y)
                        case .ceiling:
                            ceilingYValues.append(p.y)
                        default:
                            break
                        }
                    }
                }
            }
        }

        let rawMesh = ScannedMeshPayload(
            vertices: allVertices,
            normals: allNormals,
            colors: allColors,
            faces: allFaces
        )

        let processedMesh = rawMesh.processed(
            voxelSizeMeters: processingConfig.effectiveVoxelMeters,
            simplificationRatio: processingConfig.effectiveSimplificationRatio
        )

        let rawCloud: ScannedPointCloudPayload = {
            if !pointVoxelMap.isEmpty {
                return ScannedPointCloudPayload(points: Array(pointVoxelMap.values))
            }
            return ScannedPointCloudPayload.fromMesh(processedMesh)
        }()

        let processedCloud = rawCloud.processed(voxelSizeMeters: processingConfig.effectiveVoxelMeters)

        let synthesizedPlan: ArchitecturalPlanData? = {
            guard processingConfig.includeFloorplanInSpaceMode else { return nil }
            return Self.synthesizePlanFromMeshBounds(
                roomName: roomName,
                wallPoints: wallPoints,
                allVertices: processedMesh.vertices,
                floorYValues: floorYValues,
                ceilingYValues: ceilingYValues
            )
        }()

        return (processedMesh, processedCloud, synthesizedPlan)
    }

    // MARK: - Live Depth + Camera YCbCr RGB Sampling

    fileprivate func sampleDepthPointCloud(from frame: ARFrame, force: Bool = false) {
        let now = frame.timestamp
        if !force {
            guard shutterMode == .auto else { return }
            guard now - lastSampleTimestamp >= 0.22 else { return }
        }
        lastSampleTimestamp = now

        guard let sceneDepth = frame.smoothedSceneDepth ?? frame.sceneDepth else { return }
        let depthMap = sceneDepth.depthMap
        let confidenceMap = sceneDepth.confidenceMap
        let colorBuffer = frame.capturedImage

        CVPixelBufferLockBaseAddress(depthMap, .readOnly)
        CVPixelBufferLockBaseAddress(colorBuffer, .readOnly)
        if let conf = confidenceMap {
            CVPixelBufferLockBaseAddress(conf, .readOnly)
        }
        defer {
            if let conf = confidenceMap {
                CVPixelBufferUnlockBaseAddress(conf, .readOnly)
            }
            CVPixelBufferUnlockBaseAddress(colorBuffer, .readOnly)
            CVPixelBufferUnlockBaseAddress(depthMap, .readOnly)
        }

        let dWidth = CVPixelBufferGetWidth(depthMap)
        let dHeight = CVPixelBufferGetHeight(depthMap)
        guard let depthBase = CVPixelBufferGetBaseAddress(depthMap) else { return }
        let depthBytesPerRow = CVPixelBufferGetBytesPerRow(depthMap)

        let confBase = confidenceMap.flatMap { CVPixelBufferGetBaseAddress($0) }
        let confBytesPerRow = confidenceMap.map { CVPixelBufferGetBytesPerRow($0) } ?? 0

        let cWidth = CVPixelBufferGetWidthOfPlane(colorBuffer, 0)
        let cHeight = CVPixelBufferGetHeightOfPlane(colorBuffer, 0)
        guard let yPlane = CVPixelBufferGetBaseAddressOfPlane(colorBuffer, 0),
              let cbcrPlane = CVPixelBufferGetBaseAddressOfPlane(colorBuffer, 1) else { return }
        let yRowBytes = CVPixelBufferGetBytesPerRowOfPlane(colorBuffer, 0)
        let cbcrRowBytes = CVPixelBufferGetBytesPerRowOfPlane(colorBuffer, 1)

        // Scale intrinsics from capturedImage resolution to depthMap resolution
        let intrinsics = frame.camera.intrinsics
        let scaleX = Float(dWidth) / Float(max(1, cWidth))
        let scaleY = Float(dHeight) / Float(max(1, cHeight))
        let fx = intrinsics.columns.0.x * scaleX
        let fy = intrinsics.columns.1.y * scaleY
        let cx = intrinsics.columns.2.x * scaleX
        let cy = intrinsics.columns.2.y * scaleY
        guard fx > 1e-3, fy > 1e-3 else { return }

        let camToWorld = frame.camera.transform
        // ARKit camera looks down -Z, X right, Y up in landscapeRight sensor coordinates:
        // Unproject pixel (u, v) with depth z -> sensor camera space: x_c = (u - cx)*z/fx, y_c = -(v - cy)*z/fy, z_c = -z
        let camRot = simd_float3x3(
            SIMD3<Float>(camToWorld.columns.0.x, camToWorld.columns.0.y, camToWorld.columns.0.z),
            SIMD3<Float>(camToWorld.columns.1.x, camToWorld.columns.1.y, camToWorld.columns.1.z),
            SIMD3<Float>(camToWorld.columns.2.x, camToWorld.columns.2.y, camToWorld.columns.2.z)
        )
        let camNormal = simd_normalize(-SIMD3<Float>(camRot.columns.2.x, camRot.columns.2.y, camRot.columns.2.z))

        let maxRange = processingConfig.maxDepthRangeMeters
        let liveVoxel = max(0.015, processingConfig.effectiveVoxelMeters)
        let step = 4 // Subsample 256x192 depth grid cleanly at ~3,000 pts/keyframe

        for dy in stride(from: 0, to: dHeight, by: step) {
            let dRow = depthBase.advanced(by: dy * depthBytesPerRow).assumingMemoryBound(to: Float32.self)
            let confRow = confBase?.advanced(by: dy * confBytesPerRow).assumingMemoryBound(to: UInt8.self)

            for dx in stride(from: 0, to: dWidth, by: step) {
                if let cRow = confRow, cRow[dx] < UInt8(ARConfidenceLevel.medium.rawValue) {
                    continue
                }
                let z = dRow[dx]
                guard z.isFinite, z >= 0.20, z <= maxRange else { continue }

                let xc = (Float(dx) - cx) * z / fx
                let yc = -(Float(dy) - cy) * z / fy
                let zc = -z

                let world4 = camToWorld * SIMD4<Float>(xc, yc, zc, 1.0)
                let worldPos = SIMD3<Float>(world4.x, world4.y, world4.z)

                // Sample YCbCr camera color
                let imgX = min(cWidth - 1, max(0, Int(Float(dx) / scaleX)))
                let imgY = min(cHeight - 1, max(0, Int(Float(dy) / scaleY)))

                let yVal = Float(yPlane.advanced(by: imgY * yRowBytes + imgX).assumingMemoryBound(to: UInt8.self).pointee)
                let uvX = (imgX / 2) * 2
                let uvY = imgY / 2
                let uvPtr = cbcrPlane.advanced(by: uvY * cbcrRowBytes + uvX).assumingMemoryBound(to: UInt8.self)
                let cb = Float(uvPtr[0]) - 128.0
                let cr = Float(uvPtr[1]) - 128.0

                let rF = max(0.0, min(255.0, yVal + 1.402 * cr))
                let gF = max(0.0, min(255.0, yVal - 0.344136 * cb - 0.714136 * cr))
                let bF = max(0.0, min(255.0, yVal + 1.772 * cb))

                let vKey = VoxelKey(worldPos, voxelSize: liveVoxel)
                if pointVoxelMap.count < maxLivePoints || pointVoxelMap[vKey] != nil {
                    pointVoxelMap[vKey] = PointSample(
                        position: worldPos,
                        normal: -camNormal,
                        r: UInt8(rF),
                        g: UInt8(gF),
                        b: UInt8(bF)
                    )
                }

                let colorKey = VoxelKey(worldPos, voxelSize: 0.03)
                vertexColorCache[colorKey] = SIMD3<Float>(rF / 255.0, gF / 255.0, bF / 255.0)
            }
        }

        livePointCount = pointVoxelMap.count
    }

    // MARK: - Automatic Space-Mode Bounding Architectural Plan Synthesis

    private static func synthesizePlanFromMeshBounds(
        roomName: String,
        wallPoints: [SIMD3<Float>],
        allVertices: [SIMD3<Float>],
        floorYValues: [Float],
        ceilingYValues: [Float]
    ) -> ArchitecturalPlanData? {
        let sourcePts = wallPoints.count >= 40 ? wallPoints : allVertices
        guard sourcePts.count >= 20 else { return nil }

        var minX = sourcePts[0].x, maxX = sourcePts[0].x
        var minY = sourcePts[0].y, maxY = sourcePts[0].y
        var minZ = sourcePts[0].z, maxZ = sourcePts[0].z

        for p in sourcePts {
            minX = min(minX, p.x); maxX = max(maxX, p.x)
            minY = min(minY, p.y); maxY = max(maxY, p.y)
            minZ = min(minZ, p.z); maxZ = max(maxZ, p.z)
        }

        let floorY = floorYValues.isEmpty ? minY : (floorYValues.reduce(0, +) / Float(floorYValues.count))
        let ceilY = ceilingYValues.isEmpty ? maxY : (ceilingYValues.reduce(0, +) / Float(ceilingYValues.count))
        let height = max(1.8, min(5.5, ceilY - floorY))
        let midY = floorY + height * 0.5

        let lenX = max(1.0, maxX - minX)
        let lenZ = max(1.0, maxZ - minZ)
        let midX = (minX + maxX) * 0.5
        let midZ = (minZ + maxZ) * 0.5

        func makeMat(tx: Float, ty: Float, tz: Float, yawDeg: Float) -> [Float] {
            let r = yawDeg * .pi / 180.0
            let c = cos(r), s = sin(r)
            return PlanSurfaceItem.flattenMatrix(simd_float4x4(columns: (
                SIMD4<Float>( c, 0, s, 0),
                SIMD4<Float>( 0, 1, 0, 0),
                SIMD4<Float>(-s, 0, c, 0),
                SIMD4<Float>(tx, ty, tz, 1)
            )))
        }

        let walls = [
            PlanSurfaceItem(id: UUID(), parentId: nil, category: .wall, label: "Muro Norte (LiDAR)", dimensions: SIMD3FloatCodable(lenX, height, 0.15), transformColumns: makeMat(tx: midX, ty: midY, tz: minZ, yawDeg: 0), confidence: "medium"),
            PlanSurfaceItem(id: UUID(), parentId: nil, category: .wall, label: "Muro Sur (LiDAR)", dimensions: SIMD3FloatCodable(lenX, height, 0.15), transformColumns: makeMat(tx: midX, ty: midY, tz: maxZ, yawDeg: 0), confidence: "medium"),
            PlanSurfaceItem(id: UUID(), parentId: nil, category: .wall, label: "Muro Oeste (LiDAR)", dimensions: SIMD3FloatCodable(lenZ, height, 0.15), transformColumns: makeMat(tx: minX, ty: midY, tz: midZ, yawDeg: 90), confidence: "medium"),
            PlanSurfaceItem(id: UUID(), parentId: nil, category: .wall, label: "Muro Este (LiDAR)", dimensions: SIMD3FloatCodable(lenZ, height, 0.15), transformColumns: makeMat(tx: maxX, ty: midY, tz: midZ, yawDeg: 90), confidence: "medium")
        ]
        let floorItem = PlanSurfaceItem(
            id: UUID(), parentId: nil, category: .floor, label: "Losa Detectada",
            dimensions: SIMD3FloatCodable(lenX, 0.05, lenZ),
            transformColumns: makeMat(tx: midX, ty: floorY, tz: midZ, yawDeg: 0),
            confidence: "medium"
        )

        return ArchitecturalPlanData(
            roomName: roomName,
            capturedAt: Date(),
            walls: walls,
            doors: [],
            windows: [],
            openings: [],
            floors: [floorItem],
            objects: []
        )
    }
}

// MARK: - ARSCNViewDelegate & ARSessionDelegate (Live Cyan/White LiDAR Mesh Overlay)

extension SpaceLiDARController: ARSCNViewDelegate, ARSessionDelegate {
    nonisolated func renderer(_ renderer: any SCNSceneRenderer, nodeFor anchor: ARAnchor) -> SCNNode? {
        guard let meshAnchor = anchor as? ARMeshAnchor else { return nil }
        let node = SCNNode()
        node.geometry = Self.makeLiveOverlayGeometry(from: meshAnchor.geometry)
        return node
    }

    nonisolated func renderer(_ renderer: any SCNSceneRenderer, didUpdate node: SCNNode, for anchor: ARAnchor) {
        guard let meshAnchor = anchor as? ARMeshAnchor else { return }
        let geom = Self.makeLiveOverlayGeometry(from: meshAnchor.geometry)
        node.geometry = geom

        Task { @MainActor in
            guard self.isRecording else { return }
            self.meshAnchors[meshAnchor.identifier] = meshAnchor
            self.liveFaceCount = self.meshAnchors.values.reduce(0) { $0 + $1.geometry.faces.count }
        }
    }

    nonisolated func session(_ session: ARSession, didUpdate frame: ARFrame) {
        let trackingState = frame.camera.trackingState
        Task { @MainActor in
            switch trackingState {
            case .normal:
                self.trackingMessage = self.isRecording
                    ? "Escaneando LiDAR · Cubre las áreas vacías despacio"
                    : "Sensor LiDAR listo · Pulsa el obturador para iniciar"
            case .notAvailable:
                self.trackingMessage = "Inicializando seguimiento espacial..."
            case .limited(let reason):
                switch reason {
                case .excessiveMotion:
                    self.trackingMessage = "Movimiento muy rápido · Camina más despacio"
                case .insufficientFeatures:
                    self.trackingMessage = "Poca textura o luz · Activa la linterna"
                case .initializing:
                    self.trackingMessage = "Calibrando LiDAR · Mueve suavemente el iPhone"
                case .relocalizing:
                    self.trackingMessage = "Relocalizando posición..."
                @unknown default:
                    self.trackingMessage = "Seguimiento limitado"
                }
            }

            if self.isRecording {
                self.sampleDepthPointCloud(from: frame, force: false)
            }
        }
    }

    nonisolated private static func makeLiveOverlayGeometry(from meshGeometry: ARMeshGeometry) -> SCNGeometry {
        let vSrc = meshGeometry.vertices
        let nSrc = meshGeometry.normals
        let fElem = meshGeometry.faces

        let vertexData = Data(bytes: vSrc.buffer.contents().advanced(by: vSrc.offset), count: vSrc.stride * vSrc.count)
        let normalData = Data(bytes: nSrc.buffer.contents().advanced(by: nSrc.offset), count: nSrc.stride * nSrc.count)

        let scnVertSource = SCNGeometrySource(
            data: vertexData,
            semantic: .vertex,
            vectorCount: vSrc.count,
            usesFloatComponents: true,
            componentsPerVector: 3,
            bytesPerComponent: MemoryLayout<Float>.size,
            dataOffset: 0,
            dataStride: vSrc.stride
        )
        let scnNormSource = SCNGeometrySource(
            data: normalData,
            semantic: .normal,
            vectorCount: nSrc.count,
            usesFloatComponents: true,
            componentsPerVector: 3,
            bytesPerComponent: MemoryLayout<Float>.size,
            dataOffset: 0,
            dataStride: nSrc.stride
        )

        let indexByteCount = fElem.count * fElem.indexCountPerPrimitive * fElem.bytesPerIndex
        let indexData = Data(bytes: fElem.buffer.contents(), count: indexByteCount)
        let scnElem = SCNGeometryElement(
            data: indexData,
            primitiveType: .triangles,
            primitiveCount: fElem.count,
            bytesPerIndex: fElem.bytesPerIndex
        )

        let geometry = SCNGeometry(sources: [scnVertSource, scnNormSource], elements: [scnElem])
        let mat = SCNMaterial()
        mat.fillMode = .lines
        mat.diffuse.contents = UIColor(red: 0.25, green: 0.86, blue: 1.0, alpha: 0.72)
        mat.emission.contents = UIColor(red: 0.12, green: 0.65, blue: 0.98, alpha: 0.45)
        mat.isDoubleSided = true
        geometry.materials = [mat]
        return geometry
    }
}

// MARK: - SwiftUI Representable Wrapper

struct SpaceLiDARARViewRepresentable: UIViewRepresentable {
    @ObservedObject var controller: SpaceLiDARController

    func makeUIView(context: Context) -> ARSCNView {
        let view = ARSCNView(frame: .zero)
        view.backgroundColor = .black
        controller.attach(view: view)
        return view
    }

    func updateUIView(_ uiView: ARSCNView, context: Context) {}
}
