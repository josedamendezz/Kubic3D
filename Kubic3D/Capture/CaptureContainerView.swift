import SwiftUI

// MARK: - Unified Capture Window (Mode Strip + Tips + Shutter Row + Processing Sheet)

struct CaptureContainerView: View {
    @Environment(\.dismiss) private var dismiss
    @EnvironmentObject private var store: ProjectStore

    @State var selectedMode: ScanMode
    var onProjectCreated: (ScanProject) -> Void

    @StateObject private var spaceController = SpaceLiDARController()
    @StateObject private var roomController = FloorplanRoomController()
    @StateObject private var objectManager = ObjectCaptureManager()

    @State private var showTipsSheet = false
    @State private var showSpaceProcessingSheet = false
    @State private var showSaveRoomSheet = false
    @State private var draftScanName = ""
    @State private var selectedFolder = "General"
    @State private var isSaving = false
    @State private var errorAlertMessage: String?

    var body: some View {
        ZStack {
            Color.black.ignoresSafeArea()

            // Active Scanner Viewport
            Group {
                switch selectedMode {
                case .space:
                    if spaceController.isLiDARSupported {
                        SpaceLiDARARViewRepresentable(controller: spaceController)
                            .ignoresSafeArea()
                    } else {
                        hardwareRequirementPlaceholder(
                            title: "Space Mode requiere Sensor LiDAR",
                            detail: "Usa un iPhone 12 Pro o posterior (o iPad Pro con LiDAR) para capturar mallas 3D y nubes de puntos en tiempo real."
                        )
                    }

                case .floorplan:
                    if roomController.isSupported {
                        FloorplanRoomViewRepresentable(controller: roomController)
                            .ignoresSafeArea()
                    } else {
                        hardwareRequirementPlaceholder(
                            title: "Floorplan Mode requiere RoomPlan + LiDAR",
                            detail: "Disponible en iPhone Pro / Pro Max y iPad Pro con escáner LiDAR."
                        )
                    }

                case .object:
                    ObjectPhotogrammetryScannerView(manager: objectManager) { usdzURL, photoCount in
                        saveReconstructedObject(usdzURL: usdzURL, photoCount: photoCount)
                    }
                }
            }

            // Top & Bottom HUD Overlay
            VStack(spacing: 0) {
                topCaptureBar
                guidanceBanner
                Spacer()
                bottomControlsStack
            }
        }
        .onAppear {
            UIApplication.shared.isIdleTimerDisabled = true
            selectedFolder = store.folders.first ?? "General"
        }
        .onDisappear {
            UIApplication.shared.isIdleTimerDisabled = false
            spaceController.pauseAll()
        }
        .sheet(isPresented: $showTipsSheet) {
            captureTipsSheet
        }
        .sheet(isPresented: $showSpaceProcessingSheet) {
            spaceProcessingSheet
        }
        .sheet(isPresented: $showSaveRoomSheet) {
            roomSaveSheet
        }
        .alert("Error al guardar escaneo", isPresented: Binding(
            get: { errorAlertMessage != nil },
            set: { if !$0 { errorAlertMessage = nil } }
        )) {
            Button("Aceptar", role: .cancel) { errorAlertMessage = nil }
        } message: {
            Text(errorAlertMessage ?? "")
        }
    }

    // MARK: - Top Bar (Close, Live Counters, Flashlight, Tips)

    private var topCaptureBar: some View {
        HStack(spacing: 12) {
            Button {
                spaceController.pauseAll()
                objectManager.cancelAndCleanup()
                dismiss()
            } label: {
                Image(systemName: "xmark")
                    .font(.headline.bold())
                    .foregroundStyle(.white)
                    .frame(width: 38, height: 38)
                    .background(.black.opacity(0.55), in: Circle())
            }

            Spacer()

            liveStatsPill

            Spacer()

            if selectedMode == .space {
                Button {
                    spaceController.toggleTorch()
                } label: {
                    Image(systemName: spaceController.isTorchOn ? "flashlight.on.fill" : "flashlight.off.fill")
                        .font(.subheadline.bold())
                        .foregroundStyle(spaceController.isTorchOn ? .yellow : .white)
                        .frame(width: 38, height: 38)
                        .background(.black.opacity(0.55), in: Circle())
                }
            }

            Button {
                showTipsSheet = true
            } label: {
                HStack(spacing: 4) {
                    Image(systemName: "lightbulb.fill")
                    Text("Tips")
                        .font(.caption.bold())
                }
                .foregroundStyle(.white)
                .padding(.horizontal, 12)
                .frame(height: 38)
                .background(.black.opacity(0.55), in: Capsule())
            }
        }
        .padding(.horizontal, 16)
        .padding(.top, 8)
    }

