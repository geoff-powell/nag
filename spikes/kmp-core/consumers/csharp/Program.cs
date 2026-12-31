using System.Diagnostics;
using System.Runtime.InteropServices;
using System.Text.Json;
using NagRules.Consumer;

// Calls the Kotlin/Native library through P/Invoke: the escalation and snooze fixtures, error codes,
// string ownership, calls from many threads, and call cost next to the managed Nag.Core.
Console.WriteLine($"{RuntimeInformation.OSDescription} {RuntimeInformation.ProcessArchitecture}, .NET {Environment.Version}");
var failures = new List<string>();
void Check(string name, bool ok, string detail = "")
{
    Console.WriteLine($"{(ok ? "PASS" : "FAIL")} {name}{(ok || detail == "" ? "" : ": " + detail)}");
    if (!ok) failures.Add(name);
}

string fixtures = FindFixtures();
string[] escalations = ["steady", "gentle", "relentless"];

foreach (var (name, input, expect) in Cases("escalation"))
{
    int kind = Array.IndexOf(escalations, input.GetProperty("escalation").GetString());
    double baseSeconds = input.GetProperty("baseSeconds").GetDouble(), overdue = input.GetProperty("overdueSeconds").GetDouble();
    int status = Native.EscalationInterval(kind, baseSeconds, overdue, out double interval);
    int next = Native.EscalationNextTightening(kind, baseSeconds, overdue, out double boundary);
    var expectedNext = expect.GetProperty("nextTighteningSeconds");
    bool ok = status == Native.Ok
        && Math.Abs(interval - expect.GetProperty("intervalSeconds").GetDouble()) < 1e-9
        && (expectedNext.ValueKind == JsonValueKind.Null
            ? next == Native.NotAllowed
            : next == Native.Ok && Math.Abs(boundary - expectedNext.GetDouble()) < 1e-9);
    Check("escalation: " + name, ok, $"status {status}, interval {interval}, next {next}/{boundary}");
}

foreach (var (name, input, expect) in Cases("snooze"))
{
    long now = Millis(input, "now")!.Value, startAt = Millis(input, "startAt")!.Value;
    int finished = input.GetProperty("finished").GetBoolean() ? 1 : 0, archived = input.GetProperty("archived").GetBoolean() ? 1 : 0;
    int max = input.GetProperty("maxSnoozes").ValueKind == JsonValueKind.Null ? -1 : input.GetProperty("maxSnoozes").GetInt32();
    int count = input.GetProperty("snoozeCount").GetInt32();
    long until = Millis(input, "snoozedUntil") ?? Native.NoTime;
    int canStatus = Native.CanSnooze(startAt, finished, archived, max, count, now, out int canSnooze);
    int status = Native.Ok;
    bool expectedCan = expect.GetProperty("canSnooze").GetBoolean();
    if (input.GetProperty("action").GetString() == "snooze")
    {
        status = Native.Snooze(startAt, finished, archived, max, count, until, now,
            input.GetProperty("snoozeMinutes").GetInt32(), out int newCount, out long newUntil);
        if (status == Native.Ok) (count, until) = (newCount, newUntil);
    }
    else
    {
        status = Native.Complete(startAt, finished, archived, max, count, until, out int newCount, out long newUntil);
        if (status == Native.Ok) (count, until) = (newCount, newUntil);
    }
    bool statusOk = input.GetProperty("action").GetString() != "snooze"
        ? status == Native.Ok
        : status == (expectedCan ? Native.Ok : Native.NotAllowed);
    bool ok = statusOk && canStatus == Native.Ok && canSnooze == (expectedCan ? 1 : 0)
        && count == expect.GetProperty("snoozeCount").GetInt32()
        && until == (Millis(expect, "snoozedUntil") ?? Native.NoTime);
    Check("snooze: " + name, ok, $"status {status}, canSnooze {canStatus}/{canSnooze}, count {count}, until {until}");
}

Check("an unknown escalation is an invalid argument", Native.EscalationInterval(9, 900, 0, out _) == Native.InvalidArgument);
Check("a zero-minute snooze is an invalid argument",
    Native.Snooze(0, 0, 0, 3, 0, Native.NoTime, 0, 0, out _, out _) == Native.InvalidArgument);

string allowed = Native.SnoozeJson("""{"state":{"startAt":0},"now":0,"minutes":10}""");
Check("JSON snooze returns a library-owned string the caller frees",
    allowed == """{"allowed":true,"state":{"startAt":0,"snoozeCount":1,"snoozedUntil":600000}}""", allowed);
