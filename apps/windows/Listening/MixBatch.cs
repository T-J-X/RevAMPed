namespace RevAMPed;

// A suggestion does not grant permission. The desktop creates one batch per
// page generation and checks it again for every playback or curation action.
internal sealed class MixBatch
{
    private readonly Library snapshot;
    private readonly string? scope;
    private readonly CancellationToken authority;
    private readonly Dictionary<string, ListeningEvidence> historySources = [];
    internal MixRequest Request { get; }
    internal DateOnly Day { get; }
    internal Mix Selection { get; }

    internal MixBatch(Library library, string? connected, IReadOnlySet<string> verified, DateOnly today,
        IReadOnlyDictionary<string, ListeningEvidence> history, MixRequest request, CancellationToken listener,
        CancellationToken work = default)
    {
        snapshot = library;
        scope = connected;
        authority = listener;
        Day = today;
        Request = request;
        using var linked = CancellationTokenSource.CreateLinkedTokenSource(listener, work);
        Selection = Discovery.Build(library, connected, verified, today, history, request, linked.Token);
        if (Selection.Basis == MixBasis.Personal)
            foreach (var item in Selection.Items)
                if (history.TryGetValue(item.Evidence.Id, out var signal) && signal.Count > 0 &&
                    signal.DaysAgo is >= 0 and < 365) historySources[item.Evidence.Id] = signal;
        linked.Token.ThrowIfCancellationRequested();
    }

    private bool SameSession(Library current, string? connected, DateOnly today) =>
        !authority.IsCancellationRequested && scope == connected && Day == today && snapshot.Scope == current.Scope &&
        ReferenceEquals(current.Queue.Entries, snapshot.Queue.Entries) && current.Queue.CurrentID == snapshot.Queue.CurrentID;

    internal bool Current(Library current, string? connected, DateOnly today) =>
        SameSession(current, connected, today) &&
        ReferenceEquals(current.Tracks, snapshot.Tracks) && ReferenceEquals(current.Saved, snapshot.Saved) &&
        ReferenceEquals(current.Favourites, snapshot.Favourites) && ReferenceEquals(current.Ratings, snapshot.Ratings) &&
        ReferenceEquals(current.Playlists, snapshot.Playlists);

    internal bool CanUse(Library current, string? connected, IReadOnlySet<string> verified, DateOnly today,
        IReadOnlyList<Track> songs, bool queue) =>
        Current(current, connected, today) && Matches(current, connected, verified, songs, queue, out _) &&
        Current(current, connected, today);

    private bool Matches(Library current, string? connected, IReadOnlySet<string> verified,
        IReadOnlyList<Track> songs, bool queue, out HashSet<string> sources,
        IReadOnlyDictionary<string, Track>? catalog = null)
    {
        sources = [];
        if (songs.Count == 0 || songs.Count > Selection.Items.Length ||
            (queue && songs.Count > 100_000 - current.Queue.Entries.Length)) return false;
        var prefix = Discovery.ServerPrefix(connected);
        var pinned = Request.SavedOnly ? current.Saved.SelectMany(x => x.TrackIDs).ToHashSet() : null;
        bool Ready(Track t) => Discovery.Playable(t, current.Scope, prefix, verified) &&
            (pinned == null || (!t.Remote && pinned.Contains(t.Id)));
        var selected = new HashSet<string>();
        var required = new HashSet<Track>(ReferenceEqualityComparer.Instance);
        int index = 0;
        foreach (var item in Selection.Items)
        {
            if (!ReferenceEquals(item.Track, songs[index])) continue;
            if (!selected.Add(item.Track.Id) || !Ready(item.Track) || !Ready(item.Evidence)) return false;
            if (Request.Song != null && !ReferenceEquals(Request.Song, item.Evidence)) return false;
            required.Add(item.Track);
            required.Add(item.Evidence);
            sources.Add(item.Evidence.Id);
            if (++index == songs.Count) break;
        }
        if (index != songs.Count || current.Queue.Entries.Any(x => selected.Contains(x.TrackID))) return false;
        if (catalog != null)
        {
            if (!required.All(t => ReferenceEquals(t, catalog.GetValueOrDefault(t.Id)))) return false;
            if (ReferenceEquals(current.Tracks, snapshot.Tracks)) return true;
        }
        foreach (var candidate in current.Tracks)
            if (required.Remove(candidate) && required.Count == 0) break;
        return required.Count == 0;
    }

    // A tap has already passed the stricter presentation check. During disk
    // or server work keep only the chosen recordings and their actual basis
    // authoritative. Navigation and unrelated edits must not undo the tap.
    internal bool CanCommit(Library current, IReadOnlyDictionary<string, Track> catalog, string? connected,
        IReadOnlySet<string> verified, DateOnly today, IReadOnlyList<Track> songs,
        Func<IReadOnlyDictionary<string, ListeningEvidence>>? readHistory)
    {
        if (!SameSession(current, connected, today) ||
            !Matches(current, connected, verified, songs, true, out var sources, catalog)) return false;
        if (Selection.Basis == MixBasis.Playlists && !ReferenceEquals(snapshot.Playlists, current.Playlists))
        {
            var lists = current.Playlists.Where(list => Request.PlaylistID == null || list.Id == Request.PlaylistID);
            var members = lists.SelectMany(list => list.Entries).Select(row => row.TrackID).ToHashSet();
            if (!sources.IsSubsetOf(members) || songs.Any(t => members.Contains(t.Id))) return false;
        }
        if (sources.Overlaps(historySources.Keys))
        {
            var history = readHistory?.Invoke();
            if (history == null || sources.Any(id => historySources.TryGetValue(id, out var prior) &&
                history.GetValueOrDefault(id) != prior)) return false;
        }
        sources.UnionWith(songs.Select(t => t.Id));
        if (!ReferenceEquals(snapshot.Favourites, current.Favourites) &&
            !snapshot.Favourites.Where(sources.Contains).ToHashSet()
                .SetEquals(current.Favourites.Where(sources.Contains))) return false;
        if (!ReferenceEquals(snapshot.Ratings, current.Ratings) &&
            !snapshot.Ratings.Where(r => sources.Contains(r.TrackID)).ToHashSet()
                .SetEquals(current.Ratings.Where(r => sources.Contains(r.TrackID)))) return false;
        return SameSession(current, connected, today);
    }
}
