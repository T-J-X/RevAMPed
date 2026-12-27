using System.Text.Json;
using System.Text.RegularExpressions;

namespace RevAMPed;

public sealed record Motion(int ResponseMs, int DriftSeconds, int MaxDecorativeFPS, bool ReducedMotionDrift);
public sealed record Contrast(double BodyMinimum, double LargeTextMinimum, double NonTextControlMinimum);
public sealed record Prism(int SchemaVersion, string Name, string Ink, string Porcelain, string Azure,
    string Orchid, string Amber, string Glacier, int[] Space, Motion Motion, Contrast Contrast)
{
    public static Prism Tokens { get; } = Contracts.Read<Prism>("prism-v1.json");
}

public sealed record Study(int SchemaVersion, string Scope, Track[] Tracks, string[] Favourites, string[] Playlist);
public static class Contracts
{
    public static T Read<T>(string name)
    {
        using var stream = typeof(Contracts).Assembly.GetManifestResourceStream(name) ?? throw new InvalidDataException();
        return JsonSerializer.Deserialize<T>(stream, JsonSerializerOptions.Web) ?? throw new InvalidDataException();
    }
}

public sealed record Track(string Id, string Title, string? Artist, string? Album, string? ArtistID,
    string? AlbumID, string? Genre, int? Year, int? ToneHz, long? DurationMs, string[] Art,
    string Extension = ".wav", string Digest = "", long Bytes = 0, string? Format = null,
    int? Number = null, int? Disc = null)
{
    // Display titles may come from a filename or an availability message.
    // Keep that provenance separate from searchable media tags.
    public bool? TitleFromTag { get; init; }
    public string? Codec { get; init; }
    public string? Container { get; init; }
    public string[]? AdditionalGenres { get; init; }
    [System.Text.Json.Serialization.JsonIgnore(Condition = System.Text.Json.Serialization.JsonIgnoreCondition.WhenWritingNull)]
    [System.Text.Json.Serialization.JsonConverter(typeof(AdvisoryConverter))]
    public ContentAdvisory? Advisory { get; init; }
    [System.Text.Json.Serialization.JsonIgnore(Condition = System.Text.Json.Serialization.JsonIgnoreCondition.WhenWritingNull)]
    public SourceQuality? Quality { get; init; }
    public bool SourceInspected { get; init; }
    [System.Text.Json.Serialization.JsonIgnore]
    internal int? ProviderHalfStars { get; init; }
    [System.Text.Json.Serialization.JsonIgnore]
    internal string? Rendition { get; init; }
    [System.Text.Json.Serialization.JsonIgnore]
    public bool Remote => Id.StartsWith("plex-", StringComparison.Ordinal);
    public string DisplayArtist => Artist ?? "Unknown artist";
    public string DisplayAlbum => Album ?? "Unknown album";
    public string AlbumKey => AlbumID ?? Id;
    public string Duration => DurationMs is long ms ? Clock(ms) : "—";

    public bool Matches(string query) => new MusicQuery(query).Matches(this);

    public static string Clock(long milliseconds)
    {
        var time = TimeSpan.FromMilliseconds(Math.Max(0, milliseconds));
        return time.TotalHours >= 1 ? $"{(int)time.TotalHours}:{time.Minutes:00}:{time.Seconds:00}" :
            $"{time.Minutes}:{time.Seconds:00}";
    }
}

public enum Appearance { System, Light, Dark }
public sealed record Preferences(Appearance Theme = Appearance.System, bool Motion = true,
    bool Transparent = true, bool ArtworkColour = true, bool LargeText = false, double Volume = 0.35)
{
    public bool ShowExplicit { get; init; } = true;
    public bool ShowQuality { get; init; }
    public bool ShowCodec { get; init; }
}

public sealed record Occurrence(Guid Id, string TrackID)
{
    public static Occurrence New(string id) => new(Guid.NewGuid(), id);
}

public enum Duplicates { Keep, Skip }
public sealed record Playlist(Guid Id, string Name, Occurrence[] Entries)
{
    public static Playlist New(string name) => new(Guid.NewGuid(), CheckName(name), []);
    public static string CheckName(string name)
    {
        name = name.Trim();
        return name.Length is > 0 and <= 100 && !name.Any(char.IsControl) ? name :
            throw new ArgumentException("Choose a name of 1 to 100 characters.");
    }

    public int RepeatCount(IEnumerable<string> ids)
    {
        var seen = Entries.Select(x => x.TrackID).ToHashSet();
        return ids.Count(id => !seen.Add(id));
    }

    public Playlist Add(IEnumerable<string> ids, Duplicates policy)
    {
        var seen = Entries.Select(x => x.TrackID).ToHashSet();
        var added = ids.Where(x => policy == Duplicates.Keep || seen.Add(x)).Select(Occurrence.New);
        return this with { Entries = [.. Entries, .. added] };
    }

    public Playlist Move(IReadOnlySet<Guid> ids, int step) =>
        this with { Entries = Ordering.Move(Entries, ids, step) };
    public Playlist Remove(IReadOnlySet<Guid> ids) =>
        this with { Entries = Entries.Where(x => !ids.Contains(x.Id)).ToArray() };
}

