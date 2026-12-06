import Foundation
import IOKit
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

    /// Datové toky z paměťového řadiče (AMC Perf Counters), název kanálu → B/s.
    var amcRates: [String: Double] = [:]

    /// System Level Cache: data obsloužená z cache (zásahy) a data, pro která se muselo do DRAM (výpadky), B/s.
    var slcHits: Double = 0
    var slcMisses: Double = 0
    var slcHitRate: Double { slcHits + slcMisses > 0 ? slcHits / (slcHits + slcMisses) : 0 }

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
    /// Součet čtení/zápisu daného agenta na úrovni fabricu (kanály „<AGENT> … AF RD/WR“).
    func fabricLink(_ agent: String) -> LinkRate {
        var r = LinkRate()
        for (name, v) in amcRates where name.hasPrefix(agent + " ") && name.contains("AF ") {
            if name.hasSuffix(" RD") { r.read += v } else if name.hasSuffix(" WR") { r.write += v }
        }
        return r
    }

    /// Provoz agenta přímo do DRAM (kanály „<AGENT> DCS RD/WR“), tj. co neobsloužila SLC.
    func dramLink(_ agent: String) -> LinkRate {
        LinkRate(read: amcRates["\(agent) DCS RD"] ?? 0, write: amcRates["\(agent) DCS WR"] ?? 0)
    }

    /// Provoz mezi fabricem a DRAM.
    var dramLink: LinkRate { LinkRate(read: amcRates["DCS RD"] ?? 0, write: amcRates["DCS WR"] ?? 0) }
}

// MARK: - Sampler

final class SoCSampler {
    /// Datový tok ANE, který považujeme za „plné vytížení“ (naměřeno na M4 při klasifikaci obrázků ≈ 6 GB/s).
    static let aneFullScaleBandwidth = 8e9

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
            ("AMC Stats", "Perf Counters"),
            ("PMP", "DSID Stats"),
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
        var aneBytes: Int64 = 0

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

            case ("AMC Stats", "Perf Counters"):
                let bytes = max(0, IOReportSimpleGetIntegerValue(ch, 0))
                snap.amcRates[name, default: 0] += Double(bytes) / dt
                if name.hasPrefix("ANE NRT AF") { aneBytes += bytes }

            case ("PMP", "DSID Stats"):
                let v = Double(max(0, IOReportSimpleGetIntegerValue(ch, 0))) / dt
                if name.hasSuffix("Hits") { snap.slcHits += v } else if name.hasSuffix("Misses") { snap.slcMisses += v }

            case (_, "ane 0") where name.contains("First Level Interrupt Handler Count"):
                snap.aneInterrupts = Double(max(0, IOReportSimpleGetIntegerValue(ch, 0))) / dt

            default: break
            }
        }

        let coreCount = coreFreq.keys.max().map { $0 + 1 } ?? 0
        snap.coreFreqs = (0..<coreCount).map { coreFreq[$0] ?? 0 }
        snap.aneBandwidth = Double(aneBytes) / dt
        snap.aneActivity = min(1, snap.aneBandwidth / Self.aneFullScaleBandwidth)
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
