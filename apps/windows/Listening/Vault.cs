using System.Security.Cryptography;
using System.Text;
using System.Text.RegularExpressions;

namespace RevAMPed;

public sealed record MediaInfo(string? Title, string? Artist, string? Album, string? AlbumArtist, string? Genre,
    int? Year, long? DurationMs, string? Format, int? Number, int? Disc, byte[]? Thumbnail = null, string[]? Palette = null)
{
    public string? Codec { get; init; }
    public string? Container { get; init; }
    public string[]? AdditionalGenres { get; init; }
    public ContentAdvisory? Advisory { get; init; }
    public SourceQuality? Quality { get; init; }
}

public sealed class Vault
{
    // Extensions constrain app-owned paths and determine which files can be probed.
    // They never assert decoder availability or output quality.
    public static readonly IReadOnlyList<string> Extensions = Array.AsReadOnly(
        new[] { ".wav", ".flac", ".mp3", ".m4a", ".aac", ".ogg", ".opus", ".wma", ".aiff", ".aif" });
    private readonly string originals;
    private readonly string scope;
    private const long MaxFileSize = 4L * 1024 * 1024 * 1024;
    private const long DiskReserve = 128L * 1024 * 1024;

    public Vault(string dataRoot, string expectedScope)
    {
        scope = expectedScope;
        if (scope is not (Library.Device or Library.Study)) throw new ArgumentException(nameof(expectedScope));
        originals = Path.Combine(dataRoot, scope, "Originals");
        Directory.CreateDirectory(originals);
        if (File.GetAttributes(originals).HasFlag(FileAttributes.ReparsePoint)) throw new InvalidDataException();
    }

    public static bool ValidAddress(Track track) => Extensions.Contains(track.Extension) &&
        Regex.IsMatch(track.Digest, @"\A[0-9a-f]{64}\z");

    // The byte count is measured during import. Never let a refreshed row
    // inherit an earlier verification from its identifier or path alone.
    internal static bool SameOriginal(Track? previous, Track? current) =>
        previous is { Remote: false, Bytes: > 0 and <= MaxFileSize } && current != null &&
        previous.Id == current.Id && previous.Bytes == current.Bytes &&
        previous.Extension == current.Extension && previous.Digest == current.Digest &&
        previous.ToneHz == current.ToneHz &&
        (previous.ToneHz != null || previous.Id == previous.Digest) && ValidAddress(previous);

    internal static bool ApplyVerification(HashSet<string> verified, IReadOnlyDictionary<string, Track> catalog,
        Track inspected, bool valid)
    {
        if (!SameOriginal(inspected, catalog.GetValueOrDefault(inspected.Id))) return false;
        if (valid) verified.Add(inspected.Id);
        else verified.Remove(inspected.Id);
        return valid;
    }

    public string PathFor(Track track)
    {
        if (!ValidAddress(track) || (scope == Library.Study) != (track.ToneHz != null)) throw new InvalidDataException();
        return Path.Combine(originals, track.Digest + track.Extension);
    }

    public string CoverFor(Track track) => PathFor(track) + ".cover";

    // The caller holds this handle through playback. On Windows the share mode
    // rejects concurrent writes and deletion between verification and decoding.
    public async Task<FileStream> OpenVerified(Track track, CancellationToken cancellation)
    {
        var path = PathFor(track);
        if (File.GetAttributes(path).HasFlag(FileAttributes.ReparsePoint)) throw new InvalidDataException();
        var stream = new FileStream(path, FileMode.Open, FileAccess.Read, FileShare.Read, 65536,
            FileOptions.Asynchronous | FileOptions.SequentialScan);
        try
        {
            if (stream.Length != track.Bytes || stream.Length is <= 0 or > MaxFileSize ||
                Convert.ToHexStringLower(await SHA256.HashDataAsync(stream, cancellation).ConfigureAwait(false)) != track.Digest)
                throw new InvalidDataException();
            stream.Position = 0;
            return stream;
        }
        catch { await stream.DisposeAsync(); throw; }
    }

    public async Task<bool> Verify(Track track, CancellationToken cancellation)
    {
        try { await using var stream = await OpenVerified(track, cancellation); return true; }
        catch (Exception ex) when (ex is IOException or UnauthorizedAccessException or InvalidDataException) { return false; }
    }

