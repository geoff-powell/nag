using System.Diagnostics;
using System.Runtime.InteropServices;
using Microsoft.Win32;
using Nag.Core;

namespace Nag.Windows;

public sealed class MainWindow : Form
{
    internal static readonly Color Ink = Color.FromArgb(39, 42, 38);
    internal static readonly Color Accent = Color.FromArgb(190, 78, 33);
    internal static readonly Color Paper = Color.FromArgb(249, 248, 244);
    private readonly Store store;
    private State state;
    private readonly bool demo;
    private readonly NotifyIcon tray;
    private readonly System.Windows.Forms.Timer timer = new() { Interval = 2000 };
    private readonly FlowLayoutPanel body = new() { Dock = DockStyle.Fill, FlowDirection = FlowDirection.TopDown, WrapContents = false, AutoScroll = true, Padding = new(28, 12, 24, 24) };
    private readonly Label subtitle = new() { AutoSize = true, ForeColor = Color.DimGray };
    private readonly Label feedback = new() { Dock = DockStyle.Bottom, Height = 34, Padding = new(20, 6, 0, 0), ForeColor = Accent };
    private readonly Dictionary<string, Button> navigation = [];
    private string page = "Nags", filter = "All", signature = "";
    private Guid? tagFilter, openList, balloonList;
    private bool focusAddTask;
    private bool exiting;
    private ReminderPanel? nagPanel;
    private readonly UpdateService updates;
    private readonly ToolStripMenuItem restartItem;
    private System.Windows.Forms.Label? updateStatus;
    private Button? updateCheck, updateRestart;
    private DateTimeOffset lastBlockNotice;
    [System.ComponentModel.DesignerSerializationVisibility(System.ComponentModel.DesignerSerializationVisibility.Hidden)]
    internal bool StartInTray { get; set; }

    public MainWindow(Store store, State state, bool demo)
    {
        this.store = store; this.state = state; this.demo = demo;
        Text = demo ? "Nag · Demo" : "Nag";
        Size = new(1080, 760); MinimumSize = new(640, 520);
        StartPosition = FormStartPosition.CenterScreen;
        BackColor = Paper; ForeColor = Ink; Font = new("Segoe UI", 10);
        Icon = SystemIcons.Information;
        var sidebar = new Panel { Dock = DockStyle.Left, Width = 174, BackColor = Color.FromArgb(239, 238, 231), Padding = new(18, 28, 18, 16) };
        var brand = Label("nag", 32, true); brand.Location = new(20, 24); sidebar.Controls.Add(brand);
        var tagline = Label("A little persistence.", 9); tagline.Location = new(22, 87); sidebar.Controls.Add(tagline);
        int y = 145;
        foreach (string name in new[] { "Nags", "Lists", "Locks", "Settings" })
        {
            var button = Button(name, () => { page = name; Render(); });
            button.SetBounds(16, y, 142, 44); sidebar.Controls.Add(button); navigation[name] = button; y += 54;
        }
        var local = new System.Windows.Forms.Label { Text = "WINDOWS\nStored on this device", Dock = DockStyle.Bottom, Height = 55, ForeColor = Color.DimGray, Font = new("Segoe UI", 9) };
        sidebar.Controls.Add(local);
        var content = new Panel { Dock = DockStyle.Fill };
        var heading = new Panel { Dock = DockStyle.Top, Height = 130, Padding = new(28, 26, 28, 10) };
        var title = Label("One small step.", 23, true); title.Location = new(28, 25);
        subtitle.Location = new(30, 81); heading.Controls.Add(title); heading.Controls.Add(subtitle);
        content.Controls.Add(body); content.Controls.Add(heading); content.Controls.Add(feedback);
        Controls.Add(content); Controls.Add(sidebar);
        body.SizeChanged += (_, _) => LayoutBody();
        var menu = new ContextMenuStrip();
        menu.Items.Add("Open Nag", null, (_, _) => Open());
        menu.Items.Add("Add a nag", null, (_, _) => { Open(); Edit(null); });
        restartItem = new ToolStripMenuItem("Restart to update", null, (_, _) => RestartToUpdate()) { Visible = false };
        menu.Items.Add(restartItem);
        menu.Items.Add("Quit Nag", null, (_, _) => Quit());
        tray = new NotifyIcon { Icon = Icon, Text = "Nag · A little persistence", Visible = true, ContextMenuStrip = menu };
        tray.DoubleClick += (_, _) => Open();
        tray.BalloonTipClicked += (_, _) => { if (balloonList is { } id && this.state.Lists.Any(l => l.Id == id)) OpenList(id); else Open(); };
        FormClosing += (_, e) =>
        {
            if (!exiting && e.CloseReason == CloseReason.UserClosing)
            {
                e.Cancel = true; Hide();
                tray.ShowBalloonTip(3000, "Nag is still here", "Reminders and locks continue in the notification area. Use Quit Nag to exit.", ToolTipIcon.Info);
            }
        };
        Shown += (_, _) => { if (StartInTray) Hide(); };
        updates = new UpdateService(Path.GetDirectoryName(store.FilePath)!, !demo && Environment.GetEnvironmentVariable("NAG_WINDOWS_HOME") is null,
            () => this.state.Settings.AutoUpdate);
        updates.Changed += UpdatesChanged;
        timer.Tick += (_, _) => Tick(); timer.Start(); Render();
        updates.Start();
    }

