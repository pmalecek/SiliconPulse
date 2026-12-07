import SwiftUI
import AppKit
import Charts

// MARK: - Barvy a formátování

enum Palette {
    static let eCore = Color(red: 0.30, green: 0.78, blue: 0.95)
    static let pCore = Color(red: 0.99, green: 0.55, blue: 0.25)
    static let memory = Color(red: 0.62, green: 0.48, blue: 0.98)
    static let wired = Color(red: 0.95, green: 0.40, blue: 0.60)
    static let compressed = Color(red: 0.98, green: 0.78, blue: 0.30)
    static let read = Color(red: 0.35, green: 0.85, blue: 0.55)
    static let write = Color(red: 0.98, green: 0.42, blue: 0.42)
    static let gpu = Color(red: 0.25, green: 0.90, blue: 0.75)
    static let ane = Color(red: 0.95, green: 0.35, blue: 0.85)
    static let power = Color(red: 1.00, green: 0.80, blue: 0.25)
    static let card = Color.white.opacity(0.045)
    static let stroke = Color.white.opacity(0.08)

    /// Barva podle zátěže: klid → modrozelená, plná zátěž → červená.
    static func load(_ v: Double) -> Color {
        let v = min(max(v, 0), 1)
        return Color(hue: 0.45 - 0.45 * v, saturation: 0.75, brightness: 0.95)
    }
}

enum Fmt {
    static func percent(_ v: Double) -> String { "\(Int((v * 100).rounded())) %" }

    static func bytes(_ v: UInt64, style: ByteCountFormatter.CountStyle = .memory) -> String {
        localizedDecimal(ByteCountFormatter.string(fromByteCount: Int64(clamping: v), countStyle: style))
    }

    static func freq(_ mhz: Double) -> String {
        if mhz <= 0 { return "—" }
        if mhz < 1000 { return "\(Int(mhz.rounded())) MHz" }
        return localizedDecimal(String(format: "%.2f GHz", mhz / 1000))
    }

    static func watts(_ w: Double) -> String {
        localizedDecimal(String(format: w < 10 ? "%.2f W" : "%.1f W", w))
    }

    static func temp(_ c: Double) -> String { c > 0 ? "\(Int(c.rounded())) °C" : "—" }

    private static let rateFormatter: ByteCountFormatter = {
        let f = ByteCountFormatter()
        f.countStyle = .file
        f.allowsNonnumericFormatting = false
        return f
    }()

    static func rate(_ v: Double) -> String {
        v < 1000 ? "0 kB/s" : localizedDecimal(rateFormatter.string(fromByteCount: Int64(v))) + "/s"
    }
}

// MARK: - Hlavní dashboard

/// Upozornění na novou verzi (zobrazí se jen, když je k dispozici).
struct UpdateBanner: View {
    @State private var updater = Updater.shared

    var body: some View {
        switch updater.state {
        case .available(let r):
            banner {
                Label(L("K dispozici je SiliconPulse \(r.version)", "SiliconPulse \(r.version) is available"), systemImage: "arrow.down.circle.fill")
                Button(L("Aktualizovat", "Update")) { Task { await updater.install(r) } }
                Link(L("Co je nového", "What’s new"), destination: r.page).font(.system(size: 11))
            }
        case .downloading, .installing:
            banner {
                ProgressView().controlSize(.small)
                Text(updater.state == .downloading ? L("Stahuji aktualizaci…", "Downloading update…") : L("Instaluji, aplikace se za chvíli znovu spustí…", "Installing, the app will restart shortly…"))
            }
        case .failed(let msg) where Updater.isInstallError(msg):
            banner { Label(L("Aktualizace selhala: \(msg)", "Update failed: \(msg)"), systemImage: "exclamationmark.triangle").foregroundStyle(.orange) }
        default:
            EmptyView()
        }
    }

