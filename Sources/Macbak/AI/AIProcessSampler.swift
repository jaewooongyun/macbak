import Darwin
import Foundation

/// What is read about one process: its name, executable path, and at most two arguments.
struct ProcessFacts: Sendable {
    var name: String
    var path: String
    /// The name the process gave itself.
    var argv0: String?
    /// For script runtimes such as node: the script it runs.
    var script: String?
}

/// A file name without its extension.
func stem(_ name: Substring) -> Substring {
    guard let dot = name.lastIndex(of: "."), dot != name.startIndex else { return name }
    return name[..<dot]
}

/// Classifies processes with lookup tables built once from the catalog: one path split and a few dictionary lookups each.
/// - Important: Runs for every process a sample does not know, which is all of them (about 800) once a minute, for a scan
///   and right before a deletion. Searching each path once per tool, and parsing paths with `URL(fileURLWithPath:)` (which
///   calls `lstat`), kept a fifth of a core busy on every sample.
struct AIProcessClassifier {
    /// Runtimes whose own name says nothing; the script they run names the tool.
    static let runtimes: Set<Substring> = ["node", "bun", "deno"]
    static let catalog = AIProcessClassifier(AITool.catalog)

    private let byBundle: [Substring: AITool]
    private let byName: [Substring: AITool]
    private let byInstallPath: [(fragment: String, tool: AITool)]

    init(_ tools: [AITool]) {
        var bundles: [Substring: AITool] = [:], names: [Substring: AITool] = [:]
        for tool in tools {
            for bundle in tool.process.bundles where bundles[Substring(bundle)] == nil { bundles[Substring(bundle)] = tool }
            for name in tool.process.names where names[Substring(name)] == nil { names[Substring(name)] = tool }
        }
        byBundle = bundles
        byName = names
        byInstallPath = tools.flatMap { tool in tool.process.installPaths.map { ($0, tool) } }
    }

    static func tool(for process: ProcessFacts, in classifier: AIProcessClassifier = catalog) -> AITool? {
        classifier.tool(for: process)
    }

    func tool(for process: ProcessFacts) -> AITool? {
        let parts = process.path.split(separator: "/")
        if let app = parts.lazy.compactMap({ byBundle[$0] }).first { return app }
        if let tool = byName[Substring(process.name)] ?? parts.last.flatMap({ byName[stem($0)] }) { return tool }
        let scriptParts = process.script?.split(separator: "/") ?? []
        if let tool = scriptParts.last.flatMap({ byName[stem($0)] }) { return tool }
        // Package installs live under node_modules; checking for it first skips the substring search for everything else.
        for (path, parts) in [(process.path, parts), (process.script ?? "", scriptParts)] where parts.contains("node_modules") {
            if let match = byInstallPath.first(where: { path.contains($0.fragment) }) { return match.tool }
        }
        return nil
    }
}

extension ProcessRule {
    func isSession(argv0: String?, parentIsSameTool: Bool) -> Bool {
        switch sessions {
        case .none: false
        case .argv0(let name): argv0 == name
        case .rootProcess: !parentIsSameTool
        }
    }

    var needsArgv0: Bool {
        if case .argv0 = sessions { true } else { false }
    }
}

/// Reads argv[0] and, for script runtimes, the first non-flag argument (the script path).
/// - Important: Nothing after the script is read; later arguments can hold secrets such as tokens.
enum ProcessArguments {
    static func read(_ pid: pid_t) -> (argv0: String?, script: String?) {
        procargs(pid).map(parse) ?? (nil, nil)
    }

    /// Where the process was started from, read the way its live path reads: absolute with links resolved, so a command
    /// linked into an app still belongs to the app. It outlives an update that replaced the file there, after which
    /// `proc_pidpath` can fail though the process still runs. Nil when started by a relative path or nothing is there.
    /// - Note: The kernel keeps the start path in the process's own memory, which the process can rewrite; tools run on
    ///   node are already told by arguments read from there.
    static func startPath(_ pid: pid_t) -> String? {
        procargs(pid).flatMap(executable(in:)).flatMap(resolved)
    }

