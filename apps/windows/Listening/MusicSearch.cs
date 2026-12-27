namespace RevAMPed;

internal enum MusicArea { Library, Album, Artist, Playlist, Snapshot }
internal readonly record struct MusicScope(MusicArea Area, string Key = "", bool SavedOnly = false);
internal readonly record struct MusicHit(Track Track, Guid? Occurrence, bool Playable, int SourceRow, int SourceEntry);
internal readonly record struct MusicLink(MusicArea Area, string ID, string Name);

// A result belongs to one presentation, not just to the same account name or
// recording key. The only queue inputs are the actual occurrences in that result.
internal sealed class MusicResults(MusicSearch source, long version, MusicScope scope, MusicHit[] songs,
    MusicLink[] links, string? problem, int playable)
{
    internal MusicScope Scope { get; } = scope;
    internal MusicHit[] Songs { get; } = songs;
    internal MusicLink[] Links { get; } = links;
    internal string? Problem { get; } = problem;
    internal int Playable { get; } = playable;

    internal bool Current(Library library, string? connected) =>
        source.Current(version, library, connected);

    internal bool TryQueue(Library library, string? connected, IReadOnlySet<string> verified,
        IEnumerable<int> indices, out string[] ids)
    {
        ids = [];
        if (!Current(library, connected)) return false;
        int previous = -1;
        var selected = new List<string>();
        var saved = Scope.SavedOnly ? library.Saved.SelectMany(x => x.TrackIDs).ToHashSet(StringComparer.Ordinal) : null;
        var playlist = Scope.Area == MusicArea.Playlist && Guid.TryParse(Scope.Key, out var listID)
            ? library.Playlists.FirstOrDefault(x => x.Id == listID) : null;
        var snapshot = Scope.Area == MusicArea.Snapshot && Guid.TryParse(Scope.Key, out var setID)
            ? library.Saved.FirstOrDefault(x => x.Id == setID) : null;
        foreach (var i in indices)
        {
            if (i <= previous || i >= Songs.Length || library.Queue.Entries.Length + selected.Count >= 100000)
                return false;
            var hit = Songs[i];
            if (!ReferenceEquals(library.Tracks[hit.SourceRow], hit.Track)) return false;
            if (Scope.Area == MusicArea.Playlist && (playlist == null || hit.SourceEntry < 0 ||
                hit.SourceEntry >= playlist.Entries.Length || playlist.Entries[hit.SourceEntry].Id != hit.Occurrence ||
                playlist.Entries[hit.SourceEntry].TrackID != hit.Track.Id)) return false;
            if (Scope.Area == MusicArea.Snapshot && (snapshot == null || hit.SourceEntry < 0 ||
                hit.SourceEntry >= snapshot.TrackIDs.Length || snapshot.TrackIDs[hit.SourceEntry] != hit.Track.Id)) return false;
            // Offline entries always retain the original device digest. No
            // metadata or album match can substitute a stream for those bytes.
            if (!hit.Playable || (hit.Track.Remote ? Scope.SavedOnly : !verified.Contains(hit.Track.Id)) ||
                (saved != null && !saved.Contains(hit.Track.Id)))
                return false;
            selected.Add(hit.Track.Id);
            previous = i;
        }
        if (selected.Count == 0 || !Current(library, connected)) return false;
        ids = selected.ToArray();
        return true;
    }
}

// One index for one open search. Bounded tag reuse, no global history or
// references to former listeners. A new request cancels its predecessor.
internal sealed class MusicSearch(Library library, string? connected, CancellationToken authority) : IDisposable
{
    internal const int CacheLimit = 24_000;
    internal const int CharacterLimit = 4_000_000;
    private readonly object sync = new();
    private readonly SemaphoreSlim lane = new(1, 1);
    private readonly Dictionary<string, MusicTags> tags = new(StringComparer.Ordinal);
    private Dictionary<string, int>? admitted;
    private CancellationTokenSource? running;
    private long sequence;
    private bool disposed;
    private int stored;
    internal int Cached => tags.Count;
    internal int Characters => stored;

