import Foundation

// The helper owns all OJD child processes; the main app only consumes bounded JSON events.
@MainActor
final class NintendoOJDSession {
    private var process:Process?, pipe:Pipe?, buffer=Data()
    private var reachedEOF=false, exited=false
    var onEvent:(([String:Any])->Void)?
    var onStatus:((String)->Void)?
    var onEnd:(()->Void)?
    var active:Bool { process != nil }
    private var retryAt = 0.0
    private var stopRequested = false
    func start() {
        guard process==nil,ProcessInfo.processInfo.systemUptime >= retryAt,
              let root=Bundle.main.executableURL?.deletingLastPathComponent() else{return}
        stopRequested=false
        reachedEOF=false;exited=false;buffer.removeAll()
        let p=Process(),out=Pipe()
        p.executableURL=root.appendingPathComponent("NintendoOJDBridge")
        p.arguments=["observe"]
        p.standardInput=FileHandle.nullDevice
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
            try p.run();process=p;pipe=out
        } catch {
            out.fileHandleForReading.readabilityHandler=nil
            retryAt=ProcessInfo.processInfo.systemUptime+3
            onStatus?("OJD 观察启动失败：\(error.localizedDescription)");onEnd?()
        }
    }
    private func finishIfDrained() {
        guard reachedEOF,exited else{return}
        pipe?.fileHandleForReading.readabilityHandler=nil
        process=nil;pipe=nil;buffer.removeAll()
        retryAt=ProcessInfo.processInfo.systemUptime+(stopRequested ? 0 : 3)
        if !stopRequested { onEvent?(["kind":"disconnected"]) }
        onEnd?()
    }
    private func consume(_ bytes:Data) {
        guard !stopRequested else { return }
        buffer.append(bytes)
        while let end=buffer.firstIndex(of:10) {
            let line=Data(buffer[..<end]);buffer.removeSubrange(...end)
            guard let obj=(try? JSONSerialization.jsonObject(with:line)) as? [String:Any] else{continue}
            if obj["kind"] as? String=="status",let message=obj["message"] as? String {onStatus?(message)}
            else {onEvent?(obj)}
        }
        if buffer.count>128*1024 {onStatus?("OJD 桥接输出异常。");stop()}
    }
    func stop(){
        stopRequested=true
        if let p=process,p.isRunning{p.terminate()}
    }
}
