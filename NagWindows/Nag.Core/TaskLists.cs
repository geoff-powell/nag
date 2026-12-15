using System.Globalization;
using System.Text.Json.Serialization;

namespace Nag.Core;

public sealed record TaskItem
{
    [JsonRequired] public Guid Id { get; init; } = Guid.NewGuid();
    [JsonRequired] public string Title { get; set; } = "";
    public DateTimeOffset? CompletedAt { get; set; }
    public DateTimeOffset CreatedAt { get; set; }
    public DateTimeOffset UpdatedAt { get; set; }
    [JsonIgnore] public bool Done => CompletedAt is not null;
}

public sealed record ListTag
{
    // Orange, indigo, blue and green are left out: they mean a nag's state.
    public static readonly string[] Palette = ["red", "pink", "purple", "yellow", "brown", "teal", "gray"];
    [JsonRequired] public Guid Id { get; init; } = Guid.NewGuid();
    [JsonRequired] public string Name { get; set; } = "";
    public string ColorName { get; set; } = "purple";
    public DateTimeOffset UpdatedAt { get; set; }
    [JsonIgnore] public string Color => Palette.Contains(ColorName) ? ColorName : "gray";
}

public sealed record TaskList
{
    [JsonRequired] public Guid Id { get; init; } = Guid.NewGuid();
    [JsonRequired] public string Title { get; set; } = "";
    public List<Guid> TagIds { get; set; } = [];
    // List order. Done items stay until deleted.
    public List<TaskItem> Items { get; set; } = [];
    public bool StopNagWhenDone { get; set; } = true;
    public DateTimeOffset CreatedAt { get; set; }
    public DateTimeOffset UpdatedAt { get; set; }

    [JsonIgnore] public int DoneCount => Items.Count(i => i.Done);
    [JsonIgnore] public int Total => Items.Count;
    // An empty list is not complete.
    [JsonIgnore] public bool IsComplete => Items.Count > 0 && Items.All(i => i.Done);
    [JsonIgnore] public IEnumerable<TaskItem> OpenItems => Items.Where(i => !i.Done);
    [JsonIgnore] public IEnumerable<TaskItem> DoneItems => Items.Where(i => i.Done).OrderByDescending(i => i.CompletedAt);
    [JsonIgnore] public TaskItem? NextOpen => Items.FirstOrDefault(i => !i.Done);
    [JsonIgnore] public string ProgressLabel => $"{DoneCount} / {Total}";
    [JsonIgnore] public string ProgressSentence => NextOpen is { } next ? $"{DoneCount} of {Total} done. Next: {next.Title}" : $"{DoneCount} of {Total} done.";

    public TaskItem? AddItem(string title, DateTimeOffset now)
    {
        title = title.Trim();
        if (title.Length == 0) return null;
        var item = new TaskItem { Title = title, CreatedAt = now, UpdatedAt = now };
        Items.Add(item); UpdatedAt = now;
        return item;
    }
    // Un-ticking puts the item back in Open at its list position.
    public bool SetDone(Guid id, bool done, DateTimeOffset now)
    {
        var item = Items.Find(i => i.Id == id);
        if (item is null || item.Done == done) return false;
        item.CompletedAt = done ? now : null; item.UpdatedAt = now; UpdatedAt = now;
        return true;
    }
    public void DeleteItem(Guid id, DateTimeOffset now)
    {
        if (Items.RemoveAll(i => i.Id == id) > 0) UpdatedAt = now;
    }
    // Moves an open item past `offset` other open items. Done items keep their places.
    public void MoveOpen(Guid id, int offset, DateTimeOffset now)
    {
        var open = OpenItems.ToList();
        int from = open.FindIndex(i => i.Id == id), to = Math.Clamp(from + offset, 0, open.Count - 1);
        if (from < 0 || from == to) return;
        var item = open[from]; open.RemoveAt(from); open.Insert(to, item);
        int next = 0;
        Items = [.. Items.Select(i => i.Done ? i : open[next++])];
        UpdatedAt = now;
    }
    public void SetTags(IEnumerable<Guid> ids, DateTimeOffset now)
    {
        var unique = ids.Distinct().ToList();
        if (unique.SequenceEqual(TagIds)) return;
        TagIds = unique; UpdatedAt = now;
    }
    public void Rename(string title, DateTimeOffset now)
    {
        title = title.Trim();
        if (title.Length == 0 || title == Title) return;
        Title = title; UpdatedAt = now;
    }
    public void Validate()
    {
        if (string.IsNullOrWhiteSpace(Title) || Title.Length > 200 || TagIds is null || Items is null
            || TagIds.Distinct().Count() != TagIds.Count || Items.Select(i => i.Id).Distinct().Count() != Items.Count
            || Items.Any(i => i is null || string.IsNullOrWhiteSpace(i.Title) || i.Title.Length > 500))
            throw new InvalidDataException("Invalid task list.");
    }
}