    @ViewBuilder
    private var liveStatsPill: some View {
        switch selectedMode {
        case .space:
            HStack(spacing: 8) {
                Circle()
                    .fill(spaceController.isRecording ? Color.red : Color.cyan)
                    .frame(width: 8, height: 8)
                Text("\(ScanProject.compactCount(spaceController.liveFaceCount)) caras · \(ScanProject.compactCount(spaceController.livePointCount)) pts")
                    .font(.caption.monospacedDigit().bold())
                    .foregroundStyle(.white)
            }
            .padding(.horizontal, 12)
            .padding(.vertical, 7)
            .background(.black.opacity(0.6), in: Capsule())

        case .floorplan:
            HStack(spacing: 8) {
                Circle()
                    .fill(roomController.isScanning ? Color.green : Color.orange)
                    .frame(width: 8, height: 8)
                Text("\(roomController.detectedWalls) muros · \(roomController.detectedOpenings) vanos · \(roomController.detectedObjects) obj")
                    .font(.caption.monospacedDigit().bold())
                    .foregroundStyle(.white)
            }
            .padding(.horizontal, 12)
            .padding(.vertical, 7)
            .background(.black.opacity(0.6), in: Capsule())

        case .object:
            Text("Fotogrametría Guiada")
                .font(.caption.bold())
                .foregroundStyle(.white)
                .padding(.horizontal, 12)
                .padding(.vertical, 7)
                .background(.black.opacity(0.6), in: Capsule())
        }
    }

    private var guidanceBanner: some View {
        let message: String = {
            switch selectedMode {
            case .space: return spaceController.trackingMessage
            case .floorplan: return roomController.instructionText
            case .object: return ScanMode.object.shortGuidance
            }
        }()

        return Text(message)
            .font(.caption.weight(.medium))
            .foregroundStyle(.white)
            .multilineTextAlignment(.center)
            .padding(.horizontal, 16)
            .padding(.vertical, 8)
            .background(.black.opacity(0.58), in: Capsule())
            .padding(.top, 10)
            .padding(.horizontal, 20)
    }

    // MARK: - Bottom Shutter Row & Mode Strip

    private var bottomControlsStack: some View {
        VStack(spacing: 16) {
            if selectedMode == .space {
                spaceShutterRow
            } else if selectedMode == .floorplan {
                floorplanShutterRow
            }

            // 3-Mode Strip (Disabled while actively recording)
            let isBusy = spaceController.isRecording || roomController.isScanning || roomController.isProcessingRoom
            HStack(spacing: 6) {
                ForEach(ScanMode.allCases) { mode in
                    Button {
                        guard !isBusy else { return }
                        withAnimation(.easeInOut(duration: 0.2)) {
                            selectedMode = mode
                        }
                    } label: {
                        HStack(spacing: 6) {
                            Image(systemName: mode.systemImage)
                                .font(.caption)
                            Text(mode.title.uppercased())
                                .font(.caption.bold())
                        }
                        .foregroundStyle(selectedMode == mode ? .black : .white.opacity(0.82))
                        .padding(.horizontal, 14)
                        .padding(.vertical, 9)
                        .background(
                            selectedMode == mode ? Color.cyan : Color.clear,
                            in: Capsule()
                        )
                    }
                    .disabled(isBusy)
                }
            }
            .padding(5)
            .background(.black.opacity(0.72), in: Capsule())
            .padding(.bottom, 12)
        }
    }

