import Foundation

struct NintendoUSB09State: Equatable {
    static let names = ["B", "A", "Y", "X", "R", "ZR", "+", "R3", "Down", "Right", "Left", "Up", "L", "ZL", "-", "L3", "Home", "Capture", "GR", "GL", "C"]
    let mask: UInt32
    let axes: [Int]
    static func decode(_ bytes: [UInt8]) -> Self? {
        guard bytes.count == 64, bytes[0] == 9 else { return nil }
        let b = bytes.map(Int.init)
        let mask = UInt32(b[3] | (b[4] << 8) | ((b[5] & 31) << 16))
        return Self(mask: mask, axes: [b[6] | ((b[7] & 15) << 8), (b[7] >> 4) | (b[8] << 4), b[9] | ((b[10] & 15) << 8), (b[10] >> 4) | (b[11] << 4)])
    }
    var buttons: [String] { Self.names.enumerated().compactMap { mask & (1 << $0.offset) != 0 ? $0.element : nil } }
    func edges(from old: UInt32) -> [(name: String, down: Bool)] {
        Self.names.enumerated().compactMap { i, name in
            let bit = UInt32(1) << i
            return (old ^ mask) & bit == 0 ? nil : (name, mask & bit != 0)
        }
    }
}

struct NintendoStickCalibration {
    // Nominal fallback, not factory calibration. Supply measured per-device values explicitly.
    var center = [2048, 2048, 2048, 2048]
    var minimum = [0, 0, 0, 0]
    var maximum = [4095, 4095, 4095, 4095]
    var deadZone = 0.10
    func normalized(_ axes: [Int]) -> [Double] {
        guard axes.count == 4, center.count == 4, minimum.count == 4, maximum.count == 4 else { return [0,0,0,0] }
        var n = (0..<4).map { i -> Double in
            guard minimum[i] < center[i], center[i] < maximum[i] else { return 0 }
            let d = axes[i] - center[i]
            let range = d < 0 ? center[i] - minimum[i] : maximum[i] - center[i]
            return max(-1, min(1, Double(d) / Double(range)))
        }
        let dz = max(0, min(0.95, deadZone))
        for i in [0, 2] {
            let m = hypot(n[i], n[i+1])
            let factor = m <= dz ? 0 : min(1, (m-dz)/(1-dz))/m
            n[i] *= factor; n[i+1] *= factor
        }
        return n
    }
}
