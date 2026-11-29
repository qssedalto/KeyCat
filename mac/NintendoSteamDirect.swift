import Foundation

enum NintendoSteamDirect {
    // Steam logged this complete mapping twice and displayed GL, GR and C on 057E:2069.
    // Button labels follow SDL positional semantics; enable Nintendo layout in Steam.
    // Axis mapping retained from the client's original mapping, not independently measured.
    static let mapping = "030025597e0500006920000001010000,Nintendo Pro Controller,crc:5925,platform:macOS,a:b0,b:b1,x:b2,y:b3,back:b14,start:b6,guide:b16,leftstick:b15,rightstick:b7,leftshoulder:b12,rightshoulder:b4,dpup:b11,dpdown:b8,dpleft:b10,dpright:b9,leftx:a0,lefty:a1~,rightx:a2,righty:a3~,lefttrigger:b13,righttrigger:b5,misc1:b17,misc2:b20,paddle1:b18,paddle2:b19,hint:!SDL_GAMECONTROLLER_USE_BUTTON_LABELS:=1,steam:2,"

    static func environment(base: [String:String]) -> [String:String] {
        var env = base
        env["SDL_JOYSTICK_HIDAPI"] = "1"
        env["SDL_JOYSTICK_HIDAPI_SWITCH2"] = "1"
        env["SDL_JOYSTICK_MFI"] = "0"
        // Preserve unrelated inherited mappings; replace only our tested device GUID.
        let guid = "030025597e0500006920000001010000,"
        let other = (base["SDL_GAMECONTROLLERCONFIG"] ?? "").split(separator:"\n")
            .map(String.init).filter { !$0.lowercased().hasPrefix(guid) }
        env["SDL_GAMECONTROLLERCONFIG"] = (other + [mapping]).joined(separator:"\n")
        return env
    }
}
        else { env.removeValue(forKey:"SDL_JOYSTICK_HIDAPI_SWITCH2") }
        return env
    }
}
