import SwiftUI
import UIKit
import SceneKit
import simd

// MARK: - Interactive 3D SceneKit Viewport (Orbit, Render Modes, Orthographic, Clipping Plane, 3D Hit-Test Ruler & Pins)

enum EditorInteractionMode: Equatable {
    case orbit
    case measure
    case annotate
}

final class SceneViewportBridge: ObservableObject {
    weak var scnView: SCNView?

    func resetCamera() {
        guard let view = scnView,
              let camNode = view.scene?.rootNode.childNode(withName: "MainOrbitCamera", recursively: false) else { return }
        SCNTransaction.begin()
        SCNTransaction.animationDuration = 0.35
        view.pointOfView = camNode
        SCNTransaction.commit()
    }

    func captureSnapshot() -> UIImage? {
        scnView?.snapshot()
    }
}

struct Scene3DViewport: UIViewRepresentable {
    let usdzURL: URL?
    let mesh: ScannedMeshPayload?
    let pointCloud: ScannedPointCloudPayload?
    let renderMode: RenderDisplayMode
    let isOrthographic: Bool
    let isClippingEnabled: Bool
    let clippingHeightNormalized: Float // 0.0 (floor) ... 1.0 (ceiling)
    let scaleFactor: Float
    let measurements: [MeasurementRecord]
    let pendingMeasureStart: SIMD3<Float>?
    let annotations: [SpatialAnnotation]
    let interactionMode: EditorInteractionMode
    let bridge: SceneViewportBridge
    var onSurfaceTapped: (SIMD3<Float>) -> Void

    func makeCoordinator() -> Coordinator {
        Coordinator(parent: self)
    }

