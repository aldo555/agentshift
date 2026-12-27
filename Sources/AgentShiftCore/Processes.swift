import Darwin
import Foundation

public struct ProcInfo: Sendable, Hashable, Identifiable {
    public var pid: Int32
    public var parent: Int32
    public var uid: UInt32
    public var started: Date
    public var path: String
    public var arguments: [String]
    public var memory: Int64
    public var cpuSeconds: Double
    public var cwd: String?
    public var id: Int32 { pid }

    public init(pid: Int32, parent: Int32, uid: UInt32 = getuid(), started: Date = .distantPast, path: String,
                arguments: [String] = [], memory: Int64 = 0, cpuSeconds: Double = 0, cwd: String? = nil) {
        self.pid = pid; self.parent = parent; self.uid = uid; self.started = started; self.path = path
        self.arguments = arguments; self.memory = memory; self.cpuSeconds = cpuSeconds; self.cwd = cwd
    }

    public var name: String { (path as NSString).lastPathComponent }
    public var command: String { arguments.isEmpty ? path : arguments.joined(separator: " ") }
}

public struct ProcessTable: Sendable {
    public var all: [Int32: ProcInfo]
    public var takenAt: Date
    private var children: [Int32: [Int32]]

    public init(_ list: [ProcInfo], takenAt: Date = Date()) {
        all = Dictionary(list.map { ($0.pid, $0) }, uniquingKeysWith: { a, _ in a })
        self.takenAt = takenAt
        children = Dictionary(grouping: list, by: \.parent).mapValues { $0.map(\.pid) }
    }

    /// `pid` and everything it started, parents before children.
    public func tree(_ pid: Int32) -> [ProcInfo] {
        var result: [ProcInfo] = [], queue = [pid], seen = Set<Int32>()
        while let next = queue.popLast() {
            guard seen.insert(next).inserted, let info = all[next] else { continue }
            result.append(info)
            queue += children[next] ?? []
        }
        return result
    }

    public func ancestors(_ pid: Int32) -> [ProcInfo] {
        var result: [ProcInfo] = [], current = all[pid]?.parent, seen = Set<Int32>()
        while let c = current, c > 1, seen.insert(c).inserted, let info = all[c] {
            result.append(info)
            current = info.parent
        }
        return result
    }

    /// Reads this user's processes. System processes are left out: AgentShift never touches them.
    public static func current(details: Bool = true) -> ProcessTable {
        var count = proc_listallpids(nil, 0)
        guard count > 0 else { return ProcessTable([]) }
        var pids = [Int32](repeating: 0, count: Int(count) + 64)
        count = proc_listallpids(&pids, Int32(pids.count * MemoryLayout<Int32>.size))
        let me = getuid()
        return ProcessTable(pids.prefix(Int(max(0, count))).compactMap { pid in
            pid > 0 ? read(pid, uid: me, details: details) : nil
        })
    }

    static func read(_ pid: Int32, uid: UInt32, details: Bool) -> ProcInfo? {
        var bsd = proc_bsdinfo()
        let size = Int32(MemoryLayout<proc_bsdinfo>.size)
        guard proc_pidinfo(pid, PROC_PIDTBSDINFO, 0, &bsd, size) == size, bsd.pbi_uid == uid else { return nil }
        var buffer = [CChar](repeating: 0, count: Int(MAXPATHLEN) * 4)
        let length = proc_pidpath(pid, &buffer, UInt32(buffer.count))
        let path = length > 0 ? String(cString: buffer) : ""

        var usage = rusage_info_v4()
        let gotUsage = withUnsafeMutablePointer(to: &usage) { p in
            p.withMemoryRebound(to: rusage_info_t?.self, capacity: 1) { proc_pid_rusage(pid, RUSAGE_INFO_V4, $0) }
        } == 0
        let cpu = gotUsage ? Double(usage.ri_user_time + usage.ri_system_time) * tickToSeconds : 0
        return ProcInfo(
            pid: pid, parent: Int32(bsd.pbi_ppid), uid: bsd.pbi_uid,
            started: Date(timeIntervalSince1970: Double(bsd.pbi_start_tvsec) + Double(bsd.pbi_start_tvusec) / 1e6),
            path: path, arguments: details ? arguments(pid) : [],
            memory: gotUsage ? Int64(usage.ri_phys_footprint) : 0, cpuSeconds: cpu,
            cwd: details ? workingDirectory(pid) : nil)
    }

    private static let tickToSeconds: Double = {
        var info = mach_timebase_info_data_t()
        mach_timebase_info(&info)
        return Double(info.numer) / Double(info.denom) / 1e9
    }()

    private static func workingDirectory(_ pid: Int32) -> String? {
        var info = proc_vnodepathinfo()
        let size = Int32(MemoryLayout<proc_vnodepathinfo>.size)
        guard proc_pidinfo(pid, PROC_PIDVNODEPATHINFO, 0, &info, size) == size else { return nil }
        let path = withUnsafePointer(to: &info.pvi_cdir.vip_path) {
            $0.withMemoryRebound(to: CChar.self, capacity: Int(MAXPATHLEN)) { String(cString: $0) }
        }
        return path.isEmpty ? nil : path
    }

