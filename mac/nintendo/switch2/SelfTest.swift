import Foundation
@main
struct Switch2SelfTest {
    static func main() {
        let result = NintendoSwitch2Report.selfTest()
        print("Switch 2 report 0x09: \(result.passed) passed, \(result.failures.count) failed")
        for failure in result.failures { print("FAIL: \(failure)") }
        if !result.failures.isEmpty { exit(1) }
    }
}
