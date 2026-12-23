using System.Text.Json;
using Nag.Core;

// Runs the language-neutral cases in fixtures/core-conformance, shared with the Swift and Kotlin cores.
static class Conformance
{
    const string Implementation = "csharp";
    static readonly DateTimeOffset Reference = new(2026, 1, 15, 12, 0, 0, TimeSpan.Zero);

    public static void RunAll()
    {
        var failures = new List<string>();
        var evaluators = new Dictionary<string, (Func<JsonElement, Dictionary<string, object?>> Evaluate, string[]? Unproduced)>();
        void Register(string name, Func<JsonElement, Dictionary<string, object?>> evaluate, string[]? unproduced = null) =>
            evaluators[name] = (evaluate, unproduced);
        Register("escalation", input =>
        {
            var reminder = new Reminder
            {
                IntervalMinutes = input.GetProperty("baseSeconds").GetInt32() / 60,
                Escalation = Enum.Parse<Escalation>(input.GetProperty("escalation").GetString()!, ignoreCase: true),
                Due = Reference.LocalDateTime.AddSeconds(-input.GetProperty("overdueSeconds").GetDouble()),
            };
            return new() { ["intervalSeconds"] = reminder.NotificationInterval(Reference) * 60 };
        }, unproduced: ["nextTighteningSeconds"]);
        Register("snooze", input =>
        {
            var now = Time(input, "now")!.Value;
            var reminder = new Reminder
            {
                Due = Time(input, "startAt")!.Value.LocalDateTime,
                Repeat = input.GetProperty("repeat").GetString() == "once" ? Repeat.Once : Repeat.Daily,
                SnoozeMinutes = input.GetProperty("snoozeMinutes").GetInt32(),
                MaxSnoozes = input.GetProperty("maxSnoozes").GetInt32(),
                SnoozeCount = input.GetProperty("snoozeCount").GetInt32(),
                SnoozedUntil = Time(input, "snoozedUntil"),
                Finished = input.GetProperty("finished").GetBoolean(),
                Archived = input.GetProperty("archived").GetBoolean(),
            };
            // Nag.Core has no CanSnooze; snoozing a copy is the same check.
            bool canSnooze = Attempt(() => (reminder with { }).Snooze(now)) is null;
            if (input.GetProperty("action").GetString() == "snooze") Attempt(() => reminder.Snooze(now));
            else reminder.Complete(now);
            return new() { ["canSnooze"] = canSnooze, ["snoozeCount"] = reminder.SnoozeCount, ["snoozedUntil"] = reminder.SnoozedUntil };
        });
        Register("quiet-hours", input =>
        {
            var settings = new Settings
            {
                QuietEnabled = input.GetProperty("enabled").GetBoolean(),
                QuietStartHour = input.GetProperty("startMinute").GetInt32() / 60,
                QuietEndHour = input.GetProperty("endMinute").GetInt32() / 60,
            };
            return new() { ["quiet"] = settings.IsQuiet(Time(input, "at")!.Value) };
        }, unproduced: ["nextAllowed"]);
        Register("recurrence", input =>
        {
            var reminder = new Reminder
            {
                Due = Time(input, "startAt")!.Value.LocalDateTime,
                Repeat = Enum.Parse<Repeat>(input.GetProperty("repeat").GetString()!, ignoreCase: true),
            };
            var error = Attempt(() => reminder.Complete(Time(input, "completeAt")!.Value));
            if (error is null && Time(input, "thenCompleteAt") is { } again) error = Attempt(() => reminder.Complete(again));
            object? startAt = error is null
                ? new DateTimeOffset(reminder.Due, TimeZoneInfo.Local.GetUtcOffset(reminder.Due))
                : "threw: " + error.Message;
            return new() { ["finished"] = reminder.Finished, ["startAt"] = startAt, ["threw"] = error is not null };
        });

        var files = System.IO.Directory.GetFiles(Directory(), "*.json")
            .Select(f => Path.GetFileNameWithoutExtension(f)).Order().ToList();
        foreach (var name in files)
        {
            if (evaluators.TryGetValue(name, out var e)) failures.AddRange(Run(name, e.Evaluate, e.Unproduced));
            else failures.Add($"{name}: fixture file has no registered evaluator");
        }
        foreach (var name in evaluators.Keys.Except(files).Order())
            failures.Add($"{name}: evaluator registered but fixture file not found");
        if (failures.Count > 0) throw new Exception(string.Join(Environment.NewLine, failures));
    }

