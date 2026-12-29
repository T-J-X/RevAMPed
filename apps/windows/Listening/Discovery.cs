using System.Runtime.InteropServices;
using System.Text;

namespace RevAMPed;

public sealed record Suggestion(Track Track, string Reason, Track Evidence);
internal enum MixBasis { Song, Personal, Playlists }
public sealed record Mix(Suggestion[] Items, string? Problem = null)
{
    internal string Summary { get; init; } = "";
    internal MixBasis Basis { get; init; }
}

// A song request retains the actual recording, never just a name or a track
// number. The live controller also checks the owning presentation.
internal sealed record MixRequest(Track? Song = null, Guid? PlaylistID = null,
    bool SavedOnly = false, int Limit = 12, bool DailyFallbacks = true)
{
    internal string Title => Song != null ? "Song Mix" : PlaylistID != null ? "Playlist suggestions" : "Today’s mix";
}

public static class Discovery
{
    [DefaultDllImportSearchPaths(DllImportSearchPath.AssemblyDirectory)]
    [DllImport("PrismCore", EntryPoint = "prism_recommend_v1", CallingConvention = CallingConvention.Cdecl)]
    private static extern int Rank([In] int[] rows, int count, int options, [Out] int[] result, int limit);

    // The C boundary receives one snapshot of ephemeral integers, never paths,
    // recording names, profile identifiers, credentials or playback handles.
    internal static int RankPacked(int[] rows, int options, int[] output, int limit)
    {
        if (rows.Length % 8 != 0 || rows.Length > 250_000 * 8 || limit is < 1 or > 50 ||
            output.Length < limit * 4 || ReferenceEquals(rows, output)) return -1;
        return Rank(rows, rows.Length / 8, options, output, limit);
    }

    public static Mix Create(Library library, IReadOnlySet<string> verified, DateOnly utcDay,
        Guid? playlistID = null, int limit = 8)
        => Create(library, verified, utcDay, new Dictionary<string, ListeningEvidence>(), playlistID, limit);

    // Keep personal ranking distinct from Listen's current-song and playlist
    // fallbacks. In particular, no evidence yields no personal recommendations.
    internal static Mix Create(Library library, IReadOnlySet<string> verified, DateOnly utcDay,
        IReadOnlyDictionary<string, ListeningEvidence> history, Guid? playlistID = null, int limit = 8) =>
        Build(library, null, verified, utcDay, history,
            new(PlaylistID: playlistID, Limit: limit, DailyFallbacks: false));

    internal static string? ServerPrefix(string? active) =>
        active is { Length: 64 } && active.All(char.IsAsciiHexDigitLower) ? "plex-" + active + "-" : null;

    private static bool ScopedID(string? id, string? prefix) => id != null && prefix != null &&
        id.StartsWith(prefix, StringComparison.Ordinal) && Wire.IsID(id[prefix.Length..]);

    internal static bool Playable(Track song, string scope, string? prefix, IReadOnlySet<string> checkedFiles)
    {
        if (song.Bytes <= 0 || string.IsNullOrWhiteSpace(song.Title)) return false;
        if (song.Remote)
            return scope == Library.Device && ScopedID(song.Id, prefix) && song.Bytes <= 16L * 1024 * 1024 * 1024 &&
                song.Rendition is { Length: 64 } identity && identity.All(char.IsAsciiHexDigitLower) &&
                Vault.Extensions.Contains(song.Extension);
        if (!checkedFiles.Contains(song.Id) || song.Bytes > 4L * 1024 * 1024 * 1024 || !Vault.ValidAddress(song)) return false;
        if (scope == Library.Study) return prefix == null && song.ToneHz is >= 80 and <= 1200 &&
            song.Id.Length == 3 && song.Id[0] == 't' && char.IsAsciiDigit(song.Id[1]) && char.IsAsciiDigit(song.Id[2]);
        return scope == Library.Device && song.Id == song.Digest && song.ToneHz == null;
    }

