import SwiftUI
import AppKit

/// Ikona v systémové nabídce: symbol čipu a aktuální vytížení CPU.
/// Vykresluje se jako obrázek s pevnou šířkou, aby položka v liště při změně čísla „necestovala“.
struct MenuBarLabel: View {
    let monitor: SystemMonitor

    var body: some View {
        Image(nsImage: Self.render(percent: Int((monitor.cpuTotal * 100).rounded())))
    }

    @MainActor
    static func render(percent: Int) -> NSImage {
        let content = HStack(spacing: 4) {
            Image(systemName: "cpu").font(.system(size: 13, weight: .medium))
            Text("\(min(max(percent, 0), 100)) %")
                .font(.system(size: 12, weight: .medium).monospacedDigit())
                .frame(width: 38, alignment: .trailing)   // místo pro „100 %“
        }
        .foregroundStyle(.black)
        .frame(height: 18)
        .fixedSize()

        let renderer = ImageRenderer(content: content)
        renderer.scale = NSScreen.main?.backingScaleFactor ?? 2
        let image = renderer.nsImage ?? NSImage()
        image.isTemplate = true   // barvu určí systém (světlá/tmavá lišta)
        return image
    }
}

/// Kompaktní panel, který se otevře z lišty.
struct MenuBarPanel: View {
    let monitor: SystemMonitor
    @Environment(\.openWindow) private var openWindow
    @State private var updater = Updater.shared

    var body: some View {
        let s = monitor.soc
        VStack(alignment: .leading, spacing: 12) {
            HStack(spacing: 12) {
                ChipBadge(brand: monitor.chip.name, activity: monitor.cpuTotal, size: 46)
                VStack(alignment: .leading, spacing: 2) {
                    Text(monitor.chip.name).font(.system(size: 15, weight: .bold, design: .rounded))
                    Text("\(Fmt.watts(s.systemPower)) · \(Fmt.temp(s.socTemp))")
                        .font(.system(size: 11, design: .monospaced)).foregroundStyle(.secondary)
                        .lineLimit(1).fixedSize()
                }
                Spacer()
                LanguageToggle(compact: true)
            }

            VStack(spacing: 7) {
                MeterRow(label: "CPU", value: monitor.cpuTotal, text: Fmt.percent(monitor.cpuTotal), color: Palette.load(monitor.cpuTotal))
                MeterRow(label: "GPU", value: s.gpuUtilization, text: Fmt.percent(s.gpuUtilization), color: Palette.gpu)
                MeterRow(label: "ANE", value: s.aneActivity, text: Fmt.percent(s.aneActivity), color: Palette.ane)
                let m = monitor.memory
                MeterRow(label: "RAM", value: m.total > 0 ? Double(m.used) / Double(m.total) : 0, text: Fmt.bytes(m.used), color: Palette.memory)
            }

            HStack(alignment: .bottom, spacing: 3) {
                ForEach(Array(monitor.pCoreLoads.enumerated()), id: \.offset) { _, l in miniBar(l, Palette.pCore) }
                Divider().frame(height: 26).padding(.horizontal, 3)
                ForEach(Array(monitor.eCoreLoads.enumerated()), id: \.offset) { _, l in miniBar(l, Palette.eCore) }
            }
            .frame(height: 28)

            updateSection

            Divider()

            HStack {
                Button(L("Otevřít dashboard", "Open dashboard")) { showDashboard() }
                    .keyboardShortcut("d")
                Spacer()
                Button(L("Ukončit", "Quit")) { NSApp.terminate(nil) }
                    .keyboardShortcut("q")
            }
        }
        .padding(14)
        .frame(width: 300)
    }

    @ViewBuilder
    private var updateSection: some View {
        switch updater.state {
        case .available(let r):
            HStack {
                Label(L("Nová verze \(r.version)", "New version \(r.version)"), systemImage: "arrow.down.circle.fill").foregroundStyle(Palette.read)
                Spacer()
                Button(L("Aktualizovat", "Update")) { Task { await updater.install(r) } }
                    .controlSize(.small)
            }
            .font(.system(size: 12))
        case .downloading, .installing:
            HStack(spacing: 8) {
                ProgressView().controlSize(.small)
                Text(updater.state == .downloading ? L("Stahuji aktualizaci…", "Downloading update…") : L("Instaluji…", "Installing…")).font(.system(size: 12))
            }
        case .failed(let msg):
            HStack {
                Label(msg, systemImage: "exclamationmark.triangle").font(.system(size: 11)).foregroundStyle(.orange)
                    .lineLimit(2)
                Spacer()
                Button(L("Znovu", "Retry")) { Task { await updater.check() } }
            }
        default:
            HStack {
                Text("\(L("Verze", "Version")) \(Updater.currentVersion)\(updater.state == .upToDate ? L(" · aktuální", " · up to date") : "")")
                    .font(.system(size: 11)).foregroundStyle(.secondary)
                Spacer()
                Button(updater.state == .checking ? L("Kontroluji…", "Checking…") : L("Zkontrolovat aktualizace", "Check for updates")) {
                    Task { await updater.check() }
                }
                .disabled(updater.state == .checking)
                .controlSize(.small)
            }
        }
        Toggle(L("Kontrolovat automaticky", "Check automatically"), isOn: $updater.autoCheck).font(.system(size: 11))
        Toggle(L("Instalovat bez dotazu", "Install without asking"), isOn: $updater.autoInstall).font(.system(size: 11))
            .disabled(!updater.autoCheck)
    }

    private func miniBar(_ load: Double, _ tint: Color) -> some View {
        ZStack(alignment: .bottom) {
            RoundedRectangle(cornerRadius: 2).fill(Color.primary.opacity(0.08))
            RoundedRectangle(cornerRadius: 2).fill(Palette.load(load)).frame(height: max(2, 26 * load))
        }
        .overlay(RoundedRectangle(cornerRadius: 2).strokeBorder(tint.opacity(0.4), lineWidth: 0.5))
        .frame(maxWidth: .infinity)
        .animation(.easeOut(duration: 0.5), value: load)
    }

    private func showDashboard() {
        NSApp.setActivationPolicy(.regular)
        openWindow(id: "dashboard")
        NSApp.activate(ignoringOtherApps: true)
    }
}

struct MeterRow: View {
    let label: String
    let value: Double
    let text: String
    let color: Color

    var body: some View {
        HStack(spacing: 8) {
            Text(label).font(.system(size: 11, weight: .semibold)).frame(width: 34, alignment: .leading)
            GeometryReader { g in
                ZStack(alignment: .leading) {
                    Capsule().fill(Color.primary.opacity(0.08))
                    Capsule().fill(color).frame(width: max(3, g.size.width * min(max(value, 0), 1)))
                }
            }
            .frame(height: 7)
            .animation(.easeOut(duration: 0.5), value: value)
            Text(text).font(.system(size: 11, design: .monospaced)).frame(width: 66, alignment: .trailing)
        }
    }
}

/// Když se zavře poslední okno, aplikace zůstane v liště a zmizí z Docku.
final class AppDelegate: NSObject, NSApplicationDelegate {
    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool { false }

    func applicationDidFinishLaunching(_ notification: Notification) {
        NotificationCenter.default.addObserver(forName: NSWindow.willCloseNotification, object: nil, queue: .main) { note in
            guard let closing = note.object as? NSWindow, closing.styleMask.contains(.titled) else { return }
            DispatchQueue.main.async {
                let visible = NSApp.windows.contains { $0 !== closing && $0.isVisible && $0.styleMask.contains(.titled) }
                if !visible { NSApp.setActivationPolicy(.accessory) }
            }
        }
    }
}
