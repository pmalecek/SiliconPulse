import SwiftUI

// MARK: - Model mapy

/// Uzly mapy. Na Apple Silicon spolu komponenty nekomunikují napřímo:
/// každá čte a zapisuje do sdílené paměti přes fabric (s mezipamětí SLC).
enum FlowNode: CaseIterable {
    case pCPU, eCPU, gpu, display, ane, ssd, fabric, dram

    /// Poloha středu uzlu jako zlomek plochy.
    var anchor: CGPoint {
        switch self {
        case .pCPU:    CGPoint(x: 0.15, y: 0.14)
        case .eCPU:    CGPoint(x: 0.50, y: 0.12)
        case .gpu:     CGPoint(x: 0.85, y: 0.14)
        case .display: CGPoint(x: 0.13, y: 0.50)
        case .fabric:  CGPoint(x: 0.50, y: 0.50)
        case .ane:     CGPoint(x: 0.87, y: 0.50)
        case .ssd:     CGPoint(x: 0.15, y: 0.86)
        case .dram:    CGPoint(x: 0.50, y: 0.87)
        }
    }

    var size: CGSize {
        switch self {
        case .fabric: CGSize(width: 250, height: 84)
        case .dram:   CGSize(width: 280, height: 96)
        case .display, .ssd: CGSize(width: 200, height: 76)
        default:      CGSize(width: 220, height: 108)
        }
    }
}

struct FlowLink: Identifiable {
    let id: String
    let from: FlowNode       // komponenta (nebo fabric u DRAM)
    let to: FlowNode         // fabric (nebo DRAM)
    let rate: LinkRate
    /// Poloha popisku jako zlomek plochy (ručně rozmístěno, aby se nic nepřekrývalo).
    let label: CGPoint
}

enum FlowScale {
    /// Maximální propustnost paměti tohoto čipu (technické údaje Apple).
    static let knownBandwidth: Double? = ChipInfo.load().memoryBandwidth
    /// Pro neznámé čipy měřítko 120 GB/s jen kvůli vizuálu; procenta se pak nezobrazují.
    static let memoryBandwidth = knownBandwidth ?? 120e9
    static let bandwidthEstimated = ChipInfo.load().memoryBandwidthEstimated
    static var bandwidthLabel: String { (bandwidthEstimated ? "≈ " : "") + "\(Int((memoryBandwidth / 1e9).rounded())) GB/s" }

    /// Logaritmické měřítko pro vizuál: 1 MB/s → 0, maximum paměti → 1.
    static func level(_ bytesPerSecond: Double) -> Double {
        guard bytesPerSecond > 1e6 else { return 0 }
        return min(1, log10(bytesPerSecond / 1e6) / log10(memoryBandwidth / 1e6))
    }

    static func utilization(_ bytesPerSecond: Double) -> String {
        guard knownBandwidth != nil else { return "—" }
        let p = bytesPerSecond / memoryBandwidth * 100
        let s = p < 10 ? String(format: "%.1f", p) : String(format: "%.0f", p)
        return (bandwidthEstimated ? "≈" : "") + s.replacingOccurrences(of: ".", with: ",") + " %"
    }
}

extension SystemMonitor {
    var flowLinks: [FlowLink] {
        [
            FlowLink(id: "p", from: .pCPU, to: .fabric, rate: soc.fabricLink("PCPU"), label: CGPoint(x: 0.22, y: 0.335)),
            FlowLink(id: "e", from: .eCPU, to: .fabric, rate: soc.fabricLink("ECPU"), label: CGPoint(x: 0.405, y: 0.30)),
            FlowLink(id: "g", from: .gpu, to: .fabric, rate: soc.fabricLink("GFX"), label: CGPoint(x: 0.78, y: 0.355)),
            FlowLink(id: "d", from: .display, to: .fabric, rate: soc.displayLink, label: CGPoint(x: 0.32, y: 0.575)),
            FlowLink(id: "a", from: .ane, to: .fabric, rate: soc.fabricLink("ANE"), label: CGPoint(x: 0.685, y: 0.575)),
            FlowLink(id: "s", from: .ssd, to: .fabric, rate: soc.fabricLink("ANS"), label: CGPoint(x: 0.225, y: 0.68)),
            FlowLink(id: "m", from: .fabric, to: .dram, rate: soc.dramLink, label: CGPoint(x: 0.595, y: 0.69)),
        ]
    }
}

