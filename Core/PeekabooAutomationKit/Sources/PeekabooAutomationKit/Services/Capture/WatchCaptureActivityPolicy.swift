enum WatchCaptureActivityPolicy {
    static func shouldExitActive(
        changePercent: Double,
        threshold: Double,
        lastActivityNs: UInt64,
        quietNs: UInt64,
        nowNs: UInt64) -> Bool
    {
        guard changePercent < threshold / 2 else { return false }
        let elapsedNs = nowNs >= lastActivityNs ? nowNs - lastActivityNs : 0
        return elapsedNs >= quietNs
    }
}
