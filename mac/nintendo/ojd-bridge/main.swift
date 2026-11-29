import Foundation
import Darwin
import GameController

// Standalone opt-in adapter for the installed signed OJD CLI. No OJD source or
// private RPC credentials are bundled. All physical commands are time-bounded.
func emit(_ object: [String:Any]) {
    guard let bytes = try? JSONSerialization.data(withJSONObject:object),
          let line = String(data:bytes,encoding:.utf8) else { return }
    print(line); fflush(stdout)
}
func status(_ message: String) { emit(["kind":"status","message":message]) }
func gainValue(_ raw: Int, _ gain: Int, _ floor: Int) -> Int {
    guard raw > 0 else { return 0 }
    return min(255,max(Int(ceil(Double(floor)*2.55)),Int((Double(min(raw,65535))*255/65535*Double(gain)/100).rounded())))
}
struct Frame: Encodable {
    let buttons: [String]
    let dpad: [String]
    let axes: [String:Double]
    static let neutral = Frame(buttons:[],dpad:[],axes:[:])
}
let physicalNames = ["South":"B","East":"A","West":"Y","North":"X",
                     "LeftShoulder":"L","RightShoulder":"R","LeftTrigger":"ZL","RightTrigger":"ZR",
                     "Back":"-","Start":"+","LeftStickClick":"L3","RightStickClick":"R3",
                     "Guide":"Home","Capture":"Capture","LeftPaddle1":"GL","RightPaddle1":"GR",
                     "Auxiliary1":"C"]
let hatNames: [String:[String]] = ["Neutral":[],"North":["Up"],"NorthEast":["Up","Right"],
    "East":["Right"],"SouthEast":["Down","Right"],"South":["Down"],"SouthWest":["Down","Left"],
    "West":["Left"],"NorthWest":["Up","Left"]]
let virtualButtons = Set(["South","East","West","North","LeftShoulder","RightShoulder","LeftTrigger",
                          "RightTrigger","Back","Start","LeftStickClick","RightStickClick","Guide","Capture"])
