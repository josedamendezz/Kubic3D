import SwiftUI
import UIKit

// MARK: - iOS Share Sheet Wrapper

struct ActivityShareSheet: UIViewControllerRepresentable {
    let items: [Any]

    func makeUIViewController(context: Context) -> UIActivityViewController {
        UIActivityViewController(activityItems: items, applicationActivities: nil)
    }

    func updateUIViewController(_ uiViewController: UIActivityViewController, context: Context) {}
}

// MARK: - Categorized Export Center

struct ExportSheetView: View {
    @Environment(\.dismiss) private var dismiss
    @EnvironmentObject private var store: ProjectStore

    let project: ScanProject
    let activeMesh: ScannedMeshPayload?
    let activeCloud: ScannedPointCloudPayload?
    let activePlan: ArchitecturalPlanData?

    @State private var isExporting = false
    @State private var exportedURLs: [URL] = []
    @State private var showShareSheet = false
    @State private var errorMessage: String?

    var body: some View {
        NavigationStack {
            List {
                Section {
                    HStack(alignment: .top, spacing: 12) {
                        Image(systemName: "externaldrive.fill.badge.checkmark")
                            .font(.title2)
                            .foregroundStyle(.cyan)
                        VStack(alignment: .leading, spacing: 4) {
                            Text("Almacenamiento local")
                                .font(.subheadline.bold())
                            Text("Cada archivo exportado se comparte al instante y también queda guardado en Archivos > En mi iPhone > Kubic 3D > Exports.")
                                .font(.caption)
                                .foregroundStyle(.secondary)
                        }
                    }
                    .padding(.vertical, 4)
                }

                ForEach(ExportFormatOption.Category.allCases, id: \.rawValue) { category in
                    let options = ExportFormatOption.allCases.filter { $0.category == category }
                    Section(category.rawValue) {
                        ForEach(options) { option in
                            let enabled = isFormatAvailable(option)
                            Button {
                                runExport(option)
                            } label: {
                                HStack(spacing: 12) {
                                    Image(systemName: option.iconName)
                                        .font(.title3)
                                        .foregroundStyle(enabled ? .cyan : .secondary)
                                        .frame(width: 28)

                                    VStack(alignment: .leading, spacing: 3) {
                                        HStack {
                                            Text(option.rawValue)
                                                .font(.subheadline.bold())
                                                .foregroundStyle(enabled ? .primary : .secondary)
                                            Text(".\(option.fileExtension.uppercased())")
                                                .font(.caption2.bold())
                                                .padding(.horizontal, 6)
                                                .padding(.vertical, 2)
                                                .background(Color.cyan.opacity(enabled ? 0.2 : 0.07), in: Capsule())
                                                .foregroundStyle(enabled ? .cyan : .secondary)
                                        }
                                        Text(option.subtitle)
                                            .font(.caption)
                                            .foregroundStyle(.secondary)
                                    }

                                    Spacer()

                                    Image(systemName: "square.and.arrow.up")
                                        .font(.subheadline)
                                        .foregroundStyle(enabled ? .cyan : .secondary.opacity(0.4))
                                }
                                .padding(.vertical, 2)
                            }
                            .disabled(!enabled || isExporting)
                        }
                    }
                }
            }
            .navigationTitle("Exportar Modelo")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button("Cerrar") { dismiss() }
                }
            }
            .overlay {
                if isExporting {
                    ZStack {
                        Color.black.opacity(0.45).ignoresSafeArea()
                        ProgressView("Generando archivo...")
                            .padding(20)
                            .background(.ultraThinMaterial, in: RoundedRectangle(cornerRadius: 16))
                    }
                }
            }
            .sheet(isPresented: $showShareSheet) {
                ActivityShareSheet(items: exportedURLs)
            }
            .alert("Error de Exportación", isPresented: Binding(
                get: { errorMessage != nil },
                set: { if !$0 { errorMessage = nil } }
            )) {
                Button("Aceptar", role: .cancel) { errorMessage = nil }
            } message: {
                Text(errorMessage ?? "")
            }
        }
    }

    private func isFormatAvailable(_ option: ExportFormatOption) -> Bool {
        let hasMesh = (activeMesh != nil && !(activeMesh!.isEmpty))
        let hasUSDZ = (store.usdzURL(for: project) != nil)
        let hasCloud = (activeCloud != nil && !(activeCloud!.isEmpty)) || hasMesh
        let hasPlan = (activePlan != nil)

        switch option {
        case .obj, .dae, .stl:
            return hasMesh
        case .usdz:
            return hasUSDZ || hasMesh
        case .ply, .las, .xyz, .pts:
            return hasCloud
        case .ifc, .skpRuby, .svgPlan, .jsonBIM:
            return hasPlan
        case .dxf, .pdfReport, .csvTakeoff:
            return hasPlan || hasMesh
        }
    }

    private func runExport(_ option: ExportFormatOption) {
        isExporting = true
        let outDir = store.exportsRootDirectory
        try? FileManager.default.createDirectory(at: outDir, withIntermediateDirectories: true)

        let scale = project.scaleFactor
        let rot = project.rotationDegrees.simd
        let crop = project.cropBounds.isEnabled ? project.cropBounds : nil

        // Apply non-destructive crop, rotation & scale calibration into the exported geometry
        let exportMesh = activeMesh?.processed(
            voxelSizeMeters: nil,
            simplificationRatio: 0,
            crop: crop,
            scaleFactor: scale,
            rotationDegrees: rot
        )
        let fallbackCloud: ScannedPointCloudPayload? = {
            if let pc = activeCloud, !pc.isEmpty {
                return pc.processed(voxelSizeMeters: nil, crop: crop, scaleFactor: scale, rotationDegrees: rot)
            }
            if let m = exportMesh, !m.isEmpty {
                return ScannedPointCloudPayload.fromMesh(m)
            }
            return nil
        }()

        do {
            var urls: [URL] = []
            switch option {
            case .obj:
                guard let m = exportMesh else { throw missingError("Malla 3D") }
                urls = try MeshAndPointCloudExporter.exportOBJ(mesh: m, baseName: project.name, directory: outDir)

            case .dae:
                guard let m = exportMesh else { throw missingError("Malla 3D") }
                urls = [try MeshAndPointCloudExporter.exportCOLLADA(mesh: m, baseName: project.name, directory: outDir)]

            case .stl:
                guard let m = exportMesh else { throw missingError("Malla 3D") }
                urls = [try MeshAndPointCloudExporter.exportSTL(mesh: m, baseName: project.name, directory: outDir)]

            case .usdz:
                let existing = (crop == nil && scale == 1.0 && rot == .zero) ? store.usdzURL(for: project) : nil
                urls = [try MeshAndPointCloudExporter.exportUSDZ(existingUSDZ: existing, mesh: exportMesh, baseName: project.name, directory: outDir)]

            case .ply:
                guard let c = fallbackCloud else { throw missingError("Nube de puntos") }
                urls = [try MeshAndPointCloudExporter.exportPLY(cloud: c, baseName: project.name, directory: outDir)]

            case .las:
                guard let c = fallbackCloud else { throw missingError("Nube de puntos") }
                urls = [try MeshAndPointCloudExporter.exportLAS12(cloud: c, baseName: project.name, directory: outDir)]

            case .xyz:
                guard let c = fallbackCloud else { throw missingError("Nube de puntos") }
                urls = [try MeshAndPointCloudExporter.exportXYZ(cloud: c, baseName: project.name, directory: outDir, asPTS: false)]

            case .pts:
                guard let c = fallbackCloud else { throw missingError("Nube de puntos") }
                urls = [try MeshAndPointCloudExporter.exportXYZ(cloud: c, baseName: project.name, directory: outDir, asPTS: true)]

            case .dxf:
                urls = [try ArchitecturalExporter.exportDXF(
                    plan: activePlan, mesh: exportMesh,
                    measurements: project.measurements,
                    scale: scale, baseName: project.name, directory: outDir
                )]

            case .ifc:
                guard let plan = activePlan else { throw missingError("Plano arquitectónico RoomPlan") }
                urls = [try ArchitecturalExporter.exportIFC(plan: plan, scale: scale, baseName: project.name, directory: outDir)]

            case .skpRuby:
                guard let plan = activePlan else { throw missingError("Plano arquitectónico RoomPlan") }
                urls = [try ArchitecturalExporter.exportSketchUpRubyScript(plan: plan, scale: scale, baseName: project.name, directory: outDir)]

            case .pdfReport:
                urls = [try ArchitecturalExporter.exportPDFReport(project: project, plan: activePlan, directory: outDir)]

            case .svgPlan:
                guard let plan = activePlan else { throw missingError("Plano 2D") }
                urls = [try ArchitecturalExporter.exportSVG(plan: plan, scale: scale, baseName: project.name, directory: outDir)]

            case .csvTakeoff:
                urls = [try ArchitecturalExporter.exportCSV(project: project, plan: activePlan, directory: outDir)]

            case .jsonBIM:
                guard let plan = activePlan else { throw missingError("Esquema RoomPlan JSON") }
                urls = [try ArchitecturalExporter.exportJSON(plan: plan, baseName: project.name, directory: outDir)]
            }

            isExporting = false
            exportedURLs = urls
            showShareSheet = true
        } catch {
            isExporting = false
            errorMessage = error.localizedDescription
        }
    }

    private func missingError(_ item: String) -> NSError {
        NSError(domain: "Kubic3D", code: 199, userInfo: [NSLocalizedDescriptionKey: "\(item) no disponible en este proyecto."])
    }
}
