import CoreGraphics
import Darwin
import Foundation
import IOKit.ps

/// Where this Mac gets its power, and whether closing it stops the agents. Desktop Macs have neither worry.
public struct PowerState: Sendable, Equatable {
    /// Below this, a shift lets the Mac sleep instead of running the battery flat.
    public static let low = 20
    public var hasBattery = false
    public var onBattery = false
    public var percent = 100
    /// With power and another display connected, macOS keeps running with the lid closed.
    public var hasOtherDisplay = false

    public init(hasBattery: Bool = false, onBattery: Bool = false, percent: Int = 100, hasOtherDisplay: Bool = false) {
        self.hasBattery = hasBattery; self.onBattery = onBattery; self.percent = percent; self.hasOtherDisplay = hasOtherDisplay
    }

    public var canStayAwake: Bool { !onBattery || percent > Self.low }

    /// What to do so a shift isn't cut short, or nil when there's nothing to do.
    public var advice: String? {
        guard hasBattery else { return nil }
        if onBattery { return canStayAwake ? "Plug this Mac in and keep its lid open. At \(Self.low)% battery it’s allowed to fall asleep." : "The battery is at \(percent)%, so this Mac may fall asleep. Plug it in." }
        return hasOtherDisplay ? nil : "Keep the lid open. This Mac falls asleep when you close it."
    }

    public var text: String? { hasBattery ? "\(onBattery ? "On battery" : "Plugged in"), \(percent)%" : nil }

    public static func current() -> PowerState {
        #if DEBUG
        // For trying out a laptop on a desktop Mac, such as "battery 64" or "power 80".
        if let words = ProcessInfo.processInfo.environment["AGENTSHIFT_BATTERY"]?.split(separator: " "), words.count == 2, let percent = Int(words[1]) {
            return PowerState(hasBattery: true, onBattery: words[0] == "battery", percent: percent)
        }
        #endif
        guard let info = IOPSCopyPowerSourcesInfo()?.takeRetainedValue(),
              let list = IOPSCopyPowerSourcesList(info)?.takeRetainedValue() as? [CFTypeRef] else { return PowerState() }
        let sources = list.compactMap { IOPSGetPowerSourceDescription(info, $0)?.takeUnretainedValue() as? [String: Any] }
        return from(sources, provider: IOPSGetProvidingPowerSourceType(info)?.takeUnretainedValue() as String?, hasOtherDisplay: otherDisplay)
    }

    /// A backup battery on the desk is listed here too, but only a built-in one makes this a laptop.
    static func from(_ sources: [[String: Any]], provider: String?, hasOtherDisplay: Bool) -> PowerState {
        guard let battery = sources.first(where: { $0[kIOPSTypeKey] as? String == kIOPSInternalBatteryType }) else { return PowerState() }
        let now = battery[kIOPSCurrentCapacityKey] as? Int ?? 100, full = battery[kIOPSMaxCapacityKey] as? Int ?? 100
        return PowerState(hasBattery: true, onBattery: provider == kIOPSBatteryPowerValue, percent: full > 0 ? now * 100 / full : 100, hasOtherDisplay: hasOtherDisplay)
    }

    private static var otherDisplay: Bool {
        var ids = [CGDirectDisplayID](repeating: 0, count: 16), count: UInt32 = 0
        return CGGetOnlineDisplayList(16, &ids, &count) == .success && ids.prefix(Int(count)).contains { CGDisplayIsBuiltin($0) == 0 }
    }
}

/// This Mac's own network addresses.
struct NetworkAddress: Equatable {
    var interface: String
    var ip: String

    static func current() -> [NetworkAddress] {
        var first: UnsafeMutablePointer<ifaddrs>?
        guard getifaddrs(&first) == 0 else { return [] }
        defer { freeifaddrs(first) }
        return sequence(first: first, next: { $0?.pointee.ifa_next }).compactMap { item in
            guard let item, let address = item.pointee.ifa_addr, address.pointee.sa_family == UInt8(AF_INET) else { return nil }
            var name = [CChar](repeating: 0, count: Int(NI_MAXHOST))
            guard getnameinfo(address, socklen_t(address.pointee.sa_len), &name, socklen_t(name.count), nil, 0, NI_NUMERICHOST) == 0 else { return nil }
            return NetworkAddress(interface: String(cString: item.pointee.ifa_name), ip: String(cString: name))
        }
    }

    /// Tailscale gives every device an address from 100.64.0.0 to 100.127.255.255, on a tunnel.
    static func hasTailscale(_ list: [NetworkAddress]) -> Bool {
        list.contains { address in
            let parts = address.ip.split(separator: ".").compactMap { Int($0) }
            return address.interface.hasPrefix("utun") && parts.count == 4 && parts[0] == 100 && (64...127).contains(parts[1])
        }
    }