    private static string? Genre(Track song)
    {
        static string? Known(string? value)
        {
            if (value is not { Length: > 0 and <= 256 } || Encoding.UTF8.GetByteCount(value) > 256 ||
                MusicTags.UnsafeLabel(value)) return null;
            string text = value.Trim();
            return text.Length == 0 || text.Equals("unknown", StringComparison.OrdinalIgnoreCase) ||
                text.Equals("unknown genre", StringComparison.OrdinalIgnoreCase) ? null : text;
        }
        if (Known(song.Genre) is { } primary) return primary;
        if (song.AdditionalGenres != null)
            foreach (var other in song.AdditionalGenres)
                if (Known(other) is { } additional) return additional;
        return null;
    }

    private static bool Meaningful(string? id, string? value, string placeholder, string? prefix, bool remote) =>
        !string.IsNullOrWhiteSpace(id) && (!remote || ScopedID(id, prefix)) &&
        !string.IsNullOrWhiteSpace(value) && value.Length <= 65_536 && Encoding.UTF8.GetByteCount(value) <= 65_536 &&
        !value.Trim().Equals(placeholder, StringComparison.OrdinalIgnoreCase) && !MusicTags.UnsafeLabel(value);

    private static int Ordinal<T>(Dictionary<T, int> codes, T key) where T : notnull
    {
        if (!codes.TryGetValue(key, out int code)) codes.Add(key, code = codes.Count + 1);
        return code;
    }

    private const int Liked = 1, Seed = 2, Excluded = 4, Local = 8, Disliked = 32;

