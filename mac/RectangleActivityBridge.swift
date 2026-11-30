import Cocoa
import CoreGraphics

@MainActor
final class DeskCatRectangleActivityBridge {

    private let directory =
        FileManager.default.homeDirectoryForCurrentUser
            .appendingPathComponent(
                "Library/Application Support/DeskCat/RectangleBridge",
                isDirectory: true
            )

    private var traceURL: URL?

    private var offset: UInt64 = 0

    private var pending = Data()

    private var lastMarkerRead: TimeInterval = -100

    private var minimumEventTime: TimeInterval = 0

    private var wasEnabled = false

    private var seen:
        [String: TimeInterval] = [:]

    private let maxChunk: UInt64 = 262144

    private static let actions: [String: String] = [

        // Half-screen arrangements

        "leftHalf": "左半屏",
        "rightHalf": "右半屏",
        "centerHalf": "中间半屏",
        "topHalf": "上半屏",
        "bottomHalf": "下半屏",

        // Quadrants

        "topLeft": "左上",
        "topRight": "右上",
        "bottomLeft": "左下",
        "bottomRight": "右下",

        // Thirds

        "firstThird": "左首 1/3",
        "centerThird": "中间 1/3",
        "lastThird": "右首 1/3",

        "firstTwoThirds": "左侧 2/3",
        "centerTwoThirds": "中间 2/3",
        "lastTwoThirds": "右侧 2/3",

        // Fourths

        "firstFourth": "左首 1/4",
        "secondFourth": "左二 1/4",
        "thirdFourth": "右二 1/4",
        "lastFourth": "右首 1/4",

        "firstThreeFourths": "左侧 3/4",
        "centerThreeFourths": "中间 3/4",
        "lastThreeFourths": "右侧 3/4",

        // Sixths

        "topLeftSixth": "左上 1/6",
        "topCenterSixth": "中上 1/6",
        "topRightSixth": "右上 1/6",

        "bottomLeftSixth": "左下 1/6",
        "bottomCenterSixth": "中下 1/6",
        "bottomRightSixth": "右下 1/6",

        // Window sizing

        "maximize": "最大化",
        "almostMaximize": "接近最大化",
        "maximizeHeight": "最大化高度",

        "larger": "放大",
        "smaller": "缩小",
        "center": "居中",
        "restore": "恢复",

        // Display movement

        "nextDisplay": "移至下一个显示器",
        "previousDisplay": "移至上一个显示器",

        // Edge movement

        "moveLeft": "向左移动",
        "moveRight": "向右移动",
        "moveUp": "向上移动",
        "moveDown": "向下移动"
    ]

    private var now: TimeInterval {
        ProcessInfo.processInfo.systemUptime
    }

    private func debug(_ message: String) {

        guard ProcessInfo.processInfo.environment[
            "DESKCAT_ACTIVITY_DEBUG"
        ] == "1" else {
            return
        }

        NSLog("DeskCat Rectangle: %@", message)
    }

    private func fileSize(
        _ url: URL
    ) -> UInt64? {

        guard let attributes =
            try? FileManager.default.attributesOfItem(
                atPath: url.path
            ),

            let size =
                attributes[.size] as? NSNumber

        else {
            return nil
        }

        return size.uint64Value
    }

    private func refreshTracePath() {

        guard now - lastMarkerRead >= 1
        else {
            return
        }

        lastMarkerRead = now

        let marker = directory.appendingPathComponent(
            "current-trace-path"
        )

        var candidate: URL?

        if let value = try? String(
            contentsOf: marker,
            encoding: .utf8
        ) {

            let path = value.trimmingCharacters(
                in: .whitespacesAndNewlines
            )

            if !path.isEmpty {

                let url = URL(fileURLWithPath: path)
                    .resolvingSymlinksInPath()
                    .standardizedFileURL

                let allowedDirectory = directory
                    .resolvingSymlinksInPath()
                    .standardizedFileURL

                // Read only the private Rectangle bridge directory.

                if url.deletingLastPathComponent().path ==
                    allowedDirectory.path,

                   url.lastPathComponent.hasPrefix("trace-"),

                   url.pathExtension == "jsonl" {

                    candidate = url
                }
            }
        }

        guard candidate != traceURL
        else {
            return
        }

        traceURL = candidate

        pending.removeAll()

        seen.removeAll()

        // Never replay historical activity when DeskCat starts
        // or when Rectangle changes its trace file.

        offset = candidate.flatMap {
            fileSize($0)
        } ?? 0

        minimumEventTime = now

        if let candidate {

            debug(
                "Attached to \(candidate.lastPathComponent), "
                + "offset=\(offset)"
            )
        }
    }

