import SwiftUI

// MARK: - Home & Library Screen
// Features: Workspace/Folder Switcher · Search & Filter · Quick-Start Card · Grid/List · Recently Deleted · Floating Camera Button

struct LibraryView: View {
    @EnvironmentObject private var store: ProjectStore

    @State private var searchText: String = ""
    @State private var selectedFolderFilter: String = "Todas"
    @State private var selectedModeFilter: ScanMode? = nil
    @State private var useCompactListView: Bool = false
    @State private var showQuickStartCard: Bool = true
    @State private var showTrashSheet: Bool = false
    @State private var showNewFolderAlert: Bool = false
    @State private var draftFolderName: String = ""

    // Capture Window & Navigation
    @State private var activeCaptureModeToLaunch: ScanMode? = nil
    @State private var navigatedProject: ScanProject? = nil

    private let gridColumns = [
        GridItem(.adaptive(minimum: 162), spacing: 14)
    ]

    private var filteredProjects: [ScanProject] {
        store.activeProjects.filter { proj in
            let matchesSearch = searchText.isEmpty || proj.name.localizedCaseInsensitiveContains(searchText)
            let matchesFolder = (selectedFolderFilter == "Todas") || (proj.folderName == selectedFolderFilter)
            let matchesMode = (selectedModeFilter == nil) || (proj.mode == selectedModeFilter)
            return matchesSearch && matchesFolder && matchesMode
        }
    }

    var body: some View {
        NavigationStack {
            ZStack(alignment: .bottom) {
                ScrollView {
                    VStack(alignment: .leading, spacing: 18) {
                        folderAndModeFilterStrip

                        if showQuickStartCard {
                            quickStartCard
                        }

                        if filteredProjects.isEmpty {
                            emptyLibraryPlaceholder
                        } else if useCompactListView {
                            compactProjectList
                        } else {
                            projectThumbnailGrid
                        }
                    }
                    .padding(.horizontal, 16)
                    .padding(.top, 8)
                    .padding(.bottom, 108)
                }

                // Floating Camera CTA Button
                floatingCameraButton
                    .padding(.bottom, 18)
            }
            .navigationTitle("Kubic 3D")
            .searchable(text: $searchText, prompt: "Buscar capturas, habitaciones u objetos")
            .toolbar {
                ToolbarItem(placement: .topBarLeading) {
                    Menu {
                        Button {
                            selectedFolderFilter = "Todas"
                        } label: {
                            Label("Todas las carpetas", systemImage: selectedFolderFilter == "Todas" ? "checkmark" : "folder")
                        }
                        Divider()
                        ForEach(store.folders, id: \.self) { folder in
                            Button {
                                selectedFolderFilter = folder
                            } label: {
                                Label(folder, systemImage: selectedFolderFilter == folder ? "checkmark" : "folder.fill")
                            }
                        }
                    } label: {
                        HStack(spacing: 4) {
                            Image(systemName: "folder.fill")
                            Text(selectedFolderFilter)
                                .font(.subheadline.bold())
                            Image(systemName: "chevron.down")
                                .font(.caption2)
                        }
                        .foregroundStyle(.cyan)
                    }
                }

                ToolbarItemGroup(placement: .topBarTrailing) {
                    // '+' New Menu
                    Menu {
                        Button {
                            draftFolderName = ""
                            showNewFolderAlert = true
                        } label: {
                            Label("Nueva Carpeta", systemImage: "folder.badge.plus")
                        }

                        Button {
                            if let sample = try? store.createSampleArchitecturalProject() {
                                navigatedProject = sample
                            }
                        } label: {
                            Label("Crear Estudio Demo (3D + BIM)", systemImage: "sparkles.rectangle.stack.fill")
                        }
                    } label: {
                        Image(systemName: "plus.circle.fill")
                            .font(.title3)
                    }

                    // '...' View Options & Recently Deleted
                    Menu {
                        Button {
                            withAnimation {
                                useCompactListView.toggle()
                            }
                        } label: {
                            Label(
                                useCompactListView ? "Vista de Cuadrícula" : "Vista de Lista",
                                systemImage: useCompactListView ? "square.grid.2x2" : "list.bullet"
                            )
                        }

                        if !showQuickStartCard {
                            Button {
                                withAnimation { showQuickStartCard = true }
                            } label: {
                                Label("Mostrar Tarjeta de Inicio", systemImage: "lightbulb")
                            }
                        }

                        Divider()

                        Button {
                            showTrashSheet = true
                        } label: {
                            Label("Eliminados Recientemente (\(store.recentlyDeletedProjects.count))", systemImage: "trash")
                        }
                    } label: {
                        Image(systemName: "ellipsis.circle")
                            .font(.title3)
                    }
                }
            }
            .navigationDestination(item: $navigatedProject) { proj in
                CaptureEditorView(project: proj)
            }
            .fullScreenCover(item: $activeCaptureModeToLaunch) { initialMode in
                CaptureContainerView(selectedMode: initialMode) { createdProject in
                    DispatchQueue.main.asyncAfter(deadline: .now() + 0.3) {
                        navigatedProject = createdProject
                    }
                }
                .environmentObject(store)
            }
            .sheet(isPresented: $showTrashSheet) {
                recentlyDeletedSheet
            }
            .alert("Nueva Carpeta", isPresented: $showNewFolderAlert) {
                TextField("Nombre de carpeta (ej. Obra Norte)", text: $draftFolderName)
                Button("Cancelar", role: .cancel) {}
                Button("Crear") {
                    store.addFolder(draftFolderName)
                }
            }
        }
    }

