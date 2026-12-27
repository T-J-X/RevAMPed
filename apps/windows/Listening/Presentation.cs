namespace RevAMPed;

// Startup and Connected Services share this decision. No command line can
// select a provider, inject a credential or auto-open a protected library.
internal sealed class WindowsLaunch
{
    internal bool Study { get; }
    internal string Scope => Study ? Library.Study : Library.Device;
    internal WindowsLaunch(string[] args) => Study = args.Contains("--study", StringComparer.OrdinalIgnoreCase);

    internal PlexSession? Connection(IPrivateStore store, HttpMessageHandler? injected = null,
        TimeProvider? clock = null, Func<CancellationToken, Task>? wait = null) =>
        Study ? null : new PlexSession(store, injected, clock, wait);
}

// Size in logical units before the user's text/control scale. Only the smallest
// work areas need an outer scroller. Track and album content scroll independently.
internal readonly record struct WindowFit(double Width, double Height)
{
    internal bool Compact => Width < 975;
    internal bool Narrow => Width < 840;
    internal bool Small => Width < 670 || Height < 495;
    internal static (double Width, double Height) Minimum(double workWidth, double workHeight) =>
        (Math.Min(624, workWidth * .88), Math.Min(444, workHeight * .88));

    internal static WindowFit Measure(double width, double height, double scale,
        double verticalBar = 18, double horizontalBar = 18)
    {
        const double minW = 466, minH = 340;
        double usableW = width - 1, usableH = height - 1;
        bool vertical = usableH < minH * scale;
        bool horizontal = usableW - (vertical ? verticalBar : 0) < minW * scale;
        vertical |= usableH - (horizontal ? horizontalBar : 0) < minH * scale;
        return new(Math.Max(minW, (usableW - (vertical ? verticalBar : 0)) / scale),
            Math.Max(minH, (usableH - (horizontal ? horizontalBar : 0)) / scale));
    }

    internal static int Columns(double available) => Math.Clamp((int)(available / 158), 2, 7);
    internal static double HeaderCap(double height) => Math.Max(36, height * .37);
    internal static double FooterCap(double height) => Math.Max(36, height * .23);
}

// Ordered snapshots without stable occurrence IDs are immutable, so their
// position can distinguish duplicate songs. Mutable lists always use the ID.
internal readonly record struct RowAnchor(string TrackID, Guid? Occurrence, int SnapshotPosition)
{
    internal static RowAnchor For(string id, Guid? occurrence, int position) =>
        new(id, occurrence, occurrence == null ? position : 0);
}

internal static class ListeningLabels
{
    internal static string Row(Track track, int position, int count, string status) =>
        $"{track.Title}, {track.DisplayArtist}, {track.DisplayAlbum}, {position} of {count}" +
            (string.IsNullOrEmpty(status) ? "" : ", " + status);

    internal static string Time(long milliseconds)
    {
        long seconds = Math.Max(milliseconds, 0) / 1000;
        List<string> units = [];
        void Unit(long number, string unit) => units.Add($"{number} {unit}" + (number == 1 ? "" : "s"));
        if (seconds >= 3600) Unit(seconds / 3600, "hour");
        if (seconds / 60 % 60 > 0) Unit(seconds / 60 % 60, "minute");
        if (seconds % 60 > 0 || units.Count == 0) Unit(seconds % 60, "second");
        return string.Join(" ", units);
    }

    internal static string Seek(long elapsed, long? total) =>
        $"{Time(elapsed)} elapsed" + (total is > 0 ? $" of {Time(total.Value)}" : ", duration unknown");
    internal static long Milliseconds(double seconds) => (long)Math.Round(Math.Max(0, seconds) * 1000);
}

// A fixed, tiny BGRA sample after image admission. Ignore nearly transparent,
// desaturated and isolated pixels. The first actual pixel represents each bin.
internal static class ArtworkPalette
{
    internal const int Side = 24;
    internal static string[] Sample(byte[] pixels)
    {
        if (pixels.Length != Side * Side * 4) throw new InvalidDataException();
        var vivid = Enumerable.Range(0, Side * Side)
            .Select(i => (R: (int)pixels[i * 4 + 2], G: (int)pixels[i * 4 + 1], B: (int)pixels[i * 4], A: pixels[i * 4 + 3]))
            .Where(c => c.A > 192 && Math.Max(c.R, Math.Max(c.G, c.B)) - Math.Min(c.R, Math.Min(c.G, c.B)) > 30)
            .GroupBy(c => (c.R >> 5, c.G >> 5, c.B >> 5))
            .Where(g => g.Count() >= 6).OrderByDescending(g => g.Count())
            .Select(g => g.First()).ToArray();
        var seed = Prism.Tokens;
        static string Hex((int R, int G, int B, byte A) c) => $"#{c.R:X2}{c.G:X2}{c.B:X2}";
        if (vivid.Length == 0) return [seed.Azure, seed.Orchid, seed.Ink];
        var first = vivid[0];
        var second = vivid.Skip(1).Where(c => Math.Abs(first.R - c.R) + Math.Abs(first.G - c.G) + Math.Abs(first.B - c.B) >= 100)
            .Select(Hex).FirstOrDefault();
        return [Hex(first), second ?? seed.Glacier, seed.Ink];
    }

    internal static bool CanApply(Track? selected, string key, EffectPolicy policy, bool currentCache, CancellationToken lifetime) =>
        currentCache && !lifetime.IsCancellationRequested && policy.Colour &&
        selected is { Remote: true } && selected.AlbumKey == key;
}
