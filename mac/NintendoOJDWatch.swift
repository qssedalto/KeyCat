import Foundation

// Public OJD watch --all JSON contract at 93d79f3973f0 (0.6.0-alpha.2).
// Translate physical input only, never the remapped virtual output.
struct NintendoOJDWatch: Decodable {
    struct Input: Decodable {
        struct Stick: Decodable { let x: Int16; let y: Int16 }
        struct Connection: Decodable { let isConnected: Bool }
        let pressed: [String]
        let hat: String
        let leftStick: Stick
        let rightStick: Stick
        let leftTrigger: UInt16
        let rightTrigger: UInt16
        let connection: Connection?

        private static let names: [String: String] = [
            "South":"B", "East":"A", "West":"Y", "North":"X",
            "LeftShoulder":"L", "RightShoulder":"R", "LeftTrigger":"ZL", "RightTrigger":"ZR",
            "Back":"-", "Start":"+", "LeftStickClick":"L3", "RightStickClick":"R3",
            "Guide":"Home", "Capture":"Capture", "LeftPaddle1":"GL", "RightPaddle1":"GR",
            "Auxiliary1":"C", "DpadUp":"Up", "DpadDown":"Down", "DpadLeft":"Left", "DpadRight":"Right"
        ]
        private static let hats: [String: [String]] = [
            "Neutral":[], "North":["Up"], "NorthEast":["Up","Right"],
            "East":["Right"], "SouthEast":["Down","Right"], "South":["Down"],
            "SouthWest":["Down","Left"], "West":["Left"], "NorthWest":["Up","Left"]
        ]

        func state(previousMask: UInt32?) -> NintendoUSB09State {
            var buttons = Set(pressed.compactMap { Self.names[$0] })
            buttons.formUnion(Self.hats[hat] ?? [])
            // Some drivers expose a trigger only as an axis. Use hysteresis for digital edges.
            for (name,value) in [("ZL",leftTrigger),("ZR",rightTrigger)] {
                let bit = NintendoUSB09State.names.firstIndex(of:name)!
                let held = (previousMask ?? 0) & (UInt32(1)<<bit) != 0
                if value >= (held ? 16384 : 32768) { buttons.insert(name) }
            }
            let mask = NintendoUSB09State.names.enumerated().reduce(UInt32(0)) { result, item in
                buttons.contains(item.element) ? result | (UInt32(1)<<item.offset) : result
            }
            // Existing KeyCat animation takes nominal 12-bit positions, Y positive up.
            // These are converted values, NOT raw USB ADC readings.
            func axis(_ value: Int16, inverted: Bool = false) -> Int {
                let v = max(-1,min(1,Double(value)/32767)) * (inverted ? -1 : 1)
                return 2048 + Int((v * (v < 0 ? 2048 : 2047)).rounded())
            }
            return NintendoUSB09State(mask:mask, axes:[
                axis(leftStick.x),axis(leftStick.y,inverted:true),
                axis(rightStick.x),axis(rightStick.y,inverted:true)
            ])
        }
    }
    struct Object: Decodable {
        let id: String
        let vendorID: Int
        let productID: Int
        let connection: String
        let input: Input?
        var isNintendoUSB: Bool {
            vendorID == 0x057e && productID == 0x2069 && connection.uppercased() == "USB"
        }
    }
    let type: String
    let object: Object
}
