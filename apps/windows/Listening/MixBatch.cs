namespace RevAMPed;

// A suggestion does not grant permission. The desktop creates one batch per
// page generation and checks it again for every playback or curation action.
internal sealed class MixBatch
{
    private readonly Library snapshot;
    private readonly string? scope;
    private readonly CancellationToken authority;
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
        linked.Token.ThrowIfCancellationRequested();
    }

    internal bool Current(Library current, string? connected, DateOnly today) =>
        !authority.IsCancellationRequested && scope == connected && Day == today && snapshot.Scope == current.Scope &&
        ReferenceEquals(current.Tracks, snapshot.Tracks) && ReferenceEquals(current.Saved, snapshot.Saved) &&
        ReferenceEquals(current.Favourites, snapshot.Favourites) && ReferenceEquals(current.Ratings, snapshot.Ratings) &&
        ReferenceEquals(current.Playlists, snapshot.Playlists) && ReferenceEquals(current.Queue.Entries, snapshot.Queue.Entries) &&
        current.Queue.CurrentID == snapshot.Queue.CurrentID;

    internal bool CanUse(Library current, string? connected, IReadOnlySet<string> verified, DateOnly today,
        IReadOnlyList<Track> songs, bool queue)
    {
        if (!Current(current, connected, today) || songs.Count == 0 || songs.Count > Selection.Items.Length ||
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
            if (++index == songs.Count) break;
        }
        if (index != songs.Count || current.Queue.Entries.Any(x => selected.Contains(x.TrackID))) return false;
        foreach (var candidate in current.Tracks)
            if (required.Remove(candidate) && required.Count == 0) break;
        return required.Count == 0 && Current(current, connected, today);
    }
}
