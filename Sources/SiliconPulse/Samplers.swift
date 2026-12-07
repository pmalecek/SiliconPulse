import Foundation
import Darwin
import IOKit

// MARK: - Statické informace o čipu

struct ChipInfo {
    let name: String
    let eCores: Int
    let pCores: Int
    let gpuCores: Int
    let aneCores: Int
    let memoryBytes: UInt64
    let eL2: Int
    let pL2: Int
    let eL1i: Int, eL1d: Int
    let pL1i: Int, pL1d: Int

    /// Maximální propustnost unifikované paměti v B/s podle technických údajů Apple (nil = neznámý čip).
    /// U M3 Max a M4 Max závisí na variantě (počet jader CPU).
    var memoryBandwidth: Double? {
        let n = name.replacingOccurrences(of: "Apple ", with: "")
        let cores = pCores + eCores
        let gbps: Double? = switch n {
        case "M1": 68.25
        case "M1 Pro", "M2 Pro": 200
        case "M1 Max", "M2 Max": 400
        case "M1 Ultra", "M2 Ultra": 800
        case "M2", "M3": 100
        case "M3 Pro": 150
        case "M3 Max": cores >= 16 ? 400 : 300
        case "M3 Ultra": 819
        case "M4": 120
        case "M4 Pro": 273
        case "M4 Max": cores >= 16 ? 546 : 410
        case "M5": 153
        // Řada A (např. MacBook Neo): Apple propustnost neuvádí, viz memoryBandwidthEstimated.
        case "A18 Pro": 60
        case "A19 Pro": 76.8
        case "A20 Pro": 115
        default: nil
        }
        return gbps.map { $0 * 1e9 }
    }

    /// true = propustnost není z technických údajů Apple, ale odvozená z typu paměti.
    var memoryBandwidthEstimated: Bool { name.replacingOccurrences(of: "Apple ", with: "").hasPrefix("A") }

    /// Velikost SLC Apple oficiálně neuvádí; jde o hodnoty z veřejných analýz čipů (nil = neznámo).
    var slcEstimate: Int? {
        let n = name.replacingOccurrences(of: "Apple ", with: "")
        let mb = 1 << 20
        switch n {
        case "M1", "M2", "M3", "M4": return 8 * mb
        case "M3 Pro": return 12 * mb
        case "M1 Pro", "M2 Pro", "M4 Pro": return 24 * mb
        case "M1 Max", "M2 Max", "M3 Max": return 48 * mb
        case "M1 Ultra", "M2 Ultra", "M3 Ultra": return 96 * mb   // Ultra = 2× Max
        default: return nil
        }
    }

    static func load() -> ChipInfo {
        ChipInfo(
            name: sysctlString("machdep.cpu.brand_string") ?? "Apple Silicon",
            eCores: sysctlInt("hw.perflevel1.logicalcpu") ?? 0,
            pCores: sysctlInt("hw.perflevel0.logicalcpu") ?? 0,
            gpuCores: gpuCoreCount(),
            aneCores: aneCoreCount(),
            memoryBytes: UInt64(sysctlInt64("hw.memsize") ?? 0),
            eL2: sysctlInt("hw.perflevel1.l2cachesize") ?? 0,
            pL2: sysctlInt("hw.perflevel0.l2cachesize") ?? 0,
            eL1i: sysctlInt("hw.perflevel1.l1icachesize") ?? 0,
            eL1d: sysctlInt("hw.perflevel1.l1dcachesize") ?? 0,
            pL1i: sysctlInt("hw.perflevel0.l1icachesize") ?? 0,
            pL1d: sysctlInt("hw.perflevel0.l1dcachesize") ?? 0
        )
    }

