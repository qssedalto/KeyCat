import Foundation

// Experimental report encoder only. No USB device, HID publication, or hardware writes.
// Layout 0x09 follows the existing physical decoder and SDL Switch 2 Pro consumer.
enum NintendoSwitch2Report {
    static let size = 64
    static let buttonMask: UInt32 = 0x001fffff
    static let neutral = NintendoUSB09State(mask: 0, axes: [2048,2048,2048,2048])

    static func encode(_ state: NintendoUSB09State) -> [UInt8]? {
        guard state.axes.count == 4, state.axes.allSatisfy({ (0...4095).contains($0) }),
              state.mask & ~buttonMask == 0 else { return nil }
        var report = [UInt8](repeating: 0, count: size)
        report[0] = 0x09
        report[3] = UInt8(truncatingIfNeeded: state.mask)
        report[4] = UInt8(truncatingIfNeeded: state.mask >> 8)
        report[5] = UInt8(truncatingIfNeeded: state.mask >> 16)
        for pair in 0..<2 {
            let x = state.axes[pair * 2], y = state.axes[pair * 2 + 1], i = 6 + pair * 3
            report[i] = UInt8(truncatingIfNeeded: x)
            report[i+1] = UInt8((x >> 8) | ((y & 15) << 4))
            report[i+2] = UInt8(y >> 4)
        }
        // Unknown header/status, motion and battery bytes remain zero in offline fixtures only.
        return report
    }

    static func selfTest() -> (passed: Int, failures: [String]) {
        var passed = 0, failures = [String]()
        func check(_ name: String, _ result: Bool) {
            if result { passed += 1 } else { failures.append(name) }
        }
        let n = encode(neutral)
        check("neutral fixture", n?.count == 64 && n.map { Array($0.prefix(12)) } == [9,0,0,0,0,0,0,8,128,0,8,128])
        check("neutral round trip", n.flatMap(NintendoUSB09State.decode) == neutral)
        for (i, name) in NintendoUSB09State.names.enumerated() {
            let state = NintendoUSB09State(mask: UInt32(1) << i, axes: neutral.axes)
            let bytes = encode(state)
            var expected: [UInt8] = [0,0,0]
            expected[i/8] = UInt8(1 << (i%8))
            check("button \(name)", bytes.map { Array($0[3...5]) } == expected && bytes.flatMap(NintendoUSB09State.decode)?.buttons == [name])
        }
        let extra = NintendoUSB09State(mask: 0x1f0000, axes: [0,4095,0xabc,0x123])
        check("five extras and axis packing", encode(extra).map { Array($0[3...11]) } == [0,0,31,0,240,255,188,58,18])
        check("five extras round trip", encode(extra).flatMap(NintendoUSB09State.decode) == extra)
        let all = NintendoUSB09State(mask: buttonMask, axes: [4095,0,2048,2047])
        check("all 21 simultaneous", encode(all).flatMap(NintendoUSB09State.decode) == all)
        check("release all", encode(neutral).flatMap(NintendoUSB09State.decode)?.mask == 0)
        check("invalid axis count", encode(.init(mask:0,axes:[1])) == nil)
        check("invalid axis value", encode(.init(mask:0,axes:[0,0,0,4096])) == nil)
        check("invalid mask", encode(.init(mask:0x200000,axes:neutral.axes)) == nil)
        check("malformed report", NintendoUSB09State.decode([9]) == nil)
        // Deterministic coverage across 12-bit boundaries, including asymmetric axes.
        for i in 0..<4096 {
            let s = NintendoUSB09State(mask: UInt32(i * 7919) & buttonMask, axes:[i,4095-i,(i*17)&4095,(i*31)&4095])
            check("roundtrip \(i)", encode(s).flatMap(NintendoUSB09State.decode) == s)
        }
        return (passed,failures)
    }
}
