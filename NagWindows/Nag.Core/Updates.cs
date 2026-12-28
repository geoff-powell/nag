using System.IO.Compression;
using System.Security.Cryptography;
using System.Text.Json;
using System.Text.Json.Serialization;

namespace Nag.Core;

/// <summary>The running build, read from the assembly's informational version ("1.0.1+4001234").</summary>
public readonly record struct AppVersion(string Version, long Build)
{
    // Build 0 means a local build. Local builds never update themselves.
    public bool IsRelease => Build > 0;

    public static AppVersion Parse(string? informationalVersion)
    {
        if (string.IsNullOrWhiteSpace(informationalVersion)) return new("0", 0);
        int plus = informationalVersion.IndexOf('+');
        if (plus < 0) return new(informationalVersion, 0);
        bool numeric = long.TryParse(informationalVersion[(plus + 1)..], out long build) && build > 0;
        return new(informationalVersion[..plus], numeric ? build : 0);
    }
}

/// <summary>The latest Windows build, as published in windows-update.json on the "updates" release.</summary>
public sealed record UpdateManifest
{
    public const string AllowedPrefix = "https://github.com/geoff-powell/nag/releases/download/";
    public const long MaxSize = 500L * 1024 * 1024;
    static readonly JsonSerializerOptions Options = new() { PropertyNameCaseInsensitive = true };

    [JsonRequired] public string Version { get; init; } = "";
    [JsonRequired] public long Build { get; init; }
    [JsonRequired] public string Url { get; init; } = "";
    [JsonRequired] public string Sha256 { get; init; } = "";
    [JsonRequired] public long Size { get; init; }
    public string? NotesUrl { get; init; }

    public static UpdateManifest Parse(string json)
    {
        UpdateManifest manifest;
        try { manifest = JsonSerializer.Deserialize<UpdateManifest>(json, Options) ?? throw new InvalidDataException("The update manifest is empty."); }
        catch (JsonException ex) { throw new InvalidDataException("The update manifest is not valid.", ex); }
        manifest.Validate();
        return manifest;
    }

    public void Validate()
    {
        if (string.IsNullOrWhiteSpace(Version) || Build <= 0)
            throw new InvalidDataException("The update manifest has no version.");
        if (!Url.StartsWith(AllowedPrefix, StringComparison.Ordinal) || !Url.EndsWith(".zip", StringComparison.OrdinalIgnoreCase))
            throw new InvalidDataException("The update is not hosted on Nag's GitHub releases.");
        if (Sha256.Length != 64 || !Sha256.All(Uri.IsHexDigit))
            throw new InvalidDataException("The update manifest has no valid SHA-256.");
        if (Size is <= 0 or > MaxSize)
            throw new InvalidDataException("The update has an unexpected size.");
    }
}

/// <summary>An update that has been downloaded, checked and unpacked, and is waiting to replace the running app.</summary>
public sealed record StagedUpdate(string Version, long Build, string Directory)
{
    public const string Marker = "staged.json";
    public const string Executable = "Nag.exe";

    /// <summary>The newest complete staged update that's newer than the running build. Anything else is discarded.</summary>
    public static StagedUpdate? Find(string stagingRoot, long currentBuild)
    {
        if (!System.IO.Directory.Exists(stagingRoot)) return null;
        StagedUpdate? best = null;
        foreach (string directory in System.IO.Directory.EnumerateDirectories(stagingRoot))
        {
            var staged = Read(directory);
            if (staged is not null && staged.Build > currentBuild && (best is null || staged.Build > best.Build)) best = staged;
        }
        foreach (string directory in System.IO.Directory.EnumerateDirectories(stagingRoot))
            if (best is null || !string.Equals(directory, best.Directory, StringComparison.OrdinalIgnoreCase)) TryDelete(directory);
        return best;
    }

    static StagedUpdate? Read(string directory)
    {
        try
        {
            string marker = Path.Combine(directory, Marker);
            if (!File.Exists(marker) || !File.Exists(Path.Combine(directory, Executable))) return null;
            var info = JsonSerializer.Deserialize<StagedInfo>(File.ReadAllText(marker));
            return info is { Build: > 0 } && !string.IsNullOrWhiteSpace(info.Version) ? new(info.Version, info.Build, directory) : null;
        }
        catch (Exception ex) when (ex is IOException or JsonException or UnauthorizedAccessException) { return null; }
    }

