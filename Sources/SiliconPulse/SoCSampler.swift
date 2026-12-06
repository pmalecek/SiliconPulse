import Foundation
import IOKit
import CoreGraphics
import CSMC

// MARK: - Neveřejné API IOReport (libIOReport.dylib)

private typealias IOReportSubscriptionRef = OpaquePointer

@_silgen_name("IOReportCopyChannelsInGroup")
private func IOReportCopyChannelsInGroup(_ group: CFString?, _ subgroup: CFString?, _ a: UInt64, _ b: UInt64, _ c: UInt64) -> Unmanaged<CFMutableDictionary>?
@_silgen_name("IOReportMergeChannels")
private func IOReportMergeChannels(_ a: CFMutableDictionary, _ b: CFMutableDictionary, _ c: CFTypeRef?)
@_silgen_name("IOReportCreateSubscription")
private func IOReportCreateSubscription(_ a: UnsafeRawPointer?, _ channels: CFMutableDictionary, _ subbed: UnsafeMutablePointer<Unmanaged<CFMutableDictionary>?>, _ b: UInt64, _ c: CFTypeRef?) -> IOReportSubscriptionRef?
@_silgen_name("IOReportCreateSamples")
private func IOReportCreateSamples(_ sub: IOReportSubscriptionRef, _ channels: CFMutableDictionary, _ c: CFTypeRef?) -> Unmanaged<CFDictionary>?
@_silgen_name("IOReportCreateSamplesDelta")
private func IOReportCreateSamplesDelta(_ a: CFDictionary, _ b: CFDictionary, _ c: CFTypeRef?) -> Unmanaged<CFDictionary>?
@_silgen_name("IOReportChannelGetGroup")
private func IOReportChannelGetGroup(_ ch: CFDictionary) -> Unmanaged<CFString>?
@_silgen_name("IOReportChannelGetSubGroup")
private func IOReportChannelGetSubGroup(_ ch: CFDictionary) -> Unmanaged<CFString>?
@_silgen_name("IOReportChannelGetChannelName")
private func IOReportChannelGetChannelName(_ ch: CFDictionary) -> Unmanaged<CFString>?
@_silgen_name("IOReportChannelGetUnitLabel")
private func IOReportChannelGetUnitLabel(_ ch: CFDictionary) -> Unmanaged<CFString>?
@_silgen_name("IOReportSimpleGetIntegerValue")
private func IOReportSimpleGetIntegerValue(_ ch: CFDictionary, _ i: Int32) -> Int64
@_silgen_name("IOReportStateGetCount")
private func IOReportStateGetCount(_ ch: CFDictionary) -> Int32
@_silgen_name("IOReportStateGetNameForIndex")
private func IOReportStateGetNameForIndex(_ ch: CFDictionary, _ i: Int32) -> Unmanaged<CFString>?
@_silgen_name("IOReportStateGetResidency")
private func IOReportStateGetResidency(_ ch: CFDictionary, _ i: Int32) -> Int64

// MARK: - Výsledek měření

struct SoCSnapshot {
    /// Frekvence jednotlivých jader v MHz (index = logical-cpu-id), 0 = jádro spí.
    var coreFreqs: [Double] = []
    var eClusterFreq: Double = 0
    var pClusterFreq: Double = 0

    var gpuUtilization: Double = 0      // 0…1 (IOKit Device Utilization)
    var gpuRenderer: Double = 0
    var gpuTiler: Double = 0
    var gpuFreq: Double = 0             // MHz (průměr za aktivní dobu)
    var gpuActive: Double = 0           // podíl času mimo stav OFF
    var gpuPower: Double = 0            // W
    var gpuMemory: UInt64 = 0           // alokovaná paměť GPU

    var aneBandwidth: Double = 0        // B/s čtení + zápis
    var aneInterrupts: Double = 0       // přerušení za sekundu
    var aneActivity: Double = 0         // 0…1, odhad z datového toku

    /// Odhad toku displejů z rozlišení (viz DisplayEstimator).
    var displayEstimate = LinkRate()
    /// Porty připojených displejů („interní“, „HDMI“, „USB-C“ …).
    var displayPorts: [String] = []

    /// Datové toky z paměťového řadiče (AMC Perf Counters), název kanálu → B/s.
    var amcRates: [String: Double] = [:]

