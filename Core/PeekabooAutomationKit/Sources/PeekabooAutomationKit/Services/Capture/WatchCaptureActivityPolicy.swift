import PeekabooFoundation

enum WatchCaptureActivityPolicy {
    /// Nanoseconds for a calm window. A value that fits still waits. A value that
    /// does not fit in `UInt64` is rejected instead of trapping on the multiply.
    static func quietNanoseconds(quietMs: Int) throws -> UInt64 {
        let milliseconds = max(0, quietMs)
        let (value, overflowed) = UInt64(milliseconds).multipliedReportingOverflow(by: 1_000_000)
        guard !overflowed else {
            throw PeekabooError.invalidInput("Quiet period is too large")
        }
        return value
    }

    /// Returns true when the capture loop should drop from active to idle cadence.
    /// We leave active mode once change is below half the threshold for at least `quietMs`.
    static func shouldExitActive(
        changePercent: Double,
        threshold: Double,
        lastActivityNs: UInt64,
        quietMs: Int,
        nowNs: UInt64) throws -> Bool
    {
        guard changePercent < threshold / 2 else { return false }
        let quietNs = try quietNanoseconds(quietMs: quietMs)
        let elapsedNs = nowNs >= lastActivityNs ? nowNs - lastActivityNs : 0
        return elapsedNs >= quietNs
    }
}
