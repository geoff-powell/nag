using Nag.Core;

namespace Nag.Windows;

internal abstract class EditorWindow : Form
{
    protected readonly TableLayoutPanel Fields = new() { Dock = DockStyle.Fill, ColumnCount = 2, AutoScroll = true, Padding = new(24) };
    protected EditorWindow(string title)
    {
        Text = title; Size = new(560, 700); MinimumSize = new(460, 520); StartPosition = FormStartPosition.CenterParent;
        Font = new("Segoe UI", 10); BackColor = MainWindow.Paper; MinimizeBox = false; MaximizeBox = false;
        Fields.ColumnStyles.Add(new(SizeType.Absolute, 150)); Fields.ColumnStyles.Add(new(SizeType.Percent, 100));
        Controls.Add(Fields);
    }
    protected void Field(string caption, Control control)
    {
        int row = Fields.RowCount++;
        Fields.RowStyles.Add(new(SizeType.AutoSize));
        var label = MainWindow.Label(caption); label.Margin = new(0, 10, 10, 12);
        control.Dock = DockStyle.Fill; control.Margin = new(0, 6, 0, 12); control.AccessibleName = caption;
        Fields.Controls.Add(label, 0, row); Fields.Controls.Add(control, 1, row);
    }
    protected void Buttons(Action save)
    {
        var buttons = new FlowLayoutPanel { AutoSize = true };
        var submit = MainWindow.Button("Save", save, true); var cancel = MainWindow.Button("Cancel", () => { DialogResult = DialogResult.Cancel; Close(); });
        buttons.Controls.Add(submit); buttons.Controls.Add(cancel); Field("", buttons); AcceptButton = submit; CancelButton = cancel;
    }
    protected static ComboBox Options<T>(T selected) where T : struct, Enum
    {
        var box = new ComboBox { DropDownStyle = ComboBoxStyle.DropDownList, DataSource = Enum.GetValues<T>() }; box.SelectedItem = selected; return box;
    }
    protected static NumericUpDown Number(int value, int min, int max) => new() { Minimum = min, Maximum = max, Value = Math.Clamp(value, min, max) };
}