    private func banner<C: View>(@ViewBuilder _ content: () -> C) -> some View {
        HStack(spacing: 12) { content() }
            .font(.system(size: 12))
            .padding(.horizontal, 14).padding(.vertical, 7)
            .background(Capsule().fill(Palette.read.opacity(0.12)))
            .overlay(Capsule().strokeBorder(Palette.read.opacity(0.35)))
            .padding(.top, 8)
    }
}

enum DashboardTab: String, CaseIterable {
    case overview, flow

    var title: String { self == .overview ? L("Přehled", "Overview") : L("Tok dat", "Data flow") }
}

struct DashboardView: View {
    private let monitor = SystemMonitor.shared
    @State private var tab: DashboardTab = CommandLine.arguments.contains("flow") ? .flow : .overview

    var body: some View {
        VStack(spacing: 0) {
            Picker("", selection: $tab.animation(.easeInOut(duration: 0.25))) {
                ForEach(DashboardTab.allCases, id: \.self) { Text($0.title).tag($0) }
            }
            .pickerStyle(.segmented)
            .labelsHidden()
            .frame(width: 240)
            .frame(maxWidth: .infinity)
            .overlay(alignment: .trailing) { LanguageToggle().padding(.trailing, 20) }
            .padding(.top, 12)

            UpdateBanner()

            switch tab {
            case .overview:
                ScrollView { DashboardContent(monitor: monitor) }
                    .transition(.opacity)
            case .flow:
                FlowMapView(monitor: monitor)
                    .transition(.opacity)
            }
        }
        .background(
            LinearGradient(colors: [Color(white: 0.07), Color(red: 0.05, green: 0.06, blue: 0.10)],
                           startPoint: .top, endPoint: .bottom)
        )
        .preferredColorScheme(.dark)
        .frame(minWidth: 900, minHeight: 700)
    }
}

struct DashboardContent: View {
    let monitor: SystemMonitor

    var body: some View {
        VStack(spacing: 16) {
            HeaderView(monitor: monitor)
            CPUCard(monitor: monitor)
            HStack(alignment: .top, spacing: 16) {
                GPUCard(monitor: monitor)
                ANECard(monitor: monitor)
            }
            HStack(alignment: .top, spacing: 16) {
                MemoryCard(monitor: monitor)
                DiskCard(monitor: monitor)
            }
            PowerCard(monitor: monitor)
        }
        .padding(20)
    }
}