    public async Task<Track> Import(string selectedPath, Func<string, CancellationToken, Task<MediaInfo>> probe,
        CancellationToken cancellation, IReadOnlyList<Track>? known = null)
    {
        if (scope != Library.Device) throw new InvalidOperationException();
        var ext = Path.GetExtension(selectedPath).ToLowerInvariant();
        if (!Extensions.Contains(ext)) throw new InvalidDataException();
        await using var source = new FileStream(selectedPath, FileMode.Open, FileAccess.Read, FileShare.Read,
            65536, FileOptions.Asynchronous | FileOptions.SequentialScan);
        if (source.Length is <= 0 or > MaxFileSize) throw new InvalidDataException();
        if (new DriveInfo(Path.GetPathRoot(originals)!).AvailableFreeSpace < source.Length + DiskReserve)
            throw new IOException("Space for the original and storage reserve is required.");

        var staging = Path.Combine(originals, $"{Guid.NewGuid():N}.part{ext}");
        try
        {
            string digest;
            await using (var file = new FileStream(staging, FileMode.CreateNew, FileAccess.ReadWrite, FileShare.None,
                65536, FileOptions.Asynchronous | FileOptions.SequentialScan))
            {
                using var hash = IncrementalHash.CreateHash(HashAlgorithmName.SHA256);
                var buffer = new byte[65536];
                int length;
                while ((length = await source.ReadAsync(buffer, cancellation)) != 0)
                {
                    if (file.Position + length > MaxFileSize) throw new InvalidDataException();
                    hash.AppendData(buffer, 0, length);
                    await file.WriteAsync(buffer.AsMemory(0, length), cancellation);
                }
                file.Flush(true);
                digest = Convert.ToHexStringLower(hash.GetHashAndReset());
                if (file.Length != source.Length) throw new InvalidDataException();
            }

            var existing = known?.FirstOrDefault(t => t.Id == digest && t.Digest == digest && t.ToneHz == null);
            // The next explicit import of an untagged legacy copy may refresh
            // its metadata. Never infer fields from its recorded extension.
            // The selected bytes have the same digest. A stale manifest size
            // must still pass verification against the retained file before
            // it can be corrected. Keep previously inspected private tags.
            Track? inspected = null;
            if (existing is { TitleFromTag: not null, SourceInspected: true })
            {
                inspected = existing.Bytes == source.Length ? existing : existing with { Bytes = source.Length };
                if (await Verify(inspected, cancellation)) return inspected;
            }
            var info = await probe(staging, cancellation);
            string? Clean(string? value) => !string.IsNullOrWhiteSpace(value) && value.Length <= 512
                ? new string(value.Trim().Select(c => char.IsControl(c) ? ' ' : c).ToArray()) : null;
            var artist = Clean(info.Artist);
            var album = Clean(info.Album);
            var albumArtist = Clean(info.AlbumArtist) ?? artist;
            string? albumID = albumArtist == null || album == null ? null :
                string.Join('\u001F', albumArtist, album, info.Year?.ToString());
            var prism = Prism.Tokens;
            var title = Clean(info.Title);
            var track = inspected ?? new Track(digest, title ?? Clean(Path.GetFileNameWithoutExtension(selectedPath)) ?? "Untitled",
                artist, album, artist, albumID, Clean(info.Genre), info.Year is > 0 and <= 9999 ? info.Year : null,
                null, info.DurationMs, info.Palette ?? [prism.Azure, prism.Orchid, prism.Ink],
                existing?.Extension ?? ext, digest, source.Length, Clean(info.Format), info.Number, info.Disc)
            {
                TitleFromTag = title != null,
                Advisory = info.Advisory is ContentAdvisory.Explicit or ContentAdvisory.Clean ? info.Advisory : null,
                Quality = info.Quality is { } facts ? SourceQuality.FromSource(facts.Bits, facts.Hertz, facts.Kbps) : null,
                SourceInspected = true,
                Codec = Clean(info.Codec) is { Length: <= 128 } codec ? codec : null,
                Container = Clean(info.Container) is { Length: <= 128 } container ? container : null,
                AdditionalGenres = info.AdditionalGenres?.Take(63).Select(Clean).OfType<string>().Distinct().ToArray()
            };
            var destination = PathFor(track);
            cancellation.ThrowIfCancellationRequested();
            if (!File.Exists(destination)) File.Move(staging, destination);
            else if (!await Verify(track, cancellation))
            {
                // Preserve a damaged prior copy for recovery. Replace only with
                // a separately verified, byte-identical re-import of the same digest.
                await using (var repair = File.OpenRead(staging))
                    if (Convert.ToHexStringLower(await SHA256.HashDataAsync(repair, cancellation)) != digest)
                        throw new InvalidDataException();
                File.Replace(staging, destination, destination + $".{Guid.NewGuid():N}.damaged");
            }
            if (!await Verify(track, cancellation)) throw new InvalidDataException();
            if (inspected == null && info.Thumbnail is { Length: > 0 and <= 2097152 } picture)
            {
                try { await File.WriteAllBytesAsync(CoverFor(track), picture, cancellation); }
                catch (Exception ex) when (ex is IOException or UnauthorizedAccessException) { /* artwork is optional */ }
            }
            return track;
        }
        finally { File.Delete(staging); }
    }