    /// System Level Cache: data obsloužená z cache (zásahy) a data, pro která se muselo do DRAM (výpadky), B/s.
    var slcHits: Double = 0
    var slcMisses: Double = 0
    /// Úspěšnost SLC. Z přímých čítačů (DSID), jinak odhad z poměru provozu fabric/DRAM.
    var slcHitRate: Double {
        if slcHits + slcMisses > 0 { return slcHits / (slcHits + slcMisses) }
        let fabric = fabricTotal, dram = dramLink.total
        return fabric > 1e6 ? min(max(1 - dram / fabric, 0), 1) : 0
    }
    /// true = úspěšnost SLC je jen odhad (čip nemá čítače DSID, např. M4 Pro).
    var slcEstimated: Bool { slcHits + slcMisses == 0 }

    /// Zdroj datových toků: přímé čítače paměťového řadiče, nebo histogramy PMP (čipy bez „AMC Stats“).
    var bandwidthFromHistograms = false

    var systemPower: Double = 0         // W, SMC PSTR
    var socPower: Double = 0            // W, SMC PHPS
    var socTemp: Double = 0             // °C, maximum senzorů čipu
}

// MARK: - Toky dat přes fabric

struct LinkRate {
    /// Čtení: data tečou z paměti do komponenty.
    var read: Double = 0
    /// Zápis: data tečou z komponenty do paměti.
    var write: Double = 0
    var total: Double { read + write }
}

extension SoCSnapshot {
    /// Patří kanál danému agentovi? Přijímá i očíslované varianty (např. „PCPU0“, „PCPU1“, „ANE0“
    /// u čipů Pro/Max/Ultra), ale ne jiné agenty se stejným začátkem (např. „DISPEXT0“ pro „DISP“).
    private static func belongs(_ name: String, to agent: String) -> Bool {
        guard name.hasPrefix(agent) else { return false }
        let rest = name.dropFirst(agent.count).drop(while: \.isNumber)
        return rest.first == " "
    }

    private func sum(_ agent: String, where match: (String) -> Bool) -> LinkRate {
        var r = LinkRate()
        for (name, v) in amcRates where Self.belongs(name, to: agent) && match(name) {
            if name.hasSuffix(" RD") { r.read += v } else if name.hasSuffix(" WR") { r.write += v }
        }
        return r
    }

    /// Součet čtení/zápisu daného agenta na úrovni fabricu (kanály „<AGENT> … AF RD/WR“).
    func fabricLink(_ agent: String) -> LinkRate { sum(agent) { $0.contains("AF ") } }

    /// Celkový provoz všech agentů na fabricu (kanály „… AF RD/WR“).
    var fabricTotal: Double {
        amcRates.filter { ($0.key.hasSuffix(" RD") || $0.key.hasSuffix(" WR")) && $0.key.contains("AF ") }.values.reduce(0, +)
    }

    /// Naměřený tok všech displejů: vestavěný (DISP) i externí (DISPEXT0, DISPEXT1 …).
    var measuredDisplayLink: LinkRate {
        let a = fabricLink("DISP"), b = fabricLink("DISPEXT")
        return LinkRate(read: a.read + b.read, write: a.write + b.write)
    }

    /// Tok displejů. Když čip pro aktivní displej nic nehlásí (např. externí monitor u Mac mini),
    /// použije se odhad z rozlišení a obnovovací frekvence (displayEstimated = true).
    var displayLink: LinkRate { displayEstimated ? displayEstimate : measuredDisplayLink }
    var displayEstimated: Bool { measuredDisplayLink.total < 1e6 && displayEstimate.total > 0 }

    /// Provoz agenta přímo do DRAM (kanály „<AGENT> DCS RD/WR“), tj. co neobsloužila SLC.
    func dramLink(_ agent: String) -> LinkRate { sum(agent) { $0.contains(" DCS ") } }

    /// Provoz mezi fabricem a DRAM (souhrnné kanály „DCS RD/WR“, případně „DCS0 RD“ … za každý řadič).
    var dramLink: LinkRate {
        var r = LinkRate()
        for (name, v) in amcRates {
            let parts = name.split(separator: " ")
            guard parts.count == 2, parts[0].hasPrefix("DCS"), parts[0].dropFirst(3).allSatisfy(\.isNumber) else { continue }
            if parts[1] == "RD" { r.read += v } else if parts[1] == "WR" { r.write += v }
        }
        return r
    }
}