/// Ladicí pomůcka: `SiliconPulse --snapshot /cesta.png` uloží po pár sekundách obrázek dashboardu a skončí.
enum Snapshot {
    @MainActor
    static func runIfRequested() async {
        let args = CommandLine.arguments
        guard let i = args.firstIndex(of: "--snapshot"), i + 1 < args.count else { return }
        let monitor = SystemMonitor.shared
        let tab: DashboardTab = args.contains("flow") ? .flow : .overview
        try? await Task.sleep(for: .seconds(5))
        if args.contains("bandwidths") {
            // Ladění: tabulka propustnosti paměti pro různé čipy (název, P-jádra, E-jádra).
            let chips: [(String, Int, Int)] = [("Apple M1", 4, 4), ("Apple M2 Pro", 8, 4), ("Apple M3 Max", 10, 4),
                ("Apple M3 Max", 12, 4), ("Apple M4", 4, 6), ("Apple M4 Pro", 8, 4), ("Apple M4 Pro", 10, 4),
                ("Apple M4 Max", 10, 4), ("Apple M4 Max", 12, 4), ("Apple M2 Ultra", 16, 8), ("Apple M9", 8, 4),
                ("Apple A18 Pro", 2, 4), ("Apple A19 Pro", 2, 4), ("Apple A20 Pro", 2, 4)]
            for (n, p, e) in chips {
                let c = ChipInfo(name: n, eCores: e, pCores: p, gpuCores: 0, aneCores: 0, memoryBytes: 0, eL2: 0, pL2: 0, eL1i: 0, eL1d: 0, pL1i: 0, pL1d: 0)
                print("\(n) (\(p)P+\(e)E): SLC \(c.slcEstimate.map { "\($0 >> 20) MB" } ?? "?"), \(c.memoryBandwidth.map { "\($0 / 1e9) GB/s" } ?? "neznámá")\(c.memoryBandwidthEstimated ? " (odhad)" : "")")
            }
            print("Tento Mac: \(FlowScale.bandwidthLabel), známá: \(FlowScale.knownBandwidth != nil)")
            NSApplication.shared.terminate(nil)
            return
        }
        if args.contains("menulabel") {
            // Ladění: šířky popisku v liště pro různé hodnoty.
            for p in [0, 5, 42, 100] { print("popisek \(p) %: šířka \(MenuBarLabel.render(percent: p).size.width) pt") }
            NSApplication.shared.terminate(nil)
            return
        }
        let content: AnyView = args.contains("menubar")
            ? AnyView(MenuBarPanel(monitor: monitor).background(Color(white: 0.16)))
            : args.contains("badges")
            ? AnyView(HStack(spacing: 30) {
                ForEach(["Apple M4", "Apple M4 Pro", "Apple M3 Max", "Apple M2 Ultra", "Apple A18 Pro"], id: \.self) {
                    ChipBadge(brand: $0, activity: 0.6, size: 120)
                }
            }.padding(40))
            : tab == .flow
            ? AnyView(FlowMapView(monitor: monitor).frame(width: 1040, height: 860))
            : AnyView(DashboardContent(monitor: monitor).frame(width: 1000))
        let view = content
            .background(Color(red: 0.06, green: 0.065, blue: 0.09))
            .environment(\.colorScheme, .dark)
        let renderer = ImageRenderer(content: view)
        renderer.scale = 2
        if let img = renderer.nsImage, let tiff = img.tiffRepresentation,
           let rep = NSBitmapImageRep(data: tiff), let png = rep.representation(using: .png, properties: [:]) {
            try? png.write(to: URL(fileURLWithPath: args[i + 1]))
        }
        NSApplication.shared.terminate(nil)
    }
}

// MARK: - Společné prvky

struct Card<Content: View>: View {
    let title: String
    let symbol: String
    var accent: Color = .white
    @ViewBuilder var content: Content

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            Label(title, systemImage: symbol)
                .font(.system(size: 13, weight: .semibold))
                .foregroundStyle(accent)
                .textCase(.uppercase)
                .tracking(1.2)
            content
        }
        .padding(18)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(RoundedRectangle(cornerRadius: 18).fill(Palette.card))
        .overlay(RoundedRectangle(cornerRadius: 18).strokeBorder(Palette.stroke))
    }
}

struct Stat: View {
    let label: String
    let value: String
    var color: Color = .white
    /// Počet znaků nejdelší očekávané hodnoty. Když je zadán, má údaj pevnou šířku
    /// a sousední prvky se při změně hodnoty neposouvají.
    var chars: Int? = nil

    /// Šířka jednoho znaku písma hodnot (neproporcionální písmo → všechny znaky stejně široké).
    private static let charWidth: CGFloat = {
        let font = NSFont.monospacedSystemFont(ofSize: 15, weight: .semibold)
        return ("0" as NSString).size(withAttributes: [.font: font]).width
    }()

    /// Šířka popisku (velkými písmeny), aby se při pevné šířce nikdy neusekl.
    private var labelWidth: CGFloat {
        let font = NSFont.systemFont(ofSize: 10, weight: .medium)
        return ceil((label.uppercased() as NSString).size(withAttributes: [.font: font]).width)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(label).font(.system(size: 10, weight: .medium)).foregroundStyle(.secondary).textCase(.uppercase)
                .lineLimit(1).fixedSize()
            Text(value).font(.system(size: 15, weight: .semibold, design: .monospaced)).foregroundStyle(color)
                .lineLimit(1)
                .fixedSize()
                .contentTransition(.numericText())
        }
        .frame(width: chars.map { max(CGFloat($0) * Self.charWidth, labelWidth) + 2 }, alignment: .leading)
    }
}