struct State: Decodable {
    struct Stick: Decodable { let x: Int; let y: Int }
    struct Connection: Decodable { let isConnected: Bool }
    let pressed: [String]; let hat: String; let leftStick: Stick; let rightStick: Stick
    let leftTrigger: Int; let rightTrigger: Int; let connection: Connection?
    var physical: Set<String> {
        Set(pressed.compactMap{physicalNames[$0]} + (hatNames[hat] ?? []))
    }
    var stickAxes: [Double] {
        [leftStick.x,leftStick.y,rightStick.x,rightStick.y].map { max(-1,min(1,Double($0)/32767)) }
    }
    func frame(swapAB: Bool, swapXY: Bool) -> Frame {
        var mapped = Set(pressed.filter{virtualButtons.contains($0)})
        func swap(_ a:String,_ b:String) {
            let hasA=mapped.contains(a),hasB=mapped.contains(b)
            mapped.remove(a); mapped.remove(b)
            if hasA { mapped.insert(b) }; if hasB { mapped.insert(a) }
        }
        if swapAB { swap("South","East") }; if swapXY { swap("West","North") }
        let a=stickAxes
        return Frame(buttons:mapped.sorted(),dpad:(hatNames[hat] ?? []).map{"Dpad"+$0},
            axes:["LeftStickX":a[0],"LeftStickY":a[1],"RightStickX":a[2],"RightStickY":a[3],
                  "LeftTrigger":max(0,min(1,Double(leftTrigger)/65535)),
                  "RightTrigger":max(0,min(1,Double(rightTrigger)/65535))])
    }
}
struct Watch: Decodable {
    struct Object: Decodable {
        let id: String; let vendorID: Int; let productID: Int
        let session: String; let input: State?
    }
    let type: String; let object: Object
}
struct Feedback: Decodable {
    let type:String; let intensities:[String:Int]?; let durationMilliseconds:Int?
}
func parseRows(_ text:String) -> [String:[String]] {
    var rows:[String:[String]]=[:]
    for line in text.split(whereSeparator:\.isNewline) {
        let parts=line.split(separator:"\t",omittingEmptySubsequences:false).map(String.init)
        if let key=parts.first { rows[key]=Array(parts.dropFirst()) }
    }
    return rows
}
func safelyUnpublished(_ rows:[String:[String]]) -> Bool {
    let pub=rows["publication"] ?? [], route=rows["serving-route"] ?? []
    // "Suppressed" may still mean a neutral virtual device exists. Do NOT accept it.
    return pub.count >= 2 && pub[0] == "not-published" &&
        ["output-disabled","no-virtual-profile"].contains(pub[1]) &&
        route.first == "output-disabled"
}
if CommandLine.arguments == [CommandLine.arguments[0],"--self-test"] {
    precondition(gainValue(0,300,30)==0 && gainValue(65535,300,30)==255)
    precondition(gainValue(6553,200,15)==51 && gainValue(1,200,15)==39)
    let request=try! JSONDecoder().decode(Feedback.self,from:Data(#"{"type":"SetRumble","intensities":{"lowFrequency":6553,"highFrequency":0},"durationMilliseconds":50}"#.utf8))
    precondition(request.type=="SetRumble" && request.durationMilliseconds==50)
    precondition(gainValue(request.intensities?["lowFrequency"] ?? 0,200,15)==51)
    precondition(gainValue(request.intensities?["highFrequency"] ?? 0,200,15)==0)
    precondition(!safelyUnpublished(parseRows("publication\tpublished\t\nserving-route\tvirtual-hid")))
    precondition(!safelyUnpublished(parseRows("publication\tnot-published\tsuppressed\nserving-route\tvirtual-hid")))
    precondition(safelyUnpublished(parseRows("publication\tnot-published\toutput-disabled\nserving-route\toutput-disabled\tuser-disabled")))
    let sample=Data(#"{"pressed":["South","West","Auxiliary1"],"hat":"NorthEast","leftStick":{"x":32767,"y":-32767},"rightStick":{"x":0,"y":0},"leftTrigger":65535,"rightTrigger":0}"#.utf8)
    let state=try! JSONDecoder().decode(State.self,from:sample)
    precondition(state.physical == Set(["B","Y","C","Up","Right"]))
    let frame=state.frame(swapAB:true,swapXY:true)
    precondition(frame.buttons == ["East","North"] && frame.dpad == ["DpadUp","DpadRight"] && frame.axes["LeftStickY"] == -1)
    print("OJD bridge protocol self-test passed"); exit(0)
}
guard CommandLine.arguments.count == 6,
      ["observe","enhance"].contains(CommandLine.arguments[1]),
      let gain=Int(CommandLine.arguments[2]), (100...300).contains(gain),
      let floor=Int(CommandLine.arguments[3]), (0...30).contains(floor) else { exit(2) }
let enhance=CommandLine.arguments[1]=="enhance", swapAB=CommandLine.arguments[4]=="1", swapXY=CommandLine.arguments[5]=="1"
guard let cli=["/usr/local/bin/ojd","/opt/homebrew/bin/ojd",
               "/Applications/OpenJoystickDriver.app/Contents/MacOS/ojd"].first(where:{FileManager.default.isExecutableFile(atPath:$0)}) else {
    status("未找到已安装的 OJD CLI。请保留官方签名版本。"); exit(3)
}
signal(SIGPIPE,SIG_IGN) // confined to this disposable helper, never KeyCat itself
func command(_ args:[String], executable:String=cli) throws -> (Int32,String) {
    let p=Process(), out=Pipe()
    p.executableURL=URL(fileURLWithPath:executable);p.arguments=args
    p.standardOutput=out;p.standardError=FileHandle.standardError
    try p.run()
    let data=out.fileHandleForReading.readDataToEndOfFile()
    p.waitUntilExit()
    return(p.terminationStatus,String(decoding:data,as:UTF8.self))
}
final class Bridge {
    var watch:Process?, feed:Process?, rumble:Process?, check:Process?
    var feedInput:Pipe?, buffers:[String:Data]=[:]
    var session:String?, previous:Set<String>?, frame=Frame.neutral
    var connected=false, stopping=false
    var lastFrame:Double=0, lastCheck:Double=0, began:Double=0
    var desired=(0,0), sent=(0,0), expiry:Double=0, lastRumble:Double=0
    var feedbackCount=0, lastFeedbackStatus:Double=0
    var timer:DispatchSourceTimer?, signals:[DispatchSourceSignal]=[]
    let parent=getppid()
    var now:Double { ProcessInfo.processInfo.systemUptime }

    func start() throws {
        began=now
        let (code,text)=try command(["controller","show","057E:2069","--plain","--timeout","5"])
        let rows=parseRows(text)
        guard code==0,let id=rows["id"]?.first,!id.isEmpty else { throw NSError(domain:"OJD 未连接 057E:2069；请启动服务并连接手柄",code:1) }
        session=id
        if enhance {
            guard safelyUnpublished(rows) else {
                status("增强模式未启动：OJD 自动虚拟手柄仍在发布，或没有确认禁用。为避免双控制器，不创建 feed。请保留当前 OJD 原生游戏模式。")
                exit(4)
            }
            // The tested Apple-compatible Xbox persona has VID/PID 045e:0b13.
            // Reject an existing game controller, including Steam's Xbox 360 persona.
            RunLoop.current.run(until:Date().addingTimeInterval(0.25))
            let (hc,listing)=try command(["list"],executable:"/usr/bin/hidutil")
            let duplicates=listing.split(whereSeparator:\.isNewline).contains { line in
                let fields=line.lowercased().split(whereSeparator:\.isWhitespace)
                return fields.count>1 && ["0x45e","0x045e"].contains(String(fields[0])) &&
                       ["0xb13","0x0b13","0x28e","0x028e"].contains(String(fields[1]))
            }
            guard hc==0,!duplicates,GCController.controllers().isEmpty else {
                status("增强模式未启动：macOS 已存在游戏控制器。请退出 Steam 和游戏，避免重复虚拟设备。")
                exit(4)
            }
            let input=Pipe();feedInput=input
            let fd=input.fileHandleForWriting.fileDescriptor
            let flags=fcntl(fd,F_GETFL)
            guard flags >= 0,fcntl(fd,F_SETFL,flags|O_NONBLOCK)==0 else { throw NSError(domain:"feed pipe",code:1) }
            feed=try stream(["virtual","feed","--as","game-controller-compatible","--json","--timeout","5"],key:"feed",input:input)
            status("增强 feed 已启动；等待实际输入与游戏震动反馈（尚未验证游戏兼容）。")
        } else { status("OJD 原生观察：仅显示实体按键，不创建虚拟控制器，不改变原生震动。") }
        watch=try stream(["controller","watch","--all","--json","--timeout","5"],key:"watch")
        lastCheck=now
        let t=DispatchSource.makeTimerSource(queue:.main)
        t.schedule(deadline:.now(),repeating:.milliseconds(20));t.setEventHandler{[weak self] in self?.tick()};t.resume();timer=t
        for number in [SIGTERM,SIGINT] {
            signal(number,SIG_IGN)
            let s=DispatchSource.makeSignalSource(signal:number,queue:.main)
            s.setEventHandler{[weak self] in self?.finish("已停止 OJD 观察/增强。",code:0)}
            s.resume();signals.append(s)
        }
    }
    func stream(_ args:[String],key:String,input:Pipe?=nil) throws -> Process {
        let p=Process(),out=Pipe();p.executableURL=URL(fileURLWithPath:cli);p.arguments=args
        p.standardOutput=out;p.standardError=FileHandle.standardError
        if let input { p.standardInput=input }
        out.fileHandleForReading.readabilityHandler={[weak self] h in
            let data=h.availableData
            if data.isEmpty { h.readabilityHandler=nil; return }
            DispatchQueue.main.async { self?.consume(data,key:key) }
        }
        p.terminationHandler={[weak self] p in
            DispatchQueue.main.async {
                guard let self,!self.stopping else { return }
                self.finish("OJD \(key) 已退出（\(p.terminationStatus)）。",code:5)
            }
        }
        try p.run();return p
    }
    func consume(_ data:Data,key:String) {
        guard !stopping else { return }
        var buf=buffers[key] ?? Data();buf.append(data)
        while let end=buf.firstIndex(of:10) {
            let line=Data(buf[..<end]);buf.removeSubrange(...end)
            if key=="watch",let event=try? JSONDecoder().decode(Watch.self,from:line) { receive(event) }
            else if key=="feed",let event=try? JSONDecoder().decode(Feedback.self,from:line) { feedback(event) }
            if stopping {return}
        }
        guard buf.count<128*1024 else { finish("OJD JSON 报文过长。",code:5);return }
        buffers[key]=buf
    }
    func receive(_ event:Watch) {
        let o=event.object
        guard o.vendorID==1406,o.productID==8297 else { return }
        guard o.id==session else {
            if event.type=="ADDED" { finish("检测到另一个 057E:2069 会话；请重新启动。",code:5) }
            return
        }
        guard event.type != "DELETED" else { finish("手柄已拔出；已终止 feed，重新连接后手动启动。",code:0);return }
        guard let state=o.input else { return }
        guard state.connection?.isConnected != false else { finish("手柄断开。",code:0);return }
        let current=state.physical
        if let old=previous {
            for button in old.subtracting(current).sorted(){emit(["kind":"button","name":button,"down":false])}
            for button in current.subtracting(old).sorted(){emit(["kind":"button","name":button,"down":true])}
        } else {
            connected=true;emit(["kind":"connected"]);emit(["kind":"snapshot","buttons":current.sorted()])
        }
        previous=current
        let a=state.stickAxes
        let cat=[a[0],-a[1],a[2],-a[3]]
        emit(["kind":"sticks","axes":cat,"raw":cat.map{Int((($0+1)*2047.5).rounded())}])
        frame=state.frame(swapAB:swapAB,swapXY:swapXY)
        if enhance { sendFrame() }
    }
    func sendFrame() {
        guard let input=feedInput,feed?.isRunning==true,!stopping else { return }
        guard var data=try? JSONEncoder().encode(frame) else { return };data.append(10)
        // A single small atomic nonblocking pipe write: never accumulate a user-space frame queue.
        let fd=input.fileHandleForWriting.fileDescriptor
        let n=data.withUnsafeBytes{ ptr in Darwin.write(fd,ptr.baseAddress,ptr.count) }
        if n != data.count { finish("feed 写入阻塞或关闭；已停止，避免积压旧按键。",code:5);return }
        lastFrame=now
    }
    func feedback(_ event:Feedback) {
        guard enhance,connected else { return }
        if event.type=="StopRumble" {
            desired=(0,0);expiry=0
        } else if event.type=="SetRumble",let i=event.intensities {
            let l=max(0,min(65535,i["lowFrequency"] ?? 0)),r=max(0,min(65535,i["highFrequency"] ?? 0))
            desired=(gainValue(l,gain,floor),gainValue(r,gain,floor))
            expiry=now+min(5,max(0.04,Double(event.durationMilliseconds ?? 5000)/1000))
            feedbackCount += 1
            if now-lastFeedbackStatus>=0.5 {
                status("游戏真实震动 #\(feedbackCount)：\(l)/\(r) → \(desired.0)/\(desired.1)（0–255）")
                lastFeedbackStatus=now
            }
        } else { return }
        pumpRumble()
    }
    func pumpRumble() {
        guard enhance,!stopping,rumble==nil,let id=session else { return }
        if now>=expiry { desired=(0,0) }
        let active=desired != (0,0)
        guard desired != sent || (active && now-lastRumble>=0.12) else { return }
        let value=desired,p=Process();p.executableURL=URL(fileURLWithPath:cli)
        // A short lease is refreshed only during a real nonzero game request.
        // Crash/disconnect cannot leave a held motor command indefinitely.
        let seconds=active ? min(0.25,max(0.04,expiry-now)) : 0.04
        p.arguments=["controller","rumble",id,"--left",String(value.0),"--right",String(value.1),
            "--duration",String(format:"%.3f",locale:Locale(identifier:"en_US_POSIX"),seconds),"--timeout","1"]
        p.standardOutput=FileHandle.nullDevice;p.standardError=FileHandle.standardError
        p.terminationHandler={[weak self] ended in DispatchQueue.main.async {
            guard let self,!self.stopping,self.rumble===ended else{return}
            self.rumble=nil
            if ended.terminationStatus != 0 { self.finish("OJD 震动写入失败。",code:5) }
            else { self.pumpRumble() }
        }}
        do {try p.run();rumble=p;sent=value;lastRumble=now}
        catch {finish("无法调用 OJD 震动输出。",code:5)}
    }
    func verifyRoute() {
        guard enhance,check==nil,let id=session else{return}
        let p=Process(),out=Pipe();p.executableURL=URL(fileURLWithPath:cli)
        p.arguments=["controller","show",id,"--plain","--timeout","1"];p.standardOutput=out
        p.standardError=FileHandle.standardError
        p.terminationHandler={[weak self] ended in
            let data=out.fileHandleForReading.readDataToEndOfFile()
            DispatchQueue.main.async {
                guard let self,!self.stopping,self.check===ended else{return}
                self.check=nil
                if ended.terminationStatus != 0 || !safelyUnpublished(parseRows(String(decoding:data,as:UTF8.self))) {
                    self.finish("原生 OJD 虚拟输出状态改变，已停止增强以避免重复手柄。",code:5)
                }
            }
        }
        do {try p.run();check=p;lastCheck=now} catch {finish("无法重新检查 OJD 输出状态。",code:5)}
    }
    func tick() {
        guard !stopping else { return }
        if getppid() != parent {finish("KeyCat 已退出。",code:0);return}
        if !connected && now-began>10 {finish("10 秒内未收到实体手柄状态。",code:5);return}
        if enhance {
            if now-lastFrame>=0.020 {sendFrame()}
            if now-lastCheck>=2 {verifyRoute()}
            pumpRumble()
        }
    }
    func finish(_ message:String,code:Int32) {
        guard !stopping else{return};stopping=true
        timer?.cancel()
        // Close feed input first so the CLI can close its service-side session.
        try? feedInput?.fileHandleForWriting.close()
        for p in [watch,check,rumble] { if p?.isRunning==true { p?.terminate() } }
        if connected {emit(["kind":"disconnected"])}
        status(message)
        // OJD automatically retires an abandoned feed after its 2-second idle limit.
        // Every physical vibration command has at most a 250 ms duration.
        exit(code)
    }
}
let bridge=Bridge()
do {try bridge.start();dispatchMain()}
catch {bridge.finish(error.localizedDescription,code:5)}
