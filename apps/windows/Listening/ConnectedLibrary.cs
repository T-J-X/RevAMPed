using System.Text.RegularExpressions;

namespace RevAMPed;

// Curation and queue are local to the explicitly opened person/server/section.
// Device originals, downloads and appearance remain independent. The public
// device manifest never serializes a connected track, playlist name or queue.
internal sealed class ConnectedLibrary
{
    private sealed record Edits(int Schema, string Scope, Playlist[] Playlists, string[] Favourites,
        LocalRating[] Ratings, ListeningQueue Queue, OfflineSet[]? Snapshots = null, string? CurrentRendition = null,
        string? ResumeFingerprint = null);
    private readonly IPrivateStore vault;
    private readonly string slot;
    internal string Scope { get; }
    internal bool ProfileScoped { get; }
    internal Library Device { get; private set; }
    internal Library View { get; private set; }

    internal ConnectedLibrary(IPrivateStore vault, Library device, ConnectedCatalog fresh)
    {
        device.Validate(Library.Device);
        this.vault = vault;
        Scope = fresh.Scope;
        ProfileScoped = fresh.ProfileScoped;
        if (!Regex.IsMatch(Scope, @"\A[0-9a-f]{64}\z")) throw new InvalidDataException();
        string prefix = "plex-" + Scope + "-";
        bool Mine(string id) => id.StartsWith(prefix, StringComparison.Ordinal) && Wire.IsID(id[prefix.Length..]);
        if (fresh.Tracks.Length > 100000 || fresh.Tracks.Any(t => !Mine(t.Id)) ||
            fresh.Tracks.DistinctBy(t => t.Id).Count() != fresh.Tracks.Length) throw new InvalidDataException();
        Device = device;
        slot = "edits-" + Scope;
        // Local originals remain playable. A new Home listener starts with
        // an empty queue and cannot see the device user's private curation.
        var edits = vault.Read<Edits>(slot) ?? (ProfileScoped
            ? new Edits(1, Scope, [], [], [], new ListeningQueue()) : Snapshot(device));
        if (edits.Schema != 1 || edits.Scope != Scope) throw new InvalidDataException();
        var tracks = device.Tracks.Concat(fresh.Tracks).ToList();
        var all = tracks.Select(x => x.Id).ToHashSet();
        // Preserve repeat occurrences and their relative order when a recording
        // disappears. No title or artwork from a previous grant is restored.
        foreach (string id in edits.Playlists.SelectMany(p => p.Entries).Concat(edits.Queue.Entries)
            .Select(e => e.TrackID).Concat(edits.Favourites).Concat(edits.Ratings.Select(r => r.TrackID)))
        {
            if (!all.Add(id)) continue;
            if (!Mine(id)) throw new InvalidDataException();
            var p = Prism.Tokens;
            tracks.Add(new(id, "Unavailable recording", null, null, null, null, null, null, null, null,
                [p.Azure, p.Glacier, p.Ink], "") { TitleFromTag = false });
        }
        var queue = edits.Queue with { ResumeFingerprint = edits.ResumeFingerprint };
        if (queue.PositionMs > 0 && queue.Current is { } current &&
            tracks.FirstOrDefault(t => t.Id == current.TrackID) is { Remote: true } selected &&
            (selected.Rendition == null || selected.Rendition != edits.CurrentRendition))
            queue = queue with { PositionMs = 0, ResumeFingerprint = null };
        View = device with { Tracks = tracks.ToArray(), Favourites = edits.Favourites, Ratings = edits.Ratings,
            Queue = queue, Playlists = edits.Playlists,
            Saved = ProfileScoped ? edits.Snapshots ?? [] : [.. edits.Snapshots ?? [], .. device.Saved] };
        View.CheckCollections(all);
    }

    private Edits Snapshot(Library data)
    {
        var own = Device.Saved.Select(x => x.Id).ToHashSet();
        var selected = data.Queue.Current;
        string? version = selected == null || data.Queue.PositionMs == 0 ? null :
            data.Tracks.FirstOrDefault(t => t.Id == selected.TrackID)?.Rendition;
        return new(1, Scope, data.Playlists, data.Favourites, data.Ratings, data.Queue,
            data.Saved.Where(x => !own.Contains(x.Id)).ToArray(), version,
            version == null ? null : data.Queue.ResumeFingerprint);
    }

    internal bool PrivateSnapshot(Guid id) => !Device.Saved.Any(x => x.Id == id);

    // Instance identity fences even a close/reopen of the same profile.
    internal static bool SameView(ConnectedLibrary? captured, ConnectedLibrary? active,
        CancellationToken authority) => !authority.IsCancellationRequested && ReferenceEquals(captured, active);

    internal void Commit(Library next, Action<Library> saveDevice)
    {
        if (next.Scope != Library.Device) throw new InvalidDataException();
        bool tracksChanged = !ReferenceEquals(next.Tracks, View.Tracks);
        if (tracksChanged && !next.Tracks.Where(t => t.Remote).SequenceEqual(View.Tracks.Where(t => t.Remote)))
            throw new InvalidDataException();
        var saved = Device.Saved;
        bool snapshotsChanged = !ReferenceEquals(next.Saved, View.Saved);
        if (snapshotsChanged && !ProfileScoped)
        {
            var retained = next.Saved.ToDictionary(x => x.Id);
            foreach (var original in saved)
                if (retained.TryGetValue(original.Id, out var updated) && !ReferenceEquals(updated, original))
                    throw new InvalidDataException();
            if (saved.Any(x => !retained.ContainsKey(x.Id))) saved = saved.Where(x => retained.ContainsKey(x.Id)).ToArray();
        }
        // Never project a connected name, membership or order into the public
        // manifest, even when every recording is an imported local original.
        var local = Device with { Options = next.Options, Saved = saved,
            Tracks = tracksChanged ? next.Tracks.Where(t => !t.Remote).ToArray() : Device.Tracks };
        if (snapshotsChanged || next.Queue != View.Queue || next.Playlists != View.Playlists ||
            next.Favourites != View.Favourites || next.Ratings != View.Ratings)
        {
            next.CheckCollections(next.Tracks.Select(x => x.Id).ToHashSet());
            vault.Write(slot, Snapshot(next));
        }
        if (local != Device) saveDevice(local);
        Device = local;
        View = next;
    }
}