// MARK: - Sampler

final class SoCSampler {
    /// Datový tok ANE, který považujeme za „plné vytížení“ (naměřeno na M4 při klasifikaci obrázků ≈ 6 GB/s).
    static let aneFullScaleBandwidth = 8e9

    /// Ladění: `--pmp` ignoruje přímé čítače AMC a použije histogramy PMP (jako na M4 Pro).
    static let forceHistograms = CommandLine.arguments.contains("--pmp")

    private var subscription: IOReportSubscriptionRef?
    private var subscribed: CFMutableDictionary?
    private var lastSample: CFDictionary?
    private var lastTime = Date()

    private let eFreqs: [Double]
    private let pFreqs: [Double]
    private let gpuFreqs: [Double]
    private let eCores: Int
    private var tempKeys: [String] = []

    init(eCores: Int) {
        self.eCores = eCores
        let tables = Self.loadFrequencyTables()
        eFreqs = tables.e; pFreqs = tables.p; gpuFreqs = tables.gpu
        setupIOReport()
        if smc_open() == 0 { tempKeys = Self.findTemperatureKeys() }
        _ = sample()
    }

    // MARK: Nastavení

    private func setupIOReport() {
        let wanted: [(String, String?)] = [
            ("Energy Model", nil),
            ("CPU Stats", "CPU Core Performance States"),
            ("CPU Stats", "CPU Complex Performance States"),
            ("GPU Stats", "GPU Performance States"),
            ("AMC Stats", nil),
            ("PMP", "DSID Stats"),
            ("PMP", "AF BW"),
            ("PMP", "DCS BW"),
            ("Interrupt Statistics (by index)", "ane 0"),
        ]
        var merged: CFMutableDictionary?
        for (group, sub) in wanted {
            guard let ch = IOReportCopyChannelsInGroup(group as CFString, sub as CFString?, 0, 0, 0)?.takeRetainedValue() else { continue }
            if let m = merged { IOReportMergeChannels(m, ch, nil) } else { merged = ch }
        }
        guard let channels = merged else { return }
        var subbed: Unmanaged<CFMutableDictionary>?
        subscription = IOReportCreateSubscription(nil, channels, &subbed, 0, nil)
        subscribed = subbed?.takeRetainedValue()
    }

    /// Tabulky frekvencí z uzlu `pmgr` (CPU v kHz, GPU v Hz) → MHz.
    private static func loadFrequencyTables() -> (e: [Double], p: [Double], gpu: [Double]) {
        let service = IOServiceGetMatchingService(kIOMainPortDefault, IOServiceNameMatching("pmgr"))
        guard service != 0 else { return ([], [], []) }
        defer { IOObjectRelease(service) }
        func table(_ key: String) -> [UInt32] {
            guard let data = IORegistryEntryCreateCFProperty(service, key as CFString, kCFAllocatorDefault, 0)?.takeRetainedValue() as? Data else { return [] }
            let words = data.withUnsafeBytes { Array($0.bindMemory(to: UInt32.self)) }
            return stride(from: 0, to: words.count - 1, by: 2).map { words[$0] }
        }
        let e = table("voltage-states1-sram").map { Double($0) / 1000 }
        let p = table("voltage-states5-sram").map { Double($0) / 1000 }
        let g = table("voltage-states9").map { Double($0) / 1_000_000 }
        return (e, p, g)
    }

    /// Teplotní senzory čipu (na M4 řady TPDx / TRDx).
    private static func findTemperatureKeys() -> [String] {
        var keys: [String] = []
        var buf = [CChar](repeating: 0, count: 5)
        for i in 0..<smc_key_count() {
            guard smc_key_at(i, &buf) == 0 else { continue }
            let name = String(cString: buf)
            guard name.hasPrefix("TPD") || name.hasPrefix("TRD") else { continue }
            var v: Float = 0
            if smc_read_float(name, &v) == 0, v > 0, v < 150 { keys.append(name) }
        }
        return keys
    }

    // MARK: Měření