    internal bool SameLibrary(Library current, string? active) =>
        !authority.IsCancellationRequested && library.Scope == current.Scope && connected == active &&
        ReferenceEquals(current.Tracks, library.Tracks) && ReferenceEquals(current.Playlists, library.Playlists) &&
        ReferenceEquals(current.Saved, library.Saved);

    internal bool Current(long version, Library current, string? active)
    {
        lock (sync) return !disposed && version == sequence && SameLibrary(current, active);
    }

    internal void Cancel()
    {
        lock (sync)
        {
            ++sequence;
            running?.Cancel();
        }
    }

    public void Dispose()
    {
        lock (sync)
        {
            if (disposed) return;
            disposed = true;
            ++sequence;
            running?.Cancel();
            if (lane.Wait(0))
            {
                Clear();
                lane.Release();
            }
        }
    }

    private void Clear() { tags.Clear(); admitted = null; stored = 0; }

    internal async Task<MusicResults> Find(string text, MusicScope scope, HashSet<string> verified,
        CancellationToken token = default)
    {
        using var next = CancellationTokenSource.CreateLinkedTokenSource(authority, token);
        var ct = next.Token;
        long version;
        lock (sync)
        {
            if (disposed) throw new OperationCanceledException();
            running?.Cancel();
            running = next;
            version = ++sequence;
        }
        try
        {
            var query = new MusicQuery(text);
            if (query.Problem != null)
            {
                ct.ThrowIfCancellationRequested();
                return new(this, version, scope, [], [], query.Problem, 0);
            }
            // Clone on the owning thread before the asynchronous scan.
            var ready = new HashSet<string>(verified, StringComparer.Ordinal);
            await lane.WaitAsync(ct).ConfigureAwait(false);
            try
            {
                var result = await Task.Run(() => Scan(version, scope, query, ready, ct), ct).ConfigureAwait(false);
                ct.ThrowIfCancellationRequested();
                return result;
            }
            finally
            {
                lock (sync)
                {
                    if (disposed || authority.IsCancellationRequested) Clear();
                    lane.Release();
                }
            }
        }
        finally { lock (sync) { if (running == next) running = null; } }
    }

    private Dictionary<string, int> Registry(CancellationToken ct)
    {
        if (admitted != null) return admitted;
        var rows = new Dictionary<string, int>(library.Tracks.Length, StringComparer.Ordinal);
        string? serverPrefix = connected is { Length: 64 } && connected.All(char.IsAsciiHexDigitLower)
            ? "plex-" + connected + "-" : null;
        for (int row = 0; row < library.Tracks.Length; row++)
        {
            ct.ThrowIfCancellationRequested();
            var track = library.Tracks[row];
            if (!rows.TryAdd(track.Id, -1))
            {
                rows[track.Id] = -1;
                continue;
            }
            if (track.Remote)
            {
                if (library.Scope != Library.Device || serverPrefix == null ||
                    !track.Id.StartsWith(serverPrefix, StringComparison.Ordinal) ||
                    !Wire.IsID(track.Id[serverPrefix.Length..])) continue;
            }
            else if (!Vault.ValidAddress(track) || (library.Scope == Library.Device
                ? track.Id != track.Digest || track.ToneHz != null
                : library.Scope != Library.Study || track.ToneHz == null || connected != null)) continue;
            rows[track.Id] = row;
        }
        ct.ThrowIfCancellationRequested();
        return admitted = rows;
    }