/// Malý průběhový graf (0…max).
struct Sparkline: View {
    let series: [(String, History, Color)]
    var maxY: Double? = 1

    var body: some View {
        Chart {
            ForEach(series, id: \.0) { name, history, color in
                ForEach(history.points) { p in
                    AreaMark(x: .value("t", p.id), y: .value(name, p.value), series: .value("s", name), stacking: .unstacked)
                        .foregroundStyle(LinearGradient(colors: [color.opacity(0.35), color.opacity(0.0)], startPoint: .top, endPoint: .bottom))
                        .interpolationMethod(.catmullRom)
                    LineMark(x: .value("t", p.id), y: .value(name, p.value), series: .value("s", name))
                        .foregroundStyle(color)
                        .lineStyle(StrokeStyle(lineWidth: 1.6))
                        .interpolationMethod(.catmullRom)
                }
            }
        }
        .chartXAxis(.hidden)
        .chartYAxis(.hidden)
        .chartYScale(domain: 0...(maxY ?? autoMax))
        .chartLegend(.hidden)
    }

    private var autoMax: Double {
        max(series.flatMap { $0.1.points.map(\.value) }.max() ?? 1, 1) * 1.15
    }
}

// MARK: - Hlavička

struct HeaderView: View {
    let monitor: SystemMonitor

    var body: some View {
        HStack(alignment: .center) {
            VStack(alignment: .leading, spacing: 4) {
                Text(monitor.chip.name)
                    .font(.system(size: 30, weight: .bold, design: .rounded))
                Text("\(monitor.chip.pCores)P + \(monitor.chip.eCores)E CPU · \(monitor.chip.gpuCores) GPU \(L("jader", "cores")) · \(Fmt.bytes(monitor.chip.memoryBytes)) \(L("unifikované paměti", "unified memory"))")
                    .font(.system(size: 13))
                    .foregroundStyle(.secondary)
            }
            Spacer()
            HStack(spacing: 18) {
                Stat(label: "CPU", value: Fmt.percent(monitor.cpuTotal), color: Palette.load(monitor.cpuTotal), chars: 5)
                Stat(label: "GPU", value: Fmt.percent(monitor.soc.gpuUtilization), color: Palette.gpu, chars: 5)
                Stat(label: "ANE", value: Fmt.percent(monitor.soc.aneActivity), color: Palette.ane, chars: 5)
                Stat(label: "RAM", value: Fmt.bytes(monitor.memory.used), color: Palette.memory, chars: 8)
                Stat(label: L("Příkon", "Power"), value: Fmt.watts(monitor.soc.systemPower), color: Palette.power, chars: 6)
                Stat(label: "Disk I/O", value: Fmt.rate(monitor.disk.readPerSec + monitor.disk.writePerSec), color: Palette.read, chars: 10)
                ChipBadge(brand: monitor.chip.name, activity: monitor.cpuTotal)
            }
        }
        .padding(.horizontal, 4)
    }
}

// MARK: - CPU

struct CoreTile: View {
    let index: Int
    let load: Double
    let freq: Double
    let tint: Color

    var body: some View {
        VStack(spacing: 6) {
            ZStack(alignment: .bottom) {
                RoundedRectangle(cornerRadius: 8).fill(Color.white.opacity(0.05))
                RoundedRectangle(cornerRadius: 8)
                    .fill(LinearGradient(colors: [Palette.load(load), tint.opacity(0.6)], startPoint: .top, endPoint: .bottom))
                    .frame(height: max(3, 70 * load))
                    .shadow(color: Palette.load(load).opacity(0.6 * load), radius: 8 * load)
            }
            .frame(height: 70)
            .overlay(RoundedRectangle(cornerRadius: 8).strokeBorder(tint.opacity(0.25 + 0.5 * load)))
            Text(Fmt.percent(load))
                .font(.system(size: 11, weight: .medium, design: .monospaced))
                .contentTransition(.numericText())
            Text(Fmt.freq(freq))
                .font(.system(size: 9, weight: .medium, design: .monospaced))
                .foregroundStyle(tint.opacity(0.9))
                .contentTransition(.numericText())
            Text("#\(index)").font(.system(size: 9)).foregroundStyle(.secondary)
        }
        .animation(.spring(response: 0.6, dampingFraction: 0.8), value: load)
    }
}