    public async Task<Library> CreateStudy(CancellationToken cancellation)
    {
        if (scope != Library.Study) throw new InvalidOperationException();
        var fixture = Contracts.Read<Study>("study-v1.json");
        if (fixture.SchemaVersion != 1 || fixture.Scope != Library.Study) throw new InvalidDataException();
        var tracks = new List<Track>();
        foreach (var template in fixture.Tracks)
        {
            cancellation.ThrowIfCancellationRequested();
            var wave = DiagnosticTone(template.ToneHz!.Value, (int)template.DurationMs!.Value);
            var track = template with
            {
                Digest = Convert.ToHexStringLower(SHA256.HashData(wave)),
                Bytes = wave.Length, Format = "PCM · WAV · 16 bit · 48 kHz · mono",
                TitleFromTag = true, Codec = "PCM", Container = "WAV",
                Quality = new(16, 48000, 768), SourceInspected = true
            };
            var path = PathFor(track);
            var temp = path + $".{Guid.NewGuid():N}.part";
            try
            {
                await File.WriteAllBytesAsync(temp, wave, cancellation);
                File.Move(temp, path, overwrite: true);
            }
            finally { File.Delete(temp); }
            if (!await Verify(track, cancellation)) throw new InvalidDataException();
            tracks.Add(track);
        }
        var list = Playlist.New("Prism studies").Add(fixture.Playlist, Duplicates.Keep);
        var state = Library.Empty(scope) with
        {
            Tracks = tracks.ToArray(), Favourites = fixture.Favourites, Playlists = [list],
            Queue = new ListeningQueue().Enqueue(fixture.Playlist, Placement.End)
        };
        state.Validate(scope);
        return state;
    }

    // A previous study manifest omitted the separate encoding tags. Confirm
    // the exact generated bytes by digest before restoring that information.
    internal static Library RefreshStudy(Library saved, CancellationToken cancellation)
    {
        if (saved.Scope != Library.Study || saved.Tracks.All(t => t.TitleFromTag != null && t.SourceInspected &&
            t.Codec != null && t.Quality != null)) return saved;
        var fixtures = Contracts.Read<Study>("study-v1.json").Tracks.ToDictionary(t => t.Id);
        Track Refresh(Track track)
        {
            cancellation.ThrowIfCancellationRequested();
            if ((track.TitleFromTag != null && track.SourceInspected && track.Codec != null && track.Quality != null) ||
                !fixtures.TryGetValue(track.Id, out var fixture) ||
                fixture.ToneHz != track.ToneHz || fixture.DurationMs != track.DurationMs ||
                fixture.ToneHz is not int hz || fixture.DurationMs is not long duration) return track;
            var digest = Convert.ToHexStringLower(SHA256.HashData(DiagnosticTone(hz, checked((int)duration))));
            if (digest != track.Digest) return track;
            return track with { TitleFromTag = track.Title == fixture.Title, Codec = "PCM", Container = "WAV",
                Quality = new(16, 48000, 768), SourceInspected = true };
        }
        return saved with { Tracks = saved.Tracks.Select(Refresh).ToArray() };
    }

    // A quiet, single-frequency diagnostic tone per track. No melody or recordings.
    public static byte[] DiagnosticTone(int hertz, int durationMs)
    {
        if (hertz is < 80 or > 1200 || durationMs is < 100 or > 30_000) throw new InvalidDataException();
        const int sampleRate = 48000;
        int frames = durationMs * 48;
        using var output = new MemoryStream(44 + frames * 2);
        using var writer = new BinaryWriter(output, Encoding.ASCII, true);
        writer.Write("RIFF"u8); writer.Write(36 + frames * 2); writer.Write("WAVEfmt "u8);
        writer.Write(16); writer.Write((short)1); writer.Write((short)1); writer.Write(sampleRate);
        writer.Write(sampleRate * 2); writer.Write((short)2); writer.Write((short)16);
        writer.Write("data"u8); writer.Write(frames * 2);
        for (int i = 0; i < frames; ++i)
        {
            double edge = Math.Min(1, Math.Min(i, frames - i - 1) / 960.0);
            writer.Write((short)(1500 * edge * Math.Sin(2 * Math.PI * hertz * i / sampleRate)));
        }
        return output.ToArray();
    }
}
