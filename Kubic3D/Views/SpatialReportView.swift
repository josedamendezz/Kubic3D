import SwiftUI

// MARK: - Spatial Report Sheet (Quantitative Room & Element Analytics)

struct SpatialReportView: View {
    @Environment(\.dismiss) private var dismiss
    @EnvironmentObject private var store: ProjectStore

    let project: ScanProject
    let plan: ArchitecturalPlanData?

    @State private var shareItems: [URL] = []
    @State private var showShare = false

    var body: some View {
        NavigationStack {
            List {
                if let plan = plan {
                    let s = project.scaleFactor
                    Section("Resumen Arquitectónico · \(plan.roomName)") {
                        LabeledContent("Área de Piso Estimada", value: String(format: "%.2f m² (%.1f ft²)", plan.estimatedFloorAreaSqM(scale: s), plan.estimatedFloorAreaSqFt(scale: s)))
                        LabeledContent("Perímetro Total", value: String(format: "%.2f m", plan.totalPerimeterMeters(scale: s)))
                        LabeledContent("Altura Promedio de Techo", value: String(format: "%.2f m", plan.averageCeilingHeightMeters(scale: s)))
                        LabeledContent("Volumen Interior", value: String(format: "%.2f m³", plan.estimatedVolumeCubicM(scale: s)))
                        LabeledContent("Superficie Bruta de Muros", value: String(format: "%.2f m²", plan.grossWallAreaSqM(scale: s)))
                        LabeledContent("Área de Vanos (Puertas/Ventanas)", value: String(format: "%.2f m²", plan.openingsAreaSqM(scale: s)))
                        LabeledContent("Superficie Neta de Muros", value: String(format: "%.2f m²", plan.netWallAreaSqM(scale: s)))
                    }

                    if !plan.walls.isEmpty {
                        Section("Muros Detectados (\(plan.walls.count))") {
                            ForEach(plan.walls) { w in
                                HStack {
                                    Text(w.label)
                                    Spacer()
                                    Text(String(format: "%.2f × %.2f m", w.dimensions.x * s, w.dimensions.y * s))
                                        .font(.caption.monospacedDigit())
                                        .foregroundStyle(.secondary)
                                }
                            }
                        }
                    }

                    let openings = plan.doors + plan.windows + plan.openings
                    if !openings.isEmpty {
                        Section("Puertas, Ventanas y Vanos (\(openings.count))") {
                            ForEach(openings) { op in
                                HStack {
                                    Text(op.label)
                                    Spacer()
                                    Text(String(format: "%.2f × %.2f m", op.dimensions.x * s, op.dimensions.y * s))
                                        .font(.caption.monospacedDigit())
                                        .foregroundStyle(.secondary)
                                }
                            }
                        }
                    }

                    if !plan.objects.isEmpty {
                        Section("Mobiliario y Equipamiento (\(plan.objects.count))") {
                            ForEach(plan.objects) { obj in
                                HStack {
                                    Text(obj.label)
                                    Spacer()
                                    Text(String(format: "%.2f × %.2f × %.2f m", obj.dimensions.x * s, obj.dimensions.z * s, obj.dimensions.y * s))
                                        .font(.caption.monospacedDigit())
                                        .foregroundStyle(.secondary)
                                }
                            }
                        }
                    }
                } else {
                    Section("Métricas Geométricas 3D") {
                        LabeledContent("Modo de Captura", value: project.mode.badgeTitle)
                        LabeledContent("Vértices", value: "\(project.vertexCount)")
                        LabeledContent("Caras Triangulares", value: "\(project.faceCount)")
                        LabeledContent("Puntos LiDAR / RGB", value: "\(project.pointCloudCount)")
                        LabeledContent("Factor de Escala", value: String(format: "%.4fx", project.scaleFactor))
                    }
                }

                if !project.measurements.isEmpty {
                    Section("Mediciones Tomadas con Regla 3D (\(project.measurements.count))") {
                        ForEach(project.measurements) { m in
                            HStack {
                                Text(m.label)
                                Spacer()
                                Text("\(m.formattedMetric(scaleFactor: project.scaleFactor)) · \(m.formattedImperial(scaleFactor: project.scaleFactor))")
                                    .font(.caption.monospacedDigit().bold())
                                    .foregroundStyle(.cyan)
                            }
                        }
                    }
                }

                Section("Exportar Reporte") {
                    Button {
                        if let pdf = try? ArchitecturalExporter.exportPDFReport(
                            project: project, plan: plan, directory: store.exportsRootDirectory
                        ) {
                            shareItems = [pdf]
                            showShare = true
                        }
                    } label: {
                        Label("Exportar Reporte Espacial en PDF (A4)", systemImage: "doc.richtext.fill")
                    }

                    Button {
                        if let csv = try? ArchitecturalExporter.exportCSV(
                            project: project, plan: plan, directory: store.exportsRootDirectory
                        ) {
                            shareItems = [csv]
                            showShare = true
                        }
                    } label: {
                        Label("Exportar Tabla de Cómputos en CSV (Excel)", systemImage: "tablecells.fill")
                    }
                }
            }
            .navigationTitle("Spatial Report")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button("Cerrar") { dismiss() }
                }
            }
            .sheet(isPresented: $showShare) {
                ActivityShareSheet(items: shareItems)
            }
        }
    }
}
