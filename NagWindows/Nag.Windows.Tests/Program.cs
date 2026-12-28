using System.Drawing.Imaging;
using Nag.Core;
using Nag.Windows;
using System.Diagnostics;
using System.Reflection;
using System.Runtime.InteropServices;

internal static class Program
{
    static IEnumerable<Control> Descendants(Control root)
    {
        foreach (Control child in root.Controls)
        { yield return child; foreach (var nested in Descendants(child)) yield return nested; }
    }
    static Button Find(Form form, string text) => Descendants(form).OfType<Button>().First(b => b.Text == text);
    static void Check(bool condition, string message) { if (!condition) throw new Exception(message); Console.WriteLine("PASS " + message); }
    [STAThread]
    static int Main(string[] args)
    {
        ApplicationConfiguration.Initialize();
        if (args.Contains("--lock-target"))
        {
            using var target = new Form { Text = "Nag disposable lock target", Size = new(300, 220) };
            using var autoClose = new System.Windows.Forms.Timer { Interval = 20000 };
            autoClose.Tick += (_, _) => target.Close(); autoClose.Start(); Application.Run(target); return 0;
        }
        string directory = Path.Combine(Path.GetTempPath(), "nag-window-tests-" + Guid.NewGuid());
        string evidence = Path.GetFullPath(args.FirstOrDefault(a => !a.StartsWith("--")) ?? "build/windows-evidence");
        Directory.CreateDirectory(evidence);
        try
        {
            var store = new Store(directory);
            var state = new State
            {
                // Quiet mode suppresses the separate always-on-top panel in layout checks.
                Settings = new() { QuietEnabled = true, QuietStartHour = DateTime.Now.Hour, QuietEndHour = (DateTime.Now.Hour + 1) % 24 },
                Reminders = [new() { Title = "Take your vitamins", Notes = "A glass of water. One small step.", Due = DateTime.Now.AddMinutes(-20) },
                    new() { Title = "Send the project update", Notes = "Start with three bullet points.", Due = DateTime.Now.AddMinutes(-5) },
                    new() { Title = "Step outside for a walk", Due = DateTime.Now.AddHours(1), Repeat = Repeat.Daily }]
            };
            using var form = new MainWindow(store, state, true);
            form.Show(); Application.DoEvents();
            // DrawToBitmap checks actual WinForms layout without requiring screen capture permission.
            void Capture(string name, Size size)
            {
                form.Size = size; Application.DoEvents();
                using var bitmap = new Bitmap(form.Width, form.Height);
                form.DrawToBitmap(bitmap, new Rectangle(Point.Empty, form.Size));
                bitmap.Save(Path.Combine(evidence, name + ".png"), ImageFormat.Png);
                Console.WriteLine($"Layout {name}: requested {size}; rendered {form.Size}");
                Check(Descendants(form).OfType<Button>().Any(b => b.Text == "Settings"), name + " navigation exists");
            }
            Capture("nags-runner", new(660, 500));
            Find(form, "Mark done").PerformClick(); Application.DoEvents();
            Check(store.Load().Reminders.Count(n => n.Finished) == 1, "UI completion persisted");
            Descendants(form).OfType<Button>().First(b => b.Text.StartsWith("Snooze 10m") && b.Enabled).PerformClick(); Application.DoEvents();
            Check(store.Load().Reminders.Count(n => n.Snoozed(DateTimeOffset.UtcNow)) == 1, "UI snooze persisted");
            Find(form, "Done").PerformClick(); Application.DoEvents();
            Check(Descendants(form).OfType<Button>().Any(b => b.Text == "Reopen"), "done filter exposes reopen");
            Find(form, "Reopen").PerformClick(); Application.DoEvents();
            Check(store.Load().Reminders.All(n => !n.Finished), "reopen persisted");
            Find(form, "Open").PerformClick(); Application.DoEvents();
            Exception? editorError = null;
            using (var fillEditor = new System.Windows.Forms.Timer { Interval = 150 })
            {
                fillEditor.Tick += (_, _) =>
                {
                    fillEditor.Stop();
                    var editor = Application.OpenForms.Cast<Form>().First(f => f.Text == "Add a nag");
                    try
                    {
                        Descendants(editor).OfType<TextBox>().First(t => t.AccessibleName == "What needs doing?").Text = "Created through the editor";
                        Find(editor, "Save").PerformClick();
                    }
                    catch (Exception ex) { editorError = ex; editor.Close(); }
                };
                fillEditor.Start(); Find(form, "+ Add a nag").PerformClick();
            }
            if (editorError is not null) throw editorError;
            Check(store.Load().Reminders.Any(n => n.Title == "Created through the editor"), "editor creates and persists a nag");
            Find(form, "Locks").PerformClick(); Capture("locks-narrow", new(660, 620));
            Find(form, "Settings").PerformClick(); Capture("settings-narrow", new(660, 620));
            Check(Descendants(form).OfType<CheckBox>().Any(c => c.Text == "Check for updates automatically"), "settings offer automatic updates");
            Check(!Find(form, "Check for updates").Enabled, "demo mode never checks for updates");
            Check(!Find(form, "Restart to update").Visible, "no update restart offered when nothing is staged");
            if (args.Contains("--integration")) CheckAppMinimization(directory);
            Find(form, "Quit Nag").PerformClick(); Application.DoEvents();
            CheckLists(Path.Combine(directory, "lists"), evidence);
            Console.WriteLine("Windows UI checks passed. Layout evidence: " + evidence);
            return 0;
        }
        catch (Exception ex) { Console.Error.WriteLine(ex); return 1; }
        finally { if (Directory.Exists(directory)) Directory.Delete(directory, true); }
    }
    // Fills a modal editor from a timer, since ShowDialog blocks until it closes.
    static void WithEditor(string title, Action<Form> fill, Action open)
    {
        Exception? error = null;
        using var timer = new System.Windows.Forms.Timer { Interval = 150 };
        timer.Tick += (_, _) =>
        {
            timer.Stop();
            var editor = Application.OpenForms.Cast<Form>().First(f => f.Text == title);
            try { fill(editor); } catch (Exception ex) { error = ex; editor.Close(); }
        };
        timer.Start(); open();
        if (error is not null) throw error;
    }
    static Button Named(Form form, string name) => Descendants(form).OfType<Button>().First(b => b.AccessibleName == name);
    static bool Shows(Form form, string text) => Descendants(form).OfType<Label>().Any(l => l.Text.Contains(text));
    static void CheckLists(string directory, string evidence)
    {
        var store = new Store(directory);
        var now = DateTimeOffset.UtcNow;
        var tag = new ListTag { Name = "work", ColorName = "teal" };
        var sprint = new TaskList { Title = "Sprint follow-ups", TagIds = [tag.Id] };
        foreach (string title in new[] { "Reply to review", "Update rollout doc", "Book retro room" }) sprint.AddItem(title, now);
        var state = new State
        {
            Settings = new() { QuietEnabled = true, QuietStartHour = DateTime.Now.Hour, QuietEndHour = (DateTime.Now.Hour + 1) % 24 },
            Reminders = [new() { Title = "Sprint follow-ups", Due = DateTime.Now.AddMinutes(-5), Repeat = Repeat.Daily, ListId = sprint.Id }],
            Lists = [sprint, new() { Title = "Trip packing" }], Tags = [tag]
        };
        using var form = new MainWindow(store, state, true);
        form.Show(); form.Size = new(900, 700); Application.DoEvents();
        Check(Shows(form, "☑️ 0/3"), "nag row shows list progress");
        Find(form, "Lists").PerformClick(); Application.DoEvents();
        Check(Shows(form, "0 / 3") && Shows(form, "Trip packing"), "lists tab shows every list with progress");
        Find(form, "work").PerformClick(); Application.DoEvents();
        Check(Shows(form, "Sprint follow-ups") && !Shows(form, "Trip packing"), "tag filter shows only tagged lists");
        Find(form, "All").PerformClick(); Find(form, "Open list").PerformClick(); Application.DoEvents();
        Check(Shows(form, "OPEN (3)") && Shows(form, "DONE (0)"), "list detail shows Open and Done sections");
        Named(form, "Complete Reply to review").PerformClick(); Application.DoEvents();
        var saved = store.Load();
        Check(saved.Lists[0].Items[0].Done && saved.Reminders[0].StartedAt is not null, "ticking a task persists and starts the linked nag");
        Descendants(form).OfType<TextBox>().First(t => t.AccessibleName == "New task").Text = "Chase sign-off";
        Find(form, "+ Add task").PerformClick(); Application.DoEvents();
        Check(store.Load().Lists[0].Items.Last().Title == "Chase sign-off", "adding a task appends it");
        Named(form, "Move down Update rollout doc").PerformClick(); Application.DoEvents();
        Check(string.Join(",", store.Load().Lists[0].OpenItems.Select(i => i.Title)) == "Book retro room,Update rollout doc,Chase sign-off", "open tasks reorder");
        Named(form, "Delete Chase sign-off").PerformClick(); Application.DoEvents();
        Check(store.Load().Lists[0].Total == 3, "deleting a task persists");
        Named(form, "Complete Book retro room").PerformClick(); Application.DoEvents();
        Named(form, "Complete Update rollout doc").PerformClick(); Application.DoEvents();
        saved = store.Load();
        Check(saved.Suppressed(saved.Reminders[0]) && Shows(form, "Quiet while the list is done."), "finished list quiets its nag");
        using (var bitmap = new Bitmap(form.Width, form.Height))
        { form.DrawToBitmap(bitmap, new Rectangle(Point.Empty, form.Size)); bitmap.Save(Path.Combine(evidence, "list-detail.png"), ImageFormat.Png); }
        Named(form, "Reopen Reply to review").PerformClick(); Application.DoEvents();
        saved = store.Load();
        Check(!saved.Suppressed(saved.Reminders[0]) && saved.Lists[0].OpenItems.Single().Title == "Reply to review", "reopening a task lifts suppression");
        WithEditor("Edit list", editor =>
        {
            Descendants(editor).OfType<TextBox>().First(t => t.AccessibleName == "Name").Text = "Sprint";
            Descendants(editor).OfType<TextBox>().First(t => t.AccessibleName == "New tag").Text = "urgent";
            Find(editor, "Add tag").PerformClick(); Find(editor, "Save").PerformClick();
        }, () => Find(form, "Edit list").PerformClick());
        saved = store.Load();
        Check(saved.Lists[0].Title == "Sprint" && saved.Lists[0].TagIds.Count == 2 && saved.Tags.Count == 2 && saved.Reminders[0].ListId == saved.Lists[0].Id,
            "list editor renames, adds a tag and keeps the link");
        Find(form, "‹ Lists").PerformClick(); Application.DoEvents();
        WithEditor("New list", editor =>
        {
            Descendants(editor).OfType<TextBox>().First(t => t.AccessibleName == "Name").Text = "Weekend chores";
            Descendants(editor).OfType<ComboBox>().First(c => c.AccessibleName == "Reminder").SelectedIndex = 1;
            Find(editor, "Save").PerformClick();
        }, () => Find(form, "+ New list").PerformClick());
        saved = store.Load();
        var chores = saved.Lists.Single(l => l.Title == "Weekend chores");
        Check(saved.ReminderFor(chores.Id)?.Title == "Weekend chores" && Shows(form, "OPEN (0)"), "new list creates and links a nag, then opens");
        Find(form, "Nags").PerformClick(); Application.DoEvents();
        WithEditor("Add a nag", editor =>
        {
            Descendants(editor).OfType<TextBox>().First(t => t.AccessibleName == "What needs doing?").Text = "Stretch";
            Descendants(editor).OfType<CheckBox>().First(c => c.AccessibleName == "Time window").Checked = true;
            Find(editor, "Weekdays").PerformClick();
            var summary = Descendants(editor).OfType<Label>().First(l => l.AccessibleName == "Schedule").Text;
            if (!summary.Contains("reminders a day")) throw new Exception("No live summary: " + summary);
            Find(editor, "Save").PerformClick();
        }, () => Find(form, "+ Add a nag").PerformClick());
        var stretch = store.Load().Reminders.Single(n => n.Title == "Stretch");
        Check(stretch.Window is { RemindersPerDay: > 1 } && stretch.Repeat == Repeat.Daily, "editor saves a time window");
        Find(form, "Settings").PerformClick(); Application.DoEvents();
        var tagName = Descendants(form).OfType<TextBox>().First(t => t.AccessibleName == "Tag name work"); tagName.Text = "office";
        tagName.Parent!.Controls.OfType<Button>().First(b => b.Text == "Save tag").PerformClick(); Application.DoEvents();
        Check(store.Load().Tags.Any(t => t.Name == "office"), "settings rename a tag");
        Find(form, "Quit Nag").PerformClick(); Application.DoEvents();
    }
    static void CheckAppMinimization(string directory)
    {
        string targetPath = Path.Combine(AppContext.BaseDirectory, "NagDisposableTarget.exe");
        File.Copy(Environment.ProcessPath!, targetPath, true);
        var start = new ProcessStartInfo(targetPath, "--lock-target") { UseShellExecute = false, RedirectStandardError = true };
        start.Environment["DOTNET_ROOT"] = Path.GetFullPath(Path.Combine(RuntimeEnvironment.GetRuntimeDirectory(), "../../.."));
        using var process = Process.Start(start)!;
        try
        {
            process.Refresh();
            var readyDeadline = DateTime.UtcNow.AddSeconds(5);
            while (process.MainWindowHandle == IntPtr.Zero && !process.HasExited && DateTime.UtcNow < readyDeadline)
            { Thread.Sleep(50); process.Refresh(); }
            if (process.HasExited) throw new Exception("Lock target exited: " + process.StandardError.ReadToEnd());
            var handle = process.MainWindowHandle;
            Check(handle != IntPtr.Zero, "disposable lock target opened");
            ShowWindow(handle, 9); SetForegroundWindow(handle);
            Check(GetForegroundWindow() == handle, "disposable target is foreground");
            var now = DateTimeOffset.Now;
            var state = new State
            {
                Settings = new() { QuietEnabled = true, QuietStartHour = now.Hour, QuietEndHour = (now.Hour + 1) % 24 },
                Reminders = [new() { Title = "Test lock", Due = now.LocalDateTime.AddMinutes(-1) }],
                Locks = [new() { Enabled = true, Executables = [targetPath] }]
            };
            using var form = new MainWindow(new Store(Path.Combine(directory, "lock-test")), state, true);
            var enforce = typeof(MainWindow).GetMethod("EnforceLocks", BindingFlags.Instance | BindingFlags.NonPublic)!;
            enforce.Invoke(form, [now]);
            var deadline = DateTime.UtcNow.AddSeconds(3);
            while (!IsIconic(handle) && DateTime.UtcNow < deadline) { Application.DoEvents(); Thread.Sleep(25); }
            Check(IsIconic(handle), "foreground executable is minimized without termination");
            Check(!process.HasExited, "locked app remains running");
        }
        finally
        {
            if (!process.HasExited) { process.CloseMainWindow(); if (!process.WaitForExit(3000)) { process.Kill(); process.WaitForExit(3000); } }
            try { File.Delete(targetPath); } catch (IOException) { } catch (UnauthorizedAccessException) { }
        }
    }
    [DllImport("user32.dll")] static extern bool SetForegroundWindow(IntPtr window);
    [DllImport("user32.dll")] static extern IntPtr GetForegroundWindow();
    [DllImport("user32.dll")] static extern bool ShowWindow(IntPtr window, int command);
    [DllImport("user32.dll")] static extern bool IsIconic(IntPtr window);
}
