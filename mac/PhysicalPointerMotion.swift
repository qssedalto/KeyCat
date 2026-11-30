import Foundation

// All positions are transient; only aggregated distances are persisted.
struct DeskCatMotionMetric: Hashable {
    let category: String
    let name: String
    let source: String
}

struct DeskCatMotionBucket: Hashable {
    let metric: DeskCatMotionMetric
    let timeMS: Int64
}

struct DeskCatMotionAccumulator {
    private var remainder: [DeskCatMotionMetric: Double] = [:]
    private var pending: [DeskCatMotionBucket: Int64] = [:]

    mutating func add(_ metric: DeskCatMotionMetric, _ units: Double, at timeMS: Int64) {
        guard units.isFinite, units > 0, units < 1e12, timeMS >= 0 else { return }
        let value = units + remainder[metric, default: 0]
        let whole = Int64(value.rounded(.down))
        remainder[metric] = value - Double(whole)
        guard whole > 0 else { return }
        pending[DeskCatMotionBucket(metric: metric, timeMS: timeMS / 1000 * 1000), default: 0] += whole
    }

    mutating func drain() -> [DeskCatMotionBucket: Int64] {
        let result = pending
        pending.removeAll(keepingCapacity: true)
        return result
    }

    mutating func reset() {
        pending.removeAll()
        remainder.removeAll()
    }
}

struct DeskCatTouchPath {
    private var previous: [Int32: CGPoint] = [:]
    private var lastTime: Double?
    private var lastFrame: Int32?

    struct Sample {
        let fingerMM: Double
        let centroidMM: Double
        let centroid: CGPoint?
        let count: Int
    }

    mutating func reset() {
        previous.removeAll()
        lastTime = nil
        lastFrame = nil
    }

    mutating func ingest(_ points: [Int32: CGPoint], timestamp: Double, frame: Int32,
                         width: Double, height: Double) -> Sample? {
        guard timestamp.isFinite, timestamp >= 0,
              points.values.allSatisfy({ $0.x.isFinite && $0.y.isFinite && (0...1).contains($0.x) && (0...1).contains($0.y) }) else { return nil }
        if let lastTime {
            if timestamp == lastTime && frame == lastFrame { return nil }
            // A discontinuity or a clock restart starts a new contact session.
            if timestamp < lastTime {
                if lastTime - timestamp < 0.5 { return nil }
                previous.removeAll()
            } else if timestamp - lastTime > 0.5 {
                previous.removeAll()
            }
        }
        var total = 0.0, sumX = 0.0, sumY = 0.0
        var common = 0
        for (id, point) in points {
            guard let old = previous[id] else { continue }
            let dx = Double(point.x - old.x) * width
            let dy = Double(point.y - old.y) * height
            total += hypot(dx, dy)
            sumX += dx; sumY += dy; common += 1
        }
        // Only report centroid motion for an unchanged contact set.
        let centroidMM = common > 0 && common == points.count && common == previous.count
            ? hypot(sumX / Double(common), sumY / Double(common)) : 0
        let centroid: CGPoint? = points.isEmpty ? nil : CGPoint(
            x: points.values.reduce(0) { $0 + $1.x } / CGFloat(points.count),
            y: points.values.reduce(0) { $0 + $1.y } / CGFloat(points.count))
        previous = points
        lastTime = timestamp
        lastFrame = frame
        return Sample(fingerMM: total, centroidMM: centroidMM, centroid: centroid, count: points.count)
    }
}

// HID value callbacks are paired using the device, report ID and report timestamp.
// Different timestamps must never be combined into a single Euclidean segment.
struct DeskCatHIDPath {
    struct Key: Hashable { let device: UInt32; let report: UInt32 }
    struct Segment { var stamp: UInt64; var x: Double = 0; var y: Double = 0; var hasX = false; var hasY = false }
    private var pending: [Key: Segment] = [:]
    private(set) var lastStamp: UInt64 = 0

    mutating func ingest(device: UInt32, report: UInt32, stamp: UInt64, axis: UInt32, value: Double) -> Segment? {
        guard axis == 0x30 || axis == 0x31, value.isFinite else { return nil }
        let key = Key(device: device, report: report)
        var completed: Segment?
        var next = pending[key] ?? Segment(stamp: stamp)
        if next.stamp != stamp || (axis == 0x30 ? next.hasX : next.hasY) {
            completed = pending[key]
            next = Segment(stamp: stamp)
        }
        if axis == 0x30 { next.x = value; next.hasX = true }
        else { next.y = value; next.hasY = true }
        pending[key] = next
        lastStamp = stamp
        return completed
    }

    mutating func drain() -> [Segment] {
        let result = Array(pending.values)
        pending.removeAll(keepingCapacity: true)
        return result
    }
}

