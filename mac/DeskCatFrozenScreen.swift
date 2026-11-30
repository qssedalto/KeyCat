import Cocoa
import ScreenCaptureKit
import CoreGraphics

/// One immutable, cursor-free snapshot per connected display, held only in memory.
/// Selection coordinates use original image pixels with a bottom-left origin.
struct DeskCatFrozenScreen {
    let displayID: CGDirectDisplayID
    let frame: CGRect
    let image: CGImage

    var pixelBounds: CGRect {
        CGRect(x: 0, y: 0, width: CGFloat(image.width), height: CGFloat(image.height))
    }

    func crop(_ rect: CGRect) -> CGImage? {
        let r = rect.standardized.integral.intersection(pixelBounds)
        guard !r.isNull, r.width >= 1, r.height >= 1 else { return nil }
        // CGImage rows start at the top-left, unlike the selection model.
        return image.cropping(to: CGRect(x: r.minX, y: pixelBounds.height - r.maxY,
                                         width: r.width, height: r.height))
    }

    @MainActor
    static func capture() async throws -> [DeskCatFrozenScreen] {
        let screens: [(CGDirectDisplayID, CGRect)] = NSScreen.screens.compactMap { screen in
            guard let number = screen.deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? NSNumber else { return nil }
            return (CGDirectDisplayID(number.uint32Value), screen.frame)
        }
        let content = try await SCShareableContent.excludingDesktopWindows(false, onScreenWindowsOnly: true)
        let ownPID = ProcessInfo.processInfo.processIdentifier
        let ownApps = content.applications.filter { $0.processID == ownPID }
        var frames: [DeskCatFrozenScreen] = []
        for (id, frame) in screens {
            try Task.checkCancellation()
            guard let display = content.displays.first(where: { $0.displayID == id }) else { continue }
            let filter = SCContentFilter(display: display, excludingApplications: ownApps, exceptingWindows: [])
            filter.includeMenuBar = true
            let config = SCStreamConfiguration()
            let rect = filter.contentRect
            let scale = CGFloat(filter.pointPixelScale)
            config.width = max(1, Int((rect.width * scale).rounded()))
            config.height = max(1, Int((rect.height * scale).rounded()))
            config.showsCursor = false
            let image = try await SCScreenshotManager.captureImage(contentFilter: filter, configuration: config)
            frames.append(DeskCatFrozenScreen(displayID: id, frame: frame, image: image))
        }
        guard !frames.isEmpty, frames.count == screens.count else {
            throw NSError(domain: "DeskCatCapture", code: 1,
                          userInfo: [NSLocalizedDescriptionKey: "Could not capture every connected display"])
        }
        return frames
    }
}