    func sample() -> SoCSnapshot {
        var snap = SoCSnapshot()
        snap.coreFreqs = []
        readIOReport(into: &snap)
        readGPUStatistics(into: &snap)
        readSMC(into: &snap)
        return snap
    }

    private func readIOReport(into snap: inout SoCSnapshot) {
        guard let sub = subscription, let subscribed,
              let current = IOReportCreateSamples(sub, subscribed, nil)?.takeRetainedValue() else { return }
        let now = Date()
        defer { lastSample = current; lastTime = now }
        guard let previous = lastSample,
              let delta = IOReportCreateSamplesDelta(previous, current, nil)?.takeRetainedValue(),
              let items = (delta as NSDictionary)["IOReportChannels"] as? [NSDictionary] else { return }
        let dt = max(now.timeIntervalSince(lastTime), 0.001)

        var coreFreq: [Int: Double] = [:]
        var histograms: [(name: String, dram: Bool, sum: Double, samples: Double)] = []

        for item in items {
            let ch = item as CFDictionary
            let group = IOReportChannelGetGroup(ch)?.takeUnretainedValue() as String? ?? ""
            let subgroup = IOReportChannelGetSubGroup(ch)?.takeUnretainedValue() as String? ?? ""
            let name = IOReportChannelGetChannelName(ch)?.takeUnretainedValue() as String? ?? ""

            switch (group, subgroup) {
            case ("Energy Model", _) where name == "GPU Energy":
                let unit = IOReportChannelGetUnitLabel(ch)?.takeUnretainedValue() as String? ?? "nJ"
                snap.gpuPower = Double(IOReportSimpleGetIntegerValue(ch, 0)) * Self.joules(unit) / dt

            case ("CPU Stats", "CPU Core Performance States"):
                let isE = name.hasPrefix("ECPU"), isP = name.hasPrefix("PCPU")
                guard isE || isP, let n = Int(name.dropFirst(4)) else { continue }
                let index = isE ? n : eCores + n
                coreFreq[index] = averageFrequency(ch, table: isE ? eFreqs : pFreqs).freq

            case ("CPU Stats", "CPU Complex Performance States"):
                if name == "ECPU" { snap.eClusterFreq = averageFrequency(ch, table: eFreqs).freq }
                if name == "PCPU" { snap.pClusterFreq = averageFrequency(ch, table: pFreqs).freq }

            case ("GPU Stats", "GPU Performance States") where name == "GPUPH":
                // Tabulka GPU začíná stavem OFF (0 Hz), stejně jako stavy v IOReportu.
                let r = averageFrequency(ch, table: Array(gpuFreqs.dropFirst()))
                snap.gpuFreq = r.freq
                snap.gpuActive = r.active

            case ("AMC Stats", let sub) where sub.contains("Perf") && !Self.forceHistograms:
                // Čipy s více paměťovými řadiči hlásí stejné kanály vícekrát → sčítáme.
                let bytes = max(0, IOReportSimpleGetIntegerValue(ch, 0))
                snap.amcRates[name, default: 0] += Double(bytes) / dt

            case ("PMP", "DSID Stats"):
                let v = Double(max(0, IOReportSimpleGetIntegerValue(ch, 0))) / dt
                if name.hasSuffix("Hits") { snap.slcHits += v } else if name.hasSuffix("Misses") { snap.slcMisses += v }

            case ("PMP", let sub) where sub == "AF BW" || sub == "DCS BW":
                // Histogram: kolik vzorků připadlo na pásmo „≤ N GB/s“. Průměr počítáme ze středů pásem,
                // první pásmo (většinou klid) jako ¼ jeho šířky. Kalibrováno na M4 proti přímým čítačům
                // AMC: odchylka ~5–10 % při zátěži, u téměř nečinných komponent víc.
                guard !name.contains("+") else { continue }   // „RD+WR“ je jen součet
                var sum = 0.0, samples = 0.0, lower = 0.0
                for i in 0..<IOReportStateGetCount(ch) {
                    let label = IOReportStateGetNameForIndex(ch, i)?.takeUnretainedValue() as String? ?? ""
                    let upper = Self.bytesPerSecond(label) ?? lower
                    let count = Double(max(0, IOReportStateGetResidency(ch, i)))
                    sum += count * (i == 0 ? upper / 4 : (lower + upper) / 2)
                    samples += count
                    lower = upper
                }
                histograms.append((name, sub == "DCS BW", sum, samples))

            case (_, "ane 0") where name.contains("First Level Interrupt Handler Count"):
                snap.aneInterrupts = Double(max(0, IOReportSimpleGetIntegerValue(ch, 0))) / dt

            default: break
            }
        }

        if snap.amcRates.isEmpty && !histograms.isEmpty {
            snap.amcRates = Self.ratesFromHistograms(histograms)
            snap.bandwidthFromHistograms = true
        }

        let coreCount = coreFreq.keys.max().map { $0 + 1 } ?? 0
        snap.coreFreqs = (0..<coreCount).map { coreFreq[$0] ?? 0 }
        snap.aneBandwidth = snap.fabricLink("ANE").total
        snap.displayEstimate = DisplayEstimator.estimate()
        snap.displayPorts = DisplayPorts.current()
        snap.aneActivity = min(1, snap.aneBandwidth / Self.aneFullScaleBandwidth)
    }

