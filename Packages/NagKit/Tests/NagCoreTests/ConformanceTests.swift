import Foundation
import Testing
@testable import NagCore

/// Runs the language-neutral cases in `fixtures/core-conformance`, which the C#, Kotlin and KMP prototype
/// implementations run too. Swift is the reference, so every case must match here.
@Suite struct ConformanceTests {
    /// Fixture files this runner evaluates; a new fixture must be added here and given a test below.
    static let rules: Set<String> = ["escalation", "snooze", "quiet-hours", "recurrence"]

    @Test func everyFixtureFileHasAnEvaluator() throws {
        let files = try FileManager.default.contentsOfDirectory(atPath: Conformance.directory.path)
        let found = Set(files.filter { $0.hasSuffix(".json") }.map { String($0.dropLast(".json".count)) })
        #expect(found == Self.rules, "fixtures without an evaluator: \(found.subtracting(Self.rules).sorted()); evaluators without a fixture: \(Self.rules.subtracting(found).sorted())")
    }

    @Test func escalation() throws {
        try Conformance.run("escalation") { input, _ in
            let escalation = try #require(Escalation(rawValue: input.string("escalation")))
            let base = input.double("baseSeconds")
            let overdue = input.double("overdueSeconds")
            return [
                "intervalSeconds": escalation.interval(base: base, overdue: overdue),
                "nextTighteningSeconds": escalation.nextTightening(base: base, overdue: overdue) as Any,
            ]
        }
    }

    @Test func snooze() throws {
        try Conformance.run("snooze") { input, calendar in
            let now = input.date("now")
            let startAt = input.date("startAt")
            var task = NagTask(
                title: "Conformance",
                startAt: startAt,
                repeatRule: input.string("repeat") == "once" ? .never : .daily,
                style: NagStyle(snoozeMinutes: input.int("snoozeMinutes"), maxSnoozes: input.optionalInt("maxSnoozes")),
                now: startAt
            )
            task.snoozeCount = input.int("snoozeCount")
            task.snoozedUntil = input.optionalDate("snoozedUntil")
            if input.bool("finished") { task.completedAt = startAt }
            if input.bool("archived") { task.archiveStatus = .init(isArchived: true, changedAt: startAt) }
            let canSnooze = task.canSnooze(at: now)
            if input.string("action") == "snooze" {
                task.snooze(at: now)
            } else {
                task.complete(at: now, calendar: calendar)
            }
            return ["canSnooze": canSnooze, "snoozeCount": task.snoozeCount, "snoozedUntil": task.snoozedUntil as Any]
        }
    }

    @Test func quietHours() throws {
        try Conformance.run("quiet-hours") { input, calendar in
            let quiet = QuietHours(enabled: input.bool("enabled"), startMinute: input.int("startMinute"), endMinute: input.int("endMinute"))
            let at = input.date("at")
            return ["quiet": quiet.contains(at, calendar: calendar), "nextAllowed": quiet.nextAllowed(after: at, calendar: calendar)]
        }
    }

    @Test func recurrence() throws {
        let rules: [String: RepeatRule] = ["once": .never, "daily": .daily, "weekdays": .weekdays, "weekly": .weekly]
        try Conformance.run("recurrence") { input, calendar in
            let startAt = input.date("startAt")
            var task = NagTask(
                title: "Conformance",
                startAt: startAt,
                repeatRule: try #require(rules[input.string("repeat")]),
                now: startAt
            )
            task.complete(at: input.date("completeAt"), calendar: calendar)
            if let again = input.optionalDate("thenCompleteAt") { task.complete(at: again, calendar: calendar) }
            return ["finished": task.isFinished, "startAt": task.startAt]
        }
    }
}

