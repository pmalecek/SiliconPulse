import SwiftUI

/// Hierarchie cache procesoru: jádra/L1 → L2 (za cluster) → SLC (celý čip) → DRAM.
/// Toky L2 ↔ SLC a SLC ↔ DRAM jsou z čítačů paměťového řadiče; mezi L1 a L2 macOS bez práv roota nic neměří.
struct CacheHierarchyView: View {
    let monitor: SystemMonitor
    @State private var animator = FlowAnimator()

    private let height: CGFloat = 210

    // Vodorovné rozložení sloupců (zlomky šířky) a svislé řádky clusterů.
    private enum Col { static let l1 = 0.08, l2 = 0.33, slc = 0.62, dram = 0.915, width = 0.155 }
    private let rowP: CGFloat = 0.25, rowE: CGFloat = 0.75

    private var pLink: LinkRate { monitor.soc.fabricLink("PCPU") }
    private var eLink: LinkRate { monitor.soc.fabricLink("ECPU") }
    private var cpuDram: LinkRate {
        let p = monitor.soc.dramLink("PCPU"), e = monitor.soc.dramLink("ECPU")
        return LinkRate(read: p.read + e.read, write: p.write + e.write)
    }
    /// Podíl čtení CPU, které obsloužila SLC (nemuselo se do DRAM).
    private var cpuServedBySLC: Double {
        let fabricRead = pLink.read + eLink.read
        guard fabricRead > 1e6 else { return 0 }
        return min(max(1 - cpuDram.read / fabricRead, 0), 1)
    }

    var body: some View {
        let chip = monitor.chip
        VStack(alignment: .leading, spacing: 10) {
            HStack {
                Text(L("Hierarchie cache", "Cache hierarchy")).font(.system(size: 13, weight: .semibold))
                Text(L("tok dat mezi úrovněmi", "data flow between levels")).font(.system(size: 11)).foregroundStyle(.secondary)
                Spacer()
                legend
            }
            GeometryReader { geo in
                let w = geo.size.width, h = geo.size.height
                let boxW = w * Col.width
                ZStack {
                    TimelineView(.animation(minimumInterval: 1.0 / 60)) { context in
                        Canvas { ctx, _ in
                            drawLinks(ctx, w: w, h: h, boxW: boxW, time: context.date.timeIntervalSinceReferenceDate)
                        }
                    }

                    // L1 (za jádro)
                    levelBox(title: "L1 · \(chip.pCores)×", detail: "\(kb(chip.pL1i)) I + \(kb(chip.pL1d)) D", note: L("na každé P-jádro", "per P-core"), tint: Palette.pCore)
                        .frame(width: boxW).position(x: w * Col.l1, y: h * rowP)
                    levelBox(title: "L1 · \(chip.eCores)×", detail: "\(kb(chip.eL1i)) I + \(kb(chip.eL1d)) D", note: L("na každé E-jádro", "per E-core"), tint: Palette.eCore)
                        .frame(width: boxW).position(x: w * Col.l1, y: h * rowE)

                    // L2 (za cluster)
                    levelBox(title: "L2 · \(Fmt.bytes(UInt64(chip.pL2)))", detail: Fmt.rate(pLink.total), note: L("sdílí \(chip.pCores) P-jádra", "shared by \(chip.pCores) P-cores"), tint: Palette.pCore, glow: FlowScale.level(pLink.total))
                        .frame(width: boxW).position(x: w * Col.l2, y: h * rowP)
                    levelBox(title: "L2 · \(Fmt.bytes(UInt64(chip.eL2)))", detail: Fmt.rate(eLink.total), note: L("sdílí \(chip.eCores) E-jader", "shared by \(chip.eCores) E-cores"), tint: Palette.eCore, glow: FlowScale.level(eLink.total))
                        .frame(width: boxW).position(x: w * Col.l2, y: h * rowE)

                    // SLC (celý čip)
                    slcBox.frame(width: boxW, height: h * 0.86).position(x: w * Col.slc, y: h * 0.5)

                    // DRAM
                    levelBox(title: L("Paměť", "Memory") + " · \(Fmt.bytes(chip.memoryBytes))", detail: Fmt.rate(cpuDram.total), note: L("provoz CPU do DRAM", "CPU traffic to DRAM"), tint: Palette.memory, glow: FlowScale.level(cpuDram.total))
                        .frame(width: boxW).position(x: w * Col.dram, y: h * 0.5)

                    // Popisky tras
                    rateLabel(pLink).position(x: w * (Col.l2 + Col.slc) / 2, y: h * rowP - 30)
                    rateLabel(eLink).position(x: w * (Col.l2 + Col.slc) / 2, y: h * rowE + 30)
                    rateLabel(cpuDram).position(x: w * (Col.slc + Col.dram) / 2, y: h * 0.5 - 32)
                    Text(L("neměřeno", "not measured"))
                        .font(.system(size: 9)).foregroundStyle(.tertiary)
                        .position(x: w * (Col.l1 + Col.l2) / 2, y: h * 0.5)
                }
            }
            .frame(height: height)
            Text(L("L1 a L2: velikosti z macOS, zaplnění a úspěšnost L1/L2 nelze bez práv roota změřit. Tok L2 ↔ SLC jsou data, která v L2 nebyla (a zápisy zpět). SLC: velikost \(monitor.chip.slcEstimate == nil ? "Apple neuvádí" : "je odhad z veřejných analýz (Apple ji neuvádí)"), úspěšnost z čítačů paměťového řadiče.", "L1 and L2: sizes from macOS; L1/L2 occupancy and hit rate can’t be measured without root. L2 ↔ SLC traffic is data that missed L2 (and write-backs). SLC: size \(monitor.chip.slcEstimate == nil ? "not published by Apple" : "is an estimate from public analyses (Apple doesn’t publish it)"), hit rate from memory-controller counters."))
                .font(.system(size: 10)).foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
        }
    }