    /// Hranice pásma histogramu („4GB/s“, „500MB/s“, „250 KB/s“) v B/s.
    static func bytesPerSecond(_ label: String) -> Double? {
        let t = label.trimmingCharacters(in: .whitespaces).uppercased()
        let units: [(String, Double)] = [("GB/S", 1e9), ("MB/S", 1e6), ("KB/S", 1e3), ("B/S", 1)]
        for (unit, factor) in units where t.hasSuffix(unit) {
            let number = t.dropLast(unit.count).trimmingCharacters(in: .whitespaces).replacingOccurrences(of: ",", with: ".")
            return Double(number).map { $0 * factor }
        }
        return nil
    }

    /// Převede histogramy PMP na stejné názvy kanálů, jaké používá „AMC Stats“
    /// (např. „PACC1 RD“ → „PCPU1 AF RD“, „AGX WR“ v DCS → „GFX DCS WR“).
    private static func ratesFromHistograms(_ h: [(name: String, dram: Bool, sum: Double, samples: Double)]) -> [String: Double] {
        // Okno měření = nejvyšší počet vzorků (agent, který měl celou dobu nějaký vzorek).
        let window = h.map(\.samples).max() ?? 0
        guard window > 0 else { return [:] }
        let agents = [("PACC", "PCPU"), ("EACC", "ECPU"), ("AGX", "GFX"), ("DISPINT", "DISP"), ("DISP", "DISP"),
                      ("DISPEXT", "DISPEXT"), ("ANE", "ANE"), ("ANS", "ANS")]
        var rates: [String: Double] = [:]
        for e in h {
            let dir = e.name.hasSuffix(" RD") ? "RD" : e.name.hasSuffix(" WR") ? "WR" : nil
            guard let dir else { continue }
            let rate = e.sum / window
            let prefix = e.name.prefix { $0 != " " }
            // AMCC = celý paměťový řadič → celkový provoz DRAM (ostatní agenti jsou jeho části).
            if e.dram && prefix == "AMCC" { rates["DCS \(dir)", default: 0] += rate }
            for (pmp, app) in agents where prefix.hasPrefix(pmp) && prefix.dropFirst(pmp.count).allSatisfy(\.isNumber) {
                let digits = prefix.dropFirst(pmp.count)
                let key = "\(app)\(digits)\(e.dram ? " DCS" : " AF") \(dir)"
                rates[key, default: 0] += rate
            }
        }
        return rates
    }

    /// Vážený průměr frekvence přes aktivní stavy (bez IDLE/OFF) a podíl aktivního času.
    private func averageFrequency(_ ch: CFDictionary, table: [Double]) -> (freq: Double, active: Double) {
        let count = IOReportStateGetCount(ch)
        var total: Double = 0, activeTime: Double = 0, weighted: Double = 0
        var activeIndex = 0
        for i in 0..<count {
            let residency = Double(IOReportStateGetResidency(ch, i))
            total += residency
            let state = IOReportStateGetNameForIndex(ch, i)?.takeUnretainedValue() as String? ?? ""
            if state == "IDLE" || state == "OFF" || state == "DOWN" { continue }
            if activeIndex < table.count {
                weighted += residency * table[activeIndex]
                activeTime += residency
            }
            activeIndex += 1
        }
        return (activeTime > 0 ? weighted / activeTime : 0, total > 0 ? activeTime / total : 0)
    }

