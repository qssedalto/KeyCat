import Foundation

// Settings are expressed in physical Nintendo labels; destinations are OJD semantic controls.
// This file only builds a profile document. The signed OJD service performs all output.
struct NintendoOJDMapping {
    static let sources = ["C":"Auxiliary1","GL":"LeftPaddle1","GR":"RightPaddle1","Home":"Guide"]
    static let gamepad = ["South","East","West","North","LeftShoulder","RightShoulder","LeftStickClick","RightStickClick","Back","Start","Guide","Capture"]
    static let keys = ["Escape","Space","Enter","Tab","Backspace","ArrowUp","ArrowDown","ArrowLeft","ArrowRight"] +
        (65...90).compactMap { UnicodeScalar($0).map { "Key"+String($0) } } +
        (1...12).map { "F"+String($0) }
    static let mouse = ["Left","Right","Middle","Back","Forward"]

    static func destination(_ value: String) -> [String:Any]? {
        let parts = value.split(separator:":",omittingEmptySubsequences:false).map(String.init)
        guard parts.count == 2 else { return nil }
        let name = parts[1]
        switch parts[0] {
        case "pad" where gamepad.contains(name): return ["type":"GamepadButton","button":name]
        case "key" where keys.contains(name): return ["type":"Keyboard","key":name,"modifiers":[String]()]
        case "mouse" where mouse.contains(name): return ["type":"MouseButton","button":name]
        default: return nil
        }
    }

    static func valid(_ value: String) -> Bool { value == "native" || destination(value) != nil }

    static func document(id: UUID, letters: Bool, extras: [String:String]) -> [String:Any] {
        var bindings: [[String:Any]] = []
        func add(_ source: String, _ target: [String:Any]) {
            bindings.append(["id":UUID().uuidString,"source":["type":"Button","button":source],
                             "destination":target,"behavior":"Hold"])
        }
        if letters {
            for (source,target) in [("East","South"),("South","East"),("North","West"),("West","North")] {
                add(source,["type":"GamepadButton","button":target])
            }
        }
        for name in ["C","GL","GR","Home"] {
            if let source = sources[name], let value = extras[name], let target = destination(value) {
                add(source,target)
            }
        }
        return ["apiVersion":"openjoystickdriver/v1alpha2","kind":"Profile","id":id.uuidString,
                "name":"KeyCat Nintendo "+String(id.uuidString.prefix(8)),
                "device":["vendorID":0x057e,"productID":0x2069],
                "applicationScope":["type":"Global"],"bindings":bindings,
                "outputPolicy":["physicalInput":"Shared","virtualGamepad":"Passthrough"]]
    }
}