struct CoreCluster: View {
    let title: String
    let detail: String
    let loads: [Double]
    let freqs: [Double]
    let firstIndex: Int
    let tint: Color

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(alignment: .firstTextBaseline) {
                Circle().fill(tint).frame(width: 8, height: 8)
                Text(title).font(.system(size: 13, weight: .semibold))
                Text(detail).font(.system(size: 11)).foregroundStyle(.secondary)
            }
            HStack(spacing: 8) {
                ForEach(Array(loads.enumerated()), id: \.offset) { i, load in
                    CoreTile(index: firstIndex + i, load: load, freq: i < freqs.count ? freqs[i] : 0, tint: tint)
                }
            }
        }
    }
}

struct CPUCard: View {
    let monitor: SystemMonitor

    var body: some View {
        let chip = monitor.chip
        Card(title: L("Procesor", "Processor"), symbol: "cpu", accent: Palette.pCore) {
            HStack(alignment: .top, spacing: 28) {
                CoreCluster(title: L("Výkonná jádra", "Performance cores"), detail: "\(chip.pCores)× · L2 \(Fmt.bytes(UInt64(chip.pL2)))",
                            loads: monitor.pCoreLoads, freqs: monitor.pCoreFreqs, firstIndex: chip.eCores, tint: Palette.pCore)
                CoreCluster(title: L("Úsporná jádra", "Efficiency cores"), detail: "\(chip.eCores)× · L2 \(Fmt.bytes(UInt64(chip.eL2)))",
                            loads: monitor.eCoreLoads, freqs: monitor.eCoreFreqs, firstIndex: 0, tint: Palette.eCore)
            }
            HStack(alignment: .bottom, spacing: 20) {
                VStack(alignment: .leading, spacing: 10) {
                    Stat(label: L("Celkem", "Total"), value: Fmt.percent(monitor.cpuTotal), color: Palette.load(monitor.cpuTotal))
                    Stat(label: "P-cluster", value: "\(Fmt.percent(monitor.pHistory.points.last?.value ?? 0)) · \(Fmt.freq(monitor.soc.pClusterFreq))", color: Palette.pCore)
                    Stat(label: "E-cluster", value: "\(Fmt.percent(monitor.eHistory.points.last?.value ?? 0)) · \(Fmt.freq(monitor.soc.eClusterFreq))", color: Palette.eCore)
                }
                Sparkline(series: [("P", monitor.pHistory, Palette.pCore), ("E", monitor.eHistory, Palette.eCore)])
                    .frame(height: 110)
            }
            Divider().overlay(Palette.stroke).padding(.vertical, 4)
            CacheHierarchyView(monitor: monitor)
        }
    }
}

// MARK: - Paměť

struct MemoryCard: View {
    let monitor: SystemMonitor

    private var pressure: (String, Color) {
        switch monitor.memory.pressureLevel {
        case 4: (L("Kritický", "Critical"), .red)
        case 2: (L("Zvýšený", "Elevated"), .yellow)
        default: (L("Normální", "Normal"), .green)
        }
    }

