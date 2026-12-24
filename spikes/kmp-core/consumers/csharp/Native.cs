using System.Runtime.InteropServices;

namespace NagRules.Consumer;

// P/Invoke declarations for spikes/kmp-core/src/nativeMain/.../CApi.kt. "nagrules" resolves to
// nagrules.dll on Windows and libnagrules.dylib on macOS.
static partial class Native
{
    const string Library = "nagrules";

    public const int Ok = 0, NotAllowed = 1, InvalidArgument = 2, InternalError = 3;
    public const long NoTime = long.MinValue;

    [LibraryImport(Library, EntryPoint = "nag_escalation_interval")]
    public static partial int EscalationInterval(int escalation, double baseSeconds, double overdueSeconds, out double interval);

    [LibraryImport(Library, EntryPoint = "nag_escalation_next_tightening")]
    public static partial int EscalationNextTightening(int escalation, double baseSeconds, double overdueSeconds, out double boundary);

    [LibraryImport(Library, EntryPoint = "nag_can_snooze")]
    public static partial int CanSnooze(long startAt, int finished, int archived, int maxSnoozes, int snoozeCount, long now, out int canSnooze);

    [LibraryImport(Library, EntryPoint = "nag_snooze")]
    public static partial int Snooze(
        long startAt, int finished, int archived, int maxSnoozes, int snoozeCount, long snoozedUntil,
        long now, int minutes, out int snoozeCountAfter, out long snoozedUntilAfter);

    [LibraryImport(Library, EntryPoint = "nag_complete")]
    public static partial int Complete(
        long startAt, int finished, int archived, int maxSnoozes, int snoozeCount, long snoozedUntil,
        out int snoozeCountAfter, out long snoozedUntilAfter);

    [LibraryImport(Library, EntryPoint = "nag_snooze_json", StringMarshalling = StringMarshalling.Utf8)]
    private static partial IntPtr SnoozeJsonRaw(string request);

    [LibraryImport(Library, EntryPoint = "nag_free")]
    private static partial void Free(IntPtr pointer);

    /// The library allocates the result; copy it into a managed string, then hand it back to free.
    public static string SnoozeJson(string request)
    {
        IntPtr result = SnoozeJsonRaw(request);
        try { return Marshal.PtrToStringUTF8(result) ?? throw new InvalidOperationException("null result"); }
        finally { Free(result); }
    }
}
