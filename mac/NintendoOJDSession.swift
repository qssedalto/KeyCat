import Foundation

// The helper owns all OJD child processes; the main app only consumes bounded JSON events.
@MainActor
final class NintendoOJDSession {
    private var process:Process?, pipe:Pipe?, buffer=Data()
    private(set) var mode:String?
    private var reachedEOF=false, exited=false
    var onEvent:(([String:Any])->Void)?
    var onStatus:((String)->Void)?
    var onEnd:(()->Void)?
    var active:Bool { process != nil }
    func start(mode:String,gain:Int,floor:Int,swapAB:Bool,swapXY:Bool) {
        guard process==nil,let root=Bundle.main.executableURL?.deletingLastPathComponent() else{return}
        reachedEOF=false;exited=false;buffer.removeAll()
        let p=Process(),out=Pipe()
        p.executableURL=root.appendingPathComponent("NintendoOJDBridge")
        p.arguments=[mode,String(gain),String(floor),swapAB ? "1":"0",swapXY ? "1":"0"]
        p.standardOutput=out;p.standardError=FileHandle.standardError
        out.fileHandleForReading.readabilityHandler={[weak self,weak p] handle in
            let data=handle.availableData
            if data.isEmpty {handle.readabilityHandler=nil}
            DispatchQueue.main.async {
                guard let self,let p,self.process===p else{return}
                if data.isEmpty {self.reachedEOF=true;self.finishIfDrained()}
                else {self.consume(data)}
            }
        }
        p.terminationHandler={[weak self] ended in DispatchQueue.main.async {
            guard let self,self.process===ended else{return}
            self.exited=true;self.finishIfDrained()
        }}
        do {
            try p.run();process=p;pipe=out;self.mode=mode
        } catch {
            out.fileHandleForReading.readabilityHandler=nil
            onStatus?("OJD 桥接启动失败：\(error.localizedDescription)");onEnd?()
        }
    }
    private func finishIfDrained() {
        guard reachedEOF,exited else{return}
        pipe?.fileHandleForReading.readabilityHandler=nil
        process=nil;pipe=nil;mode=nil;buffer.removeAll()
        onEvent?(["kind":"disconnected"]);onEnd?()
    }
    private func consume(_ bytes:Data) {
        buffer.append(bytes)
        while let end=buffer.firstIndex(of:10) {
            let line=Data(buffer[..<end]);buffer.removeSubrange(...end)
            guard let obj=(try? JSONSerialization.jsonObject(with:line)) as? [String:Any] else{continue}
            if obj["kind"] as? String=="status",let message=obj["message"] as? String {onStatus?(message)}
            else {onEvent?(obj)}
        }
        if buffer.count>128*1024 {onStatus?("OJD 桥接输出异常。");stop()}
    }
    func stop(){if let p=process,p.isRunning{p.terminate()}}
}
