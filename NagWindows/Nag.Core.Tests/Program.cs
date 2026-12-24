using Nag.Core;

int passed = 0;
void Check(string name, Action test)
{
    test(); passed++; Console.WriteLine("PASS " + name);
}
void Equal<T>(T expected, T actual)
{
    if (!Equals(expected, actual)) throw new Exception($"Expected {expected}; got {actual}");
}
var friday = new DateTime(2026, 10, 30, 9, 0, 0);
Check("daily completion skips missed occurrences and retains wall clock", () =>
{
    var n = new Reminder { Due = friday, Repeat = Repeat.Daily };
    n.Complete(friday.AddDays(5).AddHours(1)); Equal(friday.AddDays(6), n.Due); Equal(false, n.Finished);
});
Check("weekdays skips weekend", () =>
{
    var n = new Reminder { Due = friday, Repeat = Repeat.Weekdays }; n.Complete(friday.AddMinutes(1)); Equal(friday.AddDays(3), n.Due);
});
Check("weekly preserves weekday after a long absence", () =>
{
    var n = new Reminder { Due = friday, Repeat = Repeat.Weekly }; n.Complete(friday.AddDays(16)); Equal(friday.AddDays(21), n.Due);
});
Check("reminders due beyond 24 hours are future", () =>
{
    var now = new DateTimeOffset(friday);
    Equal(false, new Reminder { Due = friday.AddHours(24) }.Future(now));
    Equal(true, new Reminder { Due = friday.AddHours(24).AddMinutes(1) }.Future(now));
    Equal(false, new Reminder { Due = friday }.Future(now));
    Equal(false, new Reminder { Due = friday.AddDays(3), Archived = true }.Future(now));
    Equal("Future", new Reminder { Due = friday.AddDays(3) }.Status(now)); Equal("Upcoming", new Reminder { Due = friday.AddHours(3) }.Status(now));
});
Check("snooze is outstanding, silent, and limited", () =>
{
    var n = new Reminder { Due = friday, MaxSnoozes = 1 }; n.Snooze(friday);
    Equal(true, n.Outstanding(friday)); Equal(false, n.ShouldNotify(friday, new()));
    Equal(true, n.ShouldNotify(friday.AddMinutes(10), new()));
    try { n.Snooze(friday.AddMinutes(11)); throw new Exception("Limit ignored"); } catch (InvalidOperationException) { }
});
Check("completion resets per-occurrence state", () =>
{
    var n = new Reminder { Due = friday, Repeat = Repeat.Daily }; n.Snooze(friday); n.Complete(friday);
    Equal(0, n.SnoozeCount); Equal<DateTimeOffset?>(null, n.SnoozedUntil); Equal<DateTimeOffset?>(null, n.LastNotified);
});
Check("quiet hours span midnight and exclude ending hour", () =>
{
    var settings = new Settings { QuietEnabled = true }; Equal(true, settings.IsQuiet(friday.Date.AddHours(23)));
    Equal(true, settings.IsQuiet(friday.Date.AddHours(7))); Equal(false, settings.IsQuiet(friday.Date.AddHours(8)));
    settings.QuietStartHour = 8; settings.QuietEndHour = 17; Equal(true, settings.IsQuiet(friday));
    settings.QuietEndHour = 8; Equal(false, settings.IsQuiet(friday));
});
Check("gentle escalation matches NagCore's hourly factor and one-minute floor", () =>
{
    var n = new Reminder { Due = friday, IntervalMinutes = 16, Escalation = Escalation.Gentle };
    Equal(12d, n.NotificationInterval(friday.AddHours(1))); Equal(9d, n.NotificationInterval(friday.AddHours(2)));
    n.IntervalMinutes = 1; Equal(1d, n.NotificationInterval(friday.AddDays(10)));
});
Check("reminder wording escalates with overdue time", () =>
{
    var n = new Reminder { Due = friday, Notes = "Drink some water." };
    Equal("Drink some water.", n.Message(friday));
    Equal(true, n.Message(friday.AddHours(1)).Contains("overdue"));
});
Check("escalation bounds and notification cadence", () =>
{
    var n = new Reminder { Due = friday, Escalation = Escalation.Relentless, LastNotified = friday };
    Equal(false, n.ShouldNotify(friday.AddSeconds(1), new())); Equal(true, n.ShouldNotify(friday.AddMinutes(15), new()));
    Equal(1d, n.NotificationInterval(friday.AddDays(50))); n.Escalation = Escalation.Gentle; Equal(7.5, n.NotificationInterval(friday.AddDays(50)));
});
Check("one-off completion and notification suppression", () =>
{
    var n = new Reminder { Due = friday }; n.Complete(friday); Equal(true, n.Finished); Equal(false, n.ShouldNotify(friday.AddDays(1), new()));
});
Check("due locks survive snooze; emergency unlock expires", () =>
{
    var n = new Reminder { Due = friday }; var l = new AppLock { Enabled = true }; n.Snooze(friday);
    Equal(true, l.Active(friday, [n])); l.EmergencyUntil = friday.AddMinutes(5); Equal(false, l.Active(friday, [n]));
    Equal(true, l.Active(friday.AddMinutes(5), [n])); n.Complete(friday); Equal(false, l.Active(friday, [n]));
});
Check("timed locks stop at deadline", () =>
{
    var l = new AppLock { Enabled = true, WhileDue = false, Until = friday.AddMinutes(30) };
    Equal(true, l.Active(friday, [])); Equal(false, l.Active(friday.AddMinutes(30), []));
});
// Explicit offsets (US Eastern) keep these independent of the machine's time zone.
var longAgo = new DateTime(2000, 1, 1);
var beforeFallBack = new DateTimeOffset(2026, 11, 1, 1, 58, 0, TimeSpan.FromHours(-4));
// 15 minutes later, though the wall clock reads 45 minutes earlier.
var afterFallBack = new DateTimeOffset(2026, 11, 1, 1, 13, 0, TimeSpan.FromHours(-5));
Check("emergency unlock lasts five minutes across a fall-back change", () =>
{
    var n = new Reminder { Due = longAgo }; var l = new AppLock { Enabled = true, EmergencyUntil = beforeFallBack.AddMinutes(5) };
    Equal(false, l.Active(beforeFallBack.AddMinutes(4), [n])); Equal(true, l.Active(afterFallBack, [n]));
});
Check("notification cadence continues across a fall-back change", () =>
{
    var n = new Reminder { Due = longAgo, Escalation = Escalation.Steady, LastNotified = beforeFallBack };
    Equal(false, n.ShouldNotify(beforeFallBack.AddMinutes(14), new())); Equal(true, n.ShouldNotify(afterFallBack, new()));
});
Check("snooze is not cut short by a spring-forward change", () =>
{
    var beforeSpringForward = new DateTimeOffset(2026, 3, 8, 1, 55, 0, TimeSpan.FromHours(-5));
    var afterSpringForward = new DateTimeOffset(2026, 3, 8, 3, 0, 0, TimeSpan.FromHours(-4)); // 5 minutes later
    var n = new Reminder { Due = longAgo, SnoozeMinutes = 10 }; n.Snooze(beforeSpringForward);
    Equal(true, n.Snoozed(afterSpringForward)); Equal(false, n.Snoozed(beforeSpringForward.AddMinutes(10)));
});
// Task lists and time windows (#81).
var monday = friday.AddDays(3).Date;
DateTimeOffset At(DateTime day, int hour, int minute, int second = 0) => day.Date.AddHours(hour).AddMinutes(minute).AddSeconds(second);
Reminder Windowed(Escalation escalation = Escalation.Steady) =>
    new() { Title = "Stretch", Due = friday.Date.AddMinutes(570), Repeat = Repeat.Daily, Escalation = escalation, Window = new() };
