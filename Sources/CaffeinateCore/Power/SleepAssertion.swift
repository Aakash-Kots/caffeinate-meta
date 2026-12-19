import IOKit.pwr_mgt

/// One `PreventUserIdleSystemSleep` power assertion, the same thing `caffeinate -i` holds.
///
/// The display can still sleep. macOS releases the assertion automatically if
/// this process dies, so a crash can't leave the Mac stuck awake.
public final class SleepAssertion {
    public let name: String
    private var assertionID: IOPMAssertionID = 0
    public private(set) var isHeld = false

    public init(name: String = "caffeinate-meta: coding agents are working") {
        self.name = name
    }

    deinit {
        release()
    }

    /// Returns `false` if IOKit refused the assertion.
    @discardableResult
    public func acquire() -> Bool {
        guard !isHeld else { return true }
        var id = IOPMAssertionID(0)
        let result = IOPMAssertionCreateWithName(
            "PreventUserIdleSystemSleep" as CFString,
            IOPMAssertionLevel(kIOPMAssertionLevelOn),
            name as CFString,
            &id
        )
        guard result == kIOReturnSuccess else { return false }
        assertionID = id
        isHeld = true
        return true
    }

    public func release() {
        guard isHeld else { return }
        IOPMAssertionRelease(assertionID)
        assertionID = 0
        isHeld = false
    }
}
