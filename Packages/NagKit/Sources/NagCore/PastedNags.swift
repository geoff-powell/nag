import Foundation

/// Nags in text copied from an AI assistant, such as a ChatGPT or Claude reply on the iPhone, where the
/// assistant can't reach Nag itself. Reads `nag://add` links and JSON that uses `create_nag`'s argument
/// names: one nag, a list of them, or `{"nags": [...]}`, bare or in a code block.
public struct PastedNags: Hashable, Sendable {
    public var requests: [NagRequest] = []
    /// Why items that looked like nags couldn't be read.
    public var problems: [String] = []

    public var isEmpty: Bool { requests.isEmpty && problems.isEmpty }

    /// The most nags one paste can add.
    public static let limit = 25

    /// `create_nag` argument names, and the `nag://add` parameter each one maps to.
    public static let argumentParameters = [
        "title": "title", "notes": "notes", "start": "at", "start_in": "in", "repeat": "repeat",
        "every_days": "every_days", "month_day": "month_day",
        "times": "times", "days": "days", "interval_minutes": "every", "escalation": "escalation",
        "snooze_minutes": "snooze", "max_snoozes": "snoozes", "break_through_focus": "focus",
        "source": "source", "external_id": "id", "link": "link",
    ]

    public init(requests: [NagRequest] = [], problems: [String] = []) {
        self.requests = requests
        self.problems = problems
    }

    public init(text: String, now: Date, calendar: Calendar) {
        for link in Self.links(in: text) {
            guard let url = URL(string: link) else { continue }
            add(Result { () throws(NagRequestError) in try NagRequest(url: url, now: now, calendar: calendar) })
        }
        for object in Self.jsonObjects(in: text) {
            add(Result { () throws(NagRequestError) in try Self.request(object, now: now, calendar: calendar) })
        }
        if requests.count > Self.limit {
            problems.append("Only the first \(Self.limit) nags were read.")
            requests.removeLast(requests.count - Self.limit)
        }
    }