public static class Ordering
{
    // One stable move per selected block, in canonical order, never in a search projection.
    public static Occurrence[] Move(Occurrence[] rows, IReadOnlySet<Guid> selected, int step)
    {
        if (step is not (1 or -1)) throw new ArgumentOutOfRangeException(nameof(step));
        var result = rows.ToArray();
        for (int n = 1; n < result.Length; n++)
        {
            int i = step < 0 ? n : result.Length - n - 1;
            if (selected.Contains(result[i].Id) && !selected.Contains(result[i + step].Id))
                (result[i], result[i + step]) = (result[i + step], result[i]);
        }
        return result;
    }
}

// A pin is an intentional saved snapshot, independent of a playlist's current membership.
// A verified imported original is already protected. Pinning never creates a second copy.
public sealed record OfflineSet(Guid Id, string Name, string[] TrackIDs, DateTimeOffset SavedAt);
public sealed record LocalRating(string TrackID, int HalfStars);
public sealed record Library(int SchemaVersion, string Scope, Track[] Tracks, string[] Favourites, LocalRating[] Ratings,
    Playlist[] Playlists, OfflineSet[] Saved, ListeningQueue Queue, Preferences Options)
{
    public const string Device = "device-v1";
    public const string Study = "study-v1";
    public static Library Empty(string scope) => new(1, scope, [], [], [], [], [], new(), new());

    public Library Save(Playlist playlist) => this with
    {
        Playlists = [playlist, .. Playlists.Where(x => x.Id != playlist.Id)]
    };

    public Library Favourite(string id) => this with
    {
        Favourites = Favourites.Contains(id) ? Favourites.Where(x => x != id).ToArray() : [id, .. Favourites]
    };

    public Library Rate(string id, int? halfStars)
    {
        if (halfStars is < 1 or > 10) throw new ArgumentOutOfRangeException(nameof(halfStars));
        var others = Ratings.Where(x => x.TrackID != id);
        return this with { Ratings = halfStars is int value ? [new(id, value), .. others] : [.. others] };
    }

    public Library Pin(string name, string[] ids) => this with
    {
        Saved = [new(Guid.NewGuid(), name, ids.ToArray(), DateTimeOffset.UtcNow), .. Saved]
    };

    public Library Unpin(Guid id) => this with { Saved = Saved.Where(x => x.Id != id).ToArray() };
    public long UniqueSavedBytes()
    {
        var pins = Saved.SelectMany(set => set.TrackIDs).ToHashSet();
        return Tracks.Where(x => pins.Contains(x.Id)).DistinctBy(x => x.Digest).Sum(x => x.Bytes);
    }

    public void Validate(string expectedScope)
    {
        static void Require(bool value) { if (!value) throw new InvalidDataException(); }
        Require(SchemaVersion == 1 && Scope is Device or Study && Scope == expectedScope);
        Require(Options.Volume is >= 0 and <= 1 && Enum.IsDefined(Options.Theme));
        Require(Tracks.Length <= 100_000);
        var ids = new HashSet<string>();
        foreach (var t in Tracks)
        {
            Require(ids.Add(t.Id) && t.Title.Length is >= 1 and <= 512 && t.Bytes > 0 &&
                (t.DurationMs == null || t.DurationMs is > 0 and <= 604800000));
            Require(t.Art.Length == 3 && t.Art.All(x => Regex.IsMatch(x, @"\A#[A-Fa-f0-9]{6}\z")));
            Require(Vault.ValidAddress(t));
            Require(t.Codec?.Length is not > 128 && t.Container?.Length is not > 128 &&
                (t.AdditionalGenres == null || (t.AdditionalGenres.Length <= 63 &&
                t.AdditionalGenres.All(value => value is { Length: > 0 and <= 512 }))));
            Require(Scope == Study ? t.ToneHz is >= 80 and <= 1200 && Regex.IsMatch(t.Id, @"\At[0-9]{2}\z")
                                   : t.ToneHz == null && t.Id == t.Digest);
        }

        CheckCollections(ids);
    }

    internal void CheckCollections(IReadOnlySet<string> ids)
    {
        static void Require(bool value) { if (!value) throw new InvalidDataException(); }
        var occurrences = new HashSet<Guid>();
        void Check(Occurrence[] entries)
        {
            Require(entries.Length <= 100_000);
            foreach (var entry in entries) Require(entry.Id != Guid.Empty && occurrences.Add(entry.Id) && ids.Contains(entry.TrackID));
        }

        Require(Favourites.All(ids.Contains) && Favourites.Distinct().Count() == Favourites.Length);
        Require(Ratings.All(r => ids.Contains(r.TrackID) && r.HalfStars is >= 1 and <= 10));
        Require(Ratings.DistinctBy(x => x.TrackID).Count() == Ratings.Length);
        Require(Playlists.DistinctBy(p => p.Id).Count() == Playlists.Length);
        foreach (var list in Playlists) { Require(Playlist.CheckName(list.Name) == list.Name); Check(list.Entries); }
        Require(Saved.DistinctBy(s => s.Id).Count() == Saved.Length);
        foreach (var set in Saved)
            Require(set.Name.Length is >= 1 and <= 512 && set.TrackIDs.Length > 0 && set.TrackIDs.All(id => ids.Contains(id) && !id.StartsWith("plex-", StringComparison.Ordinal)));
        Check(Queue.Entries);
        Queue.Validate();
    }
}