    private static func joules(_ unit: String) -> Double {
        switch unit.trimmingCharacters(in: .whitespaces) {
        case "mJ": 1e-3
        case "uJ", "µJ": 1e-6
        case "nJ": 1e-9
        default: 1e-9
        }
    }

    private func readGPUStatistics(into snap: inout SoCSnapshot) {
        let service = IOServiceGetMatchingService(kIOMainPortDefault, IOServiceMatching("AGXAccelerator"))
        guard service != 0 else { return }
        defer { IOObjectRelease(service) }
        guard let stats = IORegistryEntryCreateCFProperty(service, "PerformanceStatistics" as CFString, kCFAllocatorDefault, 0)?
            .takeRetainedValue() as? [String: Any] else { return }
        snap.gpuUtilization = Double((stats["Device Utilization %"] as? Int) ?? 0) / 100
        snap.gpuRenderer = Double((stats["Renderer Utilization %"] as? Int) ?? 0) / 100
        snap.gpuTiler = Double((stats["Tiler Utilization %"] as? Int) ?? 0) / 100
        snap.gpuMemory = UInt64((stats["Alloc system memory"] as? Int) ?? 0)
    }

    private func readSMC(into snap: inout SoCSnapshot) {
        var v: Float = 0
        if smc_read_float("PSTR", &v) == 0 { snap.systemPower = Double(v) }
        if smc_read_float("PHPS", &v) == 0 { snap.socPower = Double(v) }
        var maxTemp: Float = 0
        for key in tempKeys where smc_read_float(key, &v) == 0 { maxTemp = max(maxTemp, v) }
        snap.socTemp = Double(maxTemp)
    }
}

// MARK: - Diagnostika

@_silgen_name("IOReportCopyAllChannels")
private func IOReportCopyAllChannels(_ a: UInt64, _ b: UInt64) -> Unmanaged<CFMutableDictionary>?