internal sealed class ReminderEditor : EditorWindow
{
    public Reminder? Result { get; private set; }
    public bool ScheduleChanged { get; private set; }
    public Guid? ListId { get; private set; }
    static readonly DayOfWeek[] Week = [DayOfWeek.Monday, DayOfWeek.Tuesday, DayOfWeek.Wednesday, DayOfWeek.Thursday, DayOfWeek.Friday, DayOfWeek.Saturday, DayOfWeek.Sunday];
    public ReminderEditor(Reminder? original, IReadOnlyList<TaskList>? lists = null) : base(original is null ? "Add a nag" : "Edit nag")
    {
        var reminder = original ?? new();
        lists ??= [];
        var title = new TextBox { Text = reminder.Title, MaxLength = 200 };
        var notes = new TextBox { Text = reminder.Notes, Multiline = true, Height = 85, MaxLength = 10000, ScrollBars = ScrollBars.Vertical, AcceptsReturn = true };
        var due = new DateTimePicker { Format = DateTimePickerFormat.Custom, CustomFormat = "MMM dd, yyyy  HH:mm", Value = reminder.Due };
        var repeat = Options(reminder.Repeat); var escalation = Options(reminder.Escalation);
        var interval = Number(reminder.IntervalMinutes, 1, 1440); var snooze = Number(reminder.SnoozeMinutes, 1, 1440); var limit = Number(reminder.MaxSnoozes, 0, 100);
        var window = reminder.Window ?? new NagWindow();
        var windowed = new CheckBox { Text = "Remind during a time window", Checked = reminder.Window is not null, AutoSize = true };
        var days = new FlowLayoutPanel { AutoSize = true, WrapContents = true };
        var dayBoxes = Week.Select(d => new CheckBox { Text = d.ToString()[..3], AccessibleName = d.ToString(), Checked = window.Weekdays.Contains(d), AutoSize = true, Tag = d }).ToList();
        days.Controls.AddRange([.. dayBoxes]);
        void Pick(params DayOfWeek[] picked) { foreach (var box in dayBoxes) box.Checked = picked.Contains((DayOfWeek)box.Tag!); }
        var picks = new FlowLayoutPanel { AutoSize = true, WrapContents = true };
        picks.Controls.Add(MainWindow.Button("Weekdays", () => Pick(Week[..5])));
        picks.Controls.Add(MainWindow.Button("Every day", () => Pick(Week)));
        picks.Controls.Add(MainWindow.Button("Weekends", () => Pick(Week[5..])));
        DateTimePicker Clock(int minute) => new() { Format = DateTimePickerFormat.Custom, CustomFormat = "h:mm tt", ShowUpDown = true, Value = DateTime.Today.AddMinutes(minute) };
        var from = Clock(window.StartMinute); var to = Clock(window.EndMinute);
        var every = Number(window.IntervalMinutes, 5, 240);
        var summary = new System.Windows.Forms.Label { AutoSize = true, MaximumSize = new(300, 0), ForeColor = Color.DimGray };
        NagWindow Build() => new()
        {
            StartMinute = (int)from.Value.TimeOfDay.TotalMinutes, EndMinute = (int)to.Value.TimeOfDay.TotalMinutes,
            Weekdays = [.. dayBoxes.Where(b => b.Checked).Select(b => (DayOfWeek)b.Tag!)], IntervalMinutes = (int)every.Value
        };
        void Refresh()
        {
            bool on = windowed.Checked;
            foreach (Control control in new Control[] { days, picks, from, to, every }) control.Enabled = on;
            due.Enabled = repeat.Enabled = interval.Enabled = !on;
            if (!on) { summary.Text = "Off. The nag follows its start time and repeat."; return; }
            try { var w = Build(); w.Validate(); summary.Text = w.Summary(); }
            catch (InvalidDataException) { summary.Text = "Pick at least one day, and a start and end that differ."; }
        }
        windowed.CheckedChanged += (_, _) => Refresh();
        foreach (var box in dayBoxes) box.CheckedChanged += (_, _) => Refresh();
        from.ValueChanged += (_, _) => Refresh(); to.ValueChanged += (_, _) => Refresh(); every.ValueChanged += (_, _) => Refresh();
        var list = new ComboBox { DropDownStyle = ComboBoxStyle.DropDownList };
        list.Items.Add("No list"); foreach (var l in lists) list.Items.Add("☑️ " + l.Title);
        int linked = lists.ToList().FindIndex(l => l.Id == reminder.ListId); list.SelectedIndex = linked + 1;
        Field("What needs doing?", title); Field("First small step", notes); Field("Starts (local time)", due); Field("Repeat", repeat);
        Field("Nag every (minutes)", interval); Field("Escalation", escalation); Field("Snooze (minutes)", snooze); Field("Snoozes allowed", limit);
        Field("Time window", windowed); Field("Days", days); Field("", picks); Field("From", from); Field("To", to); Field("Every (minutes)", every); Field("Schedule", summary);
        Field("List", list);
        Refresh();
        Buttons(() =>
        {
            if (string.IsNullOrWhiteSpace(title.Text)) { MessageBox.Show(this, "Give your nag a title.", "Nag"); title.Focus(); return; }
            NagWindow? chosen = windowed.Checked ? Build() : null;
            try { chosen?.Validate(); }
            catch (InvalidDataException) { MessageBox.Show(this, "Pick at least one day, a start and end that differ, and 5 to 240 minutes.", "Nag"); return; }
            var updated = reminder with { Title = title.Text.Trim(), Notes = notes.Text, Due = due.Value, Repeat = (Repeat)repeat.SelectedItem!,
                IntervalMinutes = (int)interval.Value, Escalation = (Escalation)escalation.SelectedItem!, SnoozeMinutes = (int)snooze.Value, MaxSnoozes = (int)limit.Value, Window = chosen };
            // Summary covers every window field, so it doubles as an equality check.
            bool windowChanged = chosen?.Summary() != reminder.Window?.Summary();
            if (chosen is not null)
            {
                // Older builds see a daily nag at the window start.
                updated.Repeat = Repeat.Daily; updated.IntervalMinutes = chosen.IntervalMinutes;
                updated.Due = windowChanged ? chosen.CurrentOrNextStart(DateTime.Now) : reminder.Due;
            }
            bool changed = windowChanged || updated.Due != reminder.Due || updated.Repeat != reminder.Repeat;
            if (changed) { updated.SnoozeCount = 0; updated.SnoozedUntil = null; updated.LastNotified = null; updated.StartedAt = null; updated.Finished = false; }
            updated.Validate(); ScheduleChanged = changed; Result = updated;
            ListId = list.SelectedIndex > 0 ? lists[list.SelectedIndex - 1].Id : null;
            DialogResult = DialogResult.OK; Close();
        });
    }
}

