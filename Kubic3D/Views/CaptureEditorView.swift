import SwiftUI
import simd

// MARK: - Capture Editor Screen
// Layout: Top Bar (Manage + Export) · Right Floating Toolbar (View Controls) · Bottom Scrollable Toolbar (Tools & Edits)

struct CaptureEditorView: View {
    @EnvironmentObject private var store: ProjectStore

    @State var project: ScanProject

    @State private var rawMesh: ScannedMeshPayload?
    @State private var rawCloud: ScannedPointCloudPayload?
    @State private var displayMesh: ScannedMeshPayload?
    @State private var displayCloud: ScannedPointCloudPayload?
    @State private var architecturalPlan: ArchitecturalPlanData?

    // Right Floating Toolbar State (Non-destructive view controls)
    @State private var renderMode: RenderDisplayMode = .textured
    @State private var isOrthographic: Bool = false
    @State private var isClippingEnabled: Bool = false
    @State private var clippingHeightNormalized: Float = 0.72
    @StateObject private var viewportBridge = SceneViewportBridge()

    // Bottom Toolbar Active Panel
    enum BottomPanel: String, Identifiable {
        case measure
        case annotate
        case crop
        case rescale
        case remesh

        var id: String { rawValue }
    }

    @State private var activeBottomPanel: BottomPanel? = nil
    @State private var pendingMeasureStart: SIMD3<Float>? = nil
    @State private var pendingAnnotationPosition: SIMD3<Float>? = nil
    @State private var draftNoteTitle: String = ""
    @State private var draftNoteText: String = ""
    @State private var knownRealMetersInput: String = ""

    // Modal Sheets
    @State private var showFloorplan2D = false
    @State private var showSpatialReport = false
    @State private var showExportSheet = false
    @State private var showRenameAlert = false
    @State private var renameText = ""
    @State private var shareSnapshotItems: [Any] = []
    @State private var showSnapshotShare = false

    private var interactionMode: EditorInteractionMode {
        switch activeBottomPanel {
        case .measure: return .measure
        case .annotate: return .annotate
        default: return .orbit
        }
    }

