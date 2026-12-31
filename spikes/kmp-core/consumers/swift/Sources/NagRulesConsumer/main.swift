import Dispatch
import Foundation
import NagCore
import NagRules

// Calls the Kotlin framework from Swift: the escalation and snooze fixtures, errors, calls from many
// threads, and call cost next to NagCore.
var failures: [String] = []
func check(_ name: String, _ ok: Bool, _ detail: @autoclosure () -> String = "") {
    print("\(ok ? "PASS" : "FAIL") \(name)\(ok ? "" : ": \(detail())")")
    if !ok { failures.append(name) }
}

let fixtures = URL(fileURLWithPath: #filePath)
    .deletingLastPathComponent()
    .appendingPathComponent("../../../../../../fixtures/core-conformance")
    .standardized

func cases(_ rule: String) throws -> [(name: String, input: [String: Any], expect: [String: Any])] {
    let data = try Data(contentsOf: fixtures.appendingPathComponent("\(rule).json"))
    let file = try JSONSerialization.jsonObject(with: data) as! [String: Any]
    return (file["cases"] as! [[String: Any]]).compactMap { testCase in
        let excluded = (testCase["skip"] as? [String: Any])?["kmp"] != nil
            || (testCase["divergence"] as? [String: Any])?["kmp"] != nil
        if excluded { return nil }
        return (testCase["name"] as! String, testCase["input"] as! [String: Any], testCase["expect"] as! [String: Any])
    }
}

func millis(_ value: Any?) -> Int64? {
    (value as? String).flatMap { try? Date($0, strategy: .iso8601) }.map { Int64(($0.timeIntervalSince1970 * 1000).rounded()) }
}

let escalations: [String: NagRules.Escalation] = ["steady": .steady, "gentle": .gentle, "relentless": .relentless]

for (name, input, expect) in try cases("escalation") {
    let kind = escalations[input["escalation"] as! String]!
    let base = (input["baseSeconds"] as! NSNumber).doubleValue
    let overdue = (input["overdueSeconds"] as! NSNumber).doubleValue
    let interval = EscalationRules.shared.intervalSeconds(escalation: kind, baseSeconds: base, overdueSeconds: overdue)
    let next = EscalationRules.shared.nextTighteningSeconds(escalation: kind, baseSeconds: base, overdueSeconds: overdue)?.doubleValue
    let expectedNext = (expect["nextTighteningSeconds"] as? NSNumber)?.doubleValue
    check(
        "escalation: \(name)",
        abs(interval - (expect["intervalSeconds"] as! NSNumber).doubleValue) < 1e-9 && next == expectedNext,
        "interval \(interval), next \(String(describing: next))"
    )
}

for (name, input, expect) in try cases("snooze") {
    let now = millis(input["now"])!
    let state = SnoozeState(
        startAt: millis(input["startAt"])!,
        finished: input["finished"] as! Bool,
        archived: input["archived"] as! Bool,
        maxSnoozes: (input["maxSnoozes"] as? NSNumber).map { KotlinInt(int: $0.int32Value) },
        snoozeCount: (input["snoozeCount"] as! NSNumber).int32Value,
        snoozedUntil: millis(input["snoozedUntil"]).map { KotlinLong(longLong: $0) }
    )
    let canSnooze = SnoozeRules.shared.canSnooze(state: state, now: now)
    let after = input["action"] as! String == "snooze"
        ? try SnoozeRules.shared.snooze(state: state, now: now, minutes: (input["snoozeMinutes"] as! NSNumber).int32Value) ?? state
        : SnoozeRules.shared.completed(state: state)
    check(
        "snooze: \(name)",
        canSnooze == expect["canSnooze"] as! Bool
            && Int(after.snoozeCount) == (expect["snoozeCount"] as! NSNumber).intValue
            && after.snoozedUntil?.int64Value == millis(expect["snoozedUntil"]),
        "\(canSnooze) \(after)"
    )
}

// @Throws turns IllegalArgumentException into a Swift error. Any other Kotlin exception would crash.
do {
    _ = try SnoozeRules.shared.snooze(state: SnoozeState(startAt: 0, finished: false, archived: false, maxSnoozes: nil, snoozeCount: 0, snoozedUntil: nil), now: 0, minutes: 0)
    check("a zero-minute snooze throws", false, "no error")
} catch {
    check("a zero-minute snooze throws", "\(error)".contains("Snooze minutes"), "\(error)")
}
let json = JsonApi.shared.snooze(request: #"{"state":{"startAt":0},"now":0,"minutes":10}"#)
check("JSON snooze", json == #"{"allowed":true,"state":{"startAt":0,"snoozeCount":1,"snoozedUntil":600000}}"#, json)

let mismatches = ManagedAtomicCounter()
let ready = DispatchSemaphore(value: 0)
let go = DispatchSemaphore(value: 0)
let done = DispatchGroup()
let threads = (0..<16).map { _ in
    done.enter()
    return Thread {
        ready.signal()
        go.wait()
        for i in 0..<20_000 {
            let value = EscalationRules.shared.intervalSeconds(escalation: .relentless, baseSeconds: 900, overdueSeconds: Double(1800 * (i % 4)))
            if value != [900, 450, 225, 112.5][i % 4] { mismatches.increment() }
        }
        done.leave()
    }
}
threads.forEach { $0.start() }
for _ in 0..<16 { ready.wait() }
for _ in 0..<16 { go.signal() }
done.wait()
check("320,000 calls from 16 threads agree", mismatches.value == 0, "\(mismatches.value) mismatches")

// One rough timing of each path, after warming up. Not a benchmark.
let calls = 1_000_000
var sink = 0.0
for i in 0..<10_000 {
    sink += EscalationRules.shared.intervalSeconds(escalation: .relentless, baseSeconds: 900, overdueSeconds: Double(i))
    sink += NagCore.Escalation.relentless.interval(base: 900, overdue: Double(i))
}
var start = DispatchTime.now().uptimeNanoseconds
for i in 0..<calls {
    sink += EscalationRules.shared.intervalSeconds(escalation: .relentless, baseSeconds: 900, overdueSeconds: Double(i % 7200))
}
let kotlin = Double(DispatchTime.now().uptimeNanoseconds - start) / Double(calls)
start = DispatchTime.now().uptimeNanoseconds
for i in 0..<calls {
    sink += NagCore.Escalation.relentless.interval(base: 900, overdue: Double(i % 7200))
}
let swift = Double(DispatchTime.now().uptimeNanoseconds - start) / Double(calls)
let snoozeState = SnoozeState(startAt: 0, finished: false, archived: false, maxSnoozes: KotlinInt(int: 3), snoozeCount: 0, snoozedUntil: nil)
start = DispatchTime.now().uptimeNanoseconds
for _ in 0..<calls / 10 {
    sink += Double(try SnoozeRules.shared.snooze(state: snoozeState, now: 0, minutes: 10)?.snoozeCount ?? 0)
}
let snooze = Double(DispatchTime.now().uptimeNanoseconds - start) / Double(calls / 10)
print(String(format: "TIMING escalation via framework: %.0f ns/call; NagCore: %.0f ns/call; snooze via framework: %.0f ns/call (%@)", kotlin, swift, snooze, sink > 0 ? "ok" : "?"))

print(failures.isEmpty ? "All checks passed." : "\(failures.count) checks failed.")
exit(failures.isEmpty ? 0 : 1)

final class ManagedAtomicCounter: @unchecked Sendable {
    private let lock = NSLock()
    private var count = 0
    func increment() { lock.withLock { count += 1 } }
    var value: Int { lock.withLock { count } }
}