@MainActor
final class DeskCatPhysicalMotion {
    private var hid = DeskCatHIDPath()
    private var touch = DeskCatTouchPath()
    private var accumulator = DeskCatMotionAccumulator()
    private var lastFlush: TimeInterval = 0
    private var lastTouch: TimeInterval = -100
    private var lastTouchSend: TimeInterval = -100
    private var touchDirty = false
    private var touchPoint: CGPoint?
    private var mouseMM = CGPoint.zero
    private var mouseDirty = false
    private var acceptingStatistics = false
    let mouseCPI: Double
    let padWidth: Double
    let padHeight: Double
    let padCalibrated: Bool
    let invertPadY: Bool

    init(defaults: UserDefaults = .standard) {
        let cpi = defaults.double(forKey: "deskcatMouseCPI")
        mouseCPI = cpi.isFinite && (50...50000).contains(cpi) ? cpi : 0
        let width = defaults.double(forKey: "deskcatTrackpadActiveWidthMM")
        let height = defaults.double(forKey: "deskcatTrackpadActiveHeightMM")
        padCalibrated = width.isFinite && height.isFinite && (30...300).contains(width) && (30...300).contains(height)
        padWidth = padCalibrated ? width : 160
        padHeight = padCalibrated ? height : 114.9
        invertPadY = defaults.bool(forKey: "deskcatTrackpadInvertY")
    }

    private func add(_ category: String, _ name: String, _ source: String, _ units: Double) {
        guard acceptingStatistics else { return }
        accumulator.add(DeskCatMotionMetric(category: category, name: name, source: source), units,
                        at: Int64(Date().timeIntervalSince1970 * 1000))
    }

    func setRecording(_ enabled: Bool) {
        if acceptingStatistics != enabled {
            // Never carry a coordinate baseline across a privacy transition.
            _ = hid.drain()
            touch.reset()
            acceptingStatistics = enabled
        }
    }

    private func segment(_ s: DeskCatHIDPath.Segment) {
        let counts = hypot(s.x, s.y)
        guard counts > 0 else { return }
        add("raw_distance_mcount", "Movement", "mouse", counts * 1000)
        if mouseCPI > 0 {
            let scale = 25.4 / mouseCPI
            add("physical_distance_um", "Movement", "mouse", counts * scale * 1000)
            mouseMM.x += CGFloat(s.x * scale)
            mouseMM.y += CGFloat(s.y * scale)
            mouseDirty = true
        }
    }

    func mouse(device: UInt32, report: UInt32, stamp: UInt64, axis: UInt32, value: Double, recording: Bool) {
        setRecording(recording)
        if let done = hid.ingest(device: device, report: report, stamp: stamp, axis: axis, value: value) { segment(done) }
    }

    func trackpad(_ points: [Int32: CGPoint], timestamp: Double, frame: Int32, recording: Bool) {
        setRecording(recording)
        guard let sample = touch.ingest(points, timestamp: timestamp, frame: frame, width: padWidth, height: padHeight) else { return }
        let category = padCalibrated ? "physical_distance_um" : "physical_distance_estimated_um"
        add(category, "Finger total", "trackpad", sample.fingerMM * 1000)
        add(category, "Centroid", "trackpad", sample.centroidMM * 1000)
        if sample.count > 0 {
            let group = sample.count >= 4 ? "4+" : String(sample.count)
            add(category, "Fingers " + group, "trackpad", sample.fingerMM * 1000)
        }
        lastTouch = ProcessInfo.processInfo.systemUptime
        var point = sample.centroid
        if invertPadY, let p = point { point = CGPoint(x: p.x, y: 1 - p.y) }
        if point != touchPoint { touchDirty = true; touchPoint = point }
    }

    func finishReports() { for s in hid.drain() { segment(s) } }

    func flush(force: Bool = false, record: (DeskCatMotionBucket, Int64) -> Void) {
        let now = ProcessInfo.processInfo.systemUptime
        guard force || now - lastFlush >= 1 else { return }
        lastFlush = now
        for (key, count) in accumulator.drain() {
            var remaining = count
            while remaining > 0 {
                let chunk = min(remaining, 1_000_000)
                record(key, chunk)
                remaining -= chunk
            }
        }
    }

    func animationCalls() -> [String] {
        let t = ProcessInfo.processInfo.systemUptime
        var calls: [String] = []
        if mouseDirty {
            calls.append("cat.physicalMouseMove(\(Double(mouseMM.x)),\(Double(mouseMM.y)))")
            mouseMM = .zero; mouseDirty = false
        }
        if t - lastTouch > 0.5 && touchPoint != nil {
            touchPoint = nil; touchDirty = true; touch.reset()
        }
        if touchDirty || (touchPoint != nil && t - lastTouchSend >= 0.2) {
            if let p = touchPoint {
                calls.append("cat.rawTrackpadPosition(\(Double(p.x)),\(Double(p.y)),true)")
            } else {
                calls.append("cat.rawTrackpadPosition(0,0,false)")
            }
            lastTouchSend = t; touchDirty = false
        }
        return calls
    }
}
