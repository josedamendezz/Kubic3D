import SwiftUI

@main
struct Kubic3DApp: App {
    @StateObject private var projectStore = ProjectStore()

    var body: some Scene {
        WindowGroup {
            LibraryView()
                .environmentObject(projectStore)
                .preferredColorScheme(.dark)
        }
    }
}