    static func resolved(_ path: String) -> String? {
        guard path.hasPrefix("/"), let real = realpath(path, nil) else { return nil }
        defer { free(real) }
        return String(cString: real)
    }

    static func executable(in buffer: ArraySlice<UInt8>) -> String? {
        let start = buffer.startIndex + MemoryLayout<Int32>.size
        guard start < buffer.endIndex else { return nil }
        // Without its NUL the path may be cut short, and a cut path can still name a folder that exists.
        guard let end = buffer[start...].firstIndex(of: 0), end > start else { return nil }
        return String(decoding: buffer[start..<end], as: UTF8.self)
    }

    private static func procargs(_ pid: pid_t) -> ArraySlice<UInt8>? {
        var mib = [CTL_KERN, KERN_PROCARGS2, pid]
        var size = 0
        guard sysctl(&mib, 3, nil, &size, nil, 0) == 0, size > 0 else { return nil }
        var buffer = [UInt8](repeating: 0, count: size)
        guard sysctl(&mib, 3, &buffer, &size, nil, 0) == 0 else { return nil }
        return buffer.prefix(size)
    }

    /// `KERN_PROCARGS2` layout: argc (Int32), executable path, NUL padding, then argc NUL-terminated arguments.
    static func parse(_ buffer: ArraySlice<UInt8>) -> (argv0: String?, script: String?) {
        let header = MemoryLayout<Int32>.size
        guard buffer.count > header else { return (nil, nil) }
        let argc = buffer.withUnsafeBytes { $0.loadUnaligned(as: Int32.self) }
        var index = buffer.startIndex + header
        while index < buffer.endIndex && buffer[index] != 0 { index += 1 }
        while index < buffer.endIndex && buffer[index] == 0 { index += 1 }

        func nextArgument() -> String? {
            guard index < buffer.endIndex else { return nil }
            let start = index
            while index < buffer.endIndex && buffer[index] != 0 { index += 1 }
            defer { index += 1 }
            return String(decoding: buffer[start..<index], as: UTF8.self)
        }

        guard argc > 0, let argv0 = nextArgument() else { return (nil, nil) }
        guard AIProcessClassifier.runtimes.contains(argv0.split(separator: "/").last ?? "") else { return (argv0, nil) }
        var remaining = Int(argc) - 1
        while remaining > 0, let argument = nextArgument() {
            if !argument.hasPrefix("-") { return (argv0, argument) }
            remaining -= 1
        }
        return (argv0, nil)
    }
}

enum AIProcessSampler {
    struct Result: Sendable {
        let tools: [AIToolUsage]
        let cpuTimes: [pid_t: UInt64]
        let time: UInt64
        /// Ids of every tool seen running, including processes whose usage could not be read.
        let running: Set<String>
        /// The process list was read in full. When false, `running` may be missing tools.
        let complete: Bool
        /// What to hand the next sample.
        let known: [pid_t: Known]
    }

    /// What a sample made of one process.
    struct Known: Sendable {
        var process: Identity
        /// nil: not an AI tool.
        var tool: AITool?
        var readAt: ContinuousClock.Instant
    }

    /// Tells whether an id is still the process it was: another one starts at another time, and one that runs another
    /// program in its place gets that program's name. Not when the two programs share a name, hence `knownFor`.
    struct Identity: Equatable, Sendable {
        var seconds: Int
        var microseconds: Int32
        var name: String
    }

    /// How long a process is known before it is read again: with a sample every 2 seconds, never over a minute.
    static let knownFor = Duration.seconds(58)

    private struct Hit {
        let tool: AITool
        let parent: pid_t
        let argv0: String?
        let memory: UInt64
        let cpu: Double
    }