    internal static Mix Build(Library library, string? connected, IReadOnlySet<string> verified, DateOnly utcDay,
        IReadOnlyDictionary<string, ListeningEvidence> history, MixRequest request, CancellationToken token = default)
    {
        token.ThrowIfCancellationRequested();
        var invalid = new Mix([], "The library changed. Open the collection again.");
        string? prefix = ServerPrefix(connected);
        if (library.Tracks.Length > 250_000 || request.Limit is < 1 or > 50 ||
            library.Scope is not (Library.Study or Library.Device) ||
            (connected != null && (prefix == null || library.Scope != Library.Device)) ||
            (request.Song != null && request.PlaylistID != null)) return invalid;
        var playlist = request.PlaylistID is Guid listID ? library.Playlists.FirstOrDefault(x => x.Id == listID) : null;
        if (request.PlaylistID != null && playlist == null) return invalid;
        var saved = request.SavedOnly ? library.Saved.SelectMany(set => set.TrackIDs).ToHashSet() : null;
        var unique = new Dictionary<string, Track>(library.Tracks.Length, StringComparer.Ordinal);
        foreach (var song in library.Tracks)
        {
            token.ThrowIfCancellationRequested();
            if (!unique.TryAdd(song.Id, song) && unique[song.Id] != song) return invalid;
        }
        bool Eligible(Track t)
        {
            token.ThrowIfCancellationRequested();
            return Playable(t, library.Scope, prefix, verified) && (saved == null || (!t.Remote && saved.Contains(t.Id)));
        }
        if (request.Song is { } anchor && (!unique.TryGetValue(anchor.Id, out var present) ||
            present != anchor || !Eligible(present))) return invalid;
        var tracks = unique.Values.Where(Eligible).OrderBy(t => t.Id, StringComparer.Ordinal).ToArray();
        token.ThrowIfCancellationRequested();
        if (tracks.Length == 0) return new([]);

        var favourites = library.Favourites.ToHashSet();
        var ratings = new Dictionary<string, int>();
        foreach (var rating in library.Ratings)
            if (rating.HalfStars is < 1 or > 10 || !ratings.TryAdd(rating.TrackID, rating.HalfStars)) return invalid;
        var queued = library.Queue.Entries.Select(x => x.TrackID).ToHashSet();
        var artists = new Dictionary<(string id, string credit), int>();
        var albums = new Dictionary<string, int>(StringComparer.Ordinal);
        var genres = new Dictionary<string, int>(StringComparer.Ordinal);
        // A null value marks a title with distinct credits in this playable view.
        // Display disambiguation never changes the ranking keys or recording IDs.
        var titleCredits = new Dictionary<string, string?>(StringComparer.OrdinalIgnoreCase);
        var rows = new int[tracks.Length * 8];
        bool hasLikes = false, hasRatings = false, hasHistory = false;
        for (int i = 0; i < tracks.Length; ++i)
        {
            if ((i & 255) == 0) token.ThrowIfCancellationRequested();
            var song = tracks[i];
            int at = i * 8;
            rows[at] = i + 1;
            if (Meaningful(song.ArtistID, song.Artist, "Unknown artist", prefix, song.Remote))
            {
                rows[at + 1] = Ordinal(artists, (song.ArtistID!, song.Artist!));
                if (DisplayCredit(song) is { } credit)
                {
                    string title = song.Title.Trim();
                    if (!titleCredits.TryAdd(title, credit) &&
                        !credit.Equals(titleCredits[title], StringComparison.OrdinalIgnoreCase))
                        titleCredits[title] = null;
                }
            }
            if (Meaningful(song.AlbumID, song.Album, "Unknown album", prefix, song.Remote))
                rows[at + 2] = Ordinal(albums, song.AlbumID!);
            if (Genre(song) is { } tag && MusicQuery.Fold(tag) is { Length: > 0 } normalized)
                rows[at + 3] = Ordinal(genres, normalized);
            rows[at + 4] = song.Year is >= 1 and <= 9999 ? song.Year.Value : 0;
            int stars = ratings.TryGetValue(song.Id, out var localRating) ? localRating :
                song.Remote && song.ProviderHalfStars is >= 1 and <= 10 ? song.ProviderHalfStars.Value : 0;
            bool favourite = favourites.Contains(song.Id);
            bool low = stars is 1 or 2 && !favourite;
            bool chosen = request.Song?.Id == song.Id;
            hasLikes |= favourite;
            hasRatings |= stars >= 8;
            rows[at + 5] = (favourite || stars >= 8 || chosen ? Liked : 0) |
                (queued.Contains(song.Id) ? Excluded : 0) | (song.Remote ? 0 : Local) |
                (low && !chosen ? Disliked : 0);
            rows[at + 7] = -1;
            if (!low && history.TryGetValue(song.Id, out var evidence) && evidence.Count > 0 &&
                evidence.DaysAgo is >= 0 and < 365 && ((evidence.Count >= 2 && evidence.DaysAgo >= 30) ||
                rows[at + 1] != 0 || rows[at + 2] != 0 || rows[at + 3] != 0))
            {
                rows[at + 6] = evidence.Count;
                rows[at + 7] = evidence.DaysAgo;
                hasHistory = true;
            }
        }

        static string? DisplayCredit(Track song)
        {
            string? artist = song.Artist?.Trim();
            return artist is { Length: > 0 and <= 256 } && !artist.Any(char.IsControl) &&
                !artist.Equals("unknown", StringComparison.OrdinalIgnoreCase) ? artist : null;
        }

        string EvidenceTitle(Track song)
        {
            string title = song.Title.Trim();
            string quoted = $"“{song.Title}”";
            const StringComparison comparison = StringComparison.OrdinalIgnoreCase;
            if (!titleCredits.TryGetValue(title, out var soleCredit) || soleCredit != null ||
                !Meaningful(song.ArtistID, song.Artist, "Unknown artist", prefix, song.Remote) ||
                DisplayCredit(song) is not { } artist || title.Equals(artist, comparison) ||
                title.EndsWith($" by {artist}", comparison) || title.EndsWith($" ({artist})", comparison) ||
                title.StartsWith($"{artist} - ", comparison)) return quoted;
            return $"{quoted} ({artist})";
        }

        int today = (utcDay.DayNumber - new DateOnly(1970, 1, 1).DayNumber) & 65535;
        int options = (today << 2) | (request.SavedOnly || prefix == null ? 1 : 0);
        Mix Pass(HashSet<string>? seeds, string summary)
        {
            token.ThrowIfCancellationRequested();
            if (seeds != null)
            {
                bool any = false;
                for (int i = 0; i < tracks.Length; i++)
                {
                    ref int flags = ref rows[i * 8 + 5];
                    flags &= ~Seed;
                    if ((flags & Disliked) == 0 && seeds.Contains(tracks[i].Id)) { flags |= Seed; any = true; }
                }
                if (!any) return new([]);
            }
            int[] output = new int[request.Limit * 4];
            int count;
            try { count = RankPacked(rows, options | (seeds != null ? 2 : 0), output, request.Limit); }
            catch (Exception ex) when (ex is DllNotFoundException or EntryPointNotFoundException or BadImageFormatException)
            {
                return new([], "The recommendation component is missing or incompatible. Your library is still available.");
            }
            token.ThrowIfCancellationRequested();
            if (count < 0 || count > request.Limit) return invalid;
            var picks = new List<Suggestion>(count);
            var seen = new HashSet<int>();
            for (int hit = 0; hit < count * 4; hit += 4)
            {
                int target = output[hit], basis = output[hit + 2];
                if ((uint)target >= tracks.Length || (uint)basis >= tracks.Length || !seen.Add(target)) return invalid;
                int to = target * 8, from = basis * 8;
                if ((rows[to + 5] & (Seed | Excluded | Disliked)) != 0 ||
                    (rows[from + 5] & Disliked) != 0 || (seeds != null && (rows[from + 5] & Seed) == 0)) return invalid;
                var song = tracks[target];
                var source = tracks[basis];
                bool Shared(int column) => to != from && rows[to + column] != 0 && rows[to + column] == rows[from + column];
                string? reason = output[hit + 1] switch
                {
                    1 when Shared(1) => $"More by {song.Artist}",
                    2 when Shared(2) => $"Also on “{song.Album}”",
                    3 when Shared(3) => $"{Genre(song)}, like {EvidenceTitle(source)}",
                    4 when seeds == null && to == from && (rows[to + 5] & Liked) != 0 =>
                        favourites.Contains(song.Id) ? "In your favourites" : "You rated this highly",
                    5 when seeds == null && to == from && rows[to + 6] >= 2 && rows[to + 7] >= 30 =>
                        "Played more than once, last heard at least 30 days ago",
                    _ => null
                };
                if (reason == null) return invalid;
                picks.Add(new(song, reason, source));
            }
            return new Mix(picks.ToArray()) { Summary = count == 0 ? "" : summary };
        }

        if (request.Song is { } explicitSong) return Pass([explicitSong.Id], $"Inspired by {EvidenceTitle(explicitSong)}");
        if (playlist != null)
            return Pass(playlist.Entries.Select(x => x.TrackID).ToHashSet(), $"From “{playlist.Name}”")
                with { Basis = MixBasis.Playlists };
        if (hasLikes || hasRatings || hasHistory)
        {
            string signals = hasLikes && hasRatings ? "favourites and ratings" : hasLikes ? "favourites" : "ratings";
            string source = !hasHistory ? signals : hasLikes && hasRatings ? "listening history, favourites and ratings"
                : hasLikes || hasRatings ? $"listening history and {signals}" : "listening history";
            var personal = Pass(null, "Based on your " + source);
            if (personal.Items.Length > 0 || personal.Problem != null) return personal with { Basis = MixBasis.Personal };
        }
        if (!request.DailyFallbacks) return new([]);
        if (library.Queue.Current is { } current && unique.TryGetValue(current.TrackID, out var playing))
        {
            var around = Pass([playing.Id], $"Inspired by {EvidenceTitle(playing)}");
            if (around.Items.Length > 0 || around.Problem != null) return around;
        }
        var membership = library.Playlists.SelectMany(x => x.Entries).Select(x => x.TrackID).ToHashSet();
        return membership.Count == 0 ? new([]) :
            Pass(membership, "Based on your playlists") with { Basis = MixBasis.Playlists };
    }
}