    // MARK: Trasy

    private func drawLinks(_ ctx: GraphicsContext, w: CGFloat, h: CGFloat, boxW: CGFloat, time: TimeInterval) {
        let links: [(String, LinkRate)] = [("cp", pLink), ("ce", eLink), ("cd", cpuDram)]
        let phases = animator.advance(to: time, speeds: FlowRenderer.speeds(links))

        // L1 → L2: jen statická spojnice (bez dat)
        for y in [h * rowP, h * rowE] {
            var p = Path()
            p.move(to: CGPoint(x: w * Col.l1 + boxW / 2, y: y))
            p.addLine(to: CGPoint(x: w * Col.l2 - boxW / 2, y: y))
            ctx.stroke(p, with: .color(.white.opacity(0.18)), style: StrokeStyle(lineWidth: 1, dash: [2, 5]))
        }
        // L2 → SLC
        FlowRenderer.drawLink(ctx, from: CGPoint(x: w * Col.l2 + boxW / 2, y: h * rowP),
                              to: CGPoint(x: w * Col.slc - boxW / 2, y: h * rowP),
                              rate: pLink, key: "cp", phases: phases, scale: 0.7)
        FlowRenderer.drawLink(ctx, from: CGPoint(x: w * Col.l2 + boxW / 2, y: h * rowE),
                              to: CGPoint(x: w * Col.slc - boxW / 2, y: h * rowE),
                              rate: eLink, key: "ce", phases: phases, scale: 0.7)
        // SLC → DRAM
        FlowRenderer.drawLink(ctx, from: CGPoint(x: w * Col.slc + boxW / 2, y: h * 0.5),
                              to: CGPoint(x: w * Col.dram - boxW / 2, y: h * 0.5),
                              rate: cpuDram, key: "cd", phases: phases, scale: 0.7)
    }

    // MARK: Prvky

