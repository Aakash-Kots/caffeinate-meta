/// Identifies one process across scans. Process IDs are reused, so the start
/// time is part of the identity.
public struct ProcessIdentity: Sendable, Hashable, Codable {
    public var pid: Int32
    public var startSeconds: UInt64
    public var startMicroseconds: UInt64

    public init(pid: Int32, startSeconds: UInt64, startMicroseconds: UInt64) {
        self.pid = pid
        self.startSeconds = startSeconds
        self.startMicroseconds = startMicroseconds
    }
}

/// One running agent, as seen by a single scan.
public struct AgentProcess: Sendable, Hashable, Codable {
    public var identity: ProcessIdentity
    public var agentID: String
    public var executablePath: String
    /// Cumulative CPU time, in nanoseconds, of the agent, the children it has
    /// already reaped, and every live descendant. Tool calls run as child
    /// processes, so a long `npm test` shows up here even though the agent
    /// itself is idle.
    public var subtreeCPUNanoseconds: UInt64
    public var descendantCount: Int

    public var pid: Int32 { identity.pid }

    public init(
        identity: ProcessIdentity,
        agentID: String,
        executablePath: String,
        subtreeCPUNanoseconds: UInt64,
        descendantCount: Int
    ) {
        self.identity = identity
        self.agentID = agentID
        self.executablePath = executablePath
        self.subtreeCPUNanoseconds = subtreeCPUNanoseconds
        self.descendantCount = descendantCount
    }
}