// MARK: - Animace částic

/// Udržuje fázi částic každé trasy, aby se při změně rychlosti plynule zrychlily/zpomalily.
final class FlowAnimator {
    private var phases: [String: Double] = [:]
    private var last: TimeInterval?

    func advance(to t: TimeInterval, speeds: [String: Double]) -> [String: Double] {
        let dt = last.map { min(max(t - $0, 0), 0.1) } ?? 0
        last = t
        for (key, speed) in speeds {
            let start = phases[key] ?? Double(abs(key.hashValue) % 100) / 100
            var next = (start + dt * speed).truncatingRemainder(dividingBy: 1)
            if next < 0 { next += 1 }
            phases[key] = next
        }
        return phases
    }
}

/// Společné kreslení trasy s částicemi (mapa toku dat i hierarchie cache).
enum FlowRenderer {
    static func speeds(_ links: [(String, LinkRate)]) -> [String: Double] {
        var speeds: [String: Double] = [:]
        for (id, rate) in links {
            speeds[id + "r"] = 0.04 + 0.55 * FlowScale.level(rate.read)
            speeds[id + "w"] = 0.04 + 0.55 * FlowScale.level(rate.write)
        }
        return speeds
    }

    /// Trasa od komponenty `a` k cíli `b` (fabric, SLC, DRAM). Čtení teče b → a, zápis a → b.
    static func drawLink(_ ctx: GraphicsContext, from a: CGPoint, to b: CGPoint, rate: LinkRate,
                         key: String, phases: [String: Double], scale: CGFloat = 1) {
        let dx = b.x - a.x, dy = b.y - a.y
        let len = max(hypot(dx, dy), 1)
        let nx = -dy / len, ny = dx / len
        let level = FlowScale.level(rate.total)
        let trackColor = Palette.load(level)

        // Podkladová „trasa“: šířka a barva podle celkového toku.
        var track = Path()
        track.move(to: a); track.addLine(to: b)
        ctx.stroke(track, with: .color(trackColor.opacity(0.07 + 0.12 * level)),
                   style: StrokeStyle(lineWidth: (10 + 18 * level) * scale, lineCap: .round))
        ctx.stroke(track, with: .color(trackColor.opacity(0.25 + 0.4 * level)), style: StrokeStyle(lineWidth: 1, dash: [4, 6]))

        // Dva pruhy: čtení a zápis.
        let lanes: [(rate: Double, color: Color, sign: CGFloat, toward: Bool, key: String)] = [
            (rate.read, FlowColors.read, 1, false, key + "r"),
            (rate.write, FlowColors.write, -1, true, key + "w"),
        ]
        for lane in lanes where lane.rate > 1e5 {
            let l = FlowScale.level(lane.rate)
            let off = lane.sign * (3 + 4 * level) * scale
            let start = CGPoint(x: a.x + nx * off, y: a.y + ny * off)
            let end = CGPoint(x: b.x + nx * off, y: b.y + ny * off)
            let count = max(3, Int(Double(6 + Int(l * 14)) * Double(min(1, len / 300))))
            let phase = phases[lane.key] ?? 0
            let radius = (1.6 + 2.6 * l) * scale
            for i in 0..<count {
                var f = (phase + Double(i) / Double(count)).truncatingRemainder(dividingBy: 1)
                if !lane.toward { f = 1 - f }
                let p = CGPoint(x: start.x + (end.x - start.x) * f, y: start.y + (end.y - start.y) * f)
                let rect = CGRect(x: p.x - radius, y: p.y - radius, width: radius * 2, height: radius * 2)
                let glow = rect.insetBy(dx: -radius * 1.6, dy: -radius * 1.6)
                ctx.fill(Path(ellipseIn: glow), with: .color(lane.color.opacity(0.12 + 0.15 * l)))
                ctx.fill(Path(ellipseIn: rect), with: .color(lane.color.opacity(0.55 + 0.45 * l)))
            }
        }
    }
}