Check("window summary counts reminders a day with an inclusive end", () =>
{
    var w = new NagWindow();
    Equal("Every weekday, 9:30 AM–5:00 PM, every 30 minutes. 16 reminders a day, last one at 5:00 PM.", w.Summary());
    w.IntervalMinutes = 40; Equal(12, w.RemindersPerDay); Equal("4:50 PM", NagWindow.Time(w.LastMinute));
    w = new() { StartMinute = 600, EndMinute = 605, IntervalMinutes = 10, Weekdays = [DayOfWeek.Saturday, DayOfWeek.Sunday] };
    Equal("Every weekend, 10:00 AM–10:05 AM, every 10 minutes. 1 reminder a day.", w.Summary());
    Equal("Every day", new NagWindow { Weekdays = [.. Enum.GetValues<DayOfWeek>()] }.Days());
    Equal("Every Mon, Wed, Fri", new NagWindow { Weekdays = [DayOfWeek.Friday, DayOfWeek.Monday, DayOfWeek.Wednesday] }.Days());
});
Check("a window crossing midnight belongs to the weekday it starts on", () =>
{
    var w = new NagWindow { StartMinute = 22 * 60, EndMinute = 2 * 60, Weekdays = [DayOfWeek.Friday] };
    Equal(friday.Date.AddHours(22), w.InstanceAt(friday.Date.AddDays(1).AddHours(1))?.Start);
    Equal(true, w.InstanceAt(friday.Date.AddDays(1).AddHours(23)) is null);
    Equal(true, w.InstanceAt(friday.Date.AddHours(1)) is null); // Thursday's instance isn't selected
    Equal(friday.Date.AddDays(7).AddHours(22), w.NextStartAfter(friday.Date.AddHours(23)));
});
Check("windowed nags only notify inside the window, on the interval", () =>
{
    var n = Windowed(); var settings = new Settings();
    Equal(false, n.ShouldNotify(At(friday, 9, 29), settings)); Equal(true, n.ShouldNotify(At(friday, 9, 30, 1), settings));
    n.MarkNotified(At(friday, 9, 30, 1)); Equal<DateTimeOffset?>(At(friday, 9, 30), n.LastNotified);
    Equal(false, n.ShouldNotify(At(friday, 9, 59, 59), settings)); Equal(true, n.ShouldNotify(At(friday, 10, 0, 1), settings));
    n.LastNotified = At(friday, 16, 30);
    Equal(true, n.ShouldNotify(At(friday, 17, 0, 2), settings)); Equal(false, n.ShouldNotify(At(friday, 17, 1), settings));
    Equal(false, n.Outstanding(At(friday, 18, 0))); Equal(false, n.ShouldNotify(At(friday.AddDays(1), 10, 0), settings));
    Equal(true, n.ShouldNotify(At(monday, 9, 30), settings));
});
Check("missed windows keep the nag outstanding with escalation reset to the instance start", () =>
{
    var n = Windowed(Escalation.Relentless); n.LastNotified = At(monday, 9, 29);
    Equal(true, n.Outstanding(At(monday, 9, 30))); Equal(true, n.ShouldNotify(At(monday, 9, 30), new()));
    Equal(30d, n.NotificationInterval(At(monday, 9, 45))); Equal(15d, n.NotificationInterval(At(monday, 10, 0)));
    Equal(true, n.Message(At(monday, 9, 31)).Contains("smallest step"));
});
Check("quiet hours win inside a window", () =>
{
    var n = Windowed(); n.Window = new() { StartMinute = 7 * 60, EndMinute = 9 * 60, Weekdays = [.. Enum.GetValues<DayOfWeek>()] };
    n.Due = friday.Date.AddHours(7); var settings = new Settings { QuietEnabled = true };
    Equal(false, n.ShouldNotify(At(friday, 7, 30), settings)); Equal(true, n.ShouldNotify(At(friday, 8, 0), settings));
});
Check("done ends the window and resumes at the next one", () =>
{
    var n = Windowed(); n.Complete(At(friday, 11, 0));
    Equal(monday.AddMinutes(570), n.Due); Equal(false, n.Finished); Equal(false, n.Outstanding(At(friday, 12, 0)));
    Equal(false, n.CanComplete(At(friday, 12, 0))); Equal(true, n.Outstanding(At(monday, 9, 30)));
    try { n.Complete(At(friday, 12, 0)); throw new Exception("Early completion accepted"); } catch (InvalidOperationException) { }
});
Check("invalid windows are rejected", () =>
{
    foreach (var w in new NagWindow[] { new() { EndMinute = 570 }, new() { IntervalMinutes = 4 }, new() { IntervalMinutes = 241 }, new() { Weekdays = [] }, new() { StartMinute = 1440 } })
    {
        try { (Windowed() with { Window = w }).Validate(); throw new Exception("Accepted " + w); } catch (InvalidDataException) { }
    }
});
TaskList Packing(params string[] titles)
{
    var list = new TaskList { Title = "Packing" };
    foreach (string title in titles) list.AddItem(title, friday);
    return list;
}
Check("list progress, completion and ordering", () =>
{
    var list = Packing("A", "B", "C", "D");
    Equal(false, new TaskList().IsComplete); Equal(null, list.AddItem("  ", friday)); Equal(4, list.Total);
    list.SetDone(list.Items[1].Id, true, At(friday, 10, 0)); list.SetDone(list.Items[3].Id, true, At(friday, 11, 0));
    Equal("2 / 4", list.ProgressLabel); Equal("A,C", string.Join(",", list.OpenItems.Select(i => i.Title)));
    Equal("D,B", string.Join(",", list.DoneItems.Select(i => i.Title)));
    list.MoveOpen(list.Items[2].Id, -1, At(friday, 12, 0));
    Equal("C,B,A,D", string.Join(",", list.Items.Select(i => i.Title))); Equal(At(friday, 12, 0), list.UpdatedAt);
    list.SetDone(list.Items[1].Id, false, friday); Equal("C,B,A", string.Join(",", list.OpenItems.Select(i => i.Title)));
    foreach (var item in list.Items) list.SetDone(item.Id, true, friday);
    Equal(true, list.IsComplete); list.DeleteItem(list.Items[0].Id, friday); Equal(3, list.Total);
});
Check("linking keeps one nag per list; deleting lists and tags unlinks", () =>
{
    var tag = new ListTag { Name = "work" }; var list = Packing("A"); list.SetTags([tag.Id, tag.Id], friday);
    var a = new Reminder { Title = "A" }; var b = new Reminder { Title = "B" };
    var state = new State { Reminders = [a, b], Lists = [list], Tags = [tag] };
    Equal(1, list.TagIds.Count);
    state.Link(a.Id, list.Id); state.Link(b.Id, list.Id);
    Equal<Guid?>(null, a.ListId); Equal<Guid?>(list.Id, b.ListId); Equal(b, state.ReminderFor(list.Id)); state.Validate();
    Equal(1, state.ListsTagged(tag.Id).Count()); state.DeleteTag(tag.Id, friday);
    Equal(0, state.Tags.Count); Equal(0, list.TagIds.Count); Equal(0, state.ListsTagged(tag.Id).Count());
    state.DeleteList(list.Id); Equal<Guid?>(null, b.ListId); Equal(2, state.Reminders.Count);
    a.ListId = b.ListId = Guid.NewGuid();
    try { state.Validate(); throw new Exception("Double link accepted"); } catch (InvalidDataException) { }
});
Check("ticking a task starts the linked nag for one quiet interval", () =>
{
    var list = Packing("A", "B", "C"); var n = new Reminder { Title = "Pack", Due = friday, ListId = list.Id, Escalation = Escalation.Relentless };
    var state = new State { Reminders = [n], Lists = [list] };
    state.TickNext(list.Id, friday.AddHours(2));
    Equal(true, list.Items[0].Done); Equal<DateTimeOffset?>(friday.AddHours(2), n.StartedAt); Equal("Started", n.Status(friday.AddHours(2)));
    Equal(false, n.ShouldNotify(friday.AddHours(2).AddMinutes(14), new())); Equal(true, n.ShouldNotify(friday.AddHours(2).AddMinutes(15), new()));
    Equal("1 of 3 done. Next: B", state.NotificationBody(n, friday.AddMinutes(5)));
    Equal(true, state.NotificationBody(n, friday.AddHours(2)).StartsWith("1 of 3 done. Next: B\n"));
    n.Complete(friday.AddHours(3)); Equal<DateTimeOffset?>(null, n.StartedAt);
});
Check("a finished list stops its nag until something is open again", () =>
{
    var list = Packing("A"); var n = new Reminder { Title = "Pack", Due = friday, ListId = list.Id };
    var state = new State { Reminders = [n], Lists = [list] }; var appLock = new AppLock { Enabled = true };
    state.SetItemDone(list.Id, list.Items[0].Id, true, friday);
    Equal("1 of 1 done.", state.NotificationBody(n, friday));
    Equal(true, state.Suppressed(n)); Equal(0, state.ToNotify(friday.AddHours(1)).Count()); Equal(false, appLock.Active(friday, state.Nagging(friday)));
    list.AddItem("B", friday); Equal(false, state.Suppressed(n)); Equal(1, state.ToNotify(friday.AddHours(1)).Count());
    list.DeleteItem(list.Items[1].Id, friday); list.StopNagWhenDone = false; Equal(false, state.Suppressed(n));
    Equal(true, appLock.Active(friday, state.Nagging(friday)));
});
string directory = Path.Combine(Path.GetTempPath(), "nag-tests-" + Guid.NewGuid());
try
{
    var store = new Store(directory);
    Check("atomic store round-trip and backup", () =>
    {
        var state = new State { Reminders = [new() { Title = "Test", Due = friday }] }; store.Save(state);
        var next = store.Change(state, s => s.Reminders[0].Title = "Updated");
        Equal("Updated", store.Load().Reminders[0].Title); Equal("Test", state.Reminders[0].Title); Equal(true, File.Exists(store.FilePath + ".bak"));
    });
    Check("invalid mutations leave durable and in-memory state unchanged", () =>
    {
        var state = store.Load();
        try { store.Change(state, s => s.Reminders[0].IntervalMinutes = 0); throw new Exception("Invalid save accepted"); } catch (InvalidDataException) { }
        Equal(15, state.Reminders[0].IntervalMinutes); Equal(15, store.Load().Reminders[0].IntervalMinutes);
    });
    Check("corrupt state fails closed without replacement", () =>
    {
        File.WriteAllText(store.FilePath, "broken");
        try { store.Load(); throw new Exception("Corruption ignored"); } catch (System.Text.Json.JsonException) { }
        Equal("broken", File.ReadAllText(store.FilePath));
    });
    Check("incomplete store is rejected rather than treated as empty", () =>
    {
        File.WriteAllText(store.FilePath, "{}");
        try { store.Load(); throw new Exception("Incomplete store accepted"); } catch (System.Text.Json.JsonException) { }
    });
    Check("store missing a nested required key is rejected", () =>
    {
        var state = new State { Reminders = [new() { Title = "Test", Due = friday }] }; store.Save(state);
        string json = File.ReadAllText(store.FilePath);
        string withoutId = System.Text.RegularExpressions.Regex.Replace(json, "\"Id\": \"[^\"]+\",\\s*\"Title\"", "\"Title\"");
        if (withoutId == json) throw new Exception("Test setup failed to remove Id");
        File.WriteAllText(store.FilePath, withoutId);
        try { store.Load(); throw new Exception("Reminder without Id accepted"); } catch (System.Text.Json.JsonException) { }
        File.WriteAllText(store.FilePath, json.Replace("\"Settings\"", "\"Setting\""));
        try { store.Load(); throw new Exception("Store without Settings accepted"); } catch (System.Text.Json.JsonException) { }
    });
    Check("fully serialized state with null optional timestamps still loads", () =>
    {
        var state = new State { Reminders = [new() { Title = "Test", Due = friday }], Locks = [new() { Name = "Focus" }] }; store.Save(state);
        var loaded = store.Load();
        Equal<DateTimeOffset?>(null, loaded.Reminders[0].SnoozedUntil); Equal<DateTimeOffset?>(null, loaded.Reminders[0].LastNotified);
        Equal<DateTimeOffset?>(null, loaded.Locks[0].Until);
    });
    Check("stores written with local offsets load as the same instants", () =>
    {
        var state = new State { Reminders = [new() { Title = "Test", Due = friday }], Locks = [new() { Name = "Focus" }] }; store.Save(state);
        string json = File.ReadAllText(store.FilePath);
        string legacy = json.Replace("\"SnoozedUntil\": null", "\"SnoozedUntil\": \"2026-10-30T09:10:00.1234567+01:00\"")
            .Replace("\"Until\": null", "\"Until\": \"2026-10-30T09:30:00-04:00\"");
        if (legacy == json) throw new Exception("Test setup failed to write legacy timestamps");
        File.WriteAllText(store.FilePath, legacy);
        var loaded = store.Load();
        Equal<DateTimeOffset?>(new DateTimeOffset(2026, 10, 30, 8, 10, 0, TimeSpan.Zero).AddTicks(1234567), loaded.Reminders[0].SnoozedUntil);
        Equal<DateTimeOffset?>(new DateTimeOffset(2026, 10, 30, 13, 30, 0, TimeSpan.Zero), loaded.Locks[0].Until);
    });
    Check("incomplete store does not overwrite the last backup", () =>
    {
        var state = new State { Reminders = [new() { Title = "Good", Due = friday }] };
        store.Save(state); store.Save(state);
        string backup = File.ReadAllText(store.FilePath + ".bak");
        File.WriteAllText(store.FilePath, "{}");
        try { store.Load(); throw new Exception("Incomplete store accepted"); } catch (System.Text.Json.JsonException) { }
        Equal(backup, File.ReadAllText(store.FilePath + ".bak"));
    });
    Check("stores from before lists and windows still load", () =>
    {
        File.WriteAllText(store.FilePath, """
            {"Version":1,"Reminders":[{"Id":"5b0d7c3e-7f43-4c55-9a52-3c2f8f1f0a11","Title":"Old","Notes":"","Due":"2026-10-30T09:00:00","Repeat":"Daily",
            "IntervalMinutes":15,"Escalation":"Gentle","SnoozeMinutes":10,"MaxSnoozes":3,"SnoozeCount":0,"SnoozedUntil":null,"LastNotified":null,"Finished":false}],
            "Locks":[],"Settings":{"QuietEnabled":false,"QuietStartHour":22,"QuietEndHour":8}}
            """);
        var loaded = store.Load();
        Equal(0, loaded.Lists.Count); Equal(0, loaded.Tags.Count); Equal<Guid?>(null, loaded.Reminders[0].ListId);
        Equal(true, loaded.Reminders[0].Window is null); Equal(false, loaded.Suppressed(loaded.Reminders[0]));
    });
    Check("lists, tags and windows round-trip", () =>
    {
        var tag = new ListTag { Name = "work", ColorName = "teal" }; var list = Packing("A", "B"); list.TagIds = [tag.Id];
        list.SetDone(list.Items[0].Id, true, friday);
        var state = new State { Reminders = [Windowed() with { ListId = list.Id }], Lists = [list], Tags = [tag] }; store.Save(state);
        var loaded = store.Load();
        Equal(new NagWindow().Summary(), loaded.Reminders[0].Window!.Summary()); Equal("1 / 2", loaded.Lists[0].ProgressLabel);
        Equal("teal", loaded.Tags[0].Color); Equal(list.Id, loaded.ListFor(loaded.Reminders[0])!.Id);
        Equal("gray", new ListTag { ColorName = "orange" }.Color);
        string json = File.ReadAllText(store.FilePath);
        Equal(false, json.Contains("\"DoneCount\"") || json.Contains("\"Duration\"") || json.Contains("\"BaseInterval\""));
        try { store.Change(loaded, s => s.Lists[0].Title = " "); throw new Exception("Blank list title accepted"); } catch (InvalidDataException) { }
    });
}
finally { if (Directory.Exists(directory)) Directory.Delete(directory, true); }
// Updates. A fake server stands in for GitHub; nothing here touches the network.
string updateRoot = Path.Combine(Path.GetTempPath(), "nag-update-tests-" + Guid.NewGuid());
try
{
    const string zipUrl = UpdateManifest.AllowedPrefix + "v1.1-4000200/Nag-win-x64-1.1-4000200.zip";
    byte[] MakeZip(params (string Name, string Text)[] files)
    {
        using var buffer = new MemoryStream();
        using (var archive = new System.IO.Compression.ZipArchive(buffer, System.IO.Compression.ZipArchiveMode.Create, true))
            foreach (var (name, text) in files)
            {
                using var writer = new StreamWriter(archive.CreateEntry(name).Open()); writer.Write(text);
            }
        return buffer.ToArray();
    }
    string ManifestJson(byte[] zip, long build = 4000200, string url = zipUrl, string? sha = null) =>
        $$"""{"version":"1.1","build":{{build}},"url":"{{url}}","sha256":"{{sha ?? Convert.ToHexString(System.Security.Cryptography.SHA256.HashData(zip)).ToLowerInvariant()}}","size":{{zip.Length}}}""";
    UpdateClient ClientFor(string manifest, byte[] zip, string name)
    {
        var handler = new FakeHandler(url => url.EndsWith(".json") ? System.Text.Encoding.UTF8.GetBytes(manifest) : zip);
        return new(new HttpClient(handler), UpdateClient.DefaultManifestUrl, Path.Combine(updateRoot, name));
    }

    Check("app version reads the build from the informational version", () =>
    {
        Equal(new AppVersion("1.0.1", 4000100), AppVersion.Parse("1.0.1+4000100"));
        Equal(false, AppVersion.Parse("1.0.0").IsRelease);
        Equal(false, AppVersion.Parse("1.0.0+abcdef").IsRelease);
        Equal(false, AppVersion.Parse(null).IsRelease);
    });
    Check("manifest accepts only GitHub release zips with a SHA-256", () =>
    {
        var zip = MakeZip(("Nag.exe", "new"));
        Equal("1.1", UpdateManifest.Parse(ManifestJson(zip)).Version);
        foreach (string bad in new[] { ManifestJson(zip, url: "https://example.com/Nag.zip"), ManifestJson(zip, url: "http://github.com/geoff-powell/nag/releases/download/x/Nag.zip"),
            ManifestJson(zip, sha: "abc"), ManifestJson(zip, build: 0), "{}", "not json" })
        {
            try { UpdateManifest.Parse(bad); throw new Exception("Accepted: " + bad); } catch (InvalidDataException) { }
        }
    });
    Check("check reports only a newer build", () =>
    {
        var zip = MakeZip(("Nag.exe", "new")); var client = ClientFor(ManifestJson(zip), zip, "check");
        Equal(true, client.CheckAsync(4000100).GetAwaiter().GetResult() is { Build: 4000200 });
        Equal(true, client.CheckAsync(4000200).GetAwaiter().GetResult() is null);
        Equal(true, client.CheckAsync(4000300).GetAwaiter().GetResult() is null);
    });
    Check("download verifies the hash and stages the unpacked update", () =>
    {
        var zip = MakeZip(("Nag.exe", "new"), ("README.md", "readme")); var client = ClientFor(ManifestJson(zip), zip, "stage");
        var manifest = client.CheckAsync(1).GetAwaiter().GetResult()!;
        var staged = client.DownloadAsync(manifest).GetAwaiter().GetResult();
        Equal("new", File.ReadAllText(Path.Combine(staged.Directory, "Nag.exe")));
        Equal(4000200L, StagedUpdate.Find(client.StagingRoot, 4000100)!.Build);
        Equal(true, StagedUpdate.Find(client.StagingRoot, 4000200) is null);
        Equal(false, Directory.Exists(staged.Directory));
    });
    Check("a download that doesn't match its hash is rejected and leaves nothing staged", () =>
    {
        var zip = MakeZip(("Nag.exe", "new")); var tampered = MakeZip(("Nag.exe", "evil"));
        var client = ClientFor(ManifestJson(zip), tampered, "tamper");
        var manifest = client.CheckAsync(1).GetAwaiter().GetResult()!;
        try { client.DownloadAsync(manifest).GetAwaiter().GetResult(); throw new Exception("Tampered zip accepted"); } catch (InvalidDataException) { }
        Equal(true, StagedUpdate.Find(client.StagingRoot, 1) is null);
        Equal(0, Directory.Exists(client.StagingRoot) ? Directory.GetFileSystemEntries(client.StagingRoot).Length : 0);
    });
    Check("an update without Nag.exe or with paths outside its folder is rejected", () =>
    {
        foreach (var zip in new[] { MakeZip(("README.md", "x")), MakeZip(("Nag.exe", "x"), ("../outside.txt", "x")) })
        {
            var client = ClientFor(ManifestJson(zip), zip, "bad-zip-" + Guid.NewGuid().ToString("N"));
            try { client.DownloadAsync(client.CheckAsync(1).GetAwaiter().GetResult()!).GetAwaiter().GetResult(); throw new Exception("Bad zip accepted"); }
            catch (InvalidDataException) { }
        }
        Equal(false, File.Exists(Path.Combine(updateRoot, "outside.txt")));
    });
    Check("install replaces files, keeps the old ones aside, and cleans up later", () =>
    {
        var zip = MakeZip(("Nag.exe", "new"), ("README.md", "readme")); var client = ClientFor(ManifestJson(zip), zip, "install");
        var staged = client.DownloadAsync(client.CheckAsync(1).GetAwaiter().GetResult()!).GetAwaiter().GetResult();
        string app = Path.Combine(updateRoot, "app"); Directory.CreateDirectory(app);
        File.WriteAllText(Path.Combine(app, "Nag.exe"), "old"); File.WriteAllText(Path.Combine(app, "notes.txt"), "mine");
        UpdateInstaller.Install(staged, app);
        Equal("new", File.ReadAllText(Path.Combine(app, "Nag.exe"))); Equal("readme", File.ReadAllText(Path.Combine(app, "README.md")));
        Equal("old", File.ReadAllText(Path.Combine(app, "Nag.exe.old"))); Equal("mine", File.ReadAllText(Path.Combine(app, "notes.txt")));
        Equal(false, Directory.Exists(staged.Directory));
        UpdateInstaller.CleanUp(app);
        Equal(false, File.Exists(Path.Combine(app, "Nag.exe.old"))); Equal(true, File.Exists(Path.Combine(app, "Nag.exe")));
    });
    Check("a failed install restores the previous files", () =>
    {
        var zip = MakeZip(("Nag.exe", "new"), ("data/readme.txt", "x")); var client = ClientFor(ManifestJson(zip), zip, "rollback");
        var staged = client.DownloadAsync(client.CheckAsync(1).GetAwaiter().GetResult()!).GetAwaiter().GetResult();
        string app = Path.Combine(updateRoot, "app-rollback"); Directory.CreateDirectory(app);
        File.WriteAllText(Path.Combine(app, "Nag.exe"), "old");
        File.WriteAllText(Path.Combine(app, "data"), "a file where the update needs a folder");
        try { UpdateInstaller.Install(staged, app); throw new Exception("Install should fail"); } catch (IOException) { }
        Equal("old", File.ReadAllText(Path.Combine(app, "Nag.exe")));
        Equal(false, File.Exists(Path.Combine(app, "Nag.exe.old")));
    });
    Check("settings from before updates existed load with automatic updates on", () =>
    {
        var json = System.Text.Json.JsonSerializer.Serialize(new State(), Store.Json).Replace("\"AutoUpdate\": true", "\"Unused\": 0", StringComparison.Ordinal);
        Equal(true, System.Text.Json.JsonSerializer.Deserialize<State>(json, Store.Json)!.Settings.AutoUpdate);
    });
}
finally { if (Directory.Exists(updateRoot)) Directory.Delete(updateRoot, true); }
Check("shared core conformance fixtures", Conformance.RunAll);
Console.WriteLine($"{passed} checks passed.");

sealed class FakeHandler(Func<string, byte[]> respond) : HttpMessageHandler
{
    protected override Task<HttpResponseMessage> SendAsync(HttpRequestMessage request, CancellationToken cancellationToken) =>
        Task.FromResult(new HttpResponseMessage { Content = new ByteArrayContent(respond(request.RequestUri!.AbsoluteUri)) });
}