enum Conformance {
    static let directory = URL(fileURLWithPath: #filePath)
        .deletingLastPathComponent()
        .appendingPathComponent("../../../../fixtures/core-conformance")
        .standardized

    /// Evaluates every case in `<name>.json` and records an issue for each unexpected result.
    static func run(
        _ name: String,
        implementation: String = "swift",
        evaluate: (_ input: [String: Any], _ calendar: Calendar) throws -> [String: Any]
    ) throws {
        let data = try Data(contentsOf: directory.appendingPathComponent("\(name).json"))
        let file = try #require(try JSONSerialization.jsonObject(with: data) as? [String: Any])
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = try #require(TimeZone(identifier: file["zone"] as? String ?? "UTC"))
        let cases = try #require(file["cases"] as? [[String: Any]])
        #expect(!cases.isEmpty)

        for testCase in cases {
            let caseName = testCase["name"] as? String ?? "?"
            if let reason = (testCase["skip"] as? [String: String])?[implementation] {
                print("SKIP \(name): \(caseName) (\(reason))")
                continue
            }
            let input = try #require(testCase["input"] as? [String: Any])
            let expect = try #require(testCase["expect"] as? [String: Any])
            let actual = try evaluate(input, calendar)
            let mismatches = Set(expect.keys.compactMap { key -> String? in
                guard let value = actual[key] else { return key }
                return matches(expect[key]!, value) ? nil : key
            })
            func detail(_ key: String) -> String {
                guard let value = actual[key] else { return "\(key): not produced" }
                return "\(key): expected \(expect[key]!), got \(describe(value))"
            }
            let report = mismatches.sorted().map(detail).joined(separator: "; ")
            let divergence = testCase["divergence"].flatMap { ($0 as? [String: Any])?[implementation] as? [String: Any] }
            let declared = Set((divergence?["fields"] as? [String]) ?? [])
            let reason = divergence?["reason"] as? String ?? ""
            // Optional pinned observed values: a known divergence must still produce exactly these.
            let pinned = divergence?["actual"] as? [String: Any] ?? [:]
            let unpinned = pinned.keys.sorted().filter { key in actual[key].map { !matches(pinned[key]!, $0) } ?? true }
            if divergence == nil {
                if mismatches.isEmpty { print("PASS \(name): \(caseName)") }
                else { Issue.record("\(name): \(caseName): \(report)") }
            } else if mismatches == declared, unpinned.isEmpty {
                print("KNOWN \(name): \(caseName) (\(reason)) \(report)")
            } else if mismatches == declared {
                let details = unpinned.map { "\($0): pinned \(pinned[$0]!), got \(actual[$0].map(describe) ?? "nothing")" }
                Issue.record("\(name): \(caseName): known divergence changed: \(details.joined(separator: "; "))")
            } else {
                let fixed = declared.subtracting(mismatches).sorted()
                let extra = mismatches.subtracting(declared).sorted().map(detail)
                var problems: [String] = []
                if !fixed.isEmpty { problems.append("now matches \(fixed.joined(separator: ", ")); remove from its \(implementation) divergence") }
                if !extra.isEmpty { problems.append("unexpected: \(extra.joined(separator: "; "))") }
                Issue.record("\(name): \(caseName): \(problems.joined(separator: "; "))")
            }
        }
    }

    private static func isNull(_ value: Any) -> Bool {
        if value is NSNull { return true }
        if case Optional<Any>.none = value { return true }
        return false
    }

    private static func matches(_ expected: Any, _ actual: Any) -> Bool {
        if isNull(expected) || isNull(actual) { return isNull(expected) && isNull(actual) }
        if let date = actual as? Date {
            return (expected as? String).flatMap(parseDate) == date
        }
        if let bool = actual as? Bool { return (expected as? NSNumber)?.boolValue == bool && expected is Bool }
        if let number = actual as? Double { return abs(((expected as? NSNumber)?.doubleValue ?? .nan) - number) < 1e-9 }
        if let number = actual as? Int { return (expected as? NSNumber)?.intValue == number }
        return "\(expected)" == "\(actual)"
    }

    private static func describe(_ value: Any) -> String {
        if isNull(value) { return "null" }
        if let date = value as? Date { return date.formatted(.iso8601) }
        return "\(value)"
    }

    static func parseDate(_ text: String) -> Date? {
        try? Date(text, strategy: .iso8601)
    }
}

private extension Dictionary where Key == String, Value == Any {
    func string(_ key: String) -> String { self[key] as! String }
    func double(_ key: String) -> Double { (self[key] as! NSNumber).doubleValue }
    func int(_ key: String) -> Int { (self[key] as! NSNumber).intValue }
    func optionalInt(_ key: String) -> Int? { (self[key] as? NSNumber)?.intValue }
    func bool(_ key: String) -> Bool { self[key] as! Bool }
    func date(_ key: String) -> Date { Conformance.parseDate(string(key))! }
    func optionalDate(_ key: String) -> Date? { (self[key] as? String).flatMap(Conformance.parseDate) }
}
