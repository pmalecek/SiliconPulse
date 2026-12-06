import SwiftUI

// MARK: - Animovaná mřížka jader (GPU, Neural Engine)

/// Mřížka jader, která „pulzuje“ podle celkové aktivity.
/// macOS neposkytuje vytížení jednotlivých jader GPU ani ANE, takže všechna jádra
/// sdílejí jednu hodnotu a liší se jen fází animace.
struct PulseGrid: View {
    let count: Int
    let columns: Int
    let level: Double
    let color: Color
    var cellHeight: CGFloat = 26

    var body: some View {
        TimelineView(.animation(minimumInterval: 1.0 / 30)) { context in
            let t = context.date.timeIntervalSinceReferenceDate
            Grid(horizontalSpacing: 6, verticalSpacing: 6) {
                ForEach(0..<rows, id: \.self) { r in
                    GridRow {
                        ForEach(0..<columns, id: \.self) { c in
                            let i = r * columns + c
                            if i < count { cell(i, t) } else { Color.clear.frame(height: cellHeight) }
                        }
                    }
                }
            }
        }
    }

    private var rows: Int { (count + columns - 1) / columns }

    private func cell(_ i: Int, _ t: Double) -> some View {
        let lvl = min(max(level, 0), 1)
        // Rychlost i amplituda pulzu rostou s aktivitou; fáze je u každého jádra jiná.
        let wave = 0.5 + 0.5 * sin(t * (1.2 + 6 * lvl) + Double(i) * 1.7 + Double(i * i) * 0.31)
        let intensity = lvl > 0.005 ? min(1, lvl * (0.55 + 0.45 * wave) + 0.08) : 0.04
        return RoundedRectangle(cornerRadius: 6)
            .fill(color.opacity(0.08 + 0.85 * intensity))
            .overlay(RoundedRectangle(cornerRadius: 6).strokeBorder(color.opacity(0.25 + 0.5 * intensity), lineWidth: 1))
            .shadow(color: color.opacity(0.7 * intensity), radius: 6 * intensity)
            .frame(height: cellHeight)
            .overlay(
                Text("\(i)").font(.system(size: 8, weight: .medium, design: .monospaced))
                    .foregroundStyle(.white.opacity(0.35 + 0.5 * intensity))
            )
    }
}

// MARK: - GPU

struct GPUCard: View {
    let monitor: SystemMonitor

    var body: some View {
        let s = monitor.soc
        Card(title: L("Grafika", "Graphics"), symbol: "cube.transparent", accent: Palette.gpu) {
            HStack(alignment: .firstTextBaseline) {
                Text(Fmt.percent(s.gpuUtilization)).font(.system(size: 28, weight: .bold, design: .rounded))
                    .contentTransition(.numericText())
                Text("\(monitor.chip.gpuCores) \(L("jader", "cores"))").foregroundStyle(.secondary)
                Spacer()
                Text(Fmt.freq(s.gpuFreq)).font(.system(size: 13, weight: .semibold, design: .monospaced))
                    .foregroundStyle(Palette.gpu)
            }
            PulseGrid(count: monitor.chip.gpuCores, columns: 5, level: s.gpuUtilization, color: Palette.gpu)
            Grid(alignment: .leading, horizontalSpacing: 20, verticalSpacing: 8) {
                GridRow {
                    Stat(label: "Renderer", value: Fmt.percent(s.gpuRenderer), color: Palette.gpu)
                    Stat(label: "Tiler", value: Fmt.percent(s.gpuTiler), color: Palette.gpu)
                    Stat(label: L("Příkon", "Power"), value: Fmt.watts(s.gpuPower), color: Palette.power)
                }
                GridRow {
                    Stat(label: L("Aktivní čas", "Active time"), value: Fmt.percent(s.gpuActive))
                    Stat(label: L("Paměť GPU", "GPU memory"), value: Fmt.bytes(s.gpuMemory))
                    Color.clear.frame(height: 1)
                }
            }
            Sparkline(series: [("GPU", monitor.gpuHistory, Palette.gpu)])
                .frame(height: 60)
        }
    }
}