    private var spaceShutterRow: some View {
        HStack(spacing: 18) {
            // Left Pill: Auto vs Manual Shutter
            Button {
                spaceController.shutterMode = (spaceController.shutterMode == .auto) ? .manual : .auto
            } label: {
                HStack(spacing: 5) {
                    Image(systemName: spaceController.shutterMode == .auto ? "waveform.path" : "hand.tap.fill")
                    Text(spaceController.shutterMode.rawValue)
                }
                .font(.caption.bold())
                .foregroundStyle(.white)
                .padding(.horizontal, 14)
                .padding(.vertical, 10)
                .background(.black.opacity(0.68), in: Capsule())
            }

            // Center Shutter / Manual Keyframe + Done
            if !spaceController.isRecording {
                Button {
                    spaceController.startRecording()
                } label: {
                    ZStack {
                        Circle()
                            .strokeBorder(.white, lineWidth: 4)
                            .frame(width: 74, height: 74)
                        Circle()
                            .fill(.white)
                            .frame(width: 60, height: 60)
                    }
                }
                .disabled(!spaceController.isLiDARSupported)
            } else {
                HStack(spacing: 14) {
                    if spaceController.shutterMode == .manual {
                        Button {
                            spaceController.captureManualKeyframe()
                        } label: {
                            Image(systemName: "plus.viewfinder")
                                .font(.title2.bold())
                                .foregroundStyle(.black)
                                .frame(width: 58, height: 58)
                                .background(Color.cyan, in: Circle())
                        }
                    }

                    Button {
                        spaceController.stopRecording()
                        draftScanName = "Espacio LiDAR \(Self.shortTimestamp())"
                        showSpaceProcessingSheet = true
                    } label: {
                        HStack(spacing: 6) {
                            Image(systemName: "stop.fill")
                            Text("Done")
                                .font(.headline.bold())
                        }
                        .foregroundStyle(.white)
                        .padding(.horizontal, 22)
                        .frame(height: 56)
                        .background(Color.red, in: Capsule())
                    }
                }
            }

            // Right Pill: Floorplan Toggle in Space Mode
            Button {
                spaceController.processingConfig.includeFloorplanInSpaceMode.toggle()
            } label: {
                HStack(spacing: 5) {
                    Image(systemName: "square.split.bottomrightquarter")
                    Text(spaceController.processingConfig.includeFloorplanInSpaceMode ? "Plano ON" : "Plano OFF")
                }
                .font(.caption.bold())
                .foregroundStyle(spaceController.processingConfig.includeFloorplanInSpaceMode ? .cyan : .white.opacity(0.65))
                .padding(.horizontal, 13)
                .padding(.vertical, 10)
                .background(.black.opacity(0.68), in: Capsule())
            }
        }
        .padding(.horizontal, 12)
    }

    private var floorplanShutterRow: some View {
        HStack(spacing: 20) {
            if roomController.completedRoom != nil {
                Button {
                    draftScanName = "Plano RoomPlan \(Self.shortTimestamp())"
                    showSaveRoomSheet = true
                } label: {
                    Label("Guardar en Biblioteca", systemImage: "checkmark.circle.fill")
                        .font(.headline.bold())
                        .foregroundStyle(.black)
                        .padding(.horizontal, 24)
                        .padding(.vertical, 14)
                        .background(Color.cyan, in: Capsule())
                }
            } else if roomController.isProcessingRoom {
                ProgressView("Procesando geometría BIM...")
                    .tint(.cyan)
                    .foregroundStyle(.white)
                    .padding(.horizontal, 18)
                    .padding(.vertical, 12)
                    .background(.black.opacity(0.72), in: Capsule())
            } else if !roomController.isScanning {
                Button {
                    roomController.startSession()
                } label: {
                    ZStack {
                        Circle()
                            .strokeBorder(.white, lineWidth: 4)
                            .frame(width: 74, height: 74)
                        Circle()
                            .fill(Color.cyan)
                            .frame(width: 60, height: 60)
                    }
                }
                .disabled(!roomController.isSupported)
            } else {
                Button {
                    roomController.stopSession()
                } label: {
                    HStack(spacing: 6) {
                        Image(systemName: "checkmark")
                        Text("Finalizar Plano")
                            .font(.headline.bold())
                    }
                    .foregroundStyle(.white)
                    .padding(.horizontal, 24)
                    .frame(height: 56)
                    .background(Color.green, in: Capsule())
                }
            }
        }
    }