string error = Native.SnoozeJson("""{"state":{"startAt":0},"now":0,"minutes":0}""");
Check("JSON snooze reports errors as JSON", error.Contains("\"error\""), error);
Check("JSON snooze survives malformed input", Native.SnoozeJson("{").Contains("\"error\""));
Check("JSON snooze keeps non-ASCII text intact",
    Native.SnoozeJson("""{"state":{"startAt":0},"now":0,"minutes":"zehn ⏰"}""").Contains("zehn ⏰"));

// Kotlin/Native attaches each new OS thread on its first call. Results must not depend on the thread.
int threadMismatches = 0;
using (var barrier = new Barrier(16))
{
    var workers = Enumerable.Range(0, 16).Select(_ => new Thread(() =>
    {
        barrier.SignalAndWait();
        for (int i = 0; i < 20_000; i++)
        {
            Native.EscalationInterval(2, 900, 1800 * (i % 4), out double value);
            if (value != new[] { 900d, 450, 225, 112.5 }[i % 4]) Interlocked.Increment(ref threadMismatches);
            if (i % 100 == 0) Native.SnoozeJson("""{"state":{"startAt":0},"now":0,"minutes":10}""");
        }
    })).ToList();
    workers.ForEach(t => t.Start());
    workers.ForEach(t => t.Join());
}
Check("320,000 calls from 16 threads agree", threadMismatches == 0, $"{threadMismatches} mismatches");

// One rough timing of each path, after warming up. Not a benchmark.
const int Calls = 1_000_000;
var reminder = new Nag.Core.Reminder { IntervalMinutes = 15, Escalation = Nag.Core.Escalation.Relentless, Due = DateTime.Now.AddHours(-1) };
var at = DateTimeOffset.Now;
double sink = 0;
for (int i = 0; i < 10_000; i++) { Native.EscalationInterval(2, 900, 3600, out double v); sink += v + reminder.NotificationInterval(at); }
var clock = Stopwatch.StartNew();
for (int i = 0; i < Calls; i++) { Native.EscalationInterval(2, 900, i % 7200, out double v); sink += v; }
double native = clock.Elapsed.TotalNanoseconds / Calls;
clock.Restart();
for (int i = 0; i < Calls; i++) sink += reminder.NotificationInterval(at);
double managed = clock.Elapsed.TotalNanoseconds / Calls;
clock.Restart();
for (int i = 0; i < Calls / 10; i++) Native.SnoozeJson("""{"state":{"startAt":0},"now":0,"minutes":10}""");
double json = clock.Elapsed.TotalNanoseconds / (Calls / 10);
Console.WriteLine($"TIMING escalation via P/Invoke: {native:F0} ns/call; managed Nag.Core: {managed:F0} ns/call; JSON snooze via P/Invoke: {json:F0} ns/call ({sink > 0})");

Console.WriteLine(failures.Count == 0 ? "All checks passed." : $"{failures.Count} checks failed.");
return failures.Count == 0 ? 0 : 1;

IEnumerable<(string Name, JsonElement Input, JsonElement Expect)> Cases(string rule)
{
    var file = JsonDocument.Parse(File.ReadAllText(Path.Combine(fixtures, rule + ".json")));
    foreach (var testCase in file.RootElement.GetProperty("cases").EnumerateArray())
    {
        bool skipped = testCase.TryGetProperty("skip", out var skip) && skip.TryGetProperty("kmp", out _);
        bool diverges = testCase.TryGetProperty("divergence", out var divergence) && divergence.TryGetProperty("kmp", out _);
        if (!skipped && !diverges)
            yield return (testCase.GetProperty("name").GetString()!, testCase.GetProperty("input"), testCase.GetProperty("expect"));
    }
}

static long? Millis(JsonElement element, string key) =>
    element.TryGetProperty(key, out var value) && value.ValueKind == JsonValueKind.String
        ? DateTimeOffset.Parse(value.GetString()!).ToUnixTimeMilliseconds() : null;

static string FindFixtures()
{
    for (var directory = new DirectoryInfo(AppContext.BaseDirectory); directory is not null; directory = directory.Parent)
    {
        string candidate = Path.Combine(directory.FullName, "fixtures", "core-conformance");
        if (Directory.Exists(candidate)) return candidate;
    }
    throw new DirectoryNotFoundException("fixtures/core-conformance");
}