    private func application(
        for windowID: CGWindowID
    ) -> NSRunningApplication? {

        guard windowID != 0,

              let items = CGWindowListCopyWindowInfo(
                [.optionIncludingWindow],
                windowID
              ) as? [[String: Any]]

        else {
            return nil
        }

        for item in items {

            guard let number = item[
                kCGWindowNumber as String
            ] as? NSNumber,

            number.uint32Value == windowID,

            let owner = item[
                kCGWindowOwnerPID as String
            ] as? NSNumber

            else {
                continue
            }

            return NSRunningApplication(
                processIdentifier: owner.int32Value
            )
        }

        return nil
    }

    func poll(
        enabled: Bool,
        deliver: (String, NSRunningApplication) -> Void
    ) {

        if enabled != wasEnabled {

            minimumEventTime = now

            wasEnabled = enabled
        }

        refreshTracePath()

        guard let url = traceURL,

              let size = fileSize(url)

        else {
            return
        }

        if size < offset {

            offset = size

            pending.removeAll()

            return
        }

        guard size > offset
        else {
            return
        }

        // Privacy mode consumes without generating events.
        // Avoid replaying a large accumulated backlog.

        if !enabled || size - offset > maxChunk {

            offset = size

            pending.removeAll()

            return
        }

        do {

            let handle = try FileHandle(
                forReadingFrom: url
            )

            defer {
                try? handle.close()
            }

            try handle.seek(toOffset: offset)

            guard let data = try handle.read(
                upToCount: Int(size - offset)
            ),

            !data.isEmpty

            else {
                return
            }

            offset += UInt64(data.count)

            pending.append(data)

        } catch {

            debug("Read failed: \(error)")

            return
        }

        let lines = pending.split(
            separator: 10,
            omittingEmptySubsequences: false
        )

        guard let last = lines.last
        else {
            return
        }

        // Keep incomplete JSON lines for the next read.

        pending = Data(last)

        if pending.count > 32768 {

            pending.removeAll()
        }

        let t = now

        seen = seen.filter {
            t - $0.value < 10
        }

        let rectanglePIDs = Set(
            NSRunningApplication.runningApplications(
                withBundleIdentifier:
                    "com.knollsoft.Rectangle"
            ).map {
                $0.processIdentifier
            }
        )

        for line in lines.dropLast() {

            guard !line.isEmpty,

                  let event = (
                    try? JSONSerialization.jsonObject(
                        with: Data(line)
                    )
                  ) as? [String: Any],

                  // Ignore raw mouse events, drag events,
                  // snap previews and intermediate animations.

                  event["event"] as? String ==
                    "window-action-achieved",

                  let sourcePID =
                    event["pid"] as? NSNumber,

                  rectanglePIDs.contains(
                    sourcePID.int32Value
                  ),

                  let action =
                    event["action"] as? String,

                  let label = Self.actions[action],

                  let number =
                    event["windowID"] as? NSNumber,

                  let uptime =
                    event["uptime"] as? NSNumber,

                  let achieved =
                    event["achieved"] as? [NSNumber],

                  achieved.count == 4,

                  achieved.allSatisfy({
                    $0.doubleValue.isFinite
                  }),

                  achieved[2].doubleValue > 0,

                  achieved[3].doubleValue > 0

            else {
                continue
            }

            let observed = uptime.doubleValue

            guard observed >= minimumEventTime,

                  t - observed >= -0.1,

                  t - observed < 5

            else {
                continue
            }

            let id = number.uint32Value

            let key =
                "\(sourcePID.int32Value):"
                + "\(id):\(action):\(observed)"

            guard seen[key] == nil
            else {
                continue
            }

            // The log's pid identifies Rectangle itself.
            // Resolve the actual target application
            // through the WindowServer window ID.

            guard let running = application(
                for: id
            ),

            !running.isTerminated

            else {
                debug(
                    "Unable to resolve target window \(id)"
                )

                continue
            }

            seen[key] = t

            debug(
                "Confirmed action=\(action), "
                + "windowID=\(id), "
                + "app=\(running.localizedName ?? "?")"
            )

            deliver(label, running)
        }
    }
}
