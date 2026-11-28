import Foundation

// Generic HID gamepad, not a clone of any commercial USB identity.
// No report ID; 13 bytes: 16 buttons, hat/padding, four LE Int16 axes, two UInt8 triggers.
enum VirtualGamepadReport {
    static let descriptor = Data([
        0x05,0x01,0x09,0x05,0xA1,0x01,
        0x05,0x09,0x19,0x01,0x29,0x10,0x15,0x00,0x25,0x01,
        0x75,0x01,0x95,0x10,0x81,0x02,
        0x05,0x01,0x09,0x39,0x15,0x00,0x25,0x07,
        0x35,0x00,0x46,0x3B,0x01,0x65,0x14,0x75,0x04,0x95,0x01,0x81,0x42,
        0x65,0x00,0x75,0x04,0x95,0x01,0x81,0x03,
        0x09,0x30,0x09,0x31,0x09,0x33,0x09,0x34,
        0x16,0x01,0x80,0x26,0xFF,0x7F,0x36,0x01,0x80,0x46,0xFF,0x7F,
        0x75,0x10,0x95,0x04,0x81,0x02,
        0x09,0x32,0x09,0x35,0x15,0x00,0x26,0xFF,0x00,0x35,0x00,0x46,0xFF,0x00,
        0x75,0x08,0x95,0x02,0x81,0x02,0xC0
    ])

    // Physical positions (south/east/west/north), then shoulders, select/start,
    // stick clicks and extras. Generic HID consumers choose their own mappings.
    static let buttonOrder = ["B","A","Y","X","L","R","-","+","L3","R3","Home","Capture","GL","GR","C"]
    static let neutral = encode(buttons: [], axes: [0,0,0,0])

    static func encode(buttons: Set<String>, axes: [Double], invertY: Bool = true) -> Data {
        var bits: UInt16 = 0
        for (i, name) in buttonOrder.enumerated() where buttons.contains(name) {
            bits |= UInt16(1) << i
        }
        let x = (buttons.contains("Right") ? 1 : 0) - (buttons.contains("Left") ? 1 : 0)
        let y = (buttons.contains("Down") ? 1 : 0) - (buttons.contains("Up") ? 1 : 0)
        let hat: UInt8
        switch (x,y) {
        case (0,-1): hat = 0
        case (1,-1): hat = 1
        case (1,0): hat = 2
        case (1,1): hat = 3
        case (0,1): hat = 4
        case (-1,1): hat = 5
        case (-1,0): hat = 6
        case (-1,-1): hat = 7
        default: hat = 8
        }
        var bytes: [UInt8] = [UInt8(truncatingIfNeeded: bits), UInt8(truncatingIfNeeded: bits >> 8), hat]
        for i in 0..<4 {
            let raw = axes.count == 4 && axes[i].isFinite ? axes[i] : 0
            let v = max(-1.0, min(1.0, raw * (invertY && i % 2 == 1 ? -1.0 : 1.0)))
            let word = UInt16(bitPattern: Int16((v * 32767).rounded()))
            bytes += [UInt8(truncatingIfNeeded: word), UInt8(truncatingIfNeeded: word >> 8)]
        }
        bytes += [buttons.contains("ZL") ? 255 : 0, buttons.contains("ZR") ? 255 : 0]
        return Data(bytes)
    }

    static func selfTest() -> Bool {
        func check(_ name: String, _ actual: Data, _ expected: [UInt8]) -> Bool {
            let ok = Array(actual) == expected
            print("\(ok ? "PASS" : "FAIL") \(name)")
            return ok
        }
        var ok = true
        ok = check("neutral", neutral, [0,0,8,0,0,0,0,0,0,0,0,0,0]) && ok
        ok = check("all controls", encode(buttons: Set(buttonOrder + ["Up","Right","ZL","ZR"]), axes:[1,1,-1,-1]),
                   [255,127,1,255,127,1,128,1,128,255,127,255,255]) && ok
        ok = check("opposite dpad neutral", encode(buttons:["Up","Down","Left","Right"],axes:[0,0,0,0]),
                   Array(neutral)) && ok
        ok = check("button order + independent triggers", encode(buttons:["B","A","C","ZR"],axes:[0,0,0,0]),
                   [3,64,8,0,0,0,0,0,0,0,0,0,255]) && ok
        ok = check("native Y and clamp", encode(buttons:[],axes:[2,1,-2,-1],invertY:false),
                   [0,0,8,255,127,255,127,1,128,1,128,0,0]) && ok
        ok = check("non-finite axes", encode(buttons:[],axes:[.nan,.infinity,-.infinity,0]),Array(neutral)) && ok
        for (i,name) in buttonOrder.enumerated() {
            let value = UInt16(1) << i
            ok = check(name,encode(buttons:[name],axes:[0,0,0,0]),
                       [UInt8(truncatingIfNeeded:value),UInt8(truncatingIfNeeded:value>>8),8,0,0,0,0,0,0,0,0,0,0]) && ok
        }
        return ok
    }
}