    private static func aneCoreCount() -> Int {
        let service = IOServiceGetMatchingService(kIOMainPortDefault, IOServiceMatching("H11ANEIn"))
        guard service != 0 else { return 16 }
        defer { IOObjectRelease(service) }
        let props = IORegistryEntryCreateCFProperty(service, "DeviceProperties" as CFString, kCFAllocatorDefault, 0)?
            .takeRetainedValue() as? [String: Any]
        return (props?["ANEDevicePropertyNumANECores"] as? Int) ?? 16
    }

    private static func gpuCoreCount() -> Int {
        let service = IOServiceGetMatchingService(kIOMainPortDefault, IOServiceMatching("AGXAccelerator"))
        guard service != 0 else { return 0 }
        defer { IOObjectRelease(service) }
        let v = IORegistryEntryCreateCFProperty(service, "gpu-core-count" as CFString, kCFAllocatorDefault, 0)?.takeRetainedValue()
        return (v as? Int) ?? 0
    }
}

func sysctlString(_ name: String) -> String? {
    var size = 0
    guard sysctlbyname(name, nil, &size, nil, 0) == 0, size > 0 else { return nil }
    var buf = [CChar](repeating: 0, count: size)
    guard sysctlbyname(name, &buf, &size, nil, 0) == 0 else { return nil }
    return String(cString: buf)
}

func sysctlInt(_ name: String) -> Int? {
    var v: Int32 = 0
    var size = MemoryLayout<Int32>.size
    guard sysctlbyname(name, &v, &size, nil, 0) == 0 else { return nil }
    return Int(v)
}

func sysctlInt64(_ name: String) -> Int64? {
    var v: Int64 = 0
    var size = MemoryLayout<Int64>.size
    guard sysctlbyname(name, &v, &size, nil, 0) == 0 else { return nil }
    return v
}

// MARK: - CPU (vytížení jednotlivých jader)

final class CPUSampler {
    private var previous: [(user: UInt64, system: UInt64, idle: UInt64, nice: UInt64)] = []

    /// Vrací vytížení každého logického jádra v rozsahu 0…1 (index = logical-cpu-id).
    func sample() -> [Double] {
        var cpuCount: natural_t = 0
        var info: processor_info_array_t?
        var infoCount: mach_msg_type_number_t = 0
        guard host_processor_info(mach_host_self(), PROCESSOR_CPU_LOAD_INFO, &cpuCount, &info, &infoCount) == KERN_SUCCESS,
              let info else { return [] }
        defer {
            vm_deallocate(mach_task_self_, vm_address_t(bitPattern: info), vm_size_t(Int(infoCount) * MemoryLayout<integer_t>.stride))
        }

        var current: [(UInt64, UInt64, UInt64, UInt64)] = []
        for i in 0..<Int(cpuCount) {
            let base = Int(CPU_STATE_MAX) * i
            current.append((
                UInt64(UInt32(bitPattern: info[base + Int(CPU_STATE_USER)])),
                UInt64(UInt32(bitPattern: info[base + Int(CPU_STATE_SYSTEM)])),
                UInt64(UInt32(bitPattern: info[base + Int(CPU_STATE_IDLE)])),
                UInt64(UInt32(bitPattern: info[base + Int(CPU_STATE_NICE)]))
            ))
        }
        defer { previous = current.map { (user: $0.0, system: $0.1, idle: $0.2, nice: $0.3) } }
        guard previous.count == current.count else { return Array(repeating: 0, count: current.count) }

        return zip(previous, current).map { p, c in
            let user = Double(c.0 &- p.user), sys = Double(c.1 &- p.system)
            let idle = Double(c.2 &- p.idle), nice = Double(c.3 &- p.nice)
            let total = user + sys + idle + nice
            return total > 0 ? (user + sys + nice) / total : 0
        }
    }
}

// MARK: - Paměť

struct MemorySnapshot {
    var total: UInt64 = 0
    var app: UInt64 = 0
    var wired: UInt64 = 0
    var compressed: UInt64 = 0
    var cached: UInt64 = 0
    var free: UInt64 = 0
    var swapUsed: UInt64 = 0
    var swapTotal: UInt64 = 0
    /// 1 = normální, 2 = varování, 4 = kritický
    var pressureLevel: Int = 1