    internal static System.Windows.Forms.Label Label(string text, float size = 10, bool bold = false) => new()
    { Text = text, AutoSize = true, Font = new("Segoe UI", size, bold ? FontStyle.Bold : FontStyle.Regular), ForeColor = Ink };
    internal static Button Button(string text, Action click, bool primary = false)
    {
        var button = new Button { Text = text, AutoSize = true, MinimumSize = new(90, 36), Padding = new(10, 4, 10, 4),
            FlatStyle = FlatStyle.Flat, BackColor = primary ? Accent : Color.White, ForeColor = primary ? Color.White : Ink,
            Cursor = Cursors.Hand, Margin = new(0, 0, 8, 8) };
        button.FlatAppearance.BorderColor = primary ? Accent : Color.FromArgb(213, 213, 203);
        button.Click += (_, _) => click(); return button;
    }
    private void Open() { Show(); WindowState = FormWindowState.Normal; Activate(); }
    private bool Change(Action<State> change)
    {
        try { state = store.Change(state, change); feedback.Text = "Saved on this device."; Render(); return true; }
        catch (Exception ex) { MessageBox.Show(this, "The change was not saved.\n\n" + ex.Message, "Nag", MessageBoxButtons.OK, MessageBoxIcon.Error); return false; }
    }
    // Timer-driven bookkeeping: no re-render, no "Saved" feedback, no modal dialog.
    private bool Persist(Action<State> change)
    {
        try { state = store.Change(state, change); return true; }
        catch (Exception ex) { feedback.Text = "Could not save reminder bookkeeping: " + ex.Message; return false; }
    }
    private void RefreshSubtitle()
    {
        int due = state.Nagging(DateTimeOffset.UtcNow).Count();
        subtitle.Text = $"{due} waiting for you · Small steps count. " + (demo ? "Demo · App enforcement disabled" : "");
    }
    private void Render()
    {
        body.SuspendLayout();
        foreach (Control control in body.Controls.Cast<Control>().ToArray()) control.Dispose();
        body.Controls.Clear();
        foreach (var (name, button) in navigation) button.BackColor = page == name || page == "List" && name == "Lists" ? Color.FromArgb(225, 219, 203) : Color.Transparent;
        RefreshSubtitle();
        if (page == "Nags") RenderNags(); else if (page == "Lists") RenderLists(); else if (page == "List") RenderList();
        else if (page == "Locks") RenderLocks(); else RenderSettings();
        LayoutBody();
        body.ResumeLayout();
        signature = StateSignature();
        UpdatePanel();
        if (focusAddTask) { focusAddTask = false; Descendants(body).OfType<TextBox>().FirstOrDefault(t => t.AccessibleName == "New task")?.Focus(); }
    }
    private static IEnumerable<Control> Descendants(Control root) =>
        root.Controls.Cast<Control>().SelectMany(c => Descendants(c).Prepend(c));
    private void LayoutBody()
    {
        int width = Math.Max(260, body.ClientSize.Width - 64);
        subtitle.MaximumSize = new(Math.Max(200, width + 8), 0);
        foreach (Control control in body.Controls)
        {
            control.MaximumSize = new(width, 0);
            control.Width = width;
            if (control is FlowLayoutPanel panel)
            {
                int inner = Math.Max(200, width - panel.Padding.Horizontal - 4);
                foreach (Control child in panel.Controls)
                    if (child is System.Windows.Forms.Label or FlowLayoutPanel)
                        child.MaximumSize = new(inner, 0);
            }
        }
    }
    private FlowLayoutPanel Row() => new() { AutoSize = true, FlowDirection = FlowDirection.LeftToRight, WrapContents = true, Margin = new(0, 0, 0, 10) };
    private void RenderNags()
    {
        var actions = Row(); actions.Controls.Add(Button("+ Add a nag", () => Edit(null), true));
        foreach (string name in new[] { "Open", "Due", "Done", "All" })
        {
            var b = Button(name, () => { filter = name; Render(); });
            if (filter == name) b.BackColor = Color.FromArgb(239, 230, 208);
            actions.Controls.Add(b);
        }
        body.Controls.Add(actions);
        var now = DateTimeOffset.UtcNow;
        var reminders = state.Reminders.Where(n => filter switch { "Open" => !n.Finished && !n.Archived, "Due" => n.Outstanding(now) && !state.Suppressed(n), "Done" => n.Finished && !n.Archived, _ => true })
            .OrderBy(n => n.Archived).ThenBy(n => n.Finished).ThenBy(n => n.Due).ToList();
        if (reminders.Count == 0) AddText("A little breathing room.", "Add something you want to follow through on. Nag will keep it in sight until it's done.");
        string? section = null;
        foreach (var reminder in reminders)
        {
            string name = Section(reminder, now);
            if (name != section)
            {
                section = name;
                var heading = Label(name.ToUpperInvariant(), 9, true); heading.ForeColor = Accent; heading.Margin = new(0, 8, 0, 8); body.Controls.Add(heading);
            }
            var card = new FlowLayoutPanel { AutoSize = true, FlowDirection = FlowDirection.TopDown, WrapContents = false,
                BackColor = Color.White, Padding = new(18), Margin = new(0, 0, 0, 12), BorderStyle = BorderStyle.FixedSingle };
            var list = state.ListFor(reminder);
            string progress = list is null ? "" : $"  ·  ☑️ {list.DoneCount}/{list.Total}" + (state.Suppressed(reminder) ? " · list done, quiet" : "");
            var status = Label($"{reminder.Status(now).ToUpperInvariant()}  ·  {When(reminder)}{progress}", 9);
            status.ForeColor = reminder.Outstanding(now) && !state.Suppressed(reminder) ? Accent : Color.DimGray; card.Controls.Add(status);
            var title = Label(reminder.Title, 16, true); title.MaximumSize = new(460, 0); title.Margin = new(0, 8, 0, 8); card.Controls.Add(title);
            if (reminder.Notes.Length > 0)
            {
                var notes = Label(reminder.Notes); notes.MaximumSize = new(460, 0); notes.Margin = new(0, 0, 0, 10); card.Controls.Add(notes);
            }
            if (reminder.Snoozed(now)) card.Controls.Add(Label($"Quiet until {reminder.SnoozedUntil?.ToLocalTime():t}", 9));
            var controls = Row();
            if (!reminder.Archived && !reminder.Finished)
            {
                var done = Button("Mark done", () => Complete(reminder.Id), true);
                done.Enabled = reminder.CanComplete(now); controls.Controls.Add(done);
                var snooze = Button($"Snooze {reminder.SnoozeMinutes}m ({Math.Max(0, reminder.MaxSnoozes - reminder.SnoozeCount)} left)", () => Snooze(reminder.Id));
                snooze.Enabled = reminder.Outstanding(now) && !reminder.Snoozed(now) && reminder.SnoozeCount < reminder.MaxSnoozes;
                controls.Controls.Add(snooze);
            }
            else if (!reminder.Archived) controls.Controls.Add(Button("Reopen", () => Change(s => { var n = s.Reminders.Single(n => n.Id == reminder.Id); n.Finished = false; n.Due = DateTime.Now; })));
            controls.Controls.Add(Button(reminder.Archived ? "Restore" : "Archive", () =>
            {
                filter = "All";
                Change(s => s.Reminders.Single(n => n.Id == reminder.Id).Archived = !reminder.Archived);
            }));
            if (list is not null) controls.Controls.Add(Button("Open list", () => OpenList(list.Id)));
            controls.Controls.Add(Button("Edit", () => Edit(reminder)));
            controls.Controls.Add(Button("Delete", () =>
            {
                if (MessageBox.Show(this, $"Delete “{reminder.Title}”?", "Nag", MessageBoxButtons.YesNo, MessageBoxIcon.Question) == DialogResult.Yes)
                    Change(s => s.Reminders.RemoveAll(n => n.Id == reminder.Id));
            }));
            card.Controls.Add(controls); body.Controls.Add(card);
        }
    }
    private static string Section(Reminder reminder, DateTimeOffset now) =>
        reminder.Archived ? "Archived" : reminder.Finished ? "Done" : reminder.Outstanding(now) ? "Now" : reminder.Future(now) ? "Future" : "Coming up";
    private void AddText(string title, string description)
    {
        body.Controls.Add(Label(title, 18, true));
        var label = Label(description); label.MaximumSize = new(500, 0); label.Margin = new(0, 10, 0, 24); body.Controls.Add(label);
    }
    private void Edit(Reminder? reminder)
    {
        using var editor = new ReminderEditor(reminder, state.Lists);
        if (editor.ShowDialog(this) != DialogResult.OK) return;
        Change(s =>
        {
            var updated = editor.Result!;
            Guid? listId = s.Lists.Any(l => l.Id == editor.ListId) ? editor.ListId : null;
            if (reminder is null) { s.Reminders.Add(updated with { ListId = null }); s.Link(updated.Id, listId); return; }
            var current = s.Reminders.Find(n => n.Id == updated.Id);
            if (current is null) return; // deleted while the editor was open
            s.Link(current.Id, listId);
            current.Title = updated.Title; current.Notes = updated.Notes; current.Due = updated.Due; current.Repeat = updated.Repeat; current.Window = updated.Window;
            current.IntervalMinutes = updated.IntervalMinutes; current.Escalation = updated.Escalation;
            current.SnoozeMinutes = updated.SnoozeMinutes; current.MaxSnoozes = updated.MaxSnoozes;
            if (editor.ScheduleChanged)
            { current.SnoozeCount = 0; current.SnoozedUntil = null; current.LastNotified = null; current.StartedAt = null; current.Finished = false; }
        });
    }
    internal static string When(Reminder reminder) => reminder.Window?.Describe()
        ?? (reminder.Repeat == Repeat.Once ? $"{reminder.Due:g}" : $"{reminder.Repeat} · {reminder.Due:t}");
    internal void Complete(Guid id) => Change(s => s.Reminders.Single(n => n.Id == id).Complete(DateTimeOffset.UtcNow));
    internal void Snooze(Guid id) => Change(s => s.Reminders.Single(n => n.Id == id).Snooze(DateTimeOffset.UtcNow));

