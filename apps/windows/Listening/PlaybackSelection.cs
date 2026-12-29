namespace RevAMPed;

// Row facts are hints. A playable row still needs an exact local read lease
// or a fresh direct-play decision before it can replace the active occurrence.
internal readonly record struct PlaybackAvailability(string Status, string? Recovery)
{
    internal const string ChangedRecording =
        "This recording changed. Reopen the library in Settings → Connected Services before trying again.";
    internal const string RemoteRecovery =
        "Direct playback is unavailable. Choose another song or reopen the library in Settings → Connected Services.";

    internal static PlaybackAvailability For(Track song, bool verified, bool checking)
    {
        if (song.Remote) return song.Bytes > 0 ? new("Online", null) : new("Direct playback unavailable", RemoteRecovery);
        if (verified) return new("", null);
        if (checking) return new("Checking original", null);
        return song.ToneHz != null
            ? new("Study recording unavailable", "This study recording is unavailable. Choose another song in Up Next.")
            : new("Original unavailable", "Original unavailable. Choose Library → Add music (Ctrl+O) and select the same file again.");
    }
}

// A tap owns its exact order and edition. The same recording may occur many
// times. Only the selected local originals need a file check, once each.
internal sealed class QueueSelection
{
    private readonly ListeningQueue before;
    private readonly bool savedOnly;
    private readonly OfflineSet? snapshot;
    private readonly MixBatch? mix;
    private readonly string[]? order;
    private readonly bool whole;
    internal string[] IDs { get; }
    internal Track[] Editions { get; }
    internal Track? Failed { get; private set; }

    private QueueSelection(Library library, string[] ids, Track[] editions, bool saved, OfflineSet? set, bool all,
        MixBatch? suggestions)
    {
        before = library.Queue;
        IDs = ids;
        Editions = editions;
        savedOnly = saved;
        snapshot = set;
        mix = suggestions;
        order = set?.TrackIDs.ToArray();
        whole = all;
    }

    internal static QueueSelection? Capture(Library library, IReadOnlyDictionary<string, Track> catalog,
        IReadOnlySet<string> verified, IEnumerable<string> selection, MusicScope scope, OfflineSet? whole = null,
        MixBatch? mix = null)
    {
        var ids = selection.ToArray();
        if (ids.Length == 0 || ids.Length > 100_000 - library.Queue.Entries.Length) return null;
        OfflineSet? set = null;
        if (scope.Area == MusicArea.Snapshot)
        {
            if (!scope.SavedOnly || !Guid.TryParse(scope.Key, out var key)) return null;
            set = library.Saved.FirstOrDefault(x => x.Id == key);
            if (set == null) return null;
            int i = 0;
            foreach (var id in set.TrackIDs)
                if (id == ids[i] && ++i == ids.Length) break;
            if (i != ids.Length) return null;
        }
        if (whole != null && !ReferenceEquals(whole, set)) return null;
        var editions = new Dictionary<string, Track>(StringComparer.Ordinal);
        foreach (string id in ids)
        {
            if (!catalog.TryGetValue(id, out var track) || track.Id != id ||
                (scope.SavedOnly && track.Remote)) return null;
            editions.TryAdd(id, track);
        }
        if (mix != null && (mix.Request.SavedOnly != scope.SavedOnly || set != null ||
            editions.Count != ids.Length || ids.Length > mix.Selection.Items.Length))
            return null;
        var ordered = mix == null ? editions.Values.ToArray() : ids.Select(id => editions[id]).ToArray();
        var result = new QueueSelection(library, ids, ordered, scope.SavedOnly, set, whole != null, mix);
        return result.StillSaved(library, verified) ? result : null;
    }

    internal bool StillSaved(Library library, IReadOnlySet<string> verified)
    {
        if (!savedOnly) return true;
        if (snapshot != null)
            return library.Saved.Any(s => ReferenceEquals(s, snapshot)) &&
                snapshot.TrackIDs.SequenceEqual(order!) &&
                (!whole || snapshot.TrackIDs.Where(verified.Contains).SequenceEqual(IDs));
        var pinned = library.Saved.SelectMany(set => set.TrackIDs).ToHashSet(StringComparer.Ordinal);
        return Editions.All(song => pinned.Contains(song.Id)) && (mix == null ||
            mix.Selection.Items.All(item => !IDs.Contains(item.Track.Id) || pinned.Contains(item.Evidence.Id)));
    }

    internal bool Current(Library library, IReadOnlyDictionary<string, Track> catalog, IReadOnlySet<string> verified,
        string? connected = null, DateOnly today = default,
        Func<IReadOnlyDictionary<string, ListeningEvidence>>? readHistory = null) =>
        ReferenceEquals(before, library.Queue) &&
        Editions.All(track => ReferenceEquals(track, catalog.GetValueOrDefault(track.Id))) &&
        (mix == null ? StillSaved(library, verified)
            : mix.CanCommit(library, catalog, connected, verified, today, Editions, readHistory));

    // Do not retain an unbounded number of handles. The starting file is
    // opened separately for handoff. Later playback always reacquires a lease.
    internal async Task<bool> CheckOthers(Vault vault, Track? start, CancellationToken token)
    {
        Failed = null;
        // Play all in the main library may cover the entire catalogue. It
        // promises playback of the first song, not a verified offline set.
        // A ranked group is bounded, so recheck its later local picks too.
        if (start != null && !savedOnly && mix == null) return true;
        foreach (var track in Editions)
        {
            token.ThrowIfCancellationRequested();
            if (track.Remote || ReferenceEquals(track, start)) continue;
            if (await vault.Verify(track, token).ConfigureAwait(false)) continue;
            Failed = track;
            return false;
        }
        return true;
    }
}