    static List<string> Run(string name, Func<JsonElement, Dictionary<string, object?>> evaluate, string[]? unproduced = null)
    {
        var failures = new List<string>();
        using var file = JsonDocument.Parse(File.ReadAllText(Path.Combine(Directory(), name + ".json")));
        if (file.RootElement.TryGetProperty("zone", out var zone)
            && !TimeZoneInfo.Local.HasSameRules(TimeZoneInfo.FindSystemTimeZoneById(zone.GetString()!)))
        {
            // Nag.Core reads wall-clock times in the local zone. Where conformance is required (the zoned
            // CI step sets NAG_REQUIRE_CONFORMANCE), a wrong zone is a failure, not a skip.
            string message = $"{name}: needs the local time zone to be {zone.GetString()}, not {TimeZoneInfo.Local.Id}";
            if (!string.IsNullOrEmpty(Environment.GetEnvironmentVariable("NAG_REQUIRE_CONFORMANCE")))
            {
                failures.Add(message);
                return failures;
            }
            Console.WriteLine($"SKIP {message}");
            return failures;
        }
        foreach (var testCase in file.RootElement.GetProperty("cases").EnumerateArray())
        {
            string caseName = testCase.GetProperty("name").GetString()!;
            if (Reason(testCase, "skip") is { } skip)
            {
                Console.WriteLine($"SKIP {name}: {caseName} ({skip})");
                continue;
            }
            var actual = evaluate(testCase.GetProperty("input"));
            var expect = testCase.GetProperty("expect");
            // Fields this implementation can't compute are ignored; any other missing key is a mismatch.
            var mismatched = expect.EnumerateObject()
                .Where(e => actual.ContainsKey(e.Name) ? !Matches(e.Value, actual[e.Name]) : !(unproduced ?? []).Contains(e.Name))
                .Select(e => e.Name)
                .ToHashSet();
            string Detail(string key) => actual.ContainsKey(key)
                ? $"{key}: expected {expect.GetProperty(key)}, got {actual[key] ?? "null"}"
                : $"{key}: not produced";
            string report = string.Join("; ", mismatched.Order().Select(Detail));
            var divergence = Divergence(testCase);
            if (divergence is null)
            {
                if (mismatched.Count == 0) Console.WriteLine($"PASS {name}: {caseName}");
                else failures.Add($"{name}: {caseName}: {report}");
            }
            else if (mismatched.SetEquals(divergence.Value.Fields))
            {
                // Optional pinned values: a known divergence must still produce exactly these.
                var unpinned = divergence.Value.Actual
                    .Where(p => !actual.ContainsKey(p.Name) || !Matches(p.Value, actual[p.Name]))
                    .Select(p => $"{p.Name}: pinned {p.Value}, got {(actual.TryGetValue(p.Name, out var v) ? v ?? "null" : "not produced")}")
                    .ToList();
                if (unpinned.Count == 0) Console.WriteLine($"KNOWN {name}: {caseName} ({divergence.Value.Reason}) {report}");
                else failures.Add($"{name}: {caseName}: known divergence changed: {string.Join("; ", unpinned)}");
            }
            else
            {
                var fixedFields = divergence.Value.Fields.Except(mismatched).Order().ToList();
                var extra = mismatched.Except(divergence.Value.Fields).Order().ToList();
                var problems = new List<string>();
                if (fixedFields.Count > 0) problems.Add($"now matches {string.Join(", ", fixedFields)}; remove from its {Implementation} divergence");
                if (extra.Count > 0) problems.Add("unexpected: " + string.Join("; ", extra.Select(Detail)));
                failures.Add($"{name}: {caseName}: {string.Join("; ", problems)}");
            }
        }
        return failures;
    }

    static bool Matches(JsonElement expected, object? actual) => actual switch
    {
        null => expected.ValueKind == JsonValueKind.Null,
        _ when expected.ValueKind == JsonValueKind.Null => false,
        bool value => expected.ValueKind is JsonValueKind.True or JsonValueKind.False && expected.GetBoolean() == value,
        int value => expected.ValueKind == JsonValueKind.Number && expected.GetDouble() == value,
        double value => expected.ValueKind == JsonValueKind.Number && Math.Abs(expected.GetDouble() - value) < 1e-9,
        DateTimeOffset value => expected.ValueKind == JsonValueKind.String && DateTimeOffset.Parse(expected.GetString()!) == value,
        _ => false,
    };

    static string? Reason(JsonElement testCase, string kind) =>
        testCase.TryGetProperty(kind, out var reasons) && reasons.TryGetProperty(Implementation, out var reason)
            ? reason.GetString() : null;

    static (HashSet<string> Fields, string Reason, List<JsonProperty> Actual)? Divergence(JsonElement testCase) =>
        testCase.TryGetProperty("divergence", out var all) && all.TryGetProperty(Implementation, out var entry)
            ? (entry.GetProperty("fields").EnumerateArray().Select(f => f.GetString()!).ToHashSet(),
               entry.GetProperty("reason").GetString()!,
               entry.TryGetProperty("actual", out var pinned) ? pinned.EnumerateObject().ToList() : [])
            : null;

    static DateTimeOffset? Time(JsonElement input, string key) =>
        input.TryGetProperty(key, out var value) && value.ValueKind == JsonValueKind.String
            ? DateTimeOffset.Parse(value.GetString()!) : null;

    static Exception? Attempt(Action action)
    {
        try { action(); return null; }
        catch (InvalidOperationException error) { return error; }
    }

    static string Directory()
    {
        for (var directory = new DirectoryInfo(AppContext.BaseDirectory); directory is not null; directory = directory.Parent)
        {
            string candidate = Path.Combine(directory.FullName, "fixtures", "core-conformance");
            if (System.IO.Directory.Exists(candidate)) return candidate;
        }
        throw new DirectoryNotFoundException("fixtures/core-conformance not found above " + AppContext.BaseDirectory);
    }
}
