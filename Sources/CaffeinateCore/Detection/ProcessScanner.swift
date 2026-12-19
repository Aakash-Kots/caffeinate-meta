import Darwin

/// Finds running agents and measures their CPU use, using `libproc`.
///
/// Thin system adapter: the matching rules live in `AgentCatalog` and the
/// busy/idle decision in `BusyClassifier`.
public struct ProcessScanner {
    public var catalog: AgentCatalog

    /// Agent match per process, so we read each process's path and argv once
    /// rather than on every scan. `nil` means "checked, not an agent".
    private var matchCache: [ProcessIdentity: AgentDefinition?] = [:]

    public init(catalog: AgentCatalog) {
        self.catalog = catalog
    }

    public mutating func scan() -> [AgentProcess] {
        let uid = getuid()
        var parents: [Int32: Int32] = [:]
        var children: [Int32: [Int32]] = [:]
        var identities: [Int32: ProcessIdentity] = [:]

        for pid in Self.allPIDs() where pid > 0 {
            guard let info = Self.bsdInfo(pid), info.pbi_uid == uid else { continue }
            let ppid = Int32(bitPattern: info.pbi_ppid)
            parents[pid] = ppid
            children[ppid, default: []].append(pid)
            identities[pid] = ProcessIdentity(
                pid: pid,
                startSeconds: info.pbi_start_tvsec,
                startMicroseconds: info.pbi_start_tvusec
            )
        }

        var agents: [Int32: (AgentDefinition, String)] = [:]
        var nextCache: [ProcessIdentity: AgentDefinition?] = [:]
        for (pid, identity) in identities {
            let match: AgentDefinition?
            if let cached = matchCache[identity] {
                match = cached
            } else {
                match = identify(pid)
            }
            nextCache[identity] = match
            if let match, let path = Self.executablePath(pid) {
                agents[pid] = (match, path)
            }
        }
        matchCache = nextCache

        return agents.compactMap { pid, value -> AgentProcess? in
            // A sub-agent spawned by another agent is already counted in its
            // parent's subtree; don't report it twice.
            if Self.hasAncestor(pid, in: agents, parents: parents) { return nil }
            guard let identity = identities[pid] else { return nil }

            let descendants = Self.descendants(of: pid, children: children)
            let cpu = ([pid] + descendants).reduce(UInt64(0)) { $0 &+ (Self.cpuNanoseconds($1) ?? 0) }
            return AgentProcess(
                identity: identity,
                agentID: value.0.id,
                executablePath: value.1,
                subtreeCPUNanoseconds: cpu,
                descendantCount: descendants.count
            )
        }
        .sorted { $0.pid < $1.pid }
    }

    private func identify(_ pid: Int32) -> AgentDefinition? {
        guard let path = Self.executablePath(pid) else { return nil }
        let arguments = AgentCatalog.isInterpreter(basename(path)) ? (Self.arguments(pid) ?? []) : []
        return catalog.match(executablePath: path, arguments: arguments)
    }

    // MARK: - Process tree

    private static func hasAncestor(_ pid: Int32, in agents: [Int32: (AgentDefinition, String)], parents: [Int32: Int32]) -> Bool {
        var current = parents[pid]
        var hops = 0
        while let p = current, p > 1, hops < 64 {
            if agents[p] != nil { return true }
            current = parents[p]
            hops += 1
        }
        return false
    }

    private static func descendants(of pid: Int32, children: [Int32: [Int32]]) -> [Int32] {
        var result: [Int32] = []
        var queue = children[pid] ?? []
        while let next = queue.popLast() {
            result.append(next)
            queue.append(contentsOf: children[next] ?? [])
        }
        return result
    }

    // MARK: - libproc wrappers

    static func allPIDs() -> [Int32] {
        let estimate = proc_listallpids(nil, 0)
        guard estimate > 0 else { return [] }
        var pids = [Int32](repeating: 0, count: Int(estimate) + 64)
        let count = pids.withUnsafeMutableBytes { buffer in
            proc_listallpids(buffer.baseAddress, Int32(buffer.count))
        }
        guard count > 0 else { return [] }
        return Array(pids.prefix(Int(count)))
    }

    static func bsdInfo(_ pid: Int32) -> proc_bsdinfo? {
        var info = proc_bsdinfo()
        let size = Int32(MemoryLayout<proc_bsdinfo>.size)
        guard proc_pidinfo(pid, PROC_PIDTBSDINFO, 0, &info, size) == size else { return nil }
        return info
    }

    static func executablePath(_ pid: Int32) -> String? {
        var buffer = [UInt8](repeating: 0, count: 4 * Int(MAXPATHLEN))
        let length = buffer.withUnsafeMutableBytes { proc_pidpath(pid, $0.baseAddress, UInt32($0.count)) }
        guard length > 0 else { return nil }
        return String(decoding: buffer.prefix(Int(length)), as: UTF8.self)
    }

    /// Reads a process's argv with `sysctl(KERN_PROCARGS2)`.
    /// Layout: `argc` (Int32), executable path, NUL padding, then argc NUL-terminated strings.
    static func arguments(_ pid: Int32) -> [String]? {
        var argmax: Int32 = 0
        var argmaxSize = MemoryLayout<Int32>.size
        var argmaxMIB: [Int32] = [CTL_KERN, KERN_ARGMAX]
        guard sysctl(&argmaxMIB, 2, &argmax, &argmaxSize, nil, 0) == 0, argmax > 0 else { return nil }

        var size = Int(argmax)
        var buffer = [UInt8](repeating: 0, count: size)
        var mib: [Int32] = [CTL_KERN, KERN_PROCARGS2, pid]
        guard sysctl(&mib, 3, &buffer, &size, nil, 0) == 0, size > MemoryLayout<Int32>.size else { return nil }

        let argc = buffer.withUnsafeBytes { $0.loadUnaligned(as: Int32.self) }
        var index = MemoryLayout<Int32>.size
        while index < size, buffer[index] != 0 { index += 1 }  // executable path
        while index < size, buffer[index] == 0 { index += 1 }  // padding

        var arguments: [String] = []
        while arguments.count < Int(argc), index < size {
            let start = index
            while index < size, buffer[index] != 0 { index += 1 }
            arguments.append(String(decoding: buffer[start..<index], as: UTF8.self))
            index += 1
        }
        return arguments
    }

    /// User + system CPU time for the process and its reaped children, in nanoseconds.
    static func cpuNanoseconds(_ pid: Int32) -> UInt64? {
        var info = rusage_info_v2()
        let result = withUnsafeMutablePointer(to: &info) { pointer in
            pointer.withMemoryRebound(to: rusage_info_t?.self, capacity: 1) {
                proc_pid_rusage(pid, RUSAGE_INFO_V2, $0)
            }
        }
        guard result == 0 else { return nil }
        let ticks = info.ri_user_time &+ info.ri_system_time &+ info.ri_child_user_time &+ info.ri_child_system_time
        // On Apple Silicon these fields are Mach absolute-time ticks, not nanoseconds.
        return ticks &* timebase.numer / timebase.denom
    }

    private static let timebase: (numer: UInt64, denom: UInt64) = {
        var info = mach_timebase_info_data_t()
        mach_timebase_info(&info)
        return (UInt64(info.numer), UInt64(max(info.denom, 1)))
    }()
}