/// `SiliconPulse --diagnose` uloží na plochu přehled skupin a čítačů IOReport.
/// Slouží k doladění aplikace pro čipy, na kterých nebyla testována.
/// Obsahuje jen údaje o hardwaru (názvy čítačů a jejich hodnoty), nic osobního.
enum Diagnostics {
    static func run() -> URL? {
        var out = "SiliconPulse – diagnostika\n"
        out += "Čip: \(sysctlString("machdep.cpu.brand_string") ?? "?")\n"
        out += "macOS: \(ProcessInfo.processInfo.operatingSystemVersionString)\n"
        out += "Propustnost paměti: \(ChipInfo.load().memoryBandwidth.map { "\($0 / 1e9) GB/s" } ?? "neznámá")\n"
        for level in 0..<(sysctlInt("hw.nperflevels") ?? 0) {
            out += "perflevel\(level): \(sysctlString("hw.perflevel\(level).name") ?? "?") × \(sysctlInt("hw.perflevel\(level).logicalcpu") ?? 0)\n"
        }

        guard let all = IOReportCopyAllChannels(0, 0)?.takeRetainedValue() else {
            out += "\nIOReport nevrátil žádné kanály.\n"
            return write(out)
        }
        var subbed: Unmanaged<CFMutableDictionary>?
        guard let sub = IOReportCreateSubscription(nil, all, &subbed, 0, nil), let channels = subbed?.takeRetainedValue(),
              let a = IOReportCreateSamples(sub, channels, nil)?.takeRetainedValue() else {
            out += "\nNepodařilo se přihlásit k odběru IOReport.\n"
            return write(out)
        }
        Thread.sleep(forTimeInterval: 1)
        guard let b = IOReportCreateSamples(sub, channels, nil)?.takeRetainedValue(),
              let delta = IOReportCreateSamplesDelta(a, b, nil)?.takeRetainedValue(),
              let items = (delta as NSDictionary)["IOReportChannels"] as? [NSDictionary] else { return write(out) }

        var groups: [String: Int] = [:]
        var detail: [String] = []
        for item in items {
            let ch = item as CFDictionary
            let g = IOReportChannelGetGroup(ch)?.takeUnretainedValue() as String? ?? ""
            let s = IOReportChannelGetSubGroup(ch)?.takeUnretainedValue() as String? ?? ""
            let n = IOReportChannelGetChannelName(ch)?.takeUnretainedValue() as String? ?? ""
            let u = IOReportChannelGetUnitLabel(ch)?.takeUnretainedValue() as String? ?? ""
            groups["\(g) | \(s)", default: 0] += 1
            let relevant = g.hasPrefix("AMC") || g.hasPrefix("PMP") || g.contains("Fabric")
                || n.hasSuffix(" RD") || n.hasSuffix(" WR") || n.contains("ANE") || g == "Energy Model"
            if relevant && !g.hasPrefix("Interrupt") {
                var value = "\(IOReportSimpleGetIntegerValue(ch, 0))"
                if g == "PMP" && n.contains("DISP") {
                    // Histogramy displeje vypisujeme celé: popisky pásem a počty vzorků.
                    value = (0..<max(0, IOReportStateGetCount(ch))).map {
                        "\(IOReportStateGetNameForIndex(ch, $0)?.takeUnretainedValue() as String? ?? "?")=\(IOReportStateGetResidency(ch, $0))"
                    }.joined(separator: " ")
                    if value.isEmpty { value = "(žádná pásma)" }
                }
                detail.append("\(g) | \(s) | \(n) | \(u) | \(value)")
            }
        }
        out += "\n== Skupiny IOReport (skupina | podskupina: počet kanálů) ==\n"
        out += groups.sorted { $0.key < $1.key }.map { "\($0.key): \($0.value)" }.joined(separator: "\n")
        out += "\n\n== Relevantní kanály (skupina | podskupina | kanál | jednotka | hodnota za 1 s) ==\n"
        out += detail.sorted().joined(separator: "\n")

        let snap = SoCSampler(eCores: sysctlInt("hw.perflevel1.logicalcpu") ?? 0)
        Thread.sleep(forTimeInterval: 1)
        let s = snap.sample()
        out += "\n\n== Co z toho počítá aplikace ==\n"
        for agent in ["PCPU", "ECPU", "GFX", "ANE", "DISP", "DISPEXT", "ANS"] {
            let l = s.fabricLink(agent)
            out += "\(agent): čtení \(Int(l.read)) B/s, zápis \(Int(l.write)) B/s\n"
        }
        out += "Displeje: naměřeno \(Int(s.measuredDisplayLink.total)) B/s, odhad z rozlišení \(Int(s.displayEstimate.total)) B/s\n"
        out += DisplayEstimator.describe()
        out += "Porty displejů: \(DisplayPorts.read().map(\.port).joined(separator: ", "))\n"
        out += DisplayPorts.read().map { "  framebuffer: \($0.raw)\n" }.joined()
        out += "DRAM: čtení \(Int(s.dramLink.read)) B/s, zápis \(Int(s.dramLink.write)) B/s\n"
        out += "SLC: zásahy \(Int(s.slcHits)) B/s, výpadky \(Int(s.slcMisses)) B/s, úspěšnost \(Int(s.slcHitRate * 100)) %\(s.slcEstimated ? " (odhad)" : "")\n"
        out += "Zdroj toků: \(s.bandwidthFromHistograms ? "histogramy PMP" : "čítače AMC")\n"
        out += "AMC kanálů zachyceno: \(s.amcRates.count)\n"
        return write(out)
    }

    private static func write(_ text: String) -> URL? {
        let args = CommandLine.arguments
        var url: URL
        if let i = args.firstIndex(of: "--diagnose"), i + 1 < args.count, !args[i + 1].hasPrefix("--") {
            url = URL(fileURLWithPath: args[i + 1])
        } else {
            // Na ploše nikdy nepřepíše starší diagnostiku: další soubory dostanou číslo.
            let desktop = FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("Desktop")
            url = desktop.appendingPathComponent("SiliconPulse-diagnostika.txt")
            var n = 2
            while FileManager.default.fileExists(atPath: url.path) {
                url = desktop.appendingPathComponent("SiliconPulse-diagnostika-\(n).txt"); n += 1
            }
        }
        do { try text.write(to: url, atomically: true, encoding: .utf8); return url } catch { return nil }
    }
}