// MARK: - Neural Engine

struct ANECard: View {
    let monitor: SystemMonitor

    var body: some View {
        let s = monitor.soc
        Card(title: "Neural Engine", symbol: "brain", accent: Palette.ane) {
            HStack(alignment: .firstTextBaseline) {
                Text(Fmt.percent(s.aneActivity)).font(.system(size: 28, weight: .bold, design: .rounded))
                    .contentTransition(.numericText())
                Text("\(monitor.chip.aneCores) \(L("jader", "cores"))").foregroundStyle(.secondary)
                Spacer()
                Text(s.aneActivity > 0.005 ? L("aktivní", "active") : L("v klidu", "idle"))
                    .font(.system(size: 12, weight: .medium))
                    .foregroundStyle(s.aneActivity > 0.005 ? Palette.ane : .secondary)
            }
            PulseGrid(count: monitor.chip.aneCores, columns: 8, level: s.aneActivity, color: Palette.ane)
            Grid(alignment: .leading, horizontalSpacing: 20, verticalSpacing: 8) {
                GridRow {
                    Stat(label: L("Datový tok", "Bandwidth"), value: Fmt.rate(s.aneBandwidth), color: Palette.ane)
                    Stat(label: L("Přerušení", "Interrupts"), value: "\(Int(s.aneInterrupts.rounded()))/s")
                }
            }
            Text(L("Aktivita je odhad z datového toku ANE ↔ paměť (100 % ≈ \(Int(SoCSampler.aneFullScaleBandwidth / 1e9)) GB/s); macOS přímé vytížení nezveřejňuje.", "Activity is estimated from ANE ↔ memory traffic (100 % ≈ \(Int(SoCSampler.aneFullScaleBandwidth / 1e9)) GB/s); macOS does not expose direct utilization."))
                .font(.system(size: 10))
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
            Sparkline(series: [("ANE", monitor.aneHistory, Palette.ane)])
                .frame(height: 60)
        }
    }
}

// MARK: - Napájení a teplota

struct PowerCard: View {
    let monitor: SystemMonitor

    var body: some View {
        let s = monitor.soc
        Card(title: L("Napájení a teplota", "Power and temperature"), symbol: "bolt.fill", accent: Palette.power) {
            HStack(alignment: .center, spacing: 28) {
                VStack(alignment: .leading, spacing: 10) {
                    Stat(label: L("Celý systém", "Whole system"), value: Fmt.watts(s.systemPower), color: Palette.power)
                    Stat(label: L("Čip (SoC)", "Chip (SoC)"), value: Fmt.watts(s.socPower), color: Palette.pCore)
                    Stat(label: L("Z toho GPU", "of which GPU"), value: Fmt.watts(s.gpuPower), color: Palette.gpu)
                    Stat(label: L("Teplota čipu", "Chip temperature"), value: Fmt.temp(s.socTemp), color: tempColor(s.socTemp))
                }
                .frame(width: 140, alignment: .leading)
                VStack(alignment: .leading, spacing: 4) {
                    HStack(spacing: 14) {
                        legend(L("Systém", "System"), Palette.power)
                        legend("SoC", Palette.pCore)
                        legend("GPU", Palette.gpu)
                    }
                    Sparkline(series: [("Systém", monitor.systemPowerHistory, Palette.power),
                                       ("SoC", monitor.socPowerHistory, Palette.pCore),
                                       ("GPU", monitor.gpuPowerHistory, Palette.gpu)],
                              maxY: nil)
                        .frame(height: 120)
                }
            }
        }
    }

    private func legend(_ name: String, _ color: Color) -> some View {
        HStack(spacing: 5) {
            Circle().fill(color).frame(width: 7, height: 7)
            Text(name).font(.system(size: 10)).foregroundStyle(.secondary)
        }
    }

    private func tempColor(_ c: Double) -> Color {
        c >= 90 ? .red : c >= 70 ? .orange : .green
    }
}