internal sealed class ListEditor : EditorWindow
{
    public string ListTitle { get; private set; } = "";
    public List<Guid> TagIds { get; } = [];
    public List<string> NewTags { get; } = [];
    public bool StopWhenDone { get; private set; }
    public Guid? LinkReminder { get; private set; }
    public Reminder? NewReminder { get; private set; }
    public ListEditor(TaskList? original, IReadOnlyList<ListTag> tags, IReadOnlyList<Reminder> reminders, Reminder? linked) : base(original is null ? "New list" : "Edit list")
    {
        var name = new TextBox { Text = original?.Title ?? "", MaxLength = 200 };
        var tagBox = new CheckedListBox { Height = 110, CheckOnClick = true };
        var choices = new List<(Guid? Id, string Name)>();
        foreach (var tag in tags.OrderBy(t => t.Name, StringComparer.CurrentCultureIgnoreCase))
        { choices.Add((tag.Id, tag.Name)); tagBox.Items.Add(tag.Name, original?.TagIds.Contains(tag.Id) == true); }
        var newTag = new TextBox { Width = 160, MaxLength = 50, AccessibleName = "New tag", PlaceholderText = "New tag" };
        var addTag = new FlowLayoutPanel { AutoSize = true };
        addTag.Controls.Add(newTag);
        addTag.Controls.Add(MainWindow.Button("Add tag", () =>
        {
            string tagName = newTag.Text.Trim();
            if (tagName.Length == 0) return;
            int existing = choices.FindIndex(c => string.Equals(c.Name, tagName, StringComparison.CurrentCultureIgnoreCase));
            if (existing >= 0) tagBox.SetItemChecked(existing, true);
            else { choices.Add((null, tagName)); tagBox.Items.Add(tagName, true); }
            newTag.Clear();
        }));
        var reminder = new ComboBox { DropDownStyle = ComboBoxStyle.DropDownList };
        reminder.Items.AddRange(["No reminder", "New nag for this list"]);
        foreach (var r in reminders) reminder.Items.Add("Link: " + r.Title);
        int index = linked is null ? -1 : reminders.ToList().FindIndex(r => r.Id == linked.Id);
        reminder.SelectedIndex = index >= 0 ? index + 2 : 0;
        var template = new Reminder { Due = DateTime.Today.AddDays(1).AddHours(9), Repeat = Repeat.Daily };
        var due = new DateTimePicker { Format = DateTimePickerFormat.Custom, CustomFormat = "MMM dd, yyyy  HH:mm", Value = template.Due };
        var repeat = Options(template.Repeat); var escalation = Options(template.Escalation);
        var stop = new CheckBox { Text = "Stop when list is done", Checked = original?.StopNagWhenDone ?? true, AutoSize = true };
        void Refresh() { due.Enabled = repeat.Enabled = escalation.Enabled = reminder.SelectedIndex == 1; }
        reminder.SelectedIndexChanged += (_, _) => Refresh();
        Field("Name", name); Field("Tags", tagBox); Field("", addTag);
        Field("Reminder", reminder); Field("Starts (local time)", due); Field("Repeats", repeat); Field("Escalation", escalation); Field("", stop);
        Field("How it works", new System.Windows.Forms.Label { Text = "A new nag is titled after the list and shows up with your other nags. Ticking off a task quiets it for one interval.", AutoSize = true, MaximumSize = new(280, 0) });
        Refresh();
        Buttons(() =>
        {
            if (string.IsNullOrWhiteSpace(name.Text)) { MessageBox.Show(this, "Give your list a name.", "Nag"); name.Focus(); return; }
            ListTitle = name.Text.Trim(); StopWhenDone = stop.Checked;
            foreach (int i in tagBox.CheckedIndices)
                if (choices[i].Id is { } id) TagIds.Add(id); else NewTags.Add(choices[i].Name);
            if (reminder.SelectedIndex == 1)
            {
                NewReminder = template with { Title = ListTitle, Due = due.Value, Repeat = (Repeat)repeat.SelectedItem!, Escalation = (Escalation)escalation.SelectedItem! };
                NewReminder.Validate();
            }
            else if (reminder.SelectedIndex > 1) LinkReminder = reminders[reminder.SelectedIndex - 2].Id;
            DialogResult = DialogResult.OK; Close();
        });
    }
}