    /// CPU percent comes from the change in each process's CPU time between two samples.
    /// - Note: `ri_user_time`/`ri_system_time` and `mach_absolute_time()` are both in mach ticks, so the ratio needs no timebase.
    /// - Parameter known: the last result's, so a process seen before is not read and classified again: 20 ms a sample
    ///   for 1,424 processes (measured 2026-12-31). nil reads every process and remembers none, as the check right before
    ///   a deletion must.
    static func sample(previous: [pid_t: UInt64], previousTime: UInt64, known: [pid_t: Known]? = nil,
                       classifier: AIProcessClassifier = .catalog) -> Result {
        let now = mach_absolute_time()
        let readAt = ContinuousClock.now
        // Before the processes are read: one that changes in between then looks changed to the next sample.
        let identities = known == nil ? [:] : identities()
        var remembered: [pid_t: Known] = [:]
        let elapsed = previousTime > 0 ? Double(now - previousTime) : 0

        var pids = [pid_t](repeating: 0, count: 8192)
        let count = Int(proc_listallpids(&pids, Int32(pids.count * MemoryLayout<pid_t>.size)))
        // A failed or full list may have left tools out, and "not seen" must not read as "not running".
        var complete = count > 0 && count < pids.count
        let me = getuid()
        let ownID = getpid()
        var hits: [pid_t: Hit] = [:]
        var times: [pid_t: UInt64] = [:]
        var running: Set<String> = []

        for pid in pids.prefix(max(count, 0)) where pid > 0 {
            let identity = identities[pid]
            let tool: AITool?
            var argv0: String?
            if let identity, let before = known?[pid], before.process == identity, readAt - before.readAt < knownFor {
                tool = before.tool
                remembered[pid] = before
            } else {
                var facts = ProcessFacts(name: name(of: pid), path: path(of: pid))
                let told = identify(path: facts.path, mine: { owner(of: pid) == me }, started: { ProcessArguments.startPath(pid) })
                // Only what the live path told is remembered: the arguments are the process's own to rewrite, and one
                // without a path may get one, or end.
                var lasts = !facts.path.isEmpty
                facts.path = told.path
                if !told.known { complete = false }
                var found = classifier.tool(for: facts)
                if found == nil, AIProcessClassifier.runtimes.contains(Substring(facts.name)) {
                    (facts.argv0, facts.script) = ProcessArguments.read(pid)
                    found = classifier.tool(for: facts)
                    lasts = false
                }
                tool = found
                argv0 = facts.argv0
                if lasts, let identity { remembered[pid] = Known(process: identity, tool: found, readAt: readAt) }
            }
            guard let tool else { continue }
            // Running even when its usage cannot be read: dropping it here once let its cache count as unused.
            running.insert(tool.id)
            // A program Macbak started to read the account's usage runs, so its caches stay in use, but it is not the
            // person's session and its CPU and memory are not theirs.
            let parentID = parent(of: pid)
            if parentID == ownID { continue }
            if tool.process.needsArgv0, argv0 == nil { argv0 = ProcessArguments.read(pid).argv0 }
            guard let usage = resourceUsage(of: pid) else { continue }

            let cpuTime = usage.ri_user_time + usage.ri_system_time
            times[pid] = cpuTime
            var cpu = 0.0
            if elapsed > 0, let before = previous[pid], cpuTime >= before { cpu = Double(cpuTime - before) / elapsed * 100 }
            hits[pid] = Hit(tool: tool, parent: parentID, argv0: argv0, memory: usage.ri_phys_footprint, cpu: cpu)
        }

        var usage: [AITool: AIToolUsage] = [:]
        for hit in hits.values {
            var entry = usage[hit.tool] ?? AIToolUsage(tool: hit.tool)
            entry.processes += 1
            entry.memory += hit.memory
            entry.cpu += hit.cpu
            if hit.tool.process.isSession(argv0: hit.argv0, parentIsSameTool: hits[hit.parent]?.tool == hit.tool) { entry.sessions += 1 }
            usage[hit.tool] = entry
        }
        return Result(tools: Array(usage.values), cpuTimes: times, time: now, running: running, complete: complete, known: remembered)
    }