enum FlowColors {
    static let read = Color(red: 0.45, green: 0.85, blue: 1.00)
    static let write = Color(red: 1.00, green: 0.70, blue: 0.30)
}

// MARK: - Hlavní pohled

struct FlowMapView: View {
    let monitor: SystemMonitor
    @State private var animator = FlowAnimator()

    var body: some View {
        VStack(spacing: 10) {
            header
            GeometryReader { geo in
                let size = geo.size
                ZStack {
                    TimelineView(.animation(minimumInterval: 1.0 / 60)) { context in
                        Canvas { ctx, _ in
                            drawLinks(ctx, size: size, time: context.date.timeIntervalSinceReferenceDate)
                        }
                    }
                    ForEach(monitor.flowLinks) { link in
                        LinkLabel(rate: link.rate)
                            .position(labelPosition(link, size: size))
                    }
                    ForEach(FlowNode.allCases, id: \.self) { node in
                        nodeView(node)
                            .frame(width: node.size.width, height: node.size.height)
                            .position(point(node, size))
                    }
                }
            }
            .frame(minHeight: 700)
            footer
        }
        .padding(20)
    }

    // MARK: Geometrie

    private func point(_ node: FlowNode, _ size: CGSize) -> CGPoint {
        CGPoint(x: node.anchor.x * size.width, y: node.anchor.y * size.height)
    }

    private func labelPosition(_ link: FlowLink, size: CGSize) -> CGPoint {
        CGPoint(x: link.label.x * size.width, y: link.label.y * size.height)
    }

    // MARK: Kreslení tras

    private func drawLinks(_ ctx: GraphicsContext, size: CGSize, time: TimeInterval) {
        let links = monitor.flowLinks
        let phases = animator.advance(to: time, speeds: FlowRenderer.speeds(links.map { ($0.id, $0.rate) }))
        for link in links {
            FlowRenderer.drawLink(ctx, from: point(link.from, size), to: point(link.to, size),
                                  rate: link.rate, key: link.id, phases: phases)
        }
    }

    // MARK: Uzly

