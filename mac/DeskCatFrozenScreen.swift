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

    /// Sample the selected original pixel, converted to sRGB for the HEX label.
    func rgb(at point: CGPoint) -> [UInt8]? {
        let x = min(max(floor(point.x), 0), pixelBounds.width - 1)
        let y = min(max(floor(point.y), 0), pixelBounds.height - 1)
        guard let pixel = crop(CGRect(x: x, y: y, width: 1, height: 1)) else { return nil }
        var bytes = [UInt8](repeating: 0, count: 4)
        let success = bytes.withUnsafeMutableBytes { raw -> Bool in
            guard let colorSpace = CGColorSpace(name: CGColorSpace.sRGB),
                  let context = CGContext(data: raw.baseAddress, width: 1, height: 1,
                    bitsPerComponent: 8, bytesPerRow: 4, space: colorSpace,
                    bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return false }
            context.interpolationQuality = .none
            context.setBlendMode(.copy)
            context.draw(pixel, in: CGRect(x: 0, y: 0, width: 1, height: 1))
            return true
        }
        return success ? Array(bytes.prefix(3)) : nil
    }

    /// Deterministic crop/orientation check; uses a synthetic image, not the desktop.
    static func selfCheck() -> Bool {
        let bytes = Data([255,0,0,255, 0,255,0,255, 0,0,255,255, 255,255,255,255] as [UInt8])
        guard let provider = CGDataProvider(data: bytes as CFData),
              let space = CGColorSpace(name: CGColorSpace.sRGB),
              let image = CGImage(width: 2, height: 2, bitsPerComponent: 8, bitsPerPixel: 32,
                  bytesPerRow: 8, space: space, bitmapInfo: CGBitmapInfo(rawValue: CGImageAlphaInfo.noneSkipLast.rawValue),
                  provider: provider, decode: nil, shouldInterpolate: false, intent: .defaultIntent) else { return false }
        let screen = DeskCatFrozenScreen(displayID: 0, frame: CGRect(x: 0,y: 0,width: 2,height: 2), image: image)
        guard screen.rgb(at: CGPoint(x: 0,y: 1)) == [255,0,0],
              screen.rgb(at: CGPoint(x: 1,y: 1)) == [0,255,0],
              screen.rgb(at: CGPoint(x: 0,y: 0)) == [0,0,255],
              screen.rgb(at: CGPoint(x: 1,y: 0)) == [255,255,255],
              let clipped = screen.crop(CGRect(x: -1,y: 0,width: 2,height: 2)),
              clipped.width == 1, clipped.height == 2,
              screen.crop(CGRect(x: 3,y: 3,width: 1,height: 1)) == nil else { return false }
        return true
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