    /// Reads the argument list only. The environment that follows it in this buffer can
    /// hold secrets, so parsing stops at `argc`.
    private static func arguments(_ pid: Int32) -> [String] {
        var mib: [Int32] = [CTL_KERN, KERN_PROCARGS2, pid]
        var size = 0
        guard sysctl(&mib, 3, nil, &size, nil, 0) == 0, size > 4 else { return [] }
        var data = [UInt8](repeating: 0, count: size)
        guard sysctl(&mib, 3, &data, &size, nil, 0) == 0, size > 4 else { return [] }
        let argc = Int(data.withUnsafeBytes { $0.loadUnaligned(as: Int32.self) })
        var i = 4
        while i < size, data[i] != 0 { i += 1 }
        while i < size, data[i] == 0 { i += 1 }
        var result: [String] = []
        while result.count < min(argc, 200), i < size {
            var end = i
            while end < size, data[end] != 0 { end += 1 }
            result.append(String(decoding: data[i..<end], as: UTF8.self))
            i = end + 1
        }
        return result
    }

    public static func isAlive(_ pid: Int32) -> Bool { pid > 0 && (kill(pid, 0) == 0 || errno == EPERM) }

    /// TCP ports each process is listening on.
    public static func listeningPorts() -> [Int32: [Int]] {
        let r = Shell.run("/usr/sbin/lsof", ["-nP", "-a", "-u", "\(getuid())", "-iTCP", "-sTCP:LISTEN", "-Fpn"], timeout: 10)
        var result: [Int32: Set<Int>] = [:], pid: Int32 = 0
        for line in r.output.split(separator: "\n") {
            if line.first == "p" { pid = Int32(line.dropFirst()) ?? 0 }
            if line.first == "n", let port = line.split(separator: ":").last.flatMap({ Int($0) }) { result[pid, default: []].insert(port) }
        }
        return result.mapValues { $0.sorted() }
    }
}

public struct MachineStats: Sendable {
    public var cpuPercent: Double = 0
    public var memoryUsed: Int64 = 0
    public var memoryTotal: Int64 = 0
    public var swapUsed: Int64 = 0
    public var diskFree: Int64 = 0
    public var diskTotal: Int64 = 0
    public init() {}
    public var memoryFraction: Double { memoryTotal > 0 ? Double(memoryUsed) / Double(memoryTotal) : 0 }
    /// Enough of the processor and memory left that one more agent doesn't slow the others down.
    public var hasRoom: Bool { cpuPercent < 60 && memoryFraction < 0.75 }
    public var diskFreeFraction: Double { diskTotal > 0 ? Double(diskFree) / Double(diskTotal) : 0 }
}

/// CPU use is the change between two readings, so keep one of these around.
public final class MachineSampler: @unchecked Sendable {
    private var last: (busy: Double, total: Double)?
    public init() {}

    public func sample() -> MachineStats {
        var s = MachineStats()
        s.memoryTotal = Int64(ProcessInfo.processInfo.physicalMemory)

        var load = host_cpu_load_info()
        var count = mach_msg_type_number_t(MemoryLayout<host_cpu_load_info>.size / MemoryLayout<integer_t>.size)
        let host = mach_host_self()
        defer { mach_port_deallocate(mach_task_self_, host) }
        let ok = withUnsafeMutablePointer(to: &load) { p in
            p.withMemoryRebound(to: integer_t.self, capacity: Int(count)) { host_statistics(host, HOST_CPU_LOAD_INFO, $0, &count) }
        }
        if ok == KERN_SUCCESS {
            let t = load.cpu_ticks
            let busy = Double(t.0) + Double(t.1) + Double(t.3), total = busy + Double(t.2)
            if let last, total > last.total { s.cpuPercent = max(0, (busy - last.busy) / (total - last.total) * 100) }
            last = (busy, total)
        }

        var vm = vm_statistics64()
        var vmCount = mach_msg_type_number_t(MemoryLayout<vm_statistics64>.size / MemoryLayout<integer_t>.size)
        let vmOK = withUnsafeMutablePointer(to: &vm) { p in
            p.withMemoryRebound(to: integer_t.self, capacity: Int(vmCount)) { host_statistics64(host, HOST_VM_INFO64, $0, &vmCount) }
        }
        if vmOK == KERN_SUCCESS {
            // Same sum Activity Monitor shows as "Memory Used".
            let app = Int64(vm.internal_page_count) - Int64(vm.purgeable_count)
            s.memoryUsed = (app + Int64(vm.wire_count) + Int64(vm.compressor_page_count)) * Int64(getpagesize())
        }

        var swap = xsw_usage(), size = MemoryLayout<xsw_usage>.size
        if sysctlbyname("vm.swapusage", &swap, &size, nil, 0) == 0 { s.swapUsed = Int64(swap.xsu_used) }

        var fs = statfs()
        if statfs("/System/Volumes/Data", &fs) == 0 || statfs("/", &fs) == 0 {
            s.diskFree = Int64(fs.f_bavail) * Int64(fs.f_bsize)
            s.diskTotal = Int64(fs.f_blocks) * Int64(fs.f_bsize)
        }
        return s
    }

    public static var bootTime: Date {
        var t = timeval(), size = MemoryLayout<timeval>.size
        sysctlbyname("kern.boottime", &t, &size, nil, 0)
        return Date(timeIntervalSince1970: Double(t.tv_sec))
    }
}