// One pending selection per window. Only the successful commit receives the
// already opened stream and its cancellation source. No audio bytes are read
// from a remote selection until the existing player takes ownership.
internal sealed class PlaybackSelection
{
    private sealed record Play(Track Track, bool Verified, bool Checking, PlexSession? Service,
        Func<Stream, CancellationTokenSource, bool> Commit);

    private CancellationTokenSource? pending;
    private QueueSelection? batch;
    private (Guid Occurrence, CancellationToken Authority)? deferredEnd;
    internal bool Pending => pending != null;
    internal bool PendingPlay { get; private set; }
    // Each check owns a fresh linked token. A delayed click on an old
    // button must never stop the next request, even for the same song.
    internal CancellationToken PendingRequest => pending?.Token ?? default;

    internal bool TryCancel(CancellationToken request)
    {
        if (!Pending || request != PendingRequest) return false;
        Cancel();
        return true;
    }

    internal void SavedChanged(Library library, IReadOnlySet<string> verified)
    {
        if (batch != null && !batch.StillSaved(library, verified)) RetirePending();
    }

    // WinRT stops the outgoing occurrence and reports its end only once.
    // A replacement Play gets first refusal. If it fails, advance from the
    // same occurrence in the live queue, including intervening order edits.
    internal bool DeferEnd(Guid? current, CancellationToken authority)
    {
        if (!PendingPlay || current is not Guid id) return false;
        deferredEnd = (id, authority);
        return true;
    }

    internal bool TakeEnd(Guid? current, CancellationToken authority)
    {
        if (Pending || deferredEnd is not { } ended) return false;
        deferredEnd = null;
        return ended.Occurrence == current && ended.Authority == authority && !authority.IsCancellationRequested;
    }

    internal void QueueChanged(Guid? current)
    {
        if (deferredEnd?.Occurrence != current) deferredEnd = null;
        RetirePending();
    }

    internal void Cancel()
    {
        deferredEnd = null;
        RetirePending();
    }

    private void RetirePending()
    {
        var current = pending;
        pending = null;
        batch = null;
        PendingPlay = false;
        current?.Cancel();
    }

    internal Task<string?> TryStart(Track track, bool verified, bool checking, Vault vault,
        PlexSession? service, CancellationToken authority, Func<bool> current,
        Func<Stream, CancellationTokenSource, bool> commit, QueueSelection? selection = null) =>
        Prepare(vault, authority, current, selection, new(track, verified, checking, service, commit), null);

    internal Task<string?> TryAppend(QueueSelection selection, Vault vault, CancellationToken authority,
        Func<bool> current, Action append) =>
        Prepare(vault, authority, current, selection, null, append);

    private async Task<string?> Prepare(Vault vault, CancellationToken authority, Func<bool> current,
        QueueSelection? selection, Play? play, Action? append)
    {
        RetirePending();
        if (authority.IsCancellationRequested) return null;
        var work = pending = CancellationTokenSource.CreateLinkedTokenSource(authority);
        batch = selection;
        PendingPlay = play != null;
        bool Active() => pending == work && !work.IsCancellationRequested;
        // Even a synchronous view check can retire or supersede this request.
        bool Current() => Active() && current() && Active();
        Stream? input = null;
        bool transferred = false;
        try
        {
            if (!Current()) return null;
            if (play != null)
            {
                if (PlaybackAvailability.For(play.Track, play.Verified, play.Checking).Recovery is { } reason) return reason;
                if (play.Track.Remote && play.Service == null) return PlaybackAvailability.RemoteRecovery;
                if (selection != null && (selection.IDs[0] != play.Track.Id ||
                    !selection.Editions.Any(song => ReferenceEquals(song, play.Track))))
                    return "The library changed. Choose the songs again.";
            }
            if (selection != null)
            {
                bool valid;
                try { valid = await selection.CheckOthers(vault, play?.Track, work.Token); }
                catch (OperationCanceledException) when (!Current()) { return null; }
                if (!Current()) return null;
                if (!valid) return PlaybackAvailability.For(selection.Failed!, false, false).Recovery;
            }
            if (play == null)
            {
                pending = null;
                batch = null;
                append!();
                return null;
            }
            var track = play.Track;
            try
            {
                input = track.Remote
                    ? await play.Service!.OpenStream(track.Id, work.Token)
                    : await vault.OpenVerified(track, work.Token);
            }
            catch (OperationCanceledException) when (!Current()) { return null; }
            catch (PlexException error)
            {
                if (!Current()) return null;
                return error.Fault switch
                {
                    PlexFault.CatalogueChanged => PlaybackAvailability.ChangedRecording,
                    PlexFault.Unsupported or PlexFault.Incompatible => PlaybackAvailability.RemoteRecovery,
                    _ => error.Message
                };
            }
            catch (Exception error) when (error is IOException or UnauthorizedAccessException or InvalidDataException)
            {
                if (!Current()) return null;
                return track.Remote ? PlaybackAvailability.RemoteRecovery
                    : PlaybackAvailability.For(track, false, false).Recovery;
            }
            if (!Current()) return null;
            if (input is PlexReadStream { CanDispatch: false }) return PlaybackAvailability.RemoteRecovery;
            pending = null;
            batch = null;
            PendingPlay = false;
            transferred = play.Commit(input, work);
            if (transferred) deferredEnd = null;
            return null;
        }
        finally
        {
            if (pending == work) RetirePending();
            if (!transferred)
            {
                work.Cancel();
                input?.Dispose();
                work.Dispose();
            }
        }
    }
}