internal sealed class LockEditor : EditorWindow
{
    public AppLock? Result { get; private set; }
    public LockEditor() : base("Create app lock")
    {
        var name = new TextBox { Text = "Focus", MaxLength = 100 };
        var mode = new ComboBox { DropDownStyle = ComboBoxStyle.DropDownList };
        mode.Items.AddRange(["While any nag is due", "For a timer"]); mode.SelectedIndex = 0;
        var minutes = Number(30, 1, 1440);
        var apps = new ListBox { Height = 150, HorizontalScrollbar = true };
        var paths = new List<string>();
        Field("Name", name); Field("Lock condition", mode); Field("Timer (minutes)", minutes); Field("Selected executables", apps);
        Field("", MainWindow.Button("Choose .exe…", () =>
        {
            using var dialog = new OpenFileDialog { Filter = "Windows applications (*.exe)|*.exe", Multiselect = true, CheckFileExists = true };
            if (dialog.ShowDialog(this) != DialogResult.OK) return;
            foreach (string path in dialog.FileNames)
            {
                if (MainWindow.ProtectedApp(path)) { MessageBox.Show(this, "Nag and Windows system apps cannot be locked.", "Nag"); continue; }
                if (!paths.Contains(path, StringComparer.OrdinalIgnoreCase)) { paths.Add(path); apps.Items.Add(path); }
            }
        }));
        Field("", MainWindow.Button("Remove selected", () => { int i = apps.SelectedIndex; if (i >= 0) { paths.RemoveAt(i); apps.Items.RemoveAt(i); } }));
        Field("How it works", new System.Windows.Forms.Label { Text = "Apps are minimized, never closed. Locks apply only while Nag is running. Emergency unlock is always available.", AutoSize = true, MaximumSize = new(280, 0) });
        Buttons(() =>
        {
            if (string.IsNullOrWhiteSpace(name.Text) || paths.Count == 0) { MessageBox.Show(this, "Name your lock and choose at least one app.", "Nag"); return; }
            Result = new() { Name = name.Text.Trim(), Executables = paths, Enabled = true, WhileDue = mode.SelectedIndex == 0,
                Until = mode.SelectedIndex == 1 ? DateTimeOffset.UtcNow.AddMinutes((int)minutes.Value) : null };
            DialogResult = DialogResult.OK; Close();
        });
    }
}