    internal void OpenList(Guid id) { Open(); openList = id; page = "List"; Render(); }
    internal void TickNext(Guid listId) => Change(s => s.TickNext(listId, DateTimeOffset.UtcNow));
    internal static Color TagColor(ListTag tag) => tag.Color switch
    {
        "red" => Color.FromArgb(192, 57, 43), "pink" => Color.FromArgb(196, 69, 130), "purple" => Color.FromArgb(128, 78, 170),
        "yellow" => Color.FromArgb(166, 128, 0), "brown" => Color.FromArgb(138, 94, 60), "teal" => Color.FromArgb(0, 128, 128), _ => Color.Gray
    };
    private FlowLayoutPanel TagRow(TaskList list)
    {
        var row = Row(); row.Margin = new(0, 4, 0, 4);
        foreach (var tag in list.TagIds.Select(id => state.Tags.Find(t => t.Id == id)).OfType<ListTag>())
        {
            var label = Label($"[{tag.Name}]", 9, true); label.ForeColor = TagColor(tag); row.Controls.Add(label);
        }
        return row;
    }
    private static Button Small(Button button, string accessibleName)
    {
        button.MinimumSize = new(36, 32); button.AccessibleName = accessibleName; return button;
    }
    private void RenderLists()
    {
        var actions = Row(); actions.Controls.Add(Button("+ New list", () => EditList(null), true)); body.Controls.Add(actions);
        if (state.Tags.Count > 0)
        {
            var chips = Row();
            var all = Button("All", () => { tagFilter = null; Render(); }); if (tagFilter is null) all.BackColor = Color.FromArgb(239, 230, 208); chips.Controls.Add(all);
            foreach (var tag in state.Tags.OrderBy(t => t.Name, StringComparer.CurrentCultureIgnoreCase))
            {
                var chip = Button(tag.Name, () => { tagFilter = tag.Id; Render(); }); chip.ForeColor = TagColor(tag);
                if (tagFilter == tag.Id) chip.BackColor = Color.FromArgb(239, 230, 208);
                chips.Controls.Add(chip);
            }
            body.Controls.Add(chips);
        }
        if (tagFilter is { } filterId && state.Tags.All(t => t.Id != filterId)) tagFilter = null;
        var lists = state.ListsTagged(tagFilter).ToList();
        if (lists.Count == 0) AddText("No lists yet.", "Make a list for things you work through over a few days. Link a nag and it will bring you back to it.");
        foreach (var list in lists)
        {
            var card = new FlowLayoutPanel { AutoSize = true, FlowDirection = FlowDirection.TopDown, WrapContents = false,
                BackColor = Color.White, Padding = new(18), Margin = new(0, 0, 0, 12), BorderStyle = BorderStyle.FixedSingle };
            var title = Label($"{list.Title}    {list.ProgressLabel}", 15, true); title.Margin = new(0, 0, 0, 8); card.Controls.Add(title);
            card.Controls.Add(new ProgressBar { Maximum = Math.Max(1, list.Total), Value = list.DoneCount, Size = new(300, 8), AccessibleName = $"{list.Title} progress" });
            if (list.TagIds.Count > 0) card.Controls.Add(TagRow(list));
            var reminder = state.ReminderFor(list.Id);
            card.Controls.Add(Label(reminder is null ? "No reminder" : "🔔 " + When(reminder), 9));
            var controls = Row(); controls.Margin = new(0, 10, 0, 0);
            controls.Controls.Add(Button("Open list", () => OpenList(list.Id), true));
            controls.Controls.Add(Button("Edit list", () => EditList(list)));
            controls.Controls.Add(Button("Delete list", () =>
            {
                if (MessageBox.Show(this, $"Delete “{list.Title}”? Its nag stays.", "Nag", MessageBoxButtons.YesNo, MessageBoxIcon.Question) == DialogResult.Yes)
                    Change(s => s.DeleteList(list.Id));
            }));
            card.Controls.Add(controls); body.Controls.Add(card);
        }
    }
    private void RenderList()
    {
        var list = state.Lists.Find(l => l.Id == openList);
        if (list is null) { page = "Lists"; RenderLists(); return; }
        var now = DateTimeOffset.UtcNow;
        var top = Row(); top.Controls.Add(Button("‹ Lists", () => { page = "Lists"; Render(); })); top.Controls.Add(Button("Edit list", () => EditList(list)));
        body.Controls.Add(top);
        body.Controls.Add(Label(list.Title, 18, true));
        if (list.TagIds.Count > 0) body.Controls.Add(TagRow(list));
        var reminderCard = new FlowLayoutPanel { AutoSize = true, FlowDirection = FlowDirection.TopDown, WrapContents = false, BackColor = Color.White, Padding = new(14), Margin = new(0, 10, 0, 10) };
        if (state.ReminderFor(list.Id) is { } reminder)
        {
            reminderCard.Controls.Add(Label("🔔 Nags you: " + When(reminder), 10, true));
            reminderCard.Controls.Add(Label(state.Suppressed(reminder) ? "Quiet while the list is done." : $"Next: {reminder.Due:g}", 9));
            var buttons = Row(); buttons.Margin = new(0, 8, 0, 0);
            buttons.Controls.Add(Button("Edit nag", () => Edit(reminder)));
            buttons.Controls.Add(Button("Unlink nag", () => Change(s => s.UnlinkList(list.Id))));
            reminderCard.Controls.Add(buttons);
        }
        else
        {
            reminderCard.Controls.Add(Label("No reminder", 10, true));
            reminderCard.Controls.Add(Button("Add a reminder", () => EditList(list)));
        }
        body.Controls.Add(reminderCard);
        var open = list.OpenItems.ToList();
        var openHeading = Label($"OPEN ({open.Count})", 9, true); openHeading.ForeColor = Accent; openHeading.Margin = new(0, 8, 0, 8); body.Controls.Add(openHeading);
        foreach (var item in open)
        {
            var row = Row(); row.Margin = new(0, 0, 0, 2);
            row.Controls.Add(Small(Button("○", () => Change(s => s.SetItemDone(list.Id, item.Id, true, DateTimeOffset.UtcNow))), "Complete " + item.Title));
            var title = Label(item.Title, 11); title.Margin = new(4, 8, 12, 0); row.Controls.Add(title);
            row.Controls.Add(Small(Button("↑", () => Change(s => s.Lists.Single(l => l.Id == list.Id).MoveOpen(item.Id, -1, DateTimeOffset.UtcNow))), "Move up " + item.Title));
            row.Controls.Add(Small(Button("↓", () => Change(s => s.Lists.Single(l => l.Id == list.Id).MoveOpen(item.Id, 1, DateTimeOffset.UtcNow))), "Move down " + item.Title));
            row.Controls.Add(Small(Button("✕", () => Change(s => s.Lists.Single(l => l.Id == list.Id).DeleteItem(item.Id, DateTimeOffset.UtcNow))), "Delete " + item.Title));
            body.Controls.Add(row);
        }
        var add = Row(); add.Margin = new(0, 6, 0, 10);
        var text = new TextBox { Width = 300, MaxLength = 500, AccessibleName = "New task", PlaceholderText = "Add a task" };
        void AddTask()
        {
            if (string.IsNullOrWhiteSpace(text.Text)) return;
            string title = text.Text;
            focusAddTask = true;
            if (!Change(s => s.Lists.Single(l => l.Id == list.Id).AddItem(title, DateTimeOffset.UtcNow))) focusAddTask = false;
        }
        text.KeyDown += (_, e) => { if (e.KeyCode == Keys.Enter) { e.SuppressKeyPress = true; AddTask(); } };
        add.Controls.Add(text); add.Controls.Add(Button("+ Add task", AddTask)); body.Controls.Add(add);
        var done = list.DoneItems.ToList();
        var doneHeading = Label($"DONE ({done.Count}) · NEWEST FIRST", 9, true); doneHeading.ForeColor = Color.DimGray; doneHeading.Margin = new(0, 8, 0, 8); body.Controls.Add(doneHeading);
        foreach (var item in done)
        {
            var row = Row(); row.Margin = new(0, 0, 0, 2);
            row.Controls.Add(Small(Button("●", () => Change(s => s.SetItemDone(list.Id, item.Id, false, DateTimeOffset.UtcNow))), "Reopen " + item.Title));
            var title = Label(item.Title, 11); title.ForeColor = Color.DimGray; title.Margin = new(4, 8, 12, 0); row.Controls.Add(title);
            var when = Label(Completed(item.CompletedAt!.Value.LocalDateTime, now.LocalDateTime), 9); when.ForeColor = Color.DimGray; when.Margin = new(0, 10, 12, 0); row.Controls.Add(when);
            row.Controls.Add(Small(Button("✕", () => Change(s => s.Lists.Single(l => l.Id == list.Id).DeleteItem(item.Id, DateTimeOffset.UtcNow))), "Delete " + item.Title));
            body.Controls.Add(row);
        }
    }
    private static string Completed(DateTime when, DateTime now) =>
        when.Date == now.Date ? "Today" : when.Date == now.Date.AddDays(-1) ? "Yesterday" : (now - when).TotalDays < 7 ? when.ToString("ddd") : when.ToString("MMM d");
    private void EditList(TaskList? list)
    {
        using var editor = new ListEditor(list, state.Tags, state.Reminders.Where(r => !r.Archived).ToList(), list is null ? null : state.ReminderFor(list.Id));
        if (editor.ShowDialog(this) != DialogResult.OK) return;
        Guid id = list?.Id ?? Guid.NewGuid();
        bool saved = Change(s =>
        {
            var now = DateTimeOffset.UtcNow;
            var tagIds = editor.TagIds.Where(t => s.Tags.Any(tag => tag.Id == t)).ToList();
            foreach (string name in editor.NewTags)
            {
                var tag = s.Tags.Find(t => string.Equals(t.Name, name, StringComparison.CurrentCultureIgnoreCase));
                if (tag is null) { tag = new() { Name = name, ColorName = ListTag.Palette[s.Tags.Count % ListTag.Palette.Length], UpdatedAt = now }; s.Tags.Add(tag); }
                tagIds.Add(tag.Id);
            }
            var target = s.Lists.Find(l => l.Id == id);
            if (target is null)
            {
                if (list is not null) return; // deleted while the editor was open
                target = new() { Id = id, Title = editor.ListTitle, CreatedAt = now, UpdatedAt = now }; s.Lists.Add(target);
            }
            target.Rename(editor.ListTitle, now); target.SetTags(tagIds, now);
            if (target.StopNagWhenDone != editor.StopWhenDone) { target.StopNagWhenDone = editor.StopWhenDone; target.UpdatedAt = now; }
            if (editor.NewReminder is { } reminder) { s.Reminders.Add(reminder with { Title = target.Title, ListId = null }); s.Link(reminder.Id, id); }
            else if (editor.LinkReminder is { } existing && s.Reminders.Any(r => r.Id == existing)) s.Link(existing, id);
            else s.UnlinkList(id);
        });
        if (saved && list is null) OpenList(id);
    }