    var body: some View {
        let m = monitor.memory
        let total = Double(max(m.total, 1))
        Card(title: L("Operační paměť", "Memory"), symbol: "memorychip", accent: Palette.memory) {
            HStack(alignment: .firstTextBaseline) {
                Text(Fmt.bytes(m.used)).font(.system(size: 28, weight: .bold, design: .rounded))
                    .contentTransition(.numericText())
                Text(L("z \(Fmt.bytes(m.total))", "of \(Fmt.bytes(m.total))")).foregroundStyle(.secondary)
                Spacer()
                Label(pressure.0, systemImage: "gauge.with.dots.needle.33percent")
                    .font(.system(size: 12, weight: .medium))
                    .foregroundStyle(pressure.1)
            }

            GeometryReader { geo in
                HStack(spacing: 2) {
                    segment(Palette.memory, Double(m.app) / total, geo.size.width)
                    segment(Palette.wired, Double(m.wired) / total, geo.size.width)
                    segment(Palette.compressed, Double(m.compressed) / total, geo.size.width)
                    segment(Color.white.opacity(0.18), Double(m.cached) / total, geo.size.width)
                    Spacer(minLength: 0)
                }
            }
            .frame(height: 14)
            .background(Capsule().fill(Color.white.opacity(0.05)))
            .clipShape(Capsule())
            .animation(.easeInOut(duration: 0.8), value: m.used)

            Grid(alignment: .leading, horizontalSpacing: 24, verticalSpacing: 8) {
                GridRow {
                    Stat(label: L("Aplikace", "App"), value: Fmt.bytes(m.app), color: Palette.memory)
                    Stat(label: "Wired", value: Fmt.bytes(m.wired), color: Palette.wired)
                    Stat(label: L("Komprimováno", "Compressed"), value: Fmt.bytes(m.compressed), color: Palette.compressed)
                }
                GridRow {
                    Stat(label: "Cache", value: Fmt.bytes(m.cached))
                    Stat(label: "Swap", value: "\(Fmt.bytes(m.swapUsed)) / \(Fmt.bytes(m.swapTotal))")
                    Stat(label: L("Dostupné", "Available"), value: Fmt.bytes(m.free))
                }
            }

            Sparkline(series: [("RAM", monitor.memoryHistory, Palette.memory)])
                .frame(height: 60)
        }
    }

    private func segment(_ color: Color, _ fraction: Double, _ width: CGFloat) -> some View {
        Rectangle().fill(color).frame(width: max(0, width * fraction))
    }
}

// MARK: - Disk

struct DiskCard: View {
    let monitor: SystemMonitor

    var body: some View {
        let d = monitor.disk
        let usedFraction = d.total > 0 ? Double(d.used) / Double(d.total) : 0
        Card(title: "Disk", symbol: "internaldrive", accent: Palette.read) {
            HStack(spacing: 18) {
                ZStack {
                    Circle().stroke(Color.white.opacity(0.07), lineWidth: 12)
                    Circle()
                        .trim(from: 0, to: usedFraction)
                        .stroke(AngularGradient(colors: [Palette.read, Palette.eCore, Palette.read], center: .center),
                                style: StrokeStyle(lineWidth: 12, lineCap: .round))
                        .rotationEffect(.degrees(-90))
                        .animation(.easeInOut(duration: 1), value: usedFraction)
                    VStack(spacing: 0) {
                        Text(Fmt.percent(usedFraction)).font(.system(size: 18, weight: .bold, design: .rounded))
                        Text(L("obsazeno", "used")).font(.system(size: 9)).foregroundStyle(.secondary)
                    }
                }
                .frame(width: 96, height: 96)

                VStack(alignment: .leading, spacing: 8) {
                    Stat(label: L("Obsazeno", "Used"), value: Fmt.bytes(UInt64(d.used), style: .file))
                    Stat(label: L("Volné", "Free"), value: Fmt.bytes(UInt64(d.available), style: .file))
                    Stat(label: L("Kapacita", "Capacity"), value: Fmt.bytes(UInt64(d.total), style: .file))
                }
            }

            HStack(spacing: 24) {
                Stat(label: L("Čtení", "Read"), value: Fmt.rate(d.readPerSec), color: Palette.read, chars: 10)
                Stat(label: L("Zápis", "Write"), value: Fmt.rate(d.writePerSec), color: Palette.write)
            }

            Sparkline(series: [("Čtení", monitor.readHistory, Palette.read), ("Zápis", monitor.writeHistory, Palette.write)],
                      maxY: nil)
                .frame(height: 60)
        }
    }
}