    internal static void Write(string directory, string version, long build) =>
        File.WriteAllText(Path.Combine(directory, Marker), JsonSerializer.Serialize(new StagedInfo(version, build)));

    public static void TryDelete(string directory)
    {
        try { System.IO.Directory.Delete(directory, true); }
        catch (Exception ex) when (ex is IOException or UnauthorizedAccessException) { }
    }

    sealed record StagedInfo(string Version, long Build);
}

/// <summary>Looks for a newer build and stages it. Never touches the installed app; see <see cref="UpdateInstaller"/>.</summary>
public sealed class UpdateClient(HttpClient http, string manifestUrl, string directory)
{
    public const string DefaultManifestUrl = UpdateManifest.AllowedPrefix + "updates/windows-update.json";
    const int MaxManifestBytes = 64 * 1024;

    public string StagingRoot => Path.Combine(directory, "updates");

    /// <summary>The published build if it's newer than <paramref name="currentBuild"/>, otherwise null.</summary>
    public async Task<UpdateManifest?> CheckAsync(long currentBuild, CancellationToken cancellation = default)
    {
        using var response = await http.GetAsync(manifestUrl, HttpCompletionOption.ResponseHeadersRead, cancellation);
        response.EnsureSuccessStatusCode();
        await using var stream = await response.Content.ReadAsStreamAsync(cancellation);
        var buffer = new MemoryStream();
        var chunk = new byte[8192];
        int read;
        while ((read = await stream.ReadAsync(chunk, cancellation)) > 0)
        {
            buffer.Write(chunk, 0, read);
            if (buffer.Length > MaxManifestBytes) throw new InvalidDataException("The update manifest is too large.");
        }
        var manifest = UpdateManifest.Parse(System.Text.Encoding.UTF8.GetString(buffer.GetBuffer(), 0, (int)buffer.Length).TrimStart('\uFEFF'));
        return manifest.Build > currentBuild ? manifest : null;
    }

    /// <summary>Downloads the zip, checks its size and SHA-256, and unpacks it next to the app's data.</summary>
    public async Task<StagedUpdate> DownloadAsync(UpdateManifest manifest, CancellationToken cancellation = default)
    {
        manifest.Validate();
        Directory.CreateDirectory(StagingRoot);
        string zip = Path.Combine(StagingRoot, $"Nag-{manifest.Build}.zip.part");
        string unpacking = Path.Combine(StagingRoot, manifest.Build + ".unpacking");
        string final = Path.Combine(StagingRoot, manifest.Build.ToString());
        try
        {
            using var response = await http.GetAsync(manifest.Url, HttpCompletionOption.ResponseHeadersRead, cancellation);
            response.EnsureSuccessStatusCode();
            using (var sha = SHA256.Create())
            {
                long total = 0;
                await using (var source = await response.Content.ReadAsStreamAsync(cancellation))
                await using (var target = new FileStream(zip, FileMode.Create, FileAccess.Write, FileShare.None))
                {
                    var chunk = new byte[81920];
                    int read;
                    while ((read = await source.ReadAsync(chunk, cancellation)) > 0)
                    {
                        total += read;
                        if (total > manifest.Size) throw new InvalidDataException("The download is larger than the update manifest says.");
                        sha.TransformBlock(chunk, 0, read, null, 0);
                        await target.WriteAsync(chunk.AsMemory(0, read), cancellation);
                    }
                }
                sha.TransformFinalBlock([], 0, 0);
                if (total != manifest.Size) throw new InvalidDataException("The download is incomplete.");
                if (!string.Equals(Convert.ToHexString(sha.Hash!), manifest.Sha256, StringComparison.OrdinalIgnoreCase))
                    throw new InvalidDataException("The download does not match its SHA-256. It was not installed.");
            }
            if (Directory.Exists(unpacking)) Directory.Delete(unpacking, true);
            Extract(zip, unpacking);
            if (!File.Exists(Path.Combine(unpacking, StagedUpdate.Executable)))
                throw new InvalidDataException("The update does not contain Nag.exe.");
            StagedUpdate.Write(unpacking, manifest.Version, manifest.Build);
            if (Directory.Exists(final)) Directory.Delete(final, true);
            Directory.Move(unpacking, final);
            return new(manifest.Version, manifest.Build, final);
        }
        catch
        {
            StagedUpdate.TryDelete(unpacking);
            throw;
        }
        finally { try { File.Delete(zip); } catch (IOException) { } }
    }

