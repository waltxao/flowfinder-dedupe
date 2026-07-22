import Foundation
import SMBDedupCore

let results = Verification.runAll()
var allPass = true
for r in results {
    let mark = r.passed ? "PASS" : "FAIL"
    print("[\(mark)] \(r.name) — \(r.detail)")
    if !r.passed { allPass = false }
}
if allPass {
    print("\nAll checks passed.")
    exit(0)
} else {
    print("\nSome checks FAILED.")
    exit(1)
}