    private var slcBox: some View {
        let s = monitor.soc
        let size = monitor.chip.slcEstimate.map { "≈ " + Fmt.bytes(UInt64($0)) } ?? "?"
        return VStack(spacing: 6) {
            Text("SLC · \(size)").font(.system(size: 12, weight: .semibold))
            ZStack {
                Circle().stroke(Color.white.opacity(0.08), lineWidth: 7)
                Circle().trim(from: 0, to: s.slcHitRate)
                    .stroke(Palette.power, style: StrokeStyle(lineWidth: 7, lineCap: .round))
                    .rotationEffect(.degrees(-90))
                    .animation(.easeInOut(duration: 0.8), value: s.slcHitRate)
                VStack(spacing: 0) {
                    Text((s.slcEstimated ? "≈ " : "") + Fmt.percent(s.slcHitRate)).font(.system(size: 15, weight: .bold, design: .rounded))
                        .contentTransition(.numericText())
                    Text(s.slcEstimated ? L("odhad", "estimate") : L("zásahy", "hits")).font(.system(size: 8)).foregroundStyle(.secondary)
                }
            }
            .frame(width: 70, height: 70)
            Text(L("CPU z cache \(Fmt.percent(cpuServedBySLC))", "CPU from cache \(Fmt.percent(cpuServedBySLC))"))
                .font(.system(size: 10, weight: .medium, design: .monospaced)).foregroundStyle(Palette.power)
            Text(L("sdílí celý čip", "shared by whole chip")).font(.system(size: 9)).foregroundStyle(.secondary)
        }
        .padding(8)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(RoundedRectangle(cornerRadius: 12).fill(Color(red: 0.09, green: 0.10, blue: 0.13)))
        .overlay(RoundedRectangle(cornerRadius: 12).strokeBorder(Palette.power.opacity(0.35 + 0.5 * s.slcHitRate)))
        .shadow(color: Palette.power.opacity(0.1 + 0.4 * s.slcHitRate), radius: 4 + 10 * s.slcHitRate)
    }

    private func levelBox(title: String, detail: String, note: String, tint: Color, glow: Double = 0) -> some View {
        VStack(alignment: .leading, spacing: 3) {
            Text(title).font(.system(size: 12, weight: .semibold)).foregroundStyle(tint)
            Text(detail).font(.system(size: 11, weight: .medium, design: .monospaced))
                .contentTransition(.numericText())
            Text(note).font(.system(size: 9)).foregroundStyle(.secondary)
        }
        .lineLimit(1)
        .minimumScaleFactor(0.7)
        .padding(.horizontal, 10).padding(.vertical, 8)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(RoundedRectangle(cornerRadius: 12).fill(Color(red: 0.09, green: 0.10, blue: 0.13)))
        .overlay(RoundedRectangle(cornerRadius: 12).strokeBorder(tint.opacity(0.3 + 0.5 * glow)))
        .shadow(color: tint.opacity(0.1 + 0.4 * glow), radius: 3 + 10 * glow)
        .animation(.easeInOut(duration: 0.8), value: glow)
    }

    private func rateLabel(_ r: LinkRate) -> some View {
        VStack(alignment: .leading, spacing: 1) {
            HStack(spacing: 3) { Circle().fill(FlowColors.read).frame(width: 5, height: 5); Text(Fmt.rate(r.read)) }
            HStack(spacing: 3) { Circle().fill(FlowColors.write).frame(width: 5, height: 5); Text(Fmt.rate(r.write)) }
        }
        .font(.system(size: 9, weight: .medium, design: .monospaced))
        .foregroundStyle(.secondary)
        .fixedSize()
    }

    private var legend: some View {
        HStack(spacing: 12) {
            HStack(spacing: 4) { Circle().fill(FlowColors.read).frame(width: 6, height: 6); Text(L("čtení", "read")) }
            HStack(spacing: 4) { Circle().fill(FlowColors.write).frame(width: 6, height: 6); Text(L("zápis", "write")) }
        }
        .font(.system(size: 10)).foregroundStyle(.secondary)
    }

    private func kb(_ bytes: Int) -> String { "\(bytes / 1024) KB" }
}