    // MARK: - Mode Chips Strip

    private var folderAndModeFilterStrip: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 8) {
                filterChip(title: "Todos (\(store.activeProjects.count))", isSelected: selectedModeFilter == nil) {
                    selectedModeFilter = nil
                }
                ForEach(ScanMode.allCases) { mode in
                    filterChip(title: mode.title, icon: mode.systemImage, isSelected: selectedModeFilter == mode) {
                        selectedModeFilter = (selectedModeFilter == mode) ? nil : mode
                    }
                }
            }
        }
    }

    private func filterChip(title: String, icon: String? = nil, isSelected: Bool, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            HStack(spacing: 5) {
                if let icon = icon {
                    Image(systemName: icon)
                        .font(.caption)
                }
                Text(title)
                    .font(.caption.bold())
            }
            .foregroundStyle(isSelected ? .black : .primary)
            .padding(.horizontal, 13)
            .padding(.vertical, 8)
            .background(isSelected ? Color.cyan : Color(UIColor.secondarySystemBackground), in: Capsule())
        }
    }

    // MARK: - Quick-Start Card

    private var quickStartCard: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack {
                VStack(alignment: .leading, spacing: 2) {
                    Text("¿Qué deseas capturar hoy?")
                        .font(.headline)
                    Text("Elige un modo de escaneo 3D o genera un modelo demo para probar herramientas y exportaciones.")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
                Spacer()
                Button {
                    withAnimation { showQuickStartCard = false }
                } label: {
                    Image(systemName: "xmark.circle.fill")
                        .foregroundStyle(.secondary)
                }
            }

            HStack(spacing: 10) {
                quickModeButton(mode: .space, subtitle: "Malla + Nube RGB")
                quickModeButton(mode: .floorplan, subtitle: "Plano + BIM IFC")
                quickModeButton(mode: .object, subtitle: "Fotogrametría")
            }
        }
        .padding(14)
        .background(Color(UIColor.secondarySystemBackground), in: RoundedRectangle(cornerRadius: 18))
    }

    private func quickModeButton(mode: ScanMode, subtitle: String) -> some View {
        Button {
            activeCaptureModeToLaunch = mode
        } label: {
            VStack(alignment: .leading, spacing: 6) {
                Image(systemName: mode.systemImage)
                    .font(.title3)
                    .foregroundStyle(.cyan)
                Text(mode.title)
                    .font(.subheadline.bold())
                    .foregroundStyle(.primary)
                Text(subtitle)
                    .font(.system(size: 10))
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(10)
            .background(Color(UIColor.tertiarySystemBackground), in: RoundedRectangle(cornerRadius: 12))
        }
    }

    // MARK: - Project Grid & List

    private var projectThumbnailGrid: some View {
        LazyVGrid(columns: gridColumns, spacing: 14) {
            ForEach(filteredProjects) { project in
                Button {
                    navigatedProject = project
                } label: {
                    VStack(alignment: .leading, spacing: 10) {
                        ZStack(alignment: .topLeading) {
                            RoundedRectangle(cornerRadius: 14)
                                .fill(
                                    LinearGradient(
                                        colors: [Color(red: 0.10, green: 0.16, blue: 0.26), Color(red: 0.06, green: 0.09, blue: 0.15)],
                                        startPoint: .topLeading,
                                        endPoint: .bottomTrailing
                                    )
                                )
                                .frame(height: 118)

                            Image(systemName: project.mode.systemImage)
                                .font(.system(size: 38, weight: .light))
                                .foregroundStyle(.cyan.opacity(0.65))
                                .frame(maxWidth: .infinity, maxHeight: .infinity)

                            Text(project.mode.badgeTitle)
                                .font(.system(size: 9, weight: .heavy))
                                .padding(.horizontal, 8)
                                .padding(.vertical, 4)
                                .background(.black.opacity(0.65), in: Capsule())
                                .foregroundStyle(.cyan)
                                .padding(8)
                        }

                        HStack(alignment: .top) {
                            VStack(alignment: .leading, spacing: 3) {
                                Text(project.name)
                                    .font(.subheadline.bold())
                                    .foregroundStyle(.primary)
                                    .lineLimit(1)
                                Text(project.statsSummary)
                                    .font(.caption2)
                                    .foregroundStyle(.secondary)
                                    .lineLimit(1)
                            }
                            Spacer(minLength: 4)
                            projectContextMenu(for: project)
                        }
                    }
                    .padding(10)
                    .background(Color(UIColor.secondarySystemBackground), in: RoundedRectangle(cornerRadius: 18))
                }
                .buttonStyle(.plain)
            }
        }
    }

    private var compactProjectList: some View {
        VStack(spacing: 10) {
            ForEach(filteredProjects) { project in
                HStack(spacing: 12) {
                    Button {
                        navigatedProject = project
                    } label: {
                        HStack(spacing: 12) {
                            Image(systemName: project.mode.systemImage)
                                .font(.title3)
                                .foregroundStyle(.cyan)
                                .frame(width: 44, height: 44)
                                .background(Color.cyan.opacity(0.14), in: RoundedRectangle(cornerRadius: 10))

                            VStack(alignment: .leading, spacing: 3) {
                                Text(project.name)
                                    .font(.subheadline.bold())
                                    .foregroundStyle(.primary)
                                Text("\(project.mode.badgeTitle) · \(project.statsSummary)")
                                    .font(.caption)
                                    .foregroundStyle(.secondary)
                            }
                            Spacer()
                        }
                    }
                    .buttonStyle(.plain)

                    projectContextMenu(for: project)
                }
                .padding(12)
                .background(Color(UIColor.secondarySystemBackground), in: RoundedRectangle(cornerRadius: 14))
            }
        }
    }

    private func projectContextMenu(for project: ScanProject) -> some View {
        Menu {
            Button {
                navigatedProject = project
            } label: {
                Label("Abrir en Editor 3D", systemImage: "cube")
            }

            Button {
                store.duplicateProject(project)
            } label: {
                Label("Duplicar", systemImage: "plus.square.on.square")
            }

            Menu("Mover a Carpeta") {
                ForEach(store.folders, id: \.self) { folder in
                    Button(folder) {
                        store.moveProject(id: project.id, toFolder: folder)
                    }
                }
            }

            Divider()

            Button(role: .destructive) {
                store.moveToTrash(id: project.id)
            } label: {
                Label("Eliminar", systemImage: "trash")
            }
        } label: {
            Image(systemName: "ellipsis")
                .font(.subheadline.bold())
                .foregroundStyle(.secondary)
                .frame(width: 28, height: 28)
        }
    }

    private var emptyLibraryPlaceholder: some View {
        VStack(spacing: 14) {
            Image(systemName: "cube.transparent")
                .font(.system(size: 54, weight: .thin))
                .foregroundStyle(.cyan)

            Text("Tu Biblioteca 3D está vacía")
                .font(.title3.bold())

            Text("Toca el botón de cámara para escanear un espacio con LiDAR, levantar un plano RoomPlan o capturar un objeto por fotos.")
                .font(.subheadline)
                .foregroundStyle(.secondary)
                .multilineTextAlignment(.center)
                .padding(.horizontal, 20)

            Button {
                if let demo = try? store.createSampleArchitecturalProject() {
                    navigatedProject = demo
                }
            } label: {
                Label("Cargar Estudio Arquitectónico Demo", systemImage: "wand.and.stars")
                    .font(.subheadline.bold())
                    .padding(.horizontal, 18)
                    .padding(.vertical, 10)
            }
            .buttonStyle(.bordered)
            .tint(.cyan)
        }
        .frame(maxWidth: .infinity)
        .padding(.vertical, 44)
    }

    // MARK: - Floating Camera CTA

    private var floatingCameraButton: some View {
        Button {
            activeCaptureModeToLaunch = selectedModeFilter ?? .space
        } label: {
            HStack(spacing: 10) {
                Image(systemName: "camera.fill")
                    .font(.headline)
                Text("Nuevo Escaneo 3D")
                    .font(.headline.bold())
            }
            .foregroundStyle(.black)
            .padding(.horizontal, 26)
            .padding(.vertical, 16)
            .background(Color.cyan, in: Capsule())
            .shadow(color: .cyan.opacity(0.35), radius: 14, y: 5)
        }
    }

    // MARK: - Recently Deleted Sheet

    private var recentlyDeletedSheet: some View {
        NavigationStack {
            List {
                if store.recentlyDeletedProjects.isEmpty {
                    Text("No hay capturas en la papelera.")
                        .foregroundStyle(.secondary)
                } else {
                    ForEach(store.recentlyDeletedProjects) { item in
                        HStack {
                            VStack(alignment: .leading) {
                                Text(item.name).font(.headline)
                                Text(item.statsSummary).font(.caption).foregroundStyle(.secondary)
                            }
                            Spacer()
                            Button("Restaurar") {
                                store.restoreFromTrash(id: item.id)
                            }
                            .buttonStyle(.bordered)
                            .tint(.cyan)

                            Button(role: .destructive) {
                                store.permanentlyDelete(id: item.id)
                            } label: {
                                Image(systemName: "trash.slash.fill")
                            }
                            .buttonStyle(.bordered)
                        }
                    }
                }
            }
            .navigationTitle("Eliminados Recientemente")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button("Listo") { showTrashSheet = false }
                }
            }
        }
    }
}

extension ScanProject: Hashable {
    func hash(into hasher: inout Hasher) {
        hasher.combine(id)
    }
}
