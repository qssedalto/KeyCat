import Foundation
import Darwin

// Standalone read-only adapter for the installed signed OJD CLI. No OJD source or
// private RPC credentials are bundled. No physical output commands are implemented.
func emit(_ object: [String:Any]) {
    guard let bytes = try? JSONSerialization.data(withJSONObject:object),
          let line = String(data:bytes,encoding:.utf8) else { return }
    print(line); fflush(stdout)
}
func status(_ message: String) { emit(["kind":"status","message":message]) }
let physicalNames = ["South":"B","East":"A","West":"Y","North":"X",
                     "LeftShoulder":"L","RightShoulder":"R","LeftTrigger":"ZL","RightTrigger":"ZR",
                     "Back":"-","Start":"+","LeftStickClick":"L3","RightStickClick":"R3",
                     "Guide":"Home","Capture":"Capture","LeftPaddle1":"GL","RightPaddle1":"GR",
                     "Auxiliary1":"C"]
let hatNames: [String:[String]] = ["Neutral":[],"North":["Up"],"NorthEast":["Up","Right"],
    "East":["Right"],"SouthEast":["Down","Right"],"South":["Down"],"SouthWest":["Down","Left"],
    "West":["Left"],"NorthWest":["Up","Left"]]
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
}
struct Watch: Decodable {
    struct Object: Decodable {
        let id: String; let vendorID: Int; let productID: Int
        let session: String; let input: State?
    }
    let type: String; let object: Object
}
func parseRows(_ text:String) -> [String:[String]] {
    var rows:[String:[String]]=[:]
    for line in text.split(whereSeparator:\.isNewline) {
        let parts=line.split(separator:"\t",omittingEmptySubsequences:false).map(String.init)
        if let key=parts.first { rows[key]=Array(parts.dropFirst()) }
    }
    return rows
}
func serviceState(_ text:String, _ code:Int32) -> Int32 {
    guard code == 0, let value=parseRows(text)["service"]?.first?.lowercased() else { return 11 }
    if value == "running" { return 0 }
    if value == "stopped" { return 10 }
    return 11
}
if CommandLine.arguments == [CommandLine.arguments[0],"--self-test"] {
    let sample=Data(#"{"pressed":["South","West","Auxiliary1"],"hat":"NorthEast","leftStick":{"x":32767,"y":-32767},"rightStick":{"x":0,"y":0},"leftTrigger":65535,"rightTrigger":0}"#.utf8)
    let state=try! JSONDecoder().decode(State.self,from:sample)
    precondition(state.physical == Set(["B","Y","C","Up","Right"]))
    precondition(state.stickAxes == [1,-1,0,0])
    precondition(serviceState("service\tRunning\n",0)==0)
    precondition(serviceState("service\tStopped\n",0)==10)
    precondition(serviceState("service\tStopped\n",69)==11)
    precondition(serviceState("",0)==11)
    print("OJD observation protocol self-test passed"); exit(0)
}
guard CommandLine.arguments.count == 2, ["observe","--probe"].contains(CommandLine.arguments[1]) else { exit(2) }
let probing = CommandLine.arguments[1]=="--probe"
guard let cli=["/usr/local/bin/ojd","/opt/homebrew/bin/ojd",
               "/Applications/OpenJoystickDriver.app/Contents/MacOS/ojd"].first(where:{FileManager.default.isExecutableFile(atPath:$0)}) else {
    if !probing { status("未找到已安装的 OJD CLI。") }; exit(10)
}
signal(SIGPIPE,SIG_IGN) // confined to this disposable helper, never DeskCat itself
func command(_ args:[String], executable:String) throws -> (Int32,String) {
    let p=Process(), out=Pipe()
    p.executableURL=URL(fileURLWithPath:executable);p.arguments=args
    p.standardOutput=out;p.standardError=FileHandle.standardError
    p.standardInput=FileHandle.nullDevice
    try p.run()
    let data=out.fileHandleForReading.readDataToEndOfFile()
    p.waitUntilExit()
    return(p.terminationStatus,String(decoding:data,as:UTF8.self))
}
if probing {
    do {
        let (code,output)=try command(["status","--plain","--timeout","2"], executable:cli)
        exit(serviceState(output,code))
    } catch { exit(11) }
}
final class Observer {
    private let cliPath: String
    init(cliPath: String) { self.cliPath = cliPath }
    var watch:Process?, buffer=Data()
    var session:String?, previous:Set<String>?
    var connected=false, stopping=false
    var timer:DispatchSourceTimer?, signals:[DispatchSourceSignal]=[]
    let parent=getppid()
    let began=ProcessInfo.processInfo.systemUptime
    func start() throws {
        let (code,output)=try command(["controller","show","057E:2069","--plain","--timeout","5"], executable:cliPath)
        guard code==0,let id=parseRows(output)["id"]?.first,!id.isEmpty else {
            finish("OJD 正在运行，等待 Switch 2 Pro Controller。",code:1); return
        }
        session=id
        let p=Process(),out=Pipe()
        p.executableURL=URL(fileURLWithPath:cliPath)
        p.arguments=["controller","watch","--all","--json","--timeout","5"]
        p.standardInput=FileHandle.nullDevice
        p.standardOutput=out;p.standardError=FileHandle.standardError
        out.fileHandleForReading.readabilityHandler={[weak self] h in
            let data=h.availableData
            if data.isEmpty {h.readabilityHandler=nil;return}
            DispatchQueue.main.async {self?.consume(data)}
        }
        p.terminationHandler={[weak self] ended in
            DispatchQueue.main.async {self?.finish("OJD 观察已结束（\(ended.terminationStatus)），将自动重试。",code:5)}
        }
        try p.run();watch=p
        status("OJD 只读观察：游戏输入与震动保持原样。")
        let t=DispatchSource.makeTimerSource(queue:.main)
        t.schedule(deadline:.now(),repeating:.milliseconds(250))
        t.setEventHandler{[weak self] in
            guard let self else{return}
            if getppid() != self.parent {self.finish("DeskCat 已退出。",code:0)}
            if !self.connected && ProcessInfo.processInfo.systemUptime-self.began>10 {
                self.finish("等待 OJD 输入报告，将自动重试。",code:5)
            }
        }
        t.resume();timer=t
        for number in [SIGTERM,SIGINT] {
            signal(number,SIG_IGN)
            let s=DispatchSource.makeSignalSource(signal:number,queue:.main)
            s.setEventHandler{[weak self] in self?.finish("已停止 OJD 只读观察。",code:0)}
            s.resume();signals.append(s)
        }
    }
    func consume(_ data:Data) {
        guard !stopping else{return}
        buffer.append(data)
        while let end=buffer.firstIndex(of:10) {
            let line=Data(buffer[..<end]);buffer.removeSubrange(...end)
            if let event=try? JSONDecoder().decode(Watch.self,from:line) {receive(event)}
            if stopping{return}
        }
        if buffer.count>128*1024 {finish("OJD 观察输出异常。",code:5)}
    }
    func receive(_ event:Watch) {
        let o=event.object
        guard o.vendorID==1406,o.productID==8297,o.id==session else{return}
        guard event.type != "DELETED" else {finish("手柄已拔出，等待重连。",code:0);return}
        guard let state=o.input else{return}
        guard state.connection?.isConnected != false else {finish("手柄已断开。",code:0);return}
        let current=state.physical
        if let old=previous {
            for button in old.subtracting(current).sorted(){emit(["kind":"button","name":button,"down":false])}
            for button in current.subtracting(old).sorted(){emit(["kind":"button","name":button,"down":true])}
        } else {
            connected=true;emit(["kind":"connected"]);emit(["kind":"snapshot","buttons":current.sorted()])
        }
        previous=current
        let a=state.stickAxes, cat=[a[0],-a[1],a[2],-a[3]]
        emit(["kind":"sticks","axes":cat,"raw":cat.map{Int((($0+1)*2047.5).rounded())}])
    }
    func finish(_ message:String,code:Int32) {
        guard !stopping else{return};stopping=true
        timer?.cancel()
        if let p=watch,p.isRunning {p.terminate()}
        if connected {emit(["kind":"disconnected"])}
        status(message);exit(code)
    }
}
let observer=Observer(cliPath:cli)
do {try observer.start();dispatchMain()}
catch {observer.finish(error.localizedDescription,code:5)}