    /// The address other computers at home use. Names may not work yet while the disk is locked.
    static func home(_ list: [NetworkAddress]) -> String? {
        list.filter { $0.interface.hasPrefix("en") && !$0.ip.hasPrefix("169.254.") }.sorted { $0.interface.compare($1.interface, options: .numeric) == .orderedAscending }.first?.ip
    }
}

/// Finds programs built for Intel Macs. On Apple silicon they run through Rosetta, which macOS drops after version 27.
enum IntelOnly {
    static var isAppleSilicon: Bool {
        var on: Int32 = 0, size = MemoryLayout<Int32>.size
        return sysctlbyname("hw.optional.arm64", &on, &size, nil, 0) == 0 && on == 1
    }

    /// Scripts and anything unreadable count as fine.
    static func check(_ path: String) -> Bool {
        guard let file = FileHandle(forReadingAtPath: Files.real(path)) else { return false }
        defer { try? file.close() }
        guard let head = try? file.read(upToCount: 1024) else { return false }
        let kinds = processors([UInt8](head))
        return kinds.contains(intel) && !kinds.contains(arm)
    }

    static let intel: UInt32 = 0x0100_0007, arm: UInt32 = 0x0100_000C

    static func processors(_ bytes: [UInt8]) -> [UInt32] {
        func big(_ i: Int) -> UInt32? { i + 4 <= bytes.count ? bytes[i..<i + 4].reduce(0) { $0 << 8 | UInt32($1) } : nil }
        guard let magic = big(0), let second = big(4) else { return [] }
        switch magic {
        case 0xCFFA_EDFE: return [second.byteSwapped]
        // One file with a version for each kind of Mac.
        case 0xCAFE_BABE, 0xCAFE_BABF:
            let size = magic == 0xCAFE_BABE ? 20 : 32
            return second <= 16 ? (0..<Int(second)).compactMap { big(8 + $0 * size) } : []
        default: return []
        }
    }
}

/// Programs every agent starts a copy of, usually local MCP servers. They stay open as long as the agent does.
struct AgentHelpers: Codable, Equatable {
    static let file = "agent-helpers.json"
    static let agents: Set<String> = ["claude", "codex", "opencode", "grok", "cursor-agent"]
    var names: [String]
    var perAgent: Int64
    var measuredAt: Date

    /// Too much when ten agents would spend a tenth of the memory on them.
    func isHeavy(memory: Int64) -> Bool { perAgent * 100 > memory }

    /// Nil when no agent has been open long enough to tell.
    static func measure(_ table: ProcessTable, server: Int32) -> AgentHelpers? {
        let now = table.takenAt
        let agents = table.tree(server).filter { Self.agents.contains($0.name) && now.timeIntervalSince($0.started) > 60 }
            // Codex starts itself a second time, so only the outer one counts as an agent.
            .filter { agent in !table.ancestors(agent.pid).contains { Self.agents.contains($0.name) } }
        guard !agents.isEmpty else { return nil }
        var total: Int64 = 0, sizes: [String: Int64] = [:]
        for agent in agents {
            // What starts together with the agent is part of its setup. Later ones are its work.
            let early = table.tree(agent.pid).filter { $0.started.timeIntervalSince(agent.started) < 15 }
            let selves = Set(early.filter { Self.agents.contains($0.name) }.map(\.pid))
            for child in early where selves.contains(child.parent) && !selves.contains(child.pid) {
                let size = table.tree(child.pid).reduce(0) { $0 + $1.memory }
                guard size > 5_000_000 else { continue }
                total += size
                sizes[name(child), default: 0] += size
            }
        }
        let names = sizes.sorted { ($1.value, $0.key) < ($0.value, $1.key) }.map(\.key)
        return AgentHelpers(names: names, perAgent: total / Int64(agents.count), measuredAt: now)
    }

    /// "npm exec @scope/server-slack@latest" and ".../node_modules/@scope/server-slack/dist/index.js" are both server-slack.
    static func name(_ p: ProcInfo) -> String {
        let runners: Set = ["npm", "npx", "exec", "uvx", "uv", "tool", "run", "node", "bun", "bunx", "pnpm", "dlx", "x", "deno", "docker", "sh", "bash", "zsh", "env"]
        let words = p.arguments.joined(separator: " ").split(separator: " ").map(String.init)
        for word in words where !word.hasPrefix("-") {
            if let range = word.range(of: "/node_modules/", options: .backwards) {
                let parts = word[range.upperBound...].split(separator: "/")
                if let first = parts.first, first != ".bin" { return String(first.hasPrefix("@") && parts.count > 1 ? parts[1] : first) }
            }
            let last = String(word.split(separator: "/").last ?? "")
            if runners.contains(last) || last.lowercased().hasPrefix("python") || last.isEmpty { continue }
            return last.split(separator: "@").first.map(String.init) ?? last
        }
        return p.name
    }
}
