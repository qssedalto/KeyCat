import Cocoa

extension AppDelegate {

    private func recordDistance(
        category: String,
        name: String,
        source: String,
        amount: Double,
        timestamp: TimeInterval
    ) {
        guard statusReports,
              !privacy,
              amount.isFinite,
              amount > 0,
              amount < 1000000
        else {
            return
        }

        let elapsed =
            ProcessInfo.processInfo.systemUptime -
            timestamp

        let wall =
            Date().timeIntervalSince1970 -
            ((0...10).contains(elapsed) ? elapsed : 0)

        let timeMS = Int64(wall * 1000)

        var remaining = Int64(
            (amount * 1000).rounded()
        )

        while remaining > 0 {
            let count = min(remaining, 1000000)

            inputStatistics.record(
                category,
                name,
                source,
                timeMS: timeMS,
                count: count
            )

            remaining -= count
        }
    }

    func statisticsPointerDistance(
        _ event: NSEvent,
        source: String
    ) {
        let distance = hypot(
            Double(event.deltaX),
            Double(event.deltaY)
        )

        recordDistance(
            category: "pointer_distance_mpt",
            name: "Movement (0.001 pt)",
            source: source,
            amount: distance,
            timestamp: event.timestamp
        )
    }

    func statisticsScrollDistance(
        _ event: NSEvent,
        source: String
    ) {
        let precise =
            event.hasPreciseScrollingDeltas

        let category = precise
            ? "scroll_distance_mpt"
            : "scroll_distance_mline"

        let unit = precise
            ? "0.001 pt"
            : "0.001 line"

        recordDistance(
            category: category,
            name: "Horizontal (\(unit))",
            source: source,
            amount: abs(
                Double(event.scrollingDeltaX)
            ),
            timestamp: event.timestamp
        )

        recordDistance(
            category: category,
            name: "Vertical (\(unit))",
            source: source,
            amount: abs(
                Double(event.scrollingDeltaY)
            ),
            timestamp: event.timestamp
        )
    }
}