    var used: UInt64 { app + wired + compressed }
}

enum MemorySampler {
    static func sample(total: UInt64) -> MemorySnapshot {
        var stats = vm_statistics64()
        var count = mach_msg_type_number_t(MemoryLayout<vm_statistics64_data_t>.size / MemoryLayout<integer_t>.size)
        let result = withUnsafeMutablePointer(to: &stats) {
            $0.withMemoryRebound(to: integer_t.self, capacity: Int(count)) {
                host_statistics64(mach_host_self(), HOST_VM_INFO64, $0, &count)
            }
        }
        var snap = MemorySnapshot(total: total)
        guard result == KERN_SUCCESS else { return snap }

        let page = UInt64(vm_kernel_page_size)
        let internalPages = UInt64(stats.internal_page_count)
        let purgeable = UInt64(stats.purgeable_count)
        snap.app = (internalPages - min(internalPages, purgeable)) * page
        snap.wired = UInt64(stats.wire_count) * page
        snap.compressed = UInt64(stats.compressor_page_count) * page
        snap.cached = (UInt64(stats.external_page_count) + purgeable) * page
        snap.free = total > snap.used ? total - snap.used : 0

        var swap = xsw_usage()
        var size = MemoryLayout<xsw_usage>.size
        if sysctlbyname("vm.swapusage", &swap, &size, nil, 0) == 0 {
            snap.swapUsed = swap.xsu_used
            snap.swapTotal = swap.xsu_total
        }
        snap.pressureLevel = sysctlInt("kern.memorystatus_vm_pressure_level") ?? 1
        return snap
    }
}

// MARK: - Disk

struct DiskSnapshot {
    var total: Int64 = 0
    var available: Int64 = 0
    var readPerSec: Double = 0
    var writePerSec: Double = 0
    var used: Int64 { max(0, total - available) }
}

final class DiskSampler {
    private var lastRead: UInt64?
    private var lastWrite: UInt64?
    private var lastTime: Date?

    func sample() -> DiskSnapshot {
        var snap = DiskSnapshot()
        if let values = try? URL(fileURLWithPath: "/").resourceValues(forKeys: [.volumeTotalCapacityKey, .volumeAvailableCapacityForImportantUsageKey]) {
            snap.total = Int64(values.volumeTotalCapacity ?? 0)
            snap.available = values.volumeAvailableCapacityForImportantUsage ?? 0
        }

        let (read, write) = Self.ioCounters()
        let now = Date()
        if let lr = lastRead, let lw = lastWrite, let lt = lastTime {
            let dt = now.timeIntervalSince(lt)
            if dt > 0 {
                snap.readPerSec = Double(read &- lr) / dt
                snap.writePerSec = Double(write &- lw) / dt
            }
        }
        lastRead = read; lastWrite = write; lastTime = now
        return snap
    }

    /// Součet přečtených a zapsaných bajtů přes všechny blokové ovladače.
    private static func ioCounters() -> (UInt64, UInt64) {
        var iterator: io_iterator_t = 0
        guard IOServiceGetMatchingServices(kIOMainPortDefault, IOServiceMatching("IOBlockStorageDriver"), &iterator) == KERN_SUCCESS else { return (0, 0) }
        defer { IOObjectRelease(iterator) }
        var read: UInt64 = 0, write: UInt64 = 0
        while case let service = IOIteratorNext(iterator), service != 0 {
            defer { IOObjectRelease(service) }
            guard let stats = IORegistryEntryCreateCFProperty(service, "Statistics" as CFString, kCFAllocatorDefault, 0)?
                .takeRetainedValue() as? [String: Any] else { continue }
            read &+= (stats["Bytes (Read)"] as? UInt64) ?? 0
            write &+= (stats["Bytes (Write)"] as? UInt64) ?? 0
        }
        return (read, write)
    }
}