    var body: some View {
        ZStack {
            // 3D Viewport
            Scene3DViewport(
                usdzURL: store.usdzURL(for: project),
                mesh: displayMesh,
                pointCloud: displayCloud,
                renderMode: renderMode,
                isOrthographic: isOrthographic,
                isClippingEnabled: isClippingEnabled,
                clippingHeightNormalized: clippingHeightNormalized,
                scaleFactor: project.scaleFactor,
                measurements: project.measurements,
                pendingMeasureStart: pendingMeasureStart,
                annotations: project.annotations,
                interactionMode: interactionMode,
                bridge: viewportBridge,
                onSurfaceTapped: handle3DSurfaceTap
            )
            .ignoresSafeArea(edges: .bottom)

            // Right Floating View Controls
            HStack {
                Spacer()
                rightFloatingToolbar
                    .padding(.trailing, 12)
            }

            // Active Tool Overlay + Bottom Scrollable Toolbar
            VStack(spacing: 10) {
                if isClippingEnabled {
                    clippingSliderBanner
                }

                Spacer()

                if let panel = activeBottomPanel {
                    activeToolCard(for: panel)
                        .padding(.horizontal, 12)
                }

                bottomScrollableToolbar
            }
        }
        .navigationTitle(project.name)
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItemGroup(placement: .topBarTrailing) {
                Menu {
                    Button {
                        renameText = project.name
                        showRenameAlert = true
                    } label: {
                        Label("Renombrar Captura", systemImage: "pencil")
                    }

                    Button {
                        project.scaleFactor = 1.0
                        project.rotationDegrees = SIMD3FloatCodable(0, 0, 0)
                        project.cropBounds.isEnabled = false
                        store.update(project)
                        refreshProcessedPreview()
                    } label: {
                        Label("Restablecer Transformaciones", systemImage: "arrow.counterclockwise")
                    }
                } label: {
                    Image(systemName: "ellipsis.circle")
                }

                Button {
                    showExportSheet = true
                } label: {
                    HStack(spacing: 4) {
                        Image(systemName: "square.and.arrow.up")
                        Text("Export")
                            .font(.subheadline.bold())
                    }
                    .padding(.horizontal, 10)
                    .padding(.vertical, 5)
                    .background(Color.cyan, in: Capsule())
                    .foregroundStyle(.black)
                }
            }
        }
        .onAppear {
            loadPayloads()
        }
        .sheet(isPresented: $showFloorplan2D, onDismiss: {
            architecturalPlan = store.loadArchitecturalPlan(for: project)
        }) {
            if let plan = architecturalPlan {
                Floorplan2DView(project: project, plan: plan)
            }
        }
        .sheet(isPresented: $showSpatialReport) {
            SpatialReportView(project: project, plan: architecturalPlan)
        }
        .sheet(isPresented: $showExportSheet) {
            ExportSheetView(
                project: project,
                activeMesh: rawMesh,
                activeCloud: rawCloud,
                activePlan: architecturalPlan
            )
        }
        .sheet(isPresented: Binding(
            get: { pendingAnnotationPosition != nil },
            set: { if !$0 { pendingAnnotationPosition = nil } }
        )) {
            addAnnotationSheet
        }
        .sheet(isPresented: $showSnapshotShare) {
            ActivityShareSheet(items: shareSnapshotItems)
        }
        .alert("Renombrar Escaneo", isPresented: $showRenameAlert) {
            TextField("Nombre", text: $renameText)
            Button("Cancelar", role: .cancel) {}
            Button("Guardar") {
                let t = renameText.trimmingCharacters(in: .whitespacesAndNewlines)
                if !t.isEmpty {
                    project.name = t
                    store.update(project)
                }
            }
        }
    }

    // MARK: - Right Floating Toolbar (Orbit, Render Mode, Orthographic, Clipping Plane, Snapshot)

    private var rightFloatingToolbar: some View {
        VStack(spacing: 10) {
            // 1. Reset Orbit
            rightToolIconButton(icon: "view.3d", active: false, helpLabel: "Órbita") {
                viewportBridge.resetCamera()
            }

            // 2. Cycle Render Mode (Textured / Clay / Wireframe / PointCloud / Blueprint)
            Menu {
                ForEach(RenderDisplayMode.allCases) { mode in
                    Button {
                        renderMode = mode
                    } label: {
                        Label(mode.rawValue, systemImage: mode.iconName)
                    }
                }
            } label: {
                VStack(spacing: 2) {
                    Image(systemName: renderMode.iconName)
                        .font(.system(size: 16, weight: .semibold))
                    Text(renderMode.rawValue)
                        .font(.system(size: 8, weight: .bold))
                }
                .foregroundStyle(.cyan)
                .frame(width: 48, height: 46)
                .background(.black.opacity(0.68), in: RoundedRectangle(cornerRadius: 12))
            }

            // 3. Projection Mode (Perspective vs Orthographic for accurate measuring/cropping)
            rightToolIconButton(
                icon: isOrthographic ? "squareshape.split.2x2" : "perspective",
                active: isOrthographic,
                helpLabel: isOrthographic ? "Orto" : "Persp"
            ) {
                isOrthographic.toggle()
            }

            // 4. Clipping Plane (Slice Roof / Ceiling)
            rightToolIconButton(
                icon: "square.stack.3d.forward.dottedline",
                active: isClippingEnabled,
                helpLabel: "Corte"
            ) {
                withAnimation {
                    isClippingEnabled.toggle()
                }
            }

            // 5. Snapshot
            rightToolIconButton(icon: "camera.viewfinder", active: false, helpLabel: "Foto") {
                if let img = viewportBridge.captureSnapshot() {
                    shareSnapshotItems = [img]
                    showSnapshotShare = true
                }
            }
        }
    }

    private func rightToolIconButton(icon: String, active: Bool, helpLabel: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            VStack(spacing: 2) {
                Image(systemName: icon)
                    .font(.system(size: 15, weight: .semibold))
                Text(helpLabel)
                    .font(.system(size: 8, weight: .bold))
            }
            .foregroundStyle(active ? .black : .white)
            .frame(width: 48, height: 46)
            .background(active ? Color.cyan : Color.black.opacity(0.68), in: RoundedRectangle(cornerRadius: 12))
        }
    }

    private var clippingSliderBanner: some View {
        HStack(spacing: 12) {
            Image(systemName: "scissors")
                .foregroundStyle(.cyan)
            Text("Corte Techo")
                .font(.caption.bold())
                .foregroundStyle(.white)
            Slider(value: $clippingHeightNormalized, in: 0.08...1.0)
                .tint(.cyan)
            Text("\(Int(clippingHeightNormalized * 100))%")
                .font(.caption.monospacedDigit())
                .foregroundStyle(.cyan)
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 8)
        .background(.black.opacity(0.75), in: Capsule())
        .padding(.horizontal, 16)
        .padding(.top, 8)
    }

    // MARK: - Bottom Scrollable Toolbar

    private var bottomScrollableToolbar: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 10) {
                // Group 1: Reports & Floorplans
                if architecturalPlan != nil {
                    bottomBarButton(title: "Floorplan 2D", icon: "map.fill", isSelected: false) {
                        showFloorplan2D = true
                    }
                }

                bottomBarButton(title: "Spatial Report", icon: "list.clipboard.fill", isSelected: false) {
                    showSpatialReport = true
                }

                // Group 2: Measure & Annotate
                bottomBarButton(
                    title: "Measure",
                    icon: "ruler.fill",
                    isSelected: activeBottomPanel == .measure
                ) {
                    togglePanel(.measure)
                }

                bottomBarButton(
                    title: "Comments",
                    icon: "mappin.and.ellipse",
                    isSelected: activeBottomPanel == .annotate
                ) {
                    togglePanel(.annotate)
                }

                // Group 3: Change the Model (Crop, Rotate/Rescale, Remesh)
                bottomBarButton(
                    title: "Crop",
                    icon: "crop",
                    isSelected: activeBottomPanel == .crop
                ) {
                    togglePanel(.crop)
                }

                bottomBarButton(
                    title: "Rescale & Rotar",
                    icon: "arrow.up.left.and.arrow.down.right",
                    isSelected: activeBottomPanel == .rescale
                ) {
                    togglePanel(.rescale)
                }

                bottomBarButton(
                    title: "Remesh",
                    icon: "slider.horizontal.3",
                    isSelected: activeBottomPanel == .remesh
                ) {
                    togglePanel(.remesh)
                }
            }
            .padding(.horizontal, 14)
            .padding(.vertical, 10)
        }
        .background(.ultraThinMaterial)
    }

    private func bottomBarButton(title: String, icon: String, isSelected: Bool, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            HStack(spacing: 6) {
                Image(systemName: icon)
                    .font(.caption.bold())
                Text(title)
                    .font(.caption.bold())
            }
            .foregroundStyle(isSelected ? .black : .white)
            .padding(.horizontal, 13)
            .padding(.vertical, 9)
            .background(isSelected ? Color.cyan : Color.white.opacity(0.12), in: Capsule())
        }
    }

    private func togglePanel(_ panel: BottomPanel) {
        withAnimation(.easeInOut(duration: 0.2)) {
            if activeBottomPanel == panel {
                activeBottomPanel = nil
                pendingMeasureStart = nil
            } else {
                activeBottomPanel = panel
                pendingMeasureStart = nil
            }
        }
    }

    // MARK: - Active Tool Cards

    @ViewBuilder
    private func activeToolCard(for panel: BottomPanel) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            switch panel {
            case .measure:
                HStack {
                    Image(systemName: "ruler.fill").foregroundStyle(.cyan)
                    Text(pendingMeasureStart == nil
                         ? "Toca el Punto A sobre el modelo 3D"
                         : "Ahora toca el Punto B para medir la distancia")
                        .font(.caption.bold())
                    Spacer()
                    if !project.measurements.isEmpty {
                        Button("Borrar última") {
                            _ = project.measurements.popLast()
                            store.update(project)
                        }
                        .font(.caption2.bold())
                        .foregroundStyle(.red)
                    }
                }

                if !project.measurements.isEmpty {
                    ScrollView(.horizontal, showsIndicators: false) {
                        HStack(spacing: 8) {
                            ForEach(project.measurements) { m in
                                Text("\(m.label): \(m.formattedMetric(scaleFactor: project.scaleFactor))")
                                    .font(.caption2.monospacedDigit().bold())
                                    .padding(.horizontal, 10)
                                    .padding(.vertical, 5)
                                    .background(Color.cyan.opacity(0.2), in: Capsule())
                                    .foregroundStyle(.cyan)
                            }
                        }
                    }
                }

            case .annotate:
                HStack {
                    Image(systemName: "mappin.circle.fill").foregroundStyle(.orange)
                    Text("Toca cualquier punto del modelo 3D para fijar una nota técnica.")
                        .font(.caption.bold())
                    Spacer()
                }
                if !project.annotations.isEmpty {
                    ScrollView(.horizontal, showsIndicators: false) {
                        HStack(spacing: 8) {
                            ForEach(project.annotations) { note in
                                HStack(spacing: 4) {
                                    Text("📌 \(note.title)")
                                        .font(.caption2.bold())
                                    Button {
                                        project.annotations.removeAll { $0.id == note.id }
                                        store.update(project)
                                    } label: {
                                        Image(systemName: "xmark.circle.fill")
                                            .font(.caption2)
                                    }
                                }
                                .padding(.horizontal, 10)
                                .padding(.vertical, 5)
                                .background(Color.orange.opacity(0.22), in: Capsule())
                            }
                        }
                    }
                }

            case .crop:
                Toggle("Activar Caja de Recorte 3D (Crop)", isOn: $project.cropBounds.isEnabled)
                    .font(.caption.bold())
                    .tint(.cyan)
                    .onChange(of: project.cropBounds.isEnabled) { _, _ in
                        store.update(project)
                        refreshProcessedPreview()
                    }

                if project.cropBounds.isEnabled {
                    Grid(horizontalSpacing: 12, verticalSpacing: 6) {
                        cropAxisRow(label: "X Min/Max", minVal: $project.cropBounds.minX, maxVal: $project.cropBounds.maxX, range: -12...12)
                        cropAxisRow(label: "Y Piso/Techo", minVal: $project.cropBounds.minY, maxVal: $project.cropBounds.maxY, range: -4...8)
                        cropAxisRow(label: "Z Min/Max", minVal: $project.cropBounds.minZ, maxVal: $project.cropBounds.maxZ, range: -12...12)
                    }
                }

            case .rescale:
                VStack(alignment: .leading, spacing: 8) {
                    HStack {
                        Text(String(format: "Escala actual: %.3fx", project.scaleFactor))
                            .font(.caption.bold().monospacedDigit())
                        Spacer()
                        Button("Rotar 90° Y") {
                            project.rotationDegrees.y = (project.rotationDegrees.y + 90).truncatingRemainder(dividingBy: 360)
                            store.update(project)
                            refreshProcessedPreview()
                        }
                        .font(.caption.bold())
                        .buttonStyle(.bordered)
                        .tint(.cyan)
                    }

                    if let lastMeasure = project.measurements.last {
                        HStack(spacing: 8) {
                            TextField("Medida real (m) para \(lastMeasure.label)", text: $knownRealMetersInput)
                                .keyboardType(.decimalPad)
                                .textFieldStyle(.roundedBorder)
                                .font(.caption)
                            Button("Calibrar") {
                                let normalized = knownRealMetersInput.replacingOccurrences(of: ",", with: ".")
                                if let realMeters = Float(normalized), realMeters > 0.01 {
                                    let rawDist = lastMeasure.distanceMeters(scaleFactor: 1.0)
                                    if rawDist > 1e-4 {
                                        project.scaleFactor = realMeters / rawDist
                                        store.update(project)
                                        knownRealMetersInput = ""
                                    }
                                }
                            }
                            .font(.caption.bold())
                            .buttonStyle(.borderedProminent)
                            .tint(.cyan)
                        }
                    } else {
                        Slider(value: $project.scaleFactor, in: 0.1...5.0)
                            .tint(.cyan)
                            .onChange(of: project.scaleFactor) { _, _ in
                                store.update(project)
                            }
                    }
                }

            case .remesh:
                VStack(alignment: .leading, spacing: 6) {
                    HStack {
                        Text("Simplificación / Voxel Remesh")
                            .font(.caption.bold())
                        Spacer()
                        Text("\(Int(project.processingConfig.voxelSizeMM)) mm · \(Int(project.processingConfig.simplificationPercent))%")
                            .font(.caption.monospacedDigit())
                            .foregroundStyle(.cyan)
                    }
                    Slider(value: $project.processingConfig.voxelSizeMM, in: 5...50, step: 2)
                        .tint(.cyan)
                    Button("Aplicar Remesh Ligero") {
                        project.processingConfig.preset = .custom
                        store.update(project)
                        refreshProcessedPreview()
                    }
                    .font(.caption.bold())
                    .buttonStyle(.borderedProminent)
                    .tint(.cyan)
                }
            }
        }
        .padding(14)
        .background(.black.opacity(0.84), in: RoundedRectangle(cornerRadius: 16))
    }

    private func cropAxisRow(label: String, minVal: Binding<Float>, maxVal: Binding<Float>, range: ClosedRange<Float>) -> some View {
        GridRow {
            Text(label)
                .font(.caption2)
                .frame(width: 72, alignment: .leading)
            Slider(value: minVal, in: range)
                .tint(.cyan)
                .onChange(of: minVal.wrappedValue) { _, newV in
                    if newV > maxVal.wrappedValue - 0.1 {
                        maxVal.wrappedValue = newV + 0.1
                    }
                    store.update(project)
                    refreshProcessedPreview()
                }
            Slider(value: maxVal, in: range)
                .tint(.orange)
                .onChange(of: maxVal.wrappedValue) { _, newV in
                    if newV < minVal.wrappedValue + 0.1 {
                        minVal.wrappedValue = newV - 0.1
                    }
                    store.update(project)
                    refreshProcessedPreview()
                }
        }
    }

    private var addAnnotationSheet: some View {
        NavigationStack {
            Form {
                Section("Nueva Nota Espacial 3D") {
                    TextField("Título (ej. Verificar altura viga)", text: $draftNoteTitle)
                    TextField("Detalle técnico", text: $draftNoteText, axis: .vertical)
                        .lineLimit(3...6)
                }
            }
            .navigationTitle("Fijar Comentario")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Cancelar") { pendingAnnotationPosition = nil }
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button("Guardar") {
                        if let pos = pendingAnnotationPosition {
                            let title = draftNoteTitle.trimmingCharacters(in: .whitespacesAndNewlines)
                            let note = SpatialAnnotation(
                                title: title.isEmpty ? "Nota \(project.annotations.count + 1)" : title,
                                note: draftNoteText,
                                position: SIMD3FloatCodable(pos)
                            )
                            project.annotations.append(note)
                            store.update(project)
                        }
                        draftNoteTitle = ""
                        draftNoteText = ""
                        pendingAnnotationPosition = nil
                    }
                    .bold()
                }
            }
        }
        .presentationDetents([.medium])
    }

    // MARK: - Data & 3D Tap Handling

    private func loadPayloads() {
        var mesh = store.loadMesh(for: project)
        if mesh == nil, let usdz = store.usdzURL(for: project) {
            mesh = MeshAndPointCloudExporter.extractMeshFromUSDZ(url: usdz)
        }
        self.rawMesh = mesh
        self.rawCloud = store.loadPointCloud(for: project) ?? mesh.map { ScannedPointCloudPayload.fromMesh($0) }
        self.architecturalPlan = store.loadArchitecturalPlan(for: project)
        refreshProcessedPreview()
    }

    private func refreshProcessedPreview() {
        let crop = project.cropBounds.isEnabled ? project.cropBounds : nil
        let rot = project.rotationDegrees.simd
        let voxel: Float? = (project.processingConfig.preset == .custom)
            ? project.processingConfig.effectiveVoxelMeters
            : nil

        if let m = rawMesh {
            displayMesh = m.processed(
                voxelSizeMeters: voxel,
                simplificationRatio: 0,
                crop: crop,
                scaleFactor: 1.0,
                rotationDegrees: rot
            )
        }
        if let c = rawCloud {
            displayCloud = c.processed(
                voxelSizeMeters: voxel,
                crop: crop,
                scaleFactor: 1.0,
                rotationDegrees: rot
            )
        }
    }

    private func handle3DSurfaceTap(_ rawModelPoint: SIMD3<Float>) {
        switch activeBottomPanel {
        case .measure:
            if let start = pendingMeasureStart {
                let nextIdx = project.measurements.count + 1
                let rec = MeasurementRecord(
                    label: "Cota \(nextIdx)",
                    startPoint: SIMD3FloatCodable(start),
                    endPoint: SIMD3FloatCodable(rawModelPoint)
                )
                project.measurements.append(rec)
                pendingMeasureStart = nil
                store.update(project)
                UINotificationFeedbackGenerator().notificationOccurred(.success)
            } else {
                pendingMeasureStart = rawModelPoint
            }

        case .annotate:
            pendingAnnotationPosition = rawModelPoint

        default:
            break
        }
    }
}