    /// The path a process is told by, and whether the sample can still say which tools are not running.
    /// AI tools run as this user. A live process of ours that cannot be identified could be one of them; other users'
    /// processes, and ones that ended since the list was read, cannot. One an update left without a path
    /// (2026-12-07: 15 Claude Code sessions, every sample) is told by the path it was started from.
    static func identify(path: String, mine: () -> Bool, started: () -> String?) -> (path: String, known: Bool) {
        guard path.isEmpty, mine() else { return (path, true) }
        let start = started() ?? ""
        return (start, !start.isEmpty)
    }

    /// Every live process's start time and short name, by id, from the kernel's table in one call. One that ended and was not
    /// collected yet is left out, so that it is read, which tells it runs nothing. Empty when the table cannot be read,
    /// also when more processes started since its size was asked than it left room for: nothing is known then.
    private static func identities() -> [pid_t: Identity] {
        var mib = [CTL_KERN, KERN_PROC, KERN_PROC_ALL]
        var size = 0
        guard sysctl(&mib, 3, nil, &size, nil, 0) == 0 else { return [:] }
        let stride = MemoryLayout<kinfo_proc>.stride
        var table = [kinfo_proc](repeating: kinfo_proc(), count: size / stride + 64)
        size = table.count * stride
        guard sysctl(&mib, 3, &table, &size, nil, 0) == 0 else { return [:] }
        var found: [pid_t: Identity] = [:]
        for info in table.prefix(size / stride) where Int32(info.kp_proc.p_stat) != SZOMB {
            let process = info.kp_proc, started = process.p_un.__p_starttime
            found[process.p_pid] = Identity(seconds: started.tv_sec, microseconds: started.tv_usec, name: withUnsafeBytes(of: process.p_comm) {
                String(decoding: $0.prefix { $0 != 0 }, as: UTF8.self)
            })
        }
        return found
    }

    private static func name(of pid: pid_t) -> String {
        var buffer = [CChar](repeating: 0, count: 64)
        proc_name(pid, &buffer, 64)
        return string(from: buffer)
    }

    private static func path(of pid: pid_t) -> String {
        var buffer = [CChar](repeating: 0, count: 4096)
        proc_pidpath(pid, &buffer, 4096)
        return string(from: buffer)
    }

    /// The process's user id, or nil when it has ended or cannot be read.
    private static func owner(of pid: pid_t) -> uid_t? {
        var info = proc_bsdinfo()
        let size = Int32(MemoryLayout<proc_bsdinfo>.size)
        return proc_pidinfo(pid, PROC_PIDTBSDINFO, 0, &info, size) == size ? info.pbi_uid : nil
    }

    private static func parent(of pid: pid_t) -> pid_t {
        var info = proc_bsdinfo()
        let size = Int32(MemoryLayout<proc_bsdinfo>.size)
        return proc_pidinfo(pid, PROC_PIDTBSDINFO, 0, &info, size) == size ? pid_t(info.pbi_ppid) : 0
    }

    private static func resourceUsage(of pid: pid_t) -> rusage_info_v4? {
        var info = rusage_info_v4()
        let status = withUnsafeMutablePointer(to: &info) {
            $0.withMemoryRebound(to: rusage_info_t?.self, capacity: 1) { proc_pid_rusage(pid, RUSAGE_INFO_V4, $0) }
        }
        return status == 0 ? info : nil
    }

    private static func string(from buffer: [CChar]) -> String {
        String(decoding: buffer.prefix { $0 != 0 }.map { UInt8(bitPattern: $0) }, as: UTF8.self)
    }
}