// Reminds every IntervalMinutes between StartMinute and EndMinute (local, after midnight) on the chosen weekdays.
public sealed record NagWindow
{
    [JsonRequired] public int StartMinute { get; set; } = 9 * 60 + 30;
    [JsonRequired] public int EndMinute { get; set; } = 17 * 60;
    [JsonRequired] public List<DayOfWeek> Weekdays { get; set; } = [DayOfWeek.Monday, DayOfWeek.Tuesday, DayOfWeek.Wednesday, DayOfWeek.Thursday, DayOfWeek.Friday];
    [JsonRequired] public int IntervalMinutes { get; set; } = 30;

    [JsonIgnore] public int Duration => (EndMinute - StartMinute + 1440) % 1440;
    [JsonIgnore] public int RemindersPerDay => Duration / IntervalMinutes + 1;
    [JsonIgnore] public int LastMinute => (StartMinute + Duration / IntervalMinutes * IntervalMinutes) % 1440;

    // An instance crossing midnight belongs to the weekday it starts on. The end minute is inclusive,
    // so a fire polled a few seconds into it still counts.
    public (DateTime Start, DateTime End)? InstanceAt(DateTime local)
    {
        for (int back = 0; back <= 1; back++)
        {
            var day = local.Date.AddDays(-back);
            if (!Weekdays.Contains(day.DayOfWeek)) continue;
            var start = day.AddMinutes(StartMinute); var end = start.AddMinutes(Duration);
            if (local >= start && local < end.AddMinutes(1)) return (start, end);
        }
        return null;
    }
    public DateTime NextStartAfter(DateTime local)
    {
        for (int day = 0; day <= 7; day++)
        {
            var start = local.Date.AddDays(day).AddMinutes(StartMinute);
            if (start > local && Weekdays.Contains(start.DayOfWeek)) return start;
        }
        throw new InvalidOperationException("The window has no days.");
    }
    public DateTime CurrentOrNextStart(DateTime local) => InstanceAt(local)?.Start ?? NextStartAfter(local);

    static readonly DayOfWeek[] Week = [DayOfWeek.Monday, DayOfWeek.Tuesday, DayOfWeek.Wednesday, DayOfWeek.Thursday, DayOfWeek.Friday, DayOfWeek.Saturday, DayOfWeek.Sunday];
    public static string Time(int minute) => DateTime.MinValue.AddMinutes(minute).ToString("h:mm tt", CultureInfo.InvariantCulture);
    public string Days()
    {
        var days = Week.Where(Weekdays.Contains).ToList();
        if (days.Count == 7) return "Every day";
        if (days.Count == 5 && !days.Contains(DayOfWeek.Saturday) && !days.Contains(DayOfWeek.Sunday)) return "Every weekday";
        if (days.Count == 2 && days.Contains(DayOfWeek.Saturday) && days.Contains(DayOfWeek.Sunday)) return "Every weekend";
        if (days.Count == 1) return "Every " + days[0];
        return "Every " + string.Join(", ", days.Select(d => d.ToString()[..3]));
    }
    // "Every weekday, 9:30 AM–5:00 PM, every 30 minutes"
    public string Describe() => $"{Days()}, {Time(StartMinute)}–{Time(EndMinute)}, every {IntervalMinutes} minutes";
    public string Summary() => Describe() + (RemindersPerDay == 1 ? ". 1 reminder a day."
        : $". {RemindersPerDay} reminders a day, last one at {Time(LastMinute)}.");
    public void Validate()
    {
        if (StartMinute is < 0 or > 1439 || EndMinute is < 0 or > 1439 || StartMinute == EndMinute || IntervalMinutes is < 5 or > 240
            || Weekdays is null || Weekdays.Count == 0 || Weekdays.Distinct().Count() != Weekdays.Count || !Weekdays.All(Enum.IsDefined))
            throw new InvalidDataException("Invalid time window.");
    }
}