    // MARK: - Space Processing Options Sheet (Default / Dense / Custom Voxel + Depth Range + Simplification)

    private var spaceProcessingSheet: some View {
        NavigationStack {
            Form {
                Section("Identificación del Proyecto") {
                    TextField("Nombre del escaneo", text: $draftScanName)
                    Picker("Carpeta", selection: $selectedFolder) {
                        ForEach(store.folders, id: \.self) { folder in
                            Text(folder).tag(folder)
                        }
                    }
                }

                Section("Nivel de Detalle") {
                    ForEach(ProcessingPreset.allCases) { preset in
                        Button {
                            spaceController.processingConfig.preset = preset
                        } label: {
                            HStack(alignment: .top, spacing: 12) {
                                Image(systemName: spaceController.processingConfig.preset == preset ? "largecircle.fill.circle" : "circle")
                                    .foregroundStyle(.cyan)
                                    .padding(.top, 2)
                                VStack(alignment: .leading, spacing: 3) {
                                    Text(preset.rawValue)
                                        .font(.headline)
                                        .foregroundStyle(.primary)
                                    Text(preset.subtitle)
                                        .font(.caption)
                                        .foregroundStyle(.secondary)
                                }
                            }
                        }
                    }
                }

                if spaceController.processingConfig.preset == .custom {
                    Section("Parámetros Avanzados (Custom)") {
                        VStack(alignment: .leading) {
                            HStack {
                                Text("Rango Profundidad LiDAR")
                                Spacer()
                                Text(String(format: "%.1f m", spaceController.processingConfig.maxDepthRangeMeters))
                                    .foregroundStyle(.cyan)
                                    .monospacedDigit()
                            }
                            Slider(value: $spaceController.processingConfig.maxDepthRangeMeters, in: 0.5...5.0, step: 0.1)
                        }

                        VStack(alignment: .leading) {
                            HStack {
                                Text("Tamaño de Voxel")
                                Spacer()
                                Text(String(format: "%.0f mm", spaceController.processingConfig.voxelSizeMM))
                                    .foregroundStyle(.cyan)
                                    .monospacedDigit()
                            }
                            Slider(value: $spaceController.processingConfig.voxelSizeMM, in: 5...50, step: 1)
                        }

                        VStack(alignment: .leading) {
                            HStack {
                                Text("Simplificación de Malla")
                                Spacer()
                                Text(String(format: "%.0f%%", spaceController.processingConfig.simplificationPercent))
                                    .foregroundStyle(.cyan)
                                    .monospacedDigit()
                            }
                            Slider(value: $spaceController.processingConfig.simplificationPercent, in: 0...80, step: 5)
                        }
                    }
                }

                Section("Salidas Simultáneas") {
                    Toggle("Generar Plano 2D/BIM estimado", isOn: $spaceController.processingConfig.includeFloorplanInSpaceMode)
                }
            }
            .navigationTitle("Procesar Escaneo Space")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Descartar") {
                        showSpaceProcessingSheet = false
                    }
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button {
                        processAndSaveSpaceScan()
                    } label: {
                        if isSaving {
                            ProgressView()
                        } else {
                            Text("Procesar").bold()
                        }
                    }
                    .disabled(isSaving)
                }
            }
        }
        .presentationDetents([.medium, .large])
    }

    private var roomSaveSheet: some View {
        NavigationStack {
            Form {
                Section("Guardar Levantamiento RoomPlan") {
                    TextField("Nombre del recinto", text: $draftScanName)
                    Picker("Carpeta", selection: $selectedFolder) {
                        ForEach(store.folders, id: \.self) { f in
                            Text(f).tag(f)
                        }
                    }
                }
                Section("Resumen Detectado") {
                    LabeledContent("Muros", value: "\(roomController.detectedWalls)")
                    LabeledContent("Puertas y Ventanas", value: "\(roomController.detectedOpenings)")
                    LabeledContent("Mobiliario Fijo", value: "\(roomController.detectedObjects)")
                }
            }
            .navigationTitle("Guardar Floorplan")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Cancelar") { showSaveRoomSheet = false }
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button("Guardar") {
                        saveFloorplanRoomScan()
                    }
                    .bold()
                }
            }
        }
        .presentationDetents([.medium])
    }

    private var captureTipsSheet: some View {
        NavigationStack {
            List {
                Section("Guía rápida · Modo \(selectedMode.title)") {
                    ForEach(selectedMode.preparationTips, id: \.self) { tip in
                        Label(tip, systemImage: "checkmark.circle.fill")
                            .font(.subheadline)
                    }
                }
            }
            .navigationTitle("Consejos de Escaneo")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button("Entendido") { showTipsSheet = false }
                }
            }
        }
        .presentationDetents([.medium])
    }

    private func hardwareRequirementPlaceholder(title: String, detail: String) -> some View {
        VStack(spacing: 16) {
            Image(systemName: "sensor.tag.radiowaves.forward.fill")
                .font(.system(size: 52))
                .foregroundStyle(.cyan)
            Text(title)
                .font(.title3.bold())
                .foregroundStyle(.white)
            Text(detail)
                .font(.subheadline)
                .foregroundStyle(.secondary)
                .multilineTextAlignment(.center)
                .padding(.horizontal, 36)
        }
    }

    // MARK: - Save Handlers

    private func processAndSaveSpaceScan() {
        isSaving = true
        let finalName = draftScanName.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            ? "Espacio LiDAR"
            : draftScanName

        let result = spaceController.finalizeCapture(roomName: finalName)
        do {
            let created = try store.saveNewScan(
                name: finalName,
                mode: .space,
                folderName: selectedFolder,
                processingConfig: spaceController.processingConfig,
                mesh: result.mesh,
                pointCloud: result.cloud,
                architecturalPlan: result.plan
            )
            isSaving = false
            showSpaceProcessingSheet = false
            dismiss()
            onProjectCreated(created)
        } catch {
            isSaving = false
            errorAlertMessage = error.localizedDescription
        }
    }

    private func saveFloorplanRoomScan() {
        let finalName = draftScanName.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            ? "Plano Arquitectónico"
            : draftScanName
        do {
            let exported = try roomController.exportCapturedArtifacts(roomName: finalName)
            let mesh = exported.plan.buildParametricMesh()
            let cloud = ScannedPointCloudPayload.fromMesh(mesh)

            let created = try store.saveNewScan(
                name: finalName,
                mode: .floorplan,
                folderName: selectedFolder,
                mesh: mesh,
                pointCloud: cloud,
                architecturalPlan: exported.plan,
                existingUSDZSourceURL: exported.usdzURL,
                nativeRoomPlanJSONData: exported.rawJSON
            )
            showSaveRoomSheet = false
            dismiss()
            onProjectCreated(created)
        } catch {
            errorAlertMessage = error.localizedDescription
        }
    }

    private func saveReconstructedObject(usdzURL: URL, photoCount: Int) {
        let extractedMesh = MeshAndPointCloudExporter.extractMeshFromUSDZ(url: usdzURL)
        let cloud = extractedMesh.map { ScannedPointCloudPayload.fromMesh($0) }
        do {
            let created = try store.saveNewScan(
                name: "Objeto 3D \(Self.shortTimestamp())",
                mode: .object,
                folderName: "Objetos 3D",
                mesh: extractedMesh,
                pointCloud: cloud,
                existingUSDZSourceURL: usdzURL,
                photoCount: photoCount
            )
            dismiss()
            onProjectCreated(created)
        } catch {
            errorAlertMessage = error.localizedDescription
        }
    }

    private static func shortTimestamp() -> String {
        let f = DateFormatter()
        f.dateFormat = "dd MMM HH:mm"
        return f.string(from: Date())
    }
}