    private MusicResults Scan(long version, MusicScope scope, MusicQuery query, HashSet<string> ready, CancellationToken ct)
    {
        var registry = Registry(ct);
        var matches = new List<MusicHit>();
        int playable = 0;
        var links = new List<MusicLink>();
        var batch = new Dictionary<string, string>(StringComparer.Ordinal);
        var pinned = new HashSet<string>(StringComparer.Ordinal);
        var albums = new HashSet<string>(StringComparer.Ordinal);
        if (scope.SavedOnly)
        {
            foreach (var list in library.Saved)
            {
                ct.ThrowIfCancellationRequested();
                foreach (var id in list.TrackIDs)
                {
                    ct.ThrowIfCancellationRequested();
                    if (ready.Contains(id)) pinned.Add(id);
                }
            }
        }

        void Consider(string id, Guid? occurrence = null, int entry = -1)
        {
            ct.ThrowIfCancellationRequested();
            if (!registry.TryGetValue(id, out var source) || source < 0) return;
            var track = library.Tracks[source];
            bool eligible = track.Remote ? track.Bytes > 0 && track.Rendition != null : ready.Contains(track.Id);
            if (scope.SavedOnly && (track.Remote || !eligible || !pinned.Contains(id))) return;
            if (!query.IsEmpty)
            {
                if (!tags.TryGetValue(id, out var row))
                {
                    row = new MusicTags(track, batch);
                    if (tags.Count < CacheLimit && stored + row.Characters <= CharacterLimit)
                    {
                        tags.Add(id, row);
                        stored += row.Characters;
                    }
                }
                if (!query.Matches(row)) return;
            }
            if (eligible) ++playable;
            matches.Add(new(track, occurrence, eligible, source, entry));
            if (scope.Area == MusicArea.Library && albums.Count < 3 && track.Album is { } album &&
                track.AlbumID != null && !MusicTags.UnsafeLabel(album) && albums.Add(track.AlbumKey))
                links.Add(new(MusicArea.Album, track.AlbumKey, album));
        }

        switch (scope.Area)
        {
            case MusicArea.Playlist when !scope.SavedOnly:
                if (Guid.TryParse(scope.Key, out var playlistID) &&
                    library.Playlists.FirstOrDefault(x => x.Id == playlistID) is { } playlist)
                    for (int i = 0; i < playlist.Entries.Length; ++i)
                        Consider(playlist.Entries[i].TrackID, playlist.Entries[i].Id, i);
                break;
            case MusicArea.Snapshot when scope.SavedOnly:
                if (Guid.TryParse(scope.Key, out var snapshotID) &&
                    library.Saved.FirstOrDefault(x => x.Id == snapshotID) is { } snapshot)
                    for (int i = 0; i < snapshot.TrackIDs.Length; ++i)
                        Consider(snapshot.TrackIDs[i], entry: i);
                break;
            case MusicArea.Album:
            case MusicArea.Artist:
                var included = new List<Track>();
                foreach (var track in library.Tracks)
                {
                    ct.ThrowIfCancellationRequested();
                    if ((scope.Area == MusicArea.Album ? track.AlbumKey : track.ArtistID ?? track.Id) == scope.Key)
                        included.Add(track);
                }
                foreach (var track in included.OrderBy(t => t.Album).ThenBy(t => t.Disc).ThenBy(t => t.Number))
                    Consider(track.Id);
                break;
            case MusicArea.Library:
                foreach (var track in library.Tracks) Consider(track.Id);
                var lists = new List<MusicLink>();
                if (scope.SavedOnly)
                {
                    foreach (var set in library.Saved)
                    {
                        ct.ThrowIfCancellationRequested();
                        if (query.MatchesName(set.Name) && set.TrackIDs.Any(pinned.Contains))
                            lists.Add(new(MusicArea.Snapshot, set.Id.ToString(), set.Name));
                        if (lists.Count == 5) break;
                    }
                }
                else
                {
                    foreach (var list in library.Playlists)
                    {
                        ct.ThrowIfCancellationRequested();
                        if (query.MatchesName(list.Name))
                            lists.Add(new(MusicArea.Playlist, list.Id.ToString(), list.Name));
                        if (lists.Count == 5) break;
                    }
                }
                links.InsertRange(0, lists);
                break;
        }
        ct.ThrowIfCancellationRequested();
        return new(this, version, scope, matches.ToArray(), links.ToArray(), null, playable);
    }
}