    @ViewBuilder
    private func nodeView(_ node: FlowNode) -> some View {
        let s = monitor.soc
        switch node {
        case .pCPU:
            NodeBox(title: "P-jádra CPU", subtitle: Fmt.freq(s.pClusterFreq), symbol: "cpu", tint: Palette.pCore) {
                CoreBars(loads: monitor.pCoreLoads, tint: Palette.pCore)
            }
        case .eCPU:
            NodeBox(title: "E-jádra CPU", subtitle: Fmt.freq(s.eClusterFreq), symbol: "cpu", tint: Palette.eCore) {
                CoreBars(loads: monitor.eCoreLoads, tint: Palette.eCore)
            }
        case .gpu:
            NodeBox(title: "GPU", subtitle: "\(Fmt.percent(s.gpuUtilization)) · \(Fmt.freq(s.gpuFreq))", symbol: "cube.transparent", tint: Palette.gpu) {
                PulseGrid(count: monitor.chip.gpuCores, columns: 5, level: s.gpuUtilization, color: Palette.gpu, cellHeight: 22)
            }
        case .ane:
            NodeBox(title: "Neural Engine", subtitle: Fmt.percent(s.aneActivity), symbol: "brain", tint: Palette.ane) {
                PulseGrid(count: monitor.chip.aneCores, columns: 8, level: s.aneActivity, color: Palette.ane, cellHeight: 22)
            }
        case .display:
            NodeBox(title: "Displej", subtitle: s.displayEstimated ? "odhad z rozlišení" : "obnova obrazu", symbol: "display", tint: .white) {
                VStack(alignment: .leading, spacing: 4) {
                    Text((s.displayEstimated ? "≈ " : "") + Fmt.rate(s.displayLink.total))
                        .font(.system(size: 15, weight: .semibold, design: .monospaced))
                        .contentTransition(.numericText())
                    if !s.displayPorts.isEmpty {
                        Label(s.displayPorts.joined(separator: " + "), systemImage: "cable.connector")
                            .font(.system(size: 11)).foregroundStyle(.secondary).lineLimit(1)
                    }
                }
            }
        case .ssd:
            NodeBox(title: "SSD", subtitle: "\(Fmt.percent(monitor.disk.total > 0 ? Double(monitor.disk.used) / Double(monitor.disk.total) : 0)) plný", symbol: "internaldrive", tint: Palette.read) {
                HStack(spacing: 12) {
                    Text("R \(Fmt.rate(monitor.disk.readPerSec))").foregroundStyle(Palette.read)
                    Text("W \(Fmt.rate(monitor.disk.writePerSec))").foregroundStyle(Palette.write)
                }
                .font(.system(size: 11, weight: .medium, design: .monospaced))
            }
        case .fabric:
            let total = monitor.flowLinks.filter { $0.to == .fabric }.reduce(0) { $0 + $1.rate.total }
            NodeBox(title: "Fabric + SLC", subtitle: "sběrnice", symbol: "point.3.connected.trianglepath.dotted", tint: Palette.power, glow: FlowScale.level(total)) {
                HStack(alignment: .firstTextBaseline) {
                    Text(Fmt.rate(total))
                        .font(.system(size: 17, weight: .bold, design: .monospaced))
                        .foregroundStyle(Palette.power)
                    Spacer()
                    Text("SLC zásahy \(s.slcEstimated ? "≈ " : "")\(Fmt.percent(s.slcHitRate))")
                        .font(.system(size: 10, weight: .medium, design: .monospaced))
                        .foregroundStyle(.secondary)
                }
                .contentTransition(.numericText())
            }
        case .dram:
            let m = monitor.memory
            let dram = s.dramLink.total
            NodeBox(title: "Unifikovaná paměť", subtitle: Fmt.bytes(m.total), symbol: "memorychip", tint: Palette.memory, glow: FlowScale.level(dram)) {
                VStack(alignment: .leading, spacing: 6) {
                    GeometryReader { g in
                        ZStack(alignment: .leading) {
                            Capsule().fill(Color.white.opacity(0.07))
                            Capsule().fill(Palette.memory)
                                .frame(width: g.size.width * (m.total > 0 ? Double(m.used) / Double(m.total) : 0))
                        }
                    }
                    .frame(height: 8)
                    .animation(.easeInOut(duration: 0.8), value: m.used)
                    HStack {
                        Text("\(Fmt.bytes(m.used)) využito")
                        Spacer()
                        Text(FlowScale.knownBandwidth == nil ? Fmt.rate(dram) : "\(Fmt.rate(dram)) z \(FlowScale.bandwidthLabel)").foregroundStyle(Palette.memory)
                    }
                    .font(.system(size: 11, weight: .medium, design: .monospaced))
                }
            }
        }
    }

    // MARK: Hlavička a legenda

    private var header: some View {
        HStack(alignment: .firstTextBaseline) {
            VStack(alignment: .leading, spacing: 4) {
                Text("Tok dat v čipu").font(.system(size: 26, weight: .bold, design: .rounded))
                Text("Kdo právě čte a zapisuje do sdílené paměti, jakou rychlostí a jak vytížené jsou trasy")
                    .font(.system(size: 12)).foregroundStyle(.secondary)
            }
            Spacer()
            Stat(label: "Paměť celkem", value: Fmt.rate(monitor.soc.dramLink.total), color: Palette.memory, chars: 10)
            Stat(label: "Vytížení paměti", value: FlowScale.utilization(monitor.soc.dramLink.total), color: Palette.load(monitor.soc.dramLink.total / FlowScale.memoryBandwidth), chars: 7)
                .padding(.leading, 20)
        }
    }