    private mutating func add(_ result: Result<NagRequest, NagRequestError>) {
        switch result {
        case .success(let request):
            if request.title.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                problems.append(NagRequestError.missingTitle.localizedDescription)
            } else if !requests.contains(request) {
                requests.append(request)
            }
        case .failure(let error):
            problems.append(error.localizedDescription)
        }
    }

    // MARK: - Links

    static func links(in text: String) -> [String] {
        // Stops at whitespace, and at brackets and quotes around a link in Markdown or JSON.
        let pattern = #"nag://(?:add|new)\?[^\s<>()\[\]"'`]+"#
        guard let expression = try? NSRegularExpression(pattern: pattern, options: [.caseInsensitive]) else { return [] }
        let range = NSRange(text.startIndex..., in: text)
        return expression.matches(in: text, range: range).compactMap { match in
            Range(match.range, in: text).map { String(text[$0]) }
        }
    }

    // MARK: - JSON

    /// Every nag-shaped object in the text's JSON: each top-level value that parses, found by trying from
    /// each `{` or `[` that isn't inside one already read.
    static func jsonObjects(in text: String) -> [[String: Value]] {
        let characters = Array(text.utf8)
        var objects: [[String: Value]] = []
        var index = 0
        while index < characters.count {
            let byte = characters[index]
            guard byte == UInt8(ascii: "{") || byte == UInt8(ascii: "["),
                  let end = matchingEnd(characters, from: index),
                  let value = try? JSONDecoder().decode(Value.self, from: Data(characters[index...end]))
            else {
                index += 1
                continue
            }
            objects += nags(in: value)
            index = end + 1
        }
        return objects
    }

    /// The index of the bracket that closes the one at `start`, skipping brackets inside strings.
    private static func matchingEnd(_ characters: [UInt8], from start: Int) -> Int? {
        var depth = 0
        var inString = false
        var escaped = false
        for index in start..<characters.count {
            let byte = characters[index]
            if inString {
                if escaped { escaped = false }
                else if byte == UInt8(ascii: "\\") { escaped = true }
                else if byte == UInt8(ascii: "\"") { inString = false }
                continue
            }
            switch byte {
            case UInt8(ascii: "\""): inString = true
            case UInt8(ascii: "{"), UInt8(ascii: "["): depth += 1
            case UInt8(ascii: "}"), UInt8(ascii: "]"):
                depth -= 1
                if depth == 0 { return index }
            default: break
            }
        }
        return nil
    }

    private static func nags(in value: Value) -> [[String: Value]] {
        switch value {
        case .array(let items):
            return items.flatMap(nags)
        case .object(let fields):
            if let list = fields["nags"] { return nags(in: list) }
            return fields["title"] == nil ? [] : [fields]
        default:
            return []
        }
    }

    static func request(_ fields: [String: Value], now: Date, calendar: Calendar) throws(NagRequestError) -> NagRequest {
        var parameters: [String: String] = [:]
        for (name, value) in fields {
            guard let parameter = argumentParameters[name.lowercased()] else { continue }
            if case .null = value { continue }
            guard let text = value.text else {
                throw .invalidValue(parameter: name, value: "\(value)")
            }
            parameters[parameter] = text
        }
        if case .bool(true) = fields["unlimited_snoozes"] { parameters["snoozes"] = "unlimited" }
        return try NagRequest(parameters: parameters, now: now, calendar: calendar)
    }

    /// A JSON value.
    enum Value: Decodable, Hashable {
        case null
        case bool(Bool)
        case number(Double)
        case string(String)
        case array([Value])
        case object([String: Value])

        init(from decoder: Decoder) throws {
            let container = try decoder.singleValueContainer()
            if container.decodeNil() { self = .null }
            else if let bool = try? container.decode(Bool.self) { self = .bool(bool) }
            else if let number = try? container.decode(Double.self) { self = .number(number) }
            else if let string = try? container.decode(String.self) { self = .string(string) }
            else if let array = try? container.decode([Value].self) { self = .array(array) }
            else { self = .object(try container.decode([String: Value].self)) }
        }

        /// As a `nag://add` parameter value. Lists are comma separated.
        var text: String? {
            switch self {
            case .null, .object: nil
            case .bool(let bool): bool ? "true" : "false"
            case .number(let number): number == number.rounded() && abs(number) < 1e15 ? String(Int(number)) : String(number)
            case .string(let string): string
            case .array(let items):
                // A list with an item that has no text form is unreadable, not shortened.
                items.reduce(into: Optional([String]())) { parts, item in
                    guard let text = item.text, parts != nil else { parts = nil; return }
                    parts?.append(text)
                }?.joined(separator: ",")
            }
        }
    }
}

extension PastedNags {
    /// For the user to paste into an assistant's custom instructions, so its replies can be pasted into Nag.
    public static func assistantInstructions(timeZone: TimeZone) -> String {
        """
        I use an app called Nag that keeps reminding me until something is done. When I ask you to nag me \
        or remind me about something, or to turn a plan into nags, reply with a JSON code block that I can \
        copy and paste into Nag, like this:

        ```json
        {"nags": [{"title": "Call the dentist", "start": "2026-01-15T09:00", "source": "ChatGPT"}]}
        ```

        Fields (only title is required):
        - title: what needs doing. notes: extra detail, or the first tiny step.
        - start: when nagging starts, in my local time (\(timeZone.identifier)): 2026-01-15T09:00, a date, \
        or a 24-hour time like 17:30. Or start_in, a delay such as 30m or 2h. Leave both out to start now.
        - repeat: once, daily, weekdays, weekly, every_days (with every_days: 3) or monthly (with month_day: 15).
        - For set times on set days: "times": ["09:00", "21:00"] and "days": ["mon", "wed", "fri"] \
        (or weekdays, weekends, daily).
        - interval_minutes: minutes between reminders (default 15). escalation: steady, gentle or relentless.
        - source: your name. external_id: a short stable ID for the item, so pasting it again updates the \
        nag instead of adding another.
        - link: a URL that opens the original item.

        Ask me when the timing is unclear, and put nothing but JSON inside the code block.
        """
    }
}
