using System.Text.Json.Serialization;

namespace RevAMPed;

public enum RepeatMode { Off, All, One }
public enum Placement { Now, Next, End }

// Queue occurrences never share IDs with playlist occurrences. Play now interrupts the
// current entry but keeps its successors. Replacing a session is a separate operation.
public sealed record ListeningQueue
{
    public Occurrence[] Entries { get; init; } = [];
    public Guid? CurrentID { get; init; }
    public long PositionMs { get; init; }
    public RepeatMode Repeat { get; init; }
    public Guid[]? BeforeShuffle { get; init; }
    [JsonIgnore] public int Index => Array.FindIndex(Entries, x => x.Id == CurrentID);
    [JsonIgnore] public Occurrence? Current
    {
        get { int index = Index; return index < 0 ? null : Entries[index]; }
    }
    [JsonIgnore] internal string? ResumeFingerprint { get; init; }
    [JsonIgnore] public Occurrence[] Upcoming => Entries[(Index + 1)..];

    public string[] Preview(bool includeCurrent, bool includePassed)
    {
        int index = Index;
        return Entries.Where((_, n) => n > index || n == index && includeCurrent || n < index && includePassed)
            .Select(x => x.TrackID).ToArray();
    }

    public ListeningQueue Enqueue(IEnumerable<string> ids, Placement placement)
    {
        var batch = ids.Select(Occurrence.New).ToArray();
        if (batch.Length == 0) return this;
        var at = placement == Placement.End ? Entries.Length : Index + 1;
        var start = CurrentID == null || placement == Placement.Now;
        var original = BeforeShuffle;
        if (original != null)
        {
            int insert = placement == Placement.End ? original.Length : Array.FindIndex(original, x => x == CurrentID) + 1;
            original = [.. original[..insert], .. batch.Select(x => x.Id), .. original[insert..]];
        }
        return this with
        {
            Entries = [.. Entries[..at], .. batch, .. Entries[at..]],
            CurrentID = start ? batch[0].Id : CurrentID,
            PositionMs = start ? 0 : PositionMs, ResumeFingerprint = start ? null : ResumeFingerprint,
            BeforeShuffle = original
        };
    }

    public ListeningQueue? Advance(int direction, bool completed = false)
    {
        if (Entries.Length == 0) return null;
        if (completed && Repeat == RepeatMode.One) return this with { PositionMs = 0, ResumeFingerprint = null };
        int to = Index + direction;
        if (Repeat == RepeatMode.All) to = (to + Entries.Length) % Entries.Length;
        return to >= 0 && to < Entries.Length ? Jump(Entries[to].Id) : null;
    }

    public ListeningQueue Jump(Guid id) => Entries.Any(x => x.Id == id)
        ? this with { CurrentID = id, PositionMs = 0, ResumeFingerprint = null }
        : throw new InvalidOperationException("That queue entry has changed.");

    public ListeningQueue RemoveUpcoming(IReadOnlySet<Guid> ids)
    {
        var remove = Upcoming.Where(x => ids.Contains(x.Id)).Select(x => x.Id).ToHashSet();
        return this with
        {
            Entries = Entries.Where(x => !remove.Contains(x.Id)).ToArray(),
            BeforeShuffle = BeforeShuffle?.Where(x => !remove.Contains(x)).ToArray()
        };
    }

    public ListeningQueue MoveUpcoming(IReadOnlySet<Guid> ids, int step) => this with
    {
        Entries = [.. Entries[..(Index + 1)], .. Ordering.Move(Upcoming, ids, step)]
    };

    // Restore the original relative order of still-upcoming entries only. Never
    // move a previously passed song back into the future when turning shuffle off.
    public ListeningQueue Shuffle(Random random)
    {
        var future = Upcoming;
        if (BeforeShuffle == null)
        {
            random.Shuffle(future);
            return this with { Entries = [.. Entries[..(Index + 1)], .. future], BeforeShuffle = Entries.Select(x => x.Id).ToArray() };
        }
        var byID = future.ToDictionary(x => x.Id);
        return this with
        {
            Entries = [.. Entries[..(Index + 1)], .. BeforeShuffle.Where(byID.ContainsKey).Select(x => byID[x])],
            BeforeShuffle = null
        };
    }

    public void Validate()
    {
        if ((Entries.Length == 0 ? CurrentID != null : Index < 0) || PositionMs is < 0 or > 604800000 ||
            !Enum.IsDefined(Repeat) || (BeforeShuffle != null && (BeforeShuffle.Length != Entries.Length ||
               !BeforeShuffle.ToHashSet().SetEquals(Entries.Select(x => x.Id)))))
            throw new InvalidDataException();
    }
}

// One structural edit per open listener. Transport progress, skips and
// direct selection of an existing occurrence are not edits to the order.
internal sealed class QueueEdits
{
    private ListeningQueue? prior;
    internal bool Available => prior != null;
    internal void Clear() => prior = null;

    internal void Edited(ListeningQueue before, ListeningQueue after)
    {
        if (before.Repeat == after.Repeat && before.BeforeShuffle == after.BeforeShuffle &&
            before.Entries.SequenceEqual(after.Entries)) return;
        prior = before with { PositionMs = 0, ResumeFingerprint = null };
        Navigated(after);
    }

    internal void Navigated(ListeningQueue active)
    {
        // Reaching a newly inserted song expires this edit permanently.
        // A different occurrence of the same recording cannot replace it.
        if (prior != null && (active.Current is not { } current || !prior.Entries.Contains(current))) Clear();
    }

    internal ListeningQueue? Restore(ListeningQueue checkpoint)
    {
        Navigated(checkpoint);
        return prior == null ? null : prior with
        {
            CurrentID = checkpoint.CurrentID, PositionMs = checkpoint.PositionMs,
            ResumeFingerprint = checkpoint.ResumeFingerprint
        };
    }
}

public sealed class PlaybackGeneration
{
    private long generation;
    private Guid? active;
    public long Bind(Guid? occurrence) { active = occurrence; return ++generation; }
    public bool Accept(long ticket, Guid occurrence) => ticket == generation && active == occurrence;

    // The media key can wait on the dispatcher while the library changes.
    // Recheck the exact occurrence and its live lease after the generation gate.
    internal static bool CanDispatch(Occurrence issued, Track opened, Occurrence? current,
        Track? latest, bool readable) =>
        readable && current != null && issued == current && issued.TrackID == opened.Id &&
        (opened.Remote ? opened.Bytes > 0 && ReferenceEquals(opened, latest)
                       : Vault.SameOriginal(opened, latest));
}
