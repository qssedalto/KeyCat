import Foundation
import AppKit

// Only probes the installed CLI; never starts or stops the OJD service.
// A positive/uncertain service state forbids native USB initialization.
@MainActor
final class NintendoInputRouter {
    enum Service { case running, stopped, unknown }
    private var probe:Process?
    private var nextPoll=0.0
    private var generation=UUID()
    private var last:Service = .unknown
    static func source(preference:String, service:Service) -> String {
        switch (preference,service) {
        case ("native",.stopped),("auto",.stopped): return "native"
        case ("ojd",.running),("auto",.running): return "ojd"
        default: return "waiting"
        }
    }
    func invalidate() {
        generation=UUID()
        if let p=probe,p.isRunning {p.terminate()}
        probe=nil;nextPoll=0;last = .unknown
    }
    func shutdown(){invalidate();nextPoll=Double.infinity}
    func poll(_ receive:@escaping (Service)->Void) {
        let now=ProcessInfo.processInfo.systemUptime
        guard probe==nil,now>=nextPoll else{return}
        nextPoll=now+3
        // Detect the menu-bar app promptly even if the signed CLI is unavailable.
        let appRunning=NSWorkspace.shared.runningApplications.contains {
            $0.executableURL?.lastPathComponent == "OpenJoystickDriver" ||
            $0.bundleURL?.lastPathComponent == "OpenJoystickDriver.app"
        }
        if appRunning && last == .stopped {
            last = .unknown;receive(.unknown)
        }
        guard let root=Bundle.main.executableURL?.deletingLastPathComponent() else {
            last = .unknown;receive(last);return
        }
        let p=Process(),token=generation
        p.executableURL=root.appendingPathComponent("NintendoOJDBridge")
        p.arguments=["--probe"]
        p.standardInput=FileHandle.nullDevice
        p.standardOutput=FileHandle.nullDevice
        p.standardError=FileHandle.nullDevice
        p.terminationHandler={[weak self] ended in
            DispatchQueue.main.async {
                guard let self,self.generation==token,self.probe===ended else{return}
                self.probe=nil
                let appNow=NSWorkspace.shared.runningApplications.contains {
                    $0.executableURL?.lastPathComponent == "OpenJoystickDriver" ||
                    $0.bundleURL?.lastPathComponent == "OpenJoystickDriver.app"
                }
                if ended.terminationReason == .exit && ended.terminationStatus == 0 {self.last = .running}
                else if ended.terminationReason == .exit && ended.terminationStatus == 10 && !appNow {self.last = .stopped}
                else {self.last = .unknown}
                receive(self.last)
            }
        }
        do {
            try p.run();probe=p
            DispatchQueue.main.asyncAfter(deadline:.now()+6) { [weak self,weak p] in
                guard let self,let p,self.probe===p,self.generation==token,p.isRunning else{return}
                self.last = .unknown;receive(.unknown);p.terminate()
            }
        } catch {last = .unknown;receive(last)}
    }
}
