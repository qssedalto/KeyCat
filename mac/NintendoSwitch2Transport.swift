import Foundation
import IOKit

// Read-only registry inventory. Never opens a HID device or USB interface.
enum NintendoSwitch2Transport {
    private static func number(_ entry: io_registry_entry_t, _ key: String) -> Int? {
        (IORegistryEntryCreateCFProperty(entry,key as CFString,kCFAllocatorDefault,0)?.takeRetainedValue() as? NSNumber)?.intValue
    }
    private static func string(_ entry: io_registry_entry_t, _ key: String) -> String? {
        IORegistryEntryCreateCFProperty(entry,key as CFString,kCFAllocatorDefault,0)?.takeRetainedValue() as? String
    }
    private static func entries(_ cls: String, _ visit: (io_service_t)->Void) -> Bool {
        var iterator: io_iterator_t = 0
        guard IOServiceGetMatchingServices(kIOMainPortDefault,IOServiceMatching(cls),&iterator) == KERN_SUCCESS else { return false }
        defer { IOObjectRelease(iterator) }
        while true {
            let entry = IOIteratorNext(iterator)
            if entry == 0 { break }
            visit(entry)
            IOObjectRelease(entry)
        }
        return true
    }
    static func inspect() -> String {
        var lines = ["Switch 2 传输层只读检查（不打开设备、不发送指令）"]
        var usb = 0, hid = 0
        let usbOK = entries("IOUSBHostDevice") { dev in
            guard number(dev,"idVendor") == 0x057e, number(dev,"idProduct") == 0x2069 else { return }
            usb += 1
            lines.append("实体 USB 057E:2069 #\(usb)")
            var children: io_iterator_t = 0
            guard IORegistryEntryGetChildIterator(dev,kIOServicePlane,&children) == KERN_SUCCESS else {
                lines.append("  无法枚举直接子节点"); return
            }
            defer { IOObjectRelease(children) }
            var foundInterface = false
            while true {
                let child = IOIteratorNext(children)
                if child == 0 { break }
                if let index = number(child,"bInterfaceNumber") {
                    foundInterface = true
                    let cls = number(child,"bInterfaceClass").map { String(format:"0x%02X",$0) } ?? "未知"
                    let count = number(child,"bNumEndpoints").map { String($0) } ?? "未知"
                    lines.append("  Interface \(index): class=\(cls), 声明端点数=\(count)")
                }
                IOObjectRelease(child)
            }
            if !foundInterface { lines.append("  未在直接子节点找到接口属性；不代表接口一定不存在。") }
        }
        lines.append("IOUSBHostDevice 查询：\(usbOK ? "\(usb) 个目标设备" : "失败")")
        let hidOK = entries("IOHIDDevice") { dev in
            guard let vid = number(dev,"VendorID"), let pid = number(dev,"ProductID"),
                (vid == 0x057e && pid == 0x2069) || (vid == 0x045e && [0x0b0c,0x0b13].contains(pid)) ||
                (vid == 0x1209 && pid == 0x4a4f) else { return }
            hid += 1
            let transport = string(dev,"Transport") ?? "未知"
            let size = number(dev,"MaxInputReportSize").map { String($0) } ?? "未知"
            lines.append(String(format:"HID %04X:%04X",vid,pid) + " transport=\(transport) maxInput=\(size)")
        }
        lines.append("IOHIDDevice 查询：\(hidOK ? "\(hid) 个候选节点" : "失败")")
        lines.append("USB 节点与 HID 节点仅是注册表证据。不能证明 Bulk 端点可打开、Steam 已绑定或输入可用。")
        return lines.joined(separator:"\n")
    }
}