    private void RenderLocks()
    {
        AddText("Protect your attention.", "Selected apps are minimized when you open them during a lock. Snoozing a nag keeps its lock active. Nag must remain running.");
        body.Controls.Add(Button("+ Create app lock", () =>
        {
            using var editor = new LockEditor();
            if (editor.ShowDialog(this) == DialogResult.OK) Change(s => s.Locks.Add(editor.Result!));
        }, true));
        foreach (var appLock in state.Locks)
        {
            var row = new FlowLayoutPanel { AutoSize = true, FlowDirection = FlowDirection.TopDown, WrapContents = false, Padding = new(16), BackColor = Color.White, Margin = new(0, 10, 0, 10) };
            row.Controls.Add(Label(appLock.Name, 16, true));
            row.Controls.Add(Label(appLock.Active(DateTimeOffset.UtcNow, state.Nagging(DateTimeOffset.UtcNow)) ? "ACTIVE" : appLock.Enabled ? "Waiting / temporarily unlocked" : "Off", 9));
            foreach (string exe in appLock.Executables) row.Controls.Add(Label(Path.GetFileName(exe), 9));
            row.Controls.Add(Label(appLock.WhileDue ? "Until all due nags are done" : $"Timer ends {appLock.Until?.ToLocalTime():g}", 9));
            var actions = Row();
            actions.Controls.Add(Button(appLock.Enabled ? "Turn off" : "Turn on", () => Change(s =>
            {
                var item = s.Locks.Single(l => l.Id == appLock.Id);
                if (!item.Enabled && !item.WhileDue && item.Until <= DateTimeOffset.UtcNow)
                    throw new InvalidOperationException("This timer has ended. Create a new timed lock.");
                item.Enabled = !item.Enabled;
            })));
            actions.Controls.Add(Button("Emergency unlock · 5m", () => Change(s => s.Locks.Single(l => l.Id == appLock.Id).EmergencyUntil = DateTimeOffset.UtcNow.AddMinutes(5))));
            actions.Controls.Add(Button("Delete", () => Change(s => s.Locks.RemoveAll(l => l.Id == appLock.Id))));
            row.Controls.Add(actions); body.Controls.Add(row);
        }
    }
    private void RenderSettings()
    {
        AddText("Keep Nag close.", "Closing the window keeps reminders running in the notification area. Quitting Nag stops reminders and app locks. Notifications may be silenced by Windows Do not disturb.");
        var quiet = new CheckBox { Text = "Quiet hours", Checked = state.Settings.QuietEnabled, AutoSize = true };
        var start = new NumericUpDown { Minimum = 0, Maximum = 23, Value = state.Settings.QuietStartHour, Width = 80, AccessibleName = "Quiet hours start" };
        var end = new NumericUpDown { Minimum = 0, Maximum = 23, Value = state.Settings.QuietEndHour, Width = 80, AccessibleName = "Quiet hours end" };
        body.Controls.Add(quiet); var row = Row(); row.Controls.Add(Label("From hour (24h)")); row.Controls.Add(start); row.Controls.Add(Label("to")); row.Controls.Add(end); body.Controls.Add(row);
        body.Controls.Add(Button("Save quiet hours", () => Change(s => { s.Settings.QuietEnabled = quiet.Checked; s.Settings.QuietStartHour = (int)start.Value; s.Settings.QuietEndHour = (int)end.Value; })));
        RenderTags();
        RenderUpdates();
        body.Controls.Add(Button("Enable open at login", () => SetLogin(true)));
        body.Controls.Add(Button("Disable open at login", () => SetLogin(false)));
        AddText("Your data stays here.", store.FilePath + "\nWindows storage is independent of the Apple apps. iCloud, NFC, Screen Time and step-count unlocks are not available in this version.");
        body.Controls.Add(Button("Quit Nag", Quit));
    }
    private static ComboBox Colors(string selected, string accessibleName)
    {
        var box = new ComboBox { DropDownStyle = ComboBoxStyle.DropDownList, Width = 100, AccessibleName = accessibleName };
        box.Items.AddRange(ListTag.Palette); box.SelectedItem = ListTag.Palette.Contains(selected) ? selected : "gray"; return box;
    }
    private void RenderTags()
    {
        body.Controls.Add(Label("Tags", 14, true));
        var help = Label("Tags group lists. Deleting a tag removes it from lists but keeps the lists.", 9); help.Margin = new(0, 4, 0, 8); body.Controls.Add(help);
        foreach (var tag in state.Tags.OrderBy(t => t.Name, StringComparer.CurrentCultureIgnoreCase))
        {
            var row = Row();
            var swatch = Label("●", 12); swatch.ForeColor = TagColor(tag); swatch.Margin = new(0, 6, 4, 0); row.Controls.Add(swatch);
            var name = new TextBox { Text = tag.Name, Width = 160, MaxLength = 50, AccessibleName = "Tag name " + tag.Name };
            var color = Colors(tag.Color, "Tag color " + tag.Name);
            int count = state.Lists.Count(l => l.TagIds.Contains(tag.Id));
            var lists = Label(count == 1 ? "1 list" : $"{count} lists", 9); lists.Margin = new(4, 8, 8, 0);
            row.Controls.Add(name); row.Controls.Add(color); row.Controls.Add(lists);
            row.Controls.Add(Button("Save tag", () =>
            {
                if (string.IsNullOrWhiteSpace(name.Text)) { feedback.Text = "Give the tag a name."; return; }
                Change(s => { var t = s.Tags.Single(t => t.Id == tag.Id); t.Name = name.Text.Trim(); t.ColorName = (string)color.SelectedItem!; t.UpdatedAt = DateTimeOffset.UtcNow; });
            }));
            row.Controls.Add(Button("Delete tag", () =>
            {
                if (MessageBox.Show(this, $"Delete the tag “{tag.Name}”? Lists keep their tasks.", "Nag", MessageBoxButtons.YesNo, MessageBoxIcon.Question) == DialogResult.Yes)
                    Change(s => s.DeleteTag(tag.Id, DateTimeOffset.UtcNow));
            }));
            body.Controls.Add(row);
        }
        var add = Row();
        var newName = new TextBox { Width = 160, MaxLength = 50, AccessibleName = "New tag name", PlaceholderText = "New tag" };
        var newColor = Colors(ListTag.Palette[state.Tags.Count % ListTag.Palette.Length], "New tag color");
        add.Controls.Add(newName); add.Controls.Add(newColor);
        add.Controls.Add(Button("+ New tag", () =>
        {
            if (string.IsNullOrWhiteSpace(newName.Text)) { feedback.Text = "Give the tag a name."; return; }
            Change(s => s.Tags.Add(new() { Name = newName.Text.Trim(), ColorName = (string)newColor.SelectedItem!, UpdatedAt = DateTimeOffset.UtcNow }));
        }));
        body.Controls.Add(add);
    }
    private void RenderUpdates()
    {
        body.Controls.Add(Label("Updates", 14, true));
        var auto = new CheckBox { Text = "Check for updates automatically", Checked = state.Settings.AutoUpdate, AutoSize = true, Enabled = updates.Available };
        auto.CheckedChanged += (_, _) => Change(s => s.Settings.AutoUpdate = auto.Checked);
        body.Controls.Add(auto);
        updateStatus = Label(""); updateStatus.Margin = new(0, 6, 0, 10); body.Controls.Add(updateStatus);
        var row = Row();
        updateCheck = Button("Check for updates", () => _ = updates.CheckAsync(manual: true));
        updateRestart = Button("Restart to update", RestartToUpdate, true);
        row.Controls.Add(updateRestart); row.Controls.Add(updateCheck); body.Controls.Add(row);
        RefreshUpdateUi();
    }
    private void RefreshUpdateUi()
    {
        restartItem.Visible = updates.Ready is not null;
        if (updates.Ready is not null) restartItem.Text = $"Restart to update to {updates.Ready.Version}";
        if (updateStatus is { IsDisposed: false }) updateStatus.Text = $"Version {updates.Current.Version}. {updates.Detail}";
        if (updateCheck is { IsDisposed: false }) updateCheck.Enabled = updates.Available && !updates.Busy && updates.Ready is null;
        if (updateRestart is { IsDisposed: false })
        {
            updateRestart.Visible = updates.Ready is not null;
            if (updates.Ready is not null) updateRestart.Text = $"Restart to update to {updates.Ready.Version}";
        }
    }
    private UpdatePhase announced;
    private void UpdatesChanged()
    {
        RefreshUpdateUi();
        if (updates.Phase == UpdatePhase.Ready && announced != UpdatePhase.Ready)
            tray.ShowBalloonTip(8000, "A Nag update is ready", $"Version {updates.Ready?.Version} is downloaded. Right-click the Nag icon and choose Restart to update, or it installs the next time Nag starts.", ToolTipIcon.Info);
        announced = updates.Phase;
    }
    // Restarting briefly stops reminders and app locks, so it's always the user's call, and asks first during a lock.
    private void RestartToUpdate()
    {
        if (updates.Ready is null) return;
        if (!demo && state.Locks.Any(l => l.Active(DateTimeOffset.UtcNow, state.Nagging(DateTimeOffset.UtcNow)))
            && MessageBox.Show(this, "Restarting stops active app locks for a few seconds. Restart to update anyway?", "Nag", MessageBoxButtons.YesNo, MessageBoxIcon.Question) != DialogResult.Yes) return;
        try
        {
            string executable = updates.Install();
            UpdateService.Relaunch(executable, Visible ? [] : ["--background"]);
            Exit();
        }
        catch (Exception ex) when (ex is IOException or UnauthorizedAccessException or System.ComponentModel.Win32Exception)
        { MessageBox.Show(this, "Nag could not install the update. Your current version is unchanged.\n\n" + ex.Message, "Nag", MessageBoxButtons.OK, MessageBoxIcon.Error); }
    }
    private void SetLogin(bool enabled)
    {
        if (demo || Environment.GetEnvironmentVariable("NAG_WINDOWS_HOME") is not null)
        { feedback.Text = "Login changes are disabled when using an isolated store."; return; }
        try
        {
            using var key = Registry.CurrentUser.CreateSubKey(@"Software\Microsoft\Windows\CurrentVersion\Run");
            if (enabled) key.SetValue("Nag.Windows", $"\"{Environment.ProcessPath}\" --background");
            else key.DeleteValue("Nag.Windows", false);
            feedback.Text = enabled ? "Nag will open at your next Windows login." : "Open at login disabled.";
        }
        catch (Exception ex) { MessageBox.Show(this, ex.Message, "Could not change open at login"); }
    }
    private string StateSignature() => string.Join('|', state.Reminders.Select(n => n.Id + n.Status(DateTimeOffset.UtcNow)))
        + string.Join('|', state.Locks.Select(l => l.Active(DateTimeOffset.UtcNow, state.Nagging(DateTimeOffset.UtcNow))));
    private void Tick()
    {
        var now = DateTimeOffset.UtcNow;
        var due = state.ToNotify(now).ToList();
        if (due.Count > 0)
        {
            // One grouped notification per tick avoids flooding the Windows notification queue.
            if (Persist(s => { foreach (var n in s.Reminders.Where(n => due.Any(d => d.Id == n.Id))) n.MarkNotified(now); }))
            {
                string message = due.Count == 1 ? state.NotificationBody(due[0], now) : "Still here. Mark it done when it is.";
                balloonList = due.Count == 1 ? due[0].ListId : null;
                tray.ShowBalloonTip(5000, due.Count == 1 ? due[0].Title : $"{due.Count} nags need a small step", message[..Math.Min(220, message.Length)], ToolTipIcon.Info);
            }
        }
        if (signature != StateSignature())
        {
            // Keep unsaved settings and a half-typed task.
            if (page is "Settings" or "List") { RefreshSubtitle(); signature = StateSignature(); UpdatePanel(); }
            else Render();
        }
        else UpdatePanel();
        if (!demo) EnforceLocks(now);
    }
    private void UpdatePanel()
    {
        var now = DateTimeOffset.UtcNow;
        var due = state.Nagging(now).Where(n => !n.Snoozed(now) && !n.Working(now)).Select(n => (n, state.ListFor(n))).ToList();
        if (due.Count == 0 || state.Settings.IsQuiet(now)) { nagPanel?.Hide(); return; }
        if (nagPanel is null || nagPanel.IsDisposed) nagPanel = new ReminderPanel(this);
        nagPanel.UpdateReminders(due);
        if (!nagPanel.Visible) nagPanel.Show();
    }
    private void EnforceLocks(DateTimeOffset now)
    {
        var active = state.Locks.Where(l => l.Active(now, state.Nagging(now))).ToList();
        if (active.Count == 0) return;
        IntPtr window = GetForegroundWindow();
        if (window == IntPtr.Zero) return;
        GetWindowThreadProcessId(window, out uint pid);
        if (pid == Environment.ProcessId) return;
        try
        {
            using var process = Process.GetProcessById((int)pid);
            string? path = process.MainModule?.FileName;
            if (path is null || ProtectedApp(path)) return;
            if (!active.Any(l => l.Executables.Contains(path, StringComparer.OrdinalIgnoreCase))) return;
            ShowWindowAsync(window, 6); // SW_MINIMIZE: never terminate another process or discard its work.
            if ((now - lastBlockNotice).TotalSeconds > 10)
            {
                lastBlockNotice = now;
                tray.ShowBalloonTip(3000, "A little space to focus", "This app is locked. Complete your due nags or use Emergency unlock in Nag → Locks.", ToolTipIcon.Info);
            }
        }
        catch (Exception ex) when (ex is System.ComponentModel.Win32Exception or InvalidOperationException or ArgumentException or NotSupportedException)
        { feedback.Text = "Windows could not inspect this app; its lock could not be enforced."; }
    }
    internal static bool ProtectedApp(string path) => string.Equals(path, Environment.ProcessPath, StringComparison.OrdinalIgnoreCase)
        || path.StartsWith(Environment.GetFolderPath(Environment.SpecialFolder.Windows) + Path.DirectorySeparatorChar, StringComparison.OrdinalIgnoreCase);
    private void Quit()
    {
        if (!demo && state.Locks.Any(l => l.Active(DateTimeOffset.UtcNow, state.Nagging(DateTimeOffset.UtcNow)))
            && MessageBox.Show(this, "Quitting stops active app locks and reminders. Quit anyway?", "Nag", MessageBoxButtons.YesNo, MessageBoxIcon.Question) != DialogResult.Yes) return;
        Exit();
    }
    private void Exit() { exiting = true; nagPanel?.Dispose(); tray.Visible = false; Close(); }
    protected override void Dispose(bool disposing)
    {
        if (disposing) { timer.Stop(); timer.Dispose(); updates.Dispose(); tray.Dispose(); nagPanel?.Dispose(); }
        base.Dispose(disposing);
    }
    [DllImport("user32.dll")] private static extern IntPtr GetForegroundWindow();
    [DllImport("user32.dll")] private static extern uint GetWindowThreadProcessId(IntPtr window, out uint processId);
    [DllImport("user32.dll")] private static extern bool ShowWindowAsync(IntPtr window, int command);
}

