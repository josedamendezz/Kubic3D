import SwiftUI
import simd

// MARK: - Interactive 2D Floorplan Viewer & Parametric Editor

struct Floorplan2DView: View {
    @Environment(\.dismiss) private var dismiss
    @EnvironmentObject private var store: ProjectStore

    let project: ScanProject
    @State var plan: ArchitecturalPlanData

    @State private var showDimensions = true
    @State private var showFurniture = true
    @State private var useImperialUnits = false
    @State private var zoomScale: CGFloat = 1.0
    @State private var panOffset: CGSize = .zero
    @State private var dragStartOffset: CGSize = .zero
    @State private var shareURLs: [URL] = []
    @State private var showShareSheet = false

    var body: some View {
        NavigationStack {
            VStack(spacing: 0) {
                summaryHeaderBar

                // Interactive 2D Blueprint Canvas
                ZStack {
                    Color(red: 0.05, green: 0.08, blue: 0.14)

                    Canvas { context, size in
                        drawFloorplan(in: &context, canvasSize: size)
                    }
                    .gesture(
                        DragGesture()
                            .onChanged { val in
                                panOffset = CGSize(
                                    width: dragStartOffset.width + val.translation.width,
                                    height: dragStartOffset.height + val.translation.height
                                )
                            }
                            .onEnded { _ in
                                dragStartOffset = panOffset
                            }
                    )
                    .simultaneousGesture(
                        MagnificationGesture()
                            .onChanged { val in
                                zoomScale = max(0.5, min(4.0, val))
                            }
                    )

                    // Floating Controls
                    VStack {
                        Spacer()
                        HStack(spacing: 10) {
                            TogglePill(title: "Cotas", isOn: $showDimensions, icon: "ruler")
                            TogglePill(title: "Mobiliario", isOn: $showFurniture, icon: "sofa.fill")
                            TogglePill(title: useImperialUnits ? "ft / in" : "Metros", isOn: $useImperialUnits, icon: "globe")

                            Button {
                                withAnimation(.spring()) {
                                    zoomScale = 1.0
                                    panOffset = .zero
                                    dragStartOffset = .zero
                                }
                            } label: {
                                Image(systemName: "arrow.up.left.and.down.right.magnifyingglass")
                                    .font(.caption.bold())
                                    .padding(9)
                                    .background(.ultraThinMaterial, in: Circle())
                            }
                        }
                        .padding(.bottom, 12)
                    }
                }

                // Parametric Room Settings & Instant CAD/BIM Exports
                VStack(spacing: 12) {
                    HStack {
                        TextField("Nombre del recinto", text: $plan.roomName)
                            .textFieldStyle(.roundedBorder)
                            .onSubmit {
                                store.saveArchitecturalPlan(plan, for: project)
                            }

                        HStack(spacing: 6) {
                            Text("Espesor muro:")
                                .font(.caption)
                                .foregroundStyle(.secondary)
                            Stepper(
                                String(format: "%.0f cm", plan.defaultWallThicknessMeters * 100),
                                value: $plan.defaultWallThicknessMeters,
                                in: 0.08...0.45,
                                step: 0.01
                            )
                            .font(.caption.monospacedDigit())
                            .onChange(of: plan.defaultWallThicknessMeters) { _, _ in
                                store.saveArchitecturalPlan(plan, for: project)
                            }
                        }
                    }

                    ScrollView(.horizontal, showsIndicators: false) {
                        HStack(spacing: 10) {
                            quickExportButton(title: "DXF (AutoCAD)", icon: "square.stack.3d.up") {
                                try ArchitecturalExporter.exportDXF(
                                    plan: plan, mesh: nil,
                                    measurements: project.measurements,
                                    scale: project.scaleFactor,
                                    baseName: project.name,
                                    directory: store.exportsRootDirectory
                                )
                            }
                            quickExportButton(title: "IFC (Revit BIM)", icon: "building.2.fill") {
                                try ArchitecturalExporter.exportIFC(
                                    plan: plan,
                                    scale: project.scaleFactor,
                                    baseName: project.name,
                                    directory: store.exportsRootDirectory
                                )
                            }
                            quickExportButton(title: "SKP Ruby (.rb)", icon: "cube.box.fill") {
                                try ArchitecturalExporter.exportSketchUpRubyScript(
                                    plan: plan,
                                    scale: project.scaleFactor,
                                    baseName: project.name,
                                    directory: store.exportsRootDirectory
                                )
                            }
                            quickExportButton(title: "PDF Plano", icon: "doc.richtext") {
                                try ArchitecturalExporter.exportPDFReport(
                                    project: project,
                                    plan: plan,
                                    directory: store.exportsRootDirectory
                                )
                            }
                            quickExportButton(title: "SVG Vector", icon: "scribble.variable") {
                                try ArchitecturalExporter.exportSVG(
                                    plan: plan,
                                    scale: project.scaleFactor,
                                    baseName: project.name,
                                    directory: store.exportsRootDirectory
                                )
                            }
                        }
                    }
                }
                .padding(14)
                .background(Color(UIColor.secondarySystemBackground))
            }
            .navigationTitle("Editor Plano 2D")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button("Guardar") {
                        store.saveArchitecturalPlan(plan, for: project)
                        dismiss()
                    }
                    .bold()
                }
            }
            .sheet(isPresented: $showShareSheet) {
                ActivityShareSheet(items: shareURLs)
            }
        }
    }

    private var summaryHeaderBar: some View {
        let s = project.scaleFactor
        let areaM2 = plan.estimatedFloorAreaSqM(scale: s)
        let areaFt2 = plan.estimatedFloorAreaSqFt(scale: s)
        let perim = plan.totalPerimeterMeters(scale: s)
        let height = plan.averageCeilingHeightMeters(scale: s)

        return HStack(spacing: 16) {
            metricBadge(
                label: "Área",
                value: useImperialUnits ? String(format: "%.1f ft²", areaFt2) : String(format: "%.2f m²", areaM2)
            )
            Divider().frame(height: 28)
            metricBadge(
                label: "Perímetro",
                value: formatLength(perim)
            )
            Divider().frame(height: 28)
            metricBadge(
                label: "Altura Muros",
                value: formatLength(height)
            )
            Divider().frame(height: 28)
            metricBadge(
                label: "Elementos",
                value: "\(plan.walls.count)M · \(plan.doors.count)P · \(plan.windows.count)V"
            )
        }
        .padding(.vertical, 10)
        .padding(.horizontal, 12)
        .frame(maxWidth: .infinity)
        .background(Color(UIColor.secondarySystemBackground))
    }

    private func metricBadge(label: String, value: String) -> some View {
        VStack(spacing: 2) {
            Text(label)
                .font(.caption2)
                .foregroundStyle(.secondary)
            Text(value)
                .font(.caption.bold().monospacedDigit())
                .foregroundStyle(.cyan)
        }
    }

    private func quickExportButton(title: String, icon: String, action: @escaping () throws -> URL) -> some View {
        Button {
            if let url = try? action() {
                shareURLs = [url]
                showShareSheet = true
            }
        } label: {
            Label(title, systemImage: icon)
                .font(.caption.bold())
                .padding(.horizontal, 12)
                .padding(.vertical, 8)
                .background(Color.cyan.opacity(0.18), in: Capsule())
                .foregroundStyle(.cyan)
        }
    }

    // MARK: - 2D CAD Blueprint Renderer

    private func drawFloorplan(in context: inout GraphicsContext, canvasSize: CGSize) {
        let s = project.scaleFactor
        var allPts: [SIMD2<Float>] = []
        for w in plan.walls {
            allPts.append(contentsOf: w.footprintCorners2D(scale: s, defaultThickness: plan.defaultWallThicknessMeters))
        }
        for obj in plan.objects {
            allPts.append(contentsOf: obj.footprintCorners2D(scale: s))
        }
        guard !allPts.isEmpty else { return }

        var minX = allPts[0].x, maxX = allPts[0].x
        var minZ = allPts[0].y, maxZ = allPts[0].y
        for p in allPts {
            minX = min(minX, p.x); maxX = max(maxX, p.x)
            minZ = min(minZ, p.y); maxZ = max(maxZ, p.y)
        }

        let spanX = max(0.8, maxX - minX)
        let spanZ = max(0.8, maxZ - minZ)
        let baseFit = min((canvasSize.width - 80) / CGFloat(spanX), (canvasSize.height - 90) / CGFloat(spanZ))
        let pxScale = baseFit * zoomScale
        let centerModelX = (minX + maxX) * 0.5
        let centerModelZ = (minZ + maxZ) * 0.5

        func mapPoint(_ p: SIMD2<Float>) -> CGPoint {
            let x = canvasSize.width * 0.5 + CGFloat(p.x - centerModelX) * pxScale + panOffset.width
            let y = canvasSize.height * 0.5 + CGFloat(p.y - centerModelZ) * pxScale + panOffset.height
            return CGPoint(x: x, y: y)
        }

        // Subtle CAD Background Grid (1m spacing)
        let gridStartM = Int(floor(min(minX, minZ))) - 2
        let gridEndM = Int(ceil(max(maxX, maxZ))) + 2
        var gridPath = Path()
        for g in gridStartM...gridEndM {
            let fg = Float(g)
            gridPath.move(to: mapPoint(SIMD2<Float>(fg, Float(gridStartM))))
            gridPath.addLine(to: mapPoint(SIMD2<Float>(fg, Float(gridEndM))))
            gridPath.move(to: mapPoint(SIMD2<Float>(Float(gridStartM), fg)))
            gridPath.addLine(to: mapPoint(SIMD2<Float>(Float(gridEndM), fg)))
        }
        context.stroke(gridPath, with: .color(.white.opacity(0.06)), lineWidth: 1)

        // Furniture footprints
        if showFurniture {
            for obj in plan.objects {
                let corners = obj.footprintCorners2D(scale: s, defaultThickness: 0.35)
                let poly = polygonPath(corners.map(mapPoint))
                context.fill(poly, with: .color(.cyan.opacity(0.14)))
                context.stroke(poly, with: .color(.cyan.opacity(0.5)), lineWidth: 1.2)

                let mid = mapPoint(SIMD2<Float>(obj.center3D.x * s, obj.center3D.z * s))
                context.draw(
                    Text(obj.category.spanishName).font(.system(size: 10, weight: .medium)).foregroundStyle(.white.opacity(0.75)),
                    at: mid
                )
            }
        }

        // Walls
        for w in plan.walls {
            let corners = w.footprintCorners2D(scale: s, defaultThickness: plan.defaultWallThicknessMeters)
            let poly = polygonPath(corners.map(mapPoint))
            context.fill(poly, with: .color(.white.opacity(0.88)))
            context.stroke(poly, with: .color(.white), lineWidth: 1.5)

            if showDimensions {
                let mid = mapPoint(SIMD2<Float>(w.center3D.x * s, w.center3D.z * s))
                let dimLabel = formatLength(w.dimensions.x * s)
                context.draw(
                    Text(dimLabel)
                        .font(.system(size: 11, weight: .bold, design: .monospaced))
                        .foregroundStyle(Color.cyan),
                    at: CGPoint(x: mid.x, y: mid.y - 12)
                )
            }
        }

        // Windows
        for win in plan.windows {
            let corners = win.footprintCorners2D(scale: s, defaultThickness: max(0.16, plan.defaultWallThicknessMeters + 0.02))
            let poly = polygonPath(corners.map(mapPoint))
            context.fill(poly, with: .color(Color(red: 0.20, green: 0.75, blue: 1.0)))
            context.stroke(poly, with: .color(.white), lineWidth: 1.2)
        }

        // Doors + swing arc indicator
        for d in plan.doors {
            let corners = d.footprintCorners2D(scale: s, defaultThickness: max(0.16, plan.defaultWallThicknessMeters + 0.02))
            let poly = polygonPath(corners.map(mapPoint))
            context.fill(poly, with: .color(.orange))

            let ep = d.endpoints2D(scale: s)
            let hinge = mapPoint(ep.start)
            let latch = mapPoint(ep.end)
            let radius = hypot(latch.x - hinge.x, latch.y - hinge.y)
            var swing = Path()
            swing.move(to: hinge)
            swing.addLine(to: CGPoint(x: hinge.x - (latch.y - hinge.y), y: hinge.y + (latch.x - hinge.x)))
            context.stroke(swing, with: .color(.orange), style: StrokeStyle(lineWidth: 2.0, dash: [4, 2]))
            _ = radius
        }
    }

    private func polygonPath(_ pts: [CGPoint]) -> Path {
        var path = Path()
        guard let first = pts.first else { return path }
        path.move(to: first)
        for p in pts.dropFirst() { path.addLine(to: p) }
        path.closeSubpath()
        return path
    }

    private func formatLength(_ meters: Float) -> String {
        if useImperialUnits {
            let totalInches = Double(meters) * 39.3700787
            let ft = Int(totalInches / 12.0)
            let inch = totalInches.truncatingRemainder(dividingBy: 12.0)
            return String(format: "%d'%.0f\"", ft, inch)
        }
        return String(format: "%.2f m", meters)
    }
}

private struct TogglePill: View {
    let title: String
    @Binding var isOn: Bool
    let icon: String

    var body: some View {
        Button {
            isOn.toggle()
        } label: {
            Label(title, systemImage: icon)
                .font(.caption.bold())
                .foregroundStyle(isOn ? .black : .white)
                .padding(.horizontal, 12)
                .padding(.vertical, 8)
                .background(isOn ? Color.cyan : Color.white.opacity(0.14), in: Capsule())
        }
    }
}