public static class ListRules
{
    public static TaskList? ListFor(this State state, Reminder reminder) =>
        reminder.ListId is { } id ? state.Lists.Find(l => l.Id == id) : null;
    public static Reminder? ReminderFor(this State state, Guid listId) => state.Reminders.Find(r => r.ListId == listId);
    public static IEnumerable<TaskList> ListsTagged(this State state, Guid? tagId) =>
        tagId is { } id ? state.Lists.Where(l => l.TagIds.Contains(id)) : state.Lists;

    // A finished list with "Stop when list is done" keeps its nag quiet until something is open again.
    public static bool Suppressed(this State state, Reminder reminder) =>
        state.ListFor(reminder) is { StopNagWhenDone: true, IsComplete: true };
    // Due for locks, the panel and the count.
    public static IEnumerable<Reminder> Nagging(this State state, DateTimeOffset now) =>
        state.Reminders.Where(r => r.Outstanding(now) && !state.Suppressed(r));
    public static IEnumerable<Reminder> ToNotify(this State state, DateTimeOffset now) =>
        state.Reminders.Where(r => !state.Suppressed(r) && r.ShouldNotify(now, state.Settings));

    // "1 of 5 done. Next: Clean gutters", then the escalating line once the nag has waited a while.
    public static string NotificationBody(this State state, Reminder reminder, DateTimeOffset now)
    {
        if (state.ListFor(reminder) is not { } list) return reminder.Message(now);
        return reminder.Waited(now).TotalMinutes >= 15 ? list.ProgressSentence + "\n" + reminder.Message(now) : list.ProgressSentence;
    }

    // A nag links to at most one list and a list has at most one nag. Null unlinks.
    public static void Link(this State state, Guid reminderId, Guid? listId)
    {
        if (listId is { } id) foreach (var other in state.Reminders.Where(r => r.ListId == id && r.Id != reminderId)) other.ListId = null;
        if (state.Reminders.Find(r => r.Id == reminderId) is { } reminder) reminder.ListId = listId;
    }
    public static void UnlinkList(this State state, Guid listId)
    {
        foreach (var reminder in state.Reminders.Where(r => r.ListId == listId)) reminder.ListId = null;
    }
    // The nag stays.
    public static void DeleteList(this State state, Guid listId)
    {
        state.Lists.RemoveAll(l => l.Id == listId); state.UnlinkList(listId);
    }
    // The lists stay.
    public static void DeleteTag(this State state, Guid tagId, DateTimeOffset now)
    {
        state.Tags.RemoveAll(t => t.Id == tagId);
        foreach (var list in state.Lists.Where(l => l.TagIds.Contains(tagId))) list.SetTags(list.TagIds.Where(t => t != tagId), now);
    }
    // Ticking a task off marks the linked nag started.
    public static void SetItemDone(this State state, Guid listId, Guid itemId, bool done, DateTimeOffset now)
    {
        var list = state.Lists.Single(l => l.Id == listId);
        if (list.SetDone(itemId, done, now) && done) state.ReminderFor(listId)?.Start(now);
    }
    public static void TickNext(this State state, Guid listId, DateTimeOffset now)
    {
        if (state.Lists.Find(l => l.Id == listId)?.NextOpen is { } next) state.SetItemDone(listId, next.Id, true, now);
    }
}