    private var footer: some View {
        HStack(alignment: .top, spacing: 22) {
            legendDot(FlowColors.read, "čtení: paměť → komponenta")
            legendDot(FlowColors.write, "zápis: komponenta → paměť")
            HStack(spacing: 6) {
                LinearGradient(colors: [Palette.load(0), Palette.load(0.5), Palette.load(1)], startPoint: .leading, endPoint: .trailing)
                    .frame(width: 60, height: 6).clipShape(Capsule())
                Text("vytížení trasy (log. měřítko, 1 MB/s → \(FlowScale.bandwidthLabel))")
            }
            Spacer()
            Text("Komponenty Apple Silicon si data nepředávají napřímo: sdílejí jednu paměť přes fabric. " + (monitor.soc.bandwidthFromHistograms
                 ? "Tento čip nemá přímé čítače toku; hodnoty jsou odhad z histogramů řadiče výkonu (± 10 %, u malých toků víc)."
                 : "Údaje jsou z čítačů paměťového řadiče."))
                .multilineTextAlignment(.trailing)
                .frame(maxWidth: 360, alignment: .trailing)
        }
        .font(.system(size: 10))
        .foregroundStyle(.secondary)
    }

    private func legendDot(_ color: Color, _ text: String) -> some View {
        HStack(spacing: 6) {
            Circle().fill(color).frame(width: 8, height: 8).shadow(color: color, radius: 3)
            Text(text)
        }
    }
}

// MARK: - Dílčí pohledy

struct NodeBox<Content: View>: View {
    let title: String
    let subtitle: String
    let symbol: String
    let tint: Color
    var glow: Double = 0
    @ViewBuilder var content: Content

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 6) {
                Image(systemName: symbol).foregroundStyle(tint)
                Text(title).font(.system(size: 12, weight: .semibold))
                Spacer(minLength: 4)
                Text(subtitle).font(.system(size: 10, design: .monospaced)).foregroundStyle(.secondary)
                    .lineLimit(1)
            }
            content
            Spacer(minLength: 0)
        }
        .padding(12)
        .background(RoundedRectangle(cornerRadius: 14).fill(Color(red: 0.09, green: 0.10, blue: 0.13)))
        .overlay(RoundedRectangle(cornerRadius: 14).strokeBorder(tint.opacity(0.35 + 0.5 * glow), lineWidth: 1))
        .shadow(color: tint.opacity(0.15 + 0.45 * glow), radius: 6 + 14 * glow)
        .animation(.easeInOut(duration: 0.8), value: glow)
    }
}

struct CoreBars: View {
    let loads: [Double]
    let tint: Color

    var body: some View {
        HStack(alignment: .bottom, spacing: 5) {
            ForEach(Array(loads.enumerated()), id: \.offset) { _, load in
                ZStack(alignment: .bottom) {
                    RoundedRectangle(cornerRadius: 4).fill(Color.white.opacity(0.06))
                    RoundedRectangle(cornerRadius: 4)
                        .fill(LinearGradient(colors: [Palette.load(load), tint.opacity(0.6)], startPoint: .top, endPoint: .bottom))
                        .frame(height: max(2, 52 * load))
                        .shadow(color: Palette.load(load).opacity(0.6 * load), radius: 5 * load)
                }
                .frame(height: 52)
                .animation(.spring(response: 0.6, dampingFraction: 0.8), value: load)
            }
        }
    }
}

struct LinkLabel: View {
    let rate: LinkRate

    var body: some View {
        VStack(alignment: .leading, spacing: 2) {
            HStack(spacing: 4) {
                Circle().fill(FlowColors.read).frame(width: 6, height: 6)
                Text(Fmt.rate(rate.read))
            }
            HStack(spacing: 4) {
                Circle().fill(FlowColors.write).frame(width: 6, height: 6)
                Text(Fmt.rate(rate.write))
            }
            Text("vytížení \(FlowScale.utilization(rate.total))")
                .foregroundStyle(Palette.load(FlowScale.level(rate.total)))
        }
        .font(.system(size: 10, weight: .medium, design: .monospaced))
        .contentTransition(.numericText())
        .padding(.horizontal, 8).padding(.vertical, 5)
        .background(RoundedRectangle(cornerRadius: 8).fill(Color.black.opacity(0.55)))
        .overlay(RoundedRectangle(cornerRadius: 8).strokeBorder(Color.white.opacity(0.08)))
        .fixedSize()
    }
}