    func makeUIView(context: Context) -> SCNView {
        let view = SCNView(frame: .zero)
        view.allowsCameraControl = true
        view.autoenablesDefaultLighting = true
        view.antialiasingMode = .multisampling4X
        view.backgroundColor = UIColor(red: 0.07, green: 0.09, blue: 0.13, alpha: 1.0)

        let scene = SCNScene()
        view.scene = scene

        // Default Orbit Camera
        let cam = SCNCamera()
        cam.zNear = 0.02
        cam.zFar = 250.0
        cam.fieldOfView = 55
        let camNode = SCNNode()
        camNode.name = "MainOrbitCamera"
        camNode.camera = cam
        camNode.position = SCNVector3(3.6, 3.2, 4.4)
        camNode.look(at: SCNVector3(0, 0.8, 0))
        scene.rootNode.addChildNode(camNode)
        view.pointOfView = camNode

        // Reference Ground Grid
        let gridNode = Self.buildReferenceGridNode()
        gridNode.name = "ReferenceGrid"
        scene.rootNode.addChildNode(gridNode)

        // Tap Gesture for 3D Tape Measure & Annotation Pins
        let tap = UITapGestureRecognizer(target: context.coordinator, action: #selector(Coordinator.handleTap(_:)))
        view.addGestureRecognizer(tap)

        bridge.scnView = view
        context.coordinator.rebuildPrimaryContent(in: scene)
        context.coordinator.updateVisualState(in: view)
        context.coordinator.rebuildOverlays(in: scene)

        return view
    }

    func updateUIView(_ uiView: SCNView, context: Context) {
        let prev = context.coordinator.parent
        context.coordinator.parent = self
        bridge.scnView = uiView

        guard let scene = uiView.scene else { return }

        let geometryChanged = (prev.usdzURL != usdzURL) ||
                              (prev.mesh?.vertices.count != mesh?.vertices.count) ||
                              (prev.mesh?.faces.count != mesh?.faces.count) ||
                              (prev.pointCloud?.points.count != pointCloud?.points.count) ||
                              (prev.renderMode == .pointCloud) != (renderMode == .pointCloud)

        if geometryChanged {
            context.coordinator.rebuildPrimaryContent(in: scene)
        }

        context.coordinator.updateVisualState(in: uiView)
        context.coordinator.rebuildOverlays(in: scene)
    }

    // MARK: - Coordinator

    final class Coordinator: NSObject {
        var parent: Scene3DViewport
        private var modelMinY: Float = -1.0
        private var modelMaxY: Float = 3.0

        init(parent: Scene3DViewport) {
            self.parent = parent
        }

        @objc func handleTap(_ gesture: UITapGestureRecognizer) {
            guard parent.interactionMode != .orbit,
                  let view = gesture.view as? SCNView else { return }

            let loc = gesture.location(in: view)
            let hits = view.hitTest(loc, options: [
                SCNHitTestOption.searchMode: SCNHitTestSearchMode.closest.rawValue,
                SCNHitTestOption.ignoreHiddenNodes: true
            ])

            if let hit = hits.first(where: { $0.node.name != "ReferenceGrid" && $0.node.name != "OverlayGroup" }) {
                let wc = hit.worldCoordinates
                let invScale = 1.0 / max(0.0001, parent.scaleFactor)
                let rawPoint = SIMD3<Float>(wc.x * invScale, wc.y * invScale, wc.z * invScale)
                UIImpactFeedbackGenerator(style: .rigid).impactOccurred()
                parent.onSurfaceTapped(rawPoint)
            }
        }

        func rebuildPrimaryContent(in scene: SCNScene) {
            scene.rootNode.childNode(withName: "PrimaryModelGroup", recursively: false)?.removeFromParentNode()

            let container = SCNNode()
            container.name = "PrimaryModelGroup"

            if parent.renderMode == .pointCloud, let cloud = parent.pointCloud, !cloud.isEmpty {
                let pcNode = Self.makePointCloudNode(from: cloud)
                container.addChildNode(pcNode)
            } else if let mesh = parent.mesh, !mesh.isEmpty {
                let meshGeom = MeshAndPointCloudExporter.buildSCNGeometry(from: mesh)
                let meshNode = SCNNode(geometry: meshGeom)
                container.addChildNode(meshNode)
            } else if let url = parent.usdzURL,
                      let loadedScene = try? SCNScene(url: url, options: nil) {
                for child in loadedScene.rootNode.childNodes {
                    container.addChildNode(child.clone())
                }
            } else if let cloud = parent.pointCloud, !cloud.isEmpty {
                container.addChildNode(Self.makePointCloudNode(from: cloud))
            }

            scene.rootNode.addChildNode(container)

            let (minVec, maxVec) = container.boundingBox
            modelMinY = minVec.y
            modelMaxY = max(minVec.y + 0.2, maxVec.y)
        }

        func updateVisualState(in view: SCNView) {
            guard let scene = view.scene else { return }

            // Background according to render mode
            if parent.renderMode == .blueprint {
                view.backgroundColor = UIColor(red: 0.04, green: 0.11, blue: 0.22, alpha: 1.0)
            } else {
                view.backgroundColor = UIColor(red: 0.07, green: 0.09, blue: 0.13, alpha: 1.0)
            }

            // Projection Mode (Perspective vs Orthographic)
            if let povCam = view.pointOfView?.camera {
                povCam.usesOrthographicProjection = parent.isOrthographic
                if parent.isOrthographic && povCam.orthographicScale < 0.5 {
                    povCam.orthographicScale = 4.5
                }
            }

            // Scale & Material overrides + Clipping Plane Shader
            if let group = scene.rootNode.childNode(withName: "PrimaryModelGroup", recursively: false) {
                let s = parent.scaleFactor
                group.simdScale = SIMD3<Float>(s, s, s)

                let clipWorldY = (modelMinY + (modelMaxY - modelMinY) * parent.clippingHeightNormalized) * s
                let shaderSnippet: String? = parent.isClippingEnabled
                    ? "if (_surface.position.y > \(String(format: "%.4f", clipWorldY))) { discard_fragment(); }"
                    : nil

                group.enumerateChildNodes { node, _ in
                    guard let geom = node.geometry else { return }
                    for mat in geom.materials {
                        switch self.parent.renderMode {
                        case .textured, .pointCloud:
                            mat.fillMode = .fill
                            mat.diffuse.contents = UIColor.white
                            mat.emission.contents = UIColor.black
                        case .clay:
                            mat.fillMode = .fill
                            mat.diffuse.contents = UIColor(white: 0.76, alpha: 1.0)
                            mat.emission.contents = UIColor.black
                        case .wireframe:
                            mat.fillMode = .lines
                            mat.diffuse.contents = UIColor(red: 0.30, green: 0.86, blue: 1.0, alpha: 1.0)
                            mat.emission.contents = UIColor(red: 0.10, green: 0.50, blue: 0.85, alpha: 1.0)
                        case .blueprint:
                            mat.fillMode = .lines
                            mat.diffuse.contents = UIColor.white
                            mat.emission.contents = UIColor(red: 0.38, green: 0.88, blue: 1.0, alpha: 1.0)
                        }

                        if let snippet = shaderSnippet {
                            mat.shaderModifiers = [.surface: "#pragma body\n\(snippet)"]
                        } else {
                            mat.shaderModifiers = nil
                        }
                    }
                }
            }
        }

        func rebuildOverlays(in scene: SCNScene) {
            scene.rootNode.childNode(withName: "OverlayGroup", recursively: false)?.removeFromParentNode()

            let overlay = SCNNode()
            overlay.name = "OverlayGroup"
            let s = parent.scaleFactor

            // Pending first point of ruler
            if let start = parent.pendingMeasureStart {
                overlay.addChildNode(Self.makePinSphere(at: start * s, color: .systemYellow, radius: 0.035))
            }

            // Completed 3D measurements
            for m in parent.measurements {
                let p0 = m.startPoint.simd * s
                let p1 = m.endPoint.simd * s
                overlay.addChildNode(Self.makePinSphere(at: p0, color: .systemCyan, radius: 0.03))
                overlay.addChildNode(Self.makePinSphere(at: p1, color: .systemCyan, radius: 0.03))
                overlay.addChildNode(Self.makeLineCylinder(from: p0, to: p1, color: .systemCyan, radius: 0.008))
            }

            // Spatial Comment Pins
            for note in parent.annotations {
                let pos = note.position.simd * s
                overlay.addChildNode(Self.makePinSphere(at: pos, color: .systemOrange, radius: 0.045))
            }

            scene.rootNode.addChildNode(overlay)
        }

        private static func makePointCloudNode(from cloud: ScannedPointCloudPayload) -> SCNNode {
            var vData = Data(capacity: cloud.points.count * 12)
            var cData = Data(capacity: cloud.points.count * 12)
            var indices = Data(capacity: cloud.points.count * 4)

            for (idx, p) in cloud.points.enumerated() {
                var pos = [p.position.x, p.position.y, p.position.z]
                var col = [Float(p.r) / 255.0, Float(p.g) / 255.0, Float(p.b) / 255.0]
                var i32 = UInt32(idx)
                pos.withUnsafeBytes { vData.append(contentsOf: $0) }
                col.withUnsafeBytes { cData.append(contentsOf: $0) }
                withUnsafeBytes(of: &i32) { indices.append(contentsOf: $0) }
            }

            let vSrc = SCNGeometrySource(
                data: vData, semantic: .vertex, vectorCount: cloud.points.count,
                usesFloatComponents: true, componentsPerVector: 3,
                bytesPerComponent: 4, dataOffset: 0, dataStride: 12
            )
            let cSrc = SCNGeometrySource(
                data: cData, semantic: .color, vectorCount: cloud.points.count,
                usesFloatComponents: true, componentsPerVector: 3,
                bytesPerComponent: 4, dataOffset: 0, dataStride: 12
            )
            let elem = SCNGeometryElement(
                data: indices, primitiveType: .point,
                primitiveCount: cloud.points.count, bytesPerIndex: 4
            )
            elem.pointSize = 4.0
            elem.minimumPointScreenSpaceRadius = 2.0
            elem.maximumPointScreenSpaceRadius = 7.0

            let geom = SCNGeometry(sources: [vSrc, cSrc], elements: [elem])
            let mat = SCNMaterial()
            mat.lightingModel = .constant
            geom.materials = [mat]
            return SCNNode(geometry: geom)
        }

        private static func makePinSphere(at pos: SIMD3<Float>, color: UIColor, radius: CGFloat) -> SCNNode {
            let sphere = SCNSphere(radius: radius)
            let mat = SCNMaterial()
            mat.lightingModel = .constant
            mat.diffuse.contents = color
            sphere.materials = [mat]
            let node = SCNNode(geometry: sphere)
            node.simdPosition = pos
            return node
        }

        private static func makeLineCylinder(from a: SIMD3<Float>, to b: SIMD3<Float>, color: UIColor, radius: CGFloat) -> SCNNode {
            let vec = b - a
            let dist = simd_length(vec)
            guard dist > 1e-4 else { return SCNNode() }

            let cyl = SCNCylinder(radius: radius, height: CGFloat(dist))
            let mat = SCNMaterial()
            mat.lightingModel = .constant
            mat.diffuse.contents = color
            cyl.materials = [mat]

            let node = SCNNode(geometry: cyl)
            node.simdPosition = (a + b) * 0.5

            let up = SIMD3<Float>(0, 1, 0)
            let dir = vec / dist
            let crossAxis = simd_cross(up, dir)
            let crossLen = simd_length(crossAxis)
            let dotVal = max(-1.0, min(1.0, simd_dot(up, dir)))
            if crossLen > 1e-5 {
                let angle = acos(dotVal)
                node.simdOrientation = simd_quatf(angle: angle, axis: crossAxis / crossLen)
            }
            return node
        }
    }

    private static func buildReferenceGridNode() -> SCNNode {
        var vertices: [SIMD3<Float>] = []
        var indices: [UInt32] = []
        let halfExtent = 6
        for i in -halfExtent...halfExtent {
            let f = Float(i)
            let base = UInt32(vertices.count)
            vertices.append(SIMD3<Float>(f, 0, Float(-halfExtent)))
            vertices.append(SIMD3<Float>(f, 0, Float(halfExtent)))
            vertices.append(SIMD3<Float>(Float(-halfExtent), 0, f))
            vertices.append(SIMD3<Float>(Float(halfExtent), 0, f))
            indices.append(contentsOf: [base, base + 1, base + 2, base + 3])
        }

        var vData = Data()
        for v in vertices {
            var arr = [v.x, v.y, v.z]
            arr.withUnsafeBytes { vData.append(contentsOf: $0) }
        }
        var iData = Data()
        indices.withUnsafeBytes { iData.append(contentsOf: $0) }

        let src = SCNGeometrySource(
            data: vData, semantic: .vertex, vectorCount: vertices.count,
            usesFloatComponents: true, componentsPerVector: 3,
            bytesPerComponent: 4, dataOffset: 0, dataStride: 12
        )
        let elem = SCNGeometryElement(
            data: iData, primitiveType: .line,
            primitiveCount: indices.count / 2, bytesPerIndex: 4
        )
        let geom = SCNGeometry(sources: [src], elements: [elem])
        let mat = SCNMaterial()
        mat.lightingModel = .constant
        mat.diffuse.contents = UIColor(white: 1.0, alpha: 0.12)
        geom.materials = [mat]
        return SCNNode(geometry: geom)
    }
}
