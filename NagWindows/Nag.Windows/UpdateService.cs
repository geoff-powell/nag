using System.Diagnostics;
using System.Net.Http.Headers;
using System.Reflection;
using Nag.Core;

namespace Nag.Windows;

internal enum UpdatePhase { Off, Idle, Checking, Downloading, Ready, UpToDate, Failed }

/// <summary>
/// Checks for a newer Windows build every few hours, downloads it in the background and leaves it staged. It's
/// installed when the user chooses Restart to update, or the next time Nag starts. Runs on the UI thread, so
/// <see cref="Changed"/> can touch controls.
/// </summary>
internal sealed class UpdateService : IDisposable
{
    internal static readonly TimeSpan Interval = TimeSpan.FromHours(6);
    internal const string WaitFlag = "--wait-for-exit";
    static readonly TimeSpan FirstCheck = TimeSpan.FromMinutes(1);

    readonly UpdateClient client;
    readonly HttpClient http;
    readonly System.Windows.Forms.Timer timer = new();
    readonly string installDirectory;
    readonly string executable;
    readonly Func<bool> automatic;

    public AppVersion Current { get; }
    public UpdatePhase Phase { get; private set; }
    public string Detail { get; private set; } = "";
    public StagedUpdate? Ready { get; private set; }
    public event Action? Changed;

    public UpdateService(string dataDirectory, bool enabled, Func<bool> automatic)
    {
        Current = CurrentVersion();
        this.automatic = automatic;
        // Taken now: once an update renames the running exe, the old path no longer names the file.
        executable = Environment.ProcessPath ?? "";
        installDirectory = Path.GetDirectoryName(executable) ?? "";
        http = new() { Timeout = TimeSpan.FromMinutes(10) };
        http.DefaultRequestHeaders.UserAgent.Add(new ProductInfoHeaderValue("Nag-Windows", Current.Version));
        client = new(http, UpdateClient.DefaultManifestUrl, dataDirectory);
        if (!enabled || !Current.IsRelease || installDirectory.Length == 0)
        {
            Phase = UpdatePhase.Off;
            Detail = !enabled ? "Updates are off for demos and isolated stores." : "This is a local build, so it doesn't update itself.";
        }
        timer.Tick += async (_, _) => { timer.Interval = (int)Interval.TotalMilliseconds; if (automatic()) await CheckAsync(manual: false); };
    }

    public bool Available => Phase != UpdatePhase.Off;
    public bool Busy => Phase is UpdatePhase.Checking or UpdatePhase.Downloading;

    public static AppVersion CurrentVersion() => AppVersion.Parse(
        Assembly.GetEntryAssembly()?.GetCustomAttribute<AssemblyInformationalVersionAttribute>()?.InformationalVersion);

    public void Start()
    {
        if (!Available) return;
        Ready = StagedUpdate.Find(client.StagingRoot, Current.Build);
        UpdateInstaller.CleanUp(installDirectory);
        if (Ready is not null) Set(UpdatePhase.Ready, $"Version {Ready.Version} is ready to install.");
        else Set(UpdatePhase.Idle, "Checks for updates every few hours.");
        timer.Interval = (int)FirstCheck.TotalMilliseconds;
        timer.Start();
    }

    /// <summary>Checks now. A manual check says so when nothing is new; a scheduled one stays quiet.</summary>
    public async Task CheckAsync(bool manual)
    {
        if (!Available || Busy || Ready is not null) return;
        try
        {
            Set(UpdatePhase.Checking, "Checking for updates…");
            var manifest = await client.CheckAsync(Current.Build);
            if (manifest is null)
            {
                Set(manual ? UpdatePhase.UpToDate : UpdatePhase.Idle, manual ? $"Nag {Current.Version} is the latest version." : "Checks for updates every few hours.");
                return;
            }
            Set(UpdatePhase.Downloading, $"Downloading version {manifest.Version}…");
            Ready = await client.DownloadAsync(manifest);
            Set(UpdatePhase.Ready, $"Version {Ready.Version} is ready to install.");
        }
        catch (Exception ex) when (ex is HttpRequestException or IOException or InvalidDataException or TaskCanceledException or UnauthorizedAccessException)
        {
            // A scheduled check that can't reach GitHub is routine (offline, asleep). Only say so if the user asked.
            Set(manual ? UpdatePhase.Failed : UpdatePhase.Idle, manual ? "Couldn't check for updates: " + ex.Message : "Checks for updates every few hours.");
        }
    }

    /// <summary>Swaps the staged files in. Returns the exe to start. The caller starts it and exits.</summary>
    public string Install()
    {
        var staged = Ready ?? throw new InvalidOperationException("No update is ready.");
        try
        {
            UpdateInstaller.Install(staged, installDirectory);
            return executable;
        }
        catch (Exception ex) when (ex is IOException or UnauthorizedAccessException)
        {
            Ready = null;
            Set(UpdatePhase.Failed, "Couldn't install the update: " + ex.Message);
            throw;
        }
    }

    /// <summary>
    /// Run first thing at startup: installs an update that was downloaded but never applied, then starts the new
    /// version and returns true so this process can exit. Any problem discards the update rather than retrying forever.
    /// </summary>
    public static bool ApplyAtStartup(string dataDirectory, string[] args)
    {
        var current = CurrentVersion();
        string? exe = Environment.ProcessPath;
        string? installDirectory = Path.GetDirectoryName(exe);
        if (!current.IsRelease || exe is null || installDirectory is null) return false;
        string root = Path.Combine(dataDirectory, "updates");
        var staged = StagedUpdate.Find(root, current.Build);
        if (staged is null) return false;
        try
        {
            UpdateInstaller.Install(staged, installDirectory);
            Relaunch(exe, args);
            return true;
        }
        catch (Exception ex) when (ex is IOException or UnauthorizedAccessException or System.ComponentModel.Win32Exception)
        {
            StagedUpdate.TryDelete(staged.Directory);
            return false;
        }
    }

    /// <summary>Starts the (new) exe, which waits for this process to exit before taking Nag's single-instance lock.</summary>
    public static void Relaunch(string executable, IEnumerable<string> arguments)
    {
        var info = new ProcessStartInfo(executable) { UseShellExecute = false };
        bool skipNext = false;
        foreach (string argument in arguments)
        {
            if (skipNext) { skipNext = false; continue; }
            if (argument == WaitFlag) { skipNext = true; continue; }
            info.ArgumentList.Add(argument);
        }
        info.ArgumentList.Add(WaitFlag);
        info.ArgumentList.Add(Environment.ProcessId.ToString());
        Process.Start(info)?.Dispose();
    }

    void Set(UpdatePhase phase, string detail)
    {
        Phase = phase; Detail = detail;
        Changed?.Invoke();
    }

    public void Dispose() { timer.Stop(); timer.Dispose(); http.Dispose(); }
}