internal sealed class ReminderPanel : Form
{
    private readonly MainWindow owner;
    private string signature = "";
    private readonly FlowLayoutPanel contents = new() { Dock = DockStyle.Fill, Padding = new(16), FlowDirection = FlowDirection.TopDown, WrapContents = false, AutoScroll = true };
    protected override bool ShowWithoutActivation => true;
    public ReminderPanel(MainWindow owner)
    {
        this.owner = owner; Text = "Nag · Still here"; Size = new(330, 280); MinimumSize = new(300, 220);
        FormBorderStyle = FormBorderStyle.SizableToolWindow; ShowInTaskbar = false; TopMost = true;
        BackColor = MainWindow.Paper; Font = new("Segoe UI", 10); Controls.Add(contents);
        StartPosition = FormStartPosition.Manual;
        var area = Screen.PrimaryScreen!.WorkingArea; Location = new(area.Right - Width - 18, area.Bottom - Height - 18);
        FormClosing += (_, e) => { if (e.CloseReason == CloseReason.UserClosing) { e.Cancel = true; Hide(); } };
    }
    public void UpdateReminders(List<(Reminder Reminder, TaskList? List)> due)
    {
        var reminders = due.Select(d => d.Reminder).ToList();
        string next = string.Join('|', due.Select(d => $"{d.Reminder.Id}\u001f{d.Reminder.Title}\u001f{d.Reminder.SnoozeMinutes}\u001f{d.Reminder.SnoozeCount}\u001f{d.Reminder.MaxSnoozes}\u001f{d.List?.Id}\u001f{d.List?.NextOpen?.Id}\u001f{d.List?.NextOpen?.Title}\u001f{d.List?.ProgressSentence}"));
        if (signature == next) return; signature = next;
        foreach (Control c in contents.Controls.Cast<Control>().ToArray()) c.Dispose(); contents.Controls.Clear();
        contents.Controls.Add(MainWindow.Label($"{reminders.Count} waiting for you", 11, true));
        foreach (var (n, list) in due)
        {
            var label = MainWindow.Label(n.Title, 12, true); label.MaximumSize = new(260, 0); label.Margin = new(0, 14, 0, 6); contents.Controls.Add(label);
            if (list is not null) { var progress = MainWindow.Label(list.ProgressSentence, 9); progress.MaximumSize = new(260, 0); progress.Margin = new(0, 0, 0, 6); contents.Controls.Add(progress); }
            var row = new FlowLayoutPanel { AutoSize = true, MaximumSize = new(270, 0) };
            row.Controls.Add(MainWindow.Button("Done", () => owner.Complete(n.Id), true));
            var snooze = MainWindow.Button($"Snooze {n.SnoozeMinutes}m", () => owner.Snooze(n.Id)); snooze.Enabled = n.SnoozeCount < n.MaxSnoozes;
            row.Controls.Add(snooze);
            if (list?.NextOpen is { } item)
            {
                string title = item.Title.Length > 24 ? item.Title[..24] + "…" : item.Title;
                row.Controls.Add(MainWindow.Button("Done: " + title, () => owner.TickNext(list.Id)));
            }
            if (list is not null) row.Controls.Add(MainWindow.Button("Open list", () => owner.OpenList(list.Id)));
            contents.Controls.Add(row);
        }
    }
}