    static void Extract(string zipPath, string destination)
    {
        Directory.CreateDirectory(destination);
        string root = Path.GetFullPath(destination) + Path.DirectorySeparatorChar;
        long total = 0;
        using var archive = ZipFile.OpenRead(zipPath);
        foreach (var entry in archive.Entries)
        {
            string target = Path.GetFullPath(Path.Combine(destination, entry.FullName));
            if (!target.StartsWith(root, StringComparison.OrdinalIgnoreCase)) throw new InvalidDataException("The update contains a file outside its folder.");
            if (entry.FullName.EndsWith('/') || entry.FullName.EndsWith('\\')) { Directory.CreateDirectory(target); continue; }
            total += entry.Length;
            if (total > UpdateManifest.MaxSize * 2) throw new InvalidDataException("The update unpacks to an unexpected size.");
            Directory.CreateDirectory(Path.GetDirectoryName(target)!);
            entry.ExtractToFile(target, true);
        }
    }
}

public static class UpdateInstaller
{
    /// <summary>
    /// Replaces the installed files with the staged ones. A running Windows exe can be renamed but not overwritten, so
    /// each existing file moves to "name.old" first. If anything fails, the old files are put back.
    /// </summary>
    public static void Install(StagedUpdate staged, string installDirectory)
    {
        var moved = new List<(string Target, string Backup)>();
        var added = new List<string>();
        try
        {
            foreach (string source in Directory.EnumerateFiles(staged.Directory, "*", SearchOption.AllDirectories))
            {
                string relative = Path.GetRelativePath(staged.Directory, source);
                if (relative == StagedUpdate.Marker) continue;
                string target = Path.Combine(installDirectory, relative);
                Directory.CreateDirectory(Path.GetDirectoryName(target)!);
                if (File.Exists(target))
                {
                    string backup = target + ".old";
                    try { File.Delete(backup); } catch (Exception ex) when (ex is IOException or UnauthorizedAccessException) { }
                    if (File.Exists(backup)) backup = $"{target}.{Guid.NewGuid():N}.old";
                    File.Move(target, backup);
                    moved.Add((target, backup));
                }
                else added.Add(target);
                File.Copy(source, target);
            }
        }
        catch
        {
            foreach (string path in added) try { File.Delete(path); } catch (Exception ex) when (ex is IOException or UnauthorizedAccessException) { }
            foreach (var (target, backup) in Enumerable.Reverse(moved))
            {
                try { File.Delete(target); File.Move(backup, target); }
                catch (Exception ex) when (ex is IOException or UnauthorizedAccessException) { }
            }
            throw;
        }
        StagedUpdate.TryDelete(staged.Directory);
    }

    /// <summary>Removes the files an earlier update moved aside. Whatever is still in use stays until next time.</summary>
    public static void CleanUp(string installDirectory)
    {
        if (!Directory.Exists(installDirectory)) return;
        foreach (string path in Directory.EnumerateFiles(installDirectory, "*.old"))
        {
            string name = Path.GetFileName(path);
            if (!(name.StartsWith("Nag.exe.", StringComparison.OrdinalIgnoreCase)
                || name.StartsWith("README.md.", StringComparison.OrdinalIgnoreCase)
                || name.StartsWith("VERIFICATION.md.", StringComparison.OrdinalIgnoreCase))) continue;
            try { File.Delete(path); } catch (Exception ex) when (ex is IOException or UnauthorizedAccessException) { }
        }
    }
}
