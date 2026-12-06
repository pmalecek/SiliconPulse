import Foundation
import Observation

/// Jeden bod v historii pro grafy.
struct HistoryPoint: Identifiable {
    let id: Int
    let value: Double
}

/// Kruhový zásobník posledních N hodnot.
struct History {
    let capacity: Int
    private(set) var points: [HistoryPoint] = []
    private var counter = 0

    init(capacity: Int = 60) { self.capacity = capacity }

    mutating func append(_ v: Double) {
        points.append(HistoryPoint(id: counter, value: v))
        counter += 1
        if points.count > capacity { points.removeFirst(points.count - capacity) }
    }
}

@MainActor
@Observable
final class SystemMonitor {
    /// Jediná instance pro celou aplikaci (vzorkovače drží systémové prostředky).
    static let shared = SystemMonitor()

    let chip = ChipInfo.load()

    // CPU
    private(set) var coreLoads: [Double] = []
    private(set) var cpuTotal: Double = 0
    private(set) var cpuHistory = History()
    private(set) var eHistory = History()
    private(set) var pHistory = History()

    // Paměť
    private(set) var memory = MemorySnapshot()
    private(set) var memoryHistory = History()

    // Disk
    private(set) var disk = DiskSnapshot()
    private(set) var readHistory = History()
    private(set) var writeHistory = History()

    // GPU, Neural Engine, napájení
    private(set) var soc = SoCSnapshot()
    private(set) var gpuHistory = History()
    private(set) var aneHistory = History()
    private(set) var systemPowerHistory = History()
    private(set) var socPowerHistory = History()
    private(set) var gpuPowerHistory = History()
    private(set) var tempHistory = History()
    private(set) var slcHitHistory = History()

    private let cpuSampler = CPUSampler()
    private let socSampler: SoCSampler
    private let diskSampler = DiskSampler()
    private var timer: Timer?

    /// E-jádra mají na Apple Silicon nejnižší logical-cpu-id, P-jádra následují.
    var eCoreLoads: [Double] { Array(coreLoads.prefix(chip.eCores)) }
    var pCoreLoads: [Double] { Array(coreLoads.dropFirst(chip.eCores).prefix(chip.pCores)) }
    var eCoreFreqs: [Double] { Array(soc.coreFreqs.prefix(chip.eCores)) }
    var pCoreFreqs: [Double] { Array(soc.coreFreqs.dropFirst(chip.eCores).prefix(chip.pCores)) }

    init() {
        socSampler = SoCSampler(eCores: chip.eCores)
        coreLoads = Array(repeating: 0, count: chip.eCores + chip.pCores)
        _ = cpuSampler.sample()
        _ = diskSampler.sample()
        tick()
        let t = Timer(timeInterval: 1.0, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated { self?.tick() }
        }
        RunLoop.main.add(t, forMode: .common)
        timer = t
    }

    private func tick() {
        let loads = cpuSampler.sample()
        if !loads.isEmpty { coreLoads = loads }
        cpuTotal = coreLoads.isEmpty ? 0 : coreLoads.reduce(0, +) / Double(coreLoads.count)
        cpuHistory.append(cpuTotal)
        eHistory.append(average(eCoreLoads))
        pHistory.append(average(pCoreLoads))

        memory = MemorySampler.sample(total: chip.memoryBytes)
        memoryHistory.append(memory.total > 0 ? Double(memory.used) / Double(memory.total) : 0)

        soc = socSampler.sample()
        gpuHistory.append(soc.gpuUtilization)
        aneHistory.append(soc.aneActivity)
        systemPowerHistory.append(soc.systemPower)
        socPowerHistory.append(soc.socPower)
        gpuPowerHistory.append(soc.gpuPower)
        tempHistory.append(soc.socTemp)
        slcHitHistory.append(soc.slcHitRate)

        disk = diskSampler.sample()
        readHistory.append(disk.readPerSec)
        writeHistory.append(disk.writePerSec)
    }

    private func average(_ a: [Double]) -> Double {
        a.isEmpty ? 0 : a.reduce(0, +) / Double(a.count)
    }
}
