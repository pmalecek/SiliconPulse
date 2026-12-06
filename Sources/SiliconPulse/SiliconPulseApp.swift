import SwiftUI
import AppKit

@main
struct SiliconPulseApp: App {
    @NSApplicationDelegateAdaptor(AppDelegate.self) private var appDelegate
    private let monitor = SystemMonitor.shared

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
        if CommandLine.arguments.contains("--update-now") {
            // Ladění: okamžitě zkontroluje a nainstaluje aktualizaci, průběh vypisuje do terminálu.
            Task { @MainActor in
                let u = Updater.shared
                await u.check()
                print("Kontrola: \(u.state)")
                if case .available(let r) = u.state { await u.install(r) }
                print("Instalace: \(u.state)")
                exit(1)
            }
        } else if !CommandLine.arguments.contains("--snapshot") {
            Task { @MainActor in Updater.shared.startAutomaticChecks() }
        }
    }

    var body: some Scene {
        Window("SiliconPulse", id: "dashboard") {
            DashboardView()
        }
        .windowStyle(.hiddenTitleBar)
        .defaultSize(width: 1040, height: 900)

        MenuBarExtra {
            MenuBarPanel(monitor: monitor)
        } label: {
            MenuBarLabel(monitor: monitor)
        }
        .menuBarExtraStyle(.window)
    }
}
