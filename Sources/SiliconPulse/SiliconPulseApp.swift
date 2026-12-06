import SwiftUI
import AppKit

@main
struct SiliconPulseApp: App {
    init() {
        if CommandLine.arguments.contains("--diagnose") {
            if let url = Diagnostics.run() { print("Diagnostika uložena: \(url.path)") } else { print("Diagnostiku se nepodařilo uložit.") }
            exit(0)
        }
        // Aby se aplikace chovala normálně i při spuštění přímo z terminálu.
        NSApplication.shared.setActivationPolicy(.regular)
        NSApplication.shared.activate(ignoringOtherApps: true)
        // Ladicí snímek nezávislý na okně (funguje i při uspaném displeji).
        Task { @MainActor in await Snapshot.runIfRequested() }
    }

    var body: some Scene {
        WindowGroup("SiliconPulse") {
            DashboardView()
        }
        .windowStyle(.hiddenTitleBar)
        .defaultSize(width: 1040, height: 900)
    }
}