// MARK: - Odhad toku displejů

/// Displej při každém obnovení obrazu přečte celý snímek z paměti. Tok ≈ šířka × výška × frekvence
/// × 4 B × komprese. Kompresi (~0,45) jsme naměřili na M4 proti přímým čítačům (0,78 vs. 1,83 GB/s).
enum DisplayEstimator {
    static let compression = 0.45

    static func estimate() -> LinkRate {
        LinkRate(read: modes().reduce(0) { $0 + $1.bytesPerSecond } * compression, write: 0)
    }

    static func describe() -> String {
        modes().map { "  displej \($0.width)×\($0.height) @ \(Int($0.hz)) Hz\($0.builtin ? " (vestavěný)" : "")\n" }.joined()
    }

    private struct Mode { let width: Int, height: Int, hz: Double, builtin: Bool
        var bytesPerSecond: Double { Double(width * height) * hz * 4 } }

    private static func modes() -> [Mode] {
        var ids = [CGDirectDisplayID](repeating: 0, count: 16)
        var count: UInt32 = 0
        guard CGGetActiveDisplayList(16, &ids, &count) == .success else { return [] }
        return ids.prefix(Int(count)).compactMap { id in
            guard CGDisplayIsAsleep(id) == 0, let m = CGDisplayCopyDisplayMode(id) else { return nil }
            return Mode(width: m.pixelWidth, height: m.pixelHeight, hz: m.refreshRate > 0 ? m.refreshRate : 60,
                        builtin: CGDisplayIsBuiltin(id) != 0)
        }
    }
}


// MARK: - Port displeje

/// Přes jaký port je displej připojen. Čte framebuffery (IOMobileFramebufferShim): bez „external“ jde o
/// vestavěný panel, u externích určuje port slovník „Transport“ (Downstream HDMI / DP).
enum DisplayPorts {
    struct Info { let port: String; let raw: String }

    private static var cache: (time: Date, ports: [String])?

    /// Výsledek se obnovuje nejvýš jednou za 5 s (registr se mění jen při připojení displeje).
    static func current() -> [String] {
        if let c = cache, Date().timeIntervalSince(c.time) < 5 { return c.ports }
        let ports = read().map(\.port)
        cache = (Date(), ports)
        return ports
    }

    static func read() -> [Info] {
        var iterator: io_iterator_t = 0
        guard IOServiceGetMatchingServices(kIOMainPortDefault, IOServiceMatching("IOMobileFramebufferShim"), &iterator) == KERN_SUCCESS else { return [] }
        defer { IOObjectRelease(iterator) }
        var result: [Info] = []
        while case let service = IOIteratorNext(iterator), service != 0 {
            defer { IOObjectRelease(service) }
            var props: Unmanaged<CFMutableDictionary>?
            guard IORegistryEntryCreateCFProperties(service, &props, kCFAllocatorDefault, 0) == KERN_SUCCESS,
                  let d = props?.takeRetainedValue() as? [String: Any] else { continue }
            // Jen framebuffery s připojeným displejem.
            guard d["DisplayAttributes"] != nil else { continue }
            let external = (d["external"] as? Bool) ?? false
            let transport = d["Transport"] as? [String: Any]
            let down = (transport?["Downstream"] as? String) ?? ""
            let up = (transport?["Upstream"] as? String) ?? ""
            let port: String
            if !external { port = "interní" }
            else if down.uppercased().contains("HDMI") { port = "HDMI" }
            else if down.uppercased().contains("DP") || up.uppercased().contains("DP") { port = "USB-C / Thunderbolt" }
            else if !down.isEmpty { port = down }
            else { port = "externí" }
            // Pro diagnostiku: všechny krátké vlastnosti framebufferu (hledáme verzi HDMI / rychlost linky).
            let extra = d.keys.sorted().compactMap { k -> String? in
                let v = "\(d[k]!)".replacingOccurrences(of: "\n", with: " ")
                return v.count <= 300 ? "\(k)=\(v)" : "\(k)=(\(v.count) znaků)"
            }.joined(separator: "\n    ")
            result.append(Info(port: port, raw: "external=\(external) Transport=\(transport.map { "\($0)" } ?? "—")\n    \(extra)"))
        }
        return result
    }
}
