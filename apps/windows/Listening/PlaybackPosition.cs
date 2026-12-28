namespace RevAMPed;

// WinRT's SeekCompleted carries no request ID. Submit one position at a
// time and keep only the latest requested destination while it is pending.
// The dispatcher owns mutations. Native callbacks capture immutable tickets
// before posting, including when the same queue occurrence is opened again.
internal sealed class PlaybackPosition
{
    internal sealed class Request(long origin, long target)
    {
        internal long Target => target;

        // A decoder can land a frame away. Never mistake the unchanged
        // playhead, or the beginning of a nonzero resume, for confirmation.
        internal bool Matches(long actual) => actual >= 0 &&
            (target == 0 ? actual == 0 : actual > 0 &&
                Math.Abs(actual - target) <= Math.Min(50, Math.Abs(origin - target) / 2));
    }

    private enum StartState { Idle, Requested, Active, NativePaused }
    private StartState start;
    private bool playRequested;
    private volatile Request? pending;
    private volatile object cycle = new();
    internal Request? Pending => pending;
    internal object Cycle => cycle;
    internal long? Target { get; private set; }
    internal bool WantsPlay => playRequested && start != StartState.NativePaused;
    internal bool CanPlay => WantsPlay && Target == null;
    internal bool NeedsRetry => Target != null && pending == null;
    // WinRT can report Paused before MediaEnded. Only the End event may
    // advance the queue. A user Pause, unlike that report, retires the cycle.
    internal bool CanFinish(object issued) =>
        issued == cycle && playRequested && Target == null && start != StartState.Idle;

    // Play returns before the session reports Playing. A second dock tap
    // must pause immediately, including between SeekCompleted and Playing.
    internal bool TryStart()
    {
        if (!CanPlay || start != StartState.Idle) return false;
        // End events queued before this Play belong to the earlier cycle.
        cycle = new();
        start = StartState.Requested;
        return true;
    }

    internal void ObservePlayback(bool active)
    {
        if (active && start is StartState.Requested or StartState.NativePaused) start = StartState.Active;
        else if (!active && start == StartState.Active) start = StartState.NativePaused;
    }

    internal void SetPlaying(bool play)
    {
        if (playRequested != play) cycle = new();
        if (!play || start == StartState.NativePaused) start = StartState.Idle;
        playRequested = play;
    }

    internal Request? Begin(long target, long actual, bool play)
    {
        cycle = new();
        start = StartState.Idle;
        Target = target;
        playRequested = play;
        if (pending != null) return null;
        return pending = new(Math.Max(0, actual), target);
    }

    internal bool Confirm(Request ticket, long actual, out Request? next)
    {
        next = null;
        if (ticket != pending || Target is not long destination || !ticket.Matches(actual)) return false;
        if (destination != ticket.Target)
        {
            next = pending = new(actual, destination);
            return true;
        }
        pending = null;
        Target = null;
        cycle = new();
        return true;
    }

    internal bool Reject(Request ticket)
    {
        if (pending != ticket) return false;
        pending = null;
        playRequested = false;
        // Keep the destination for a checkpoint or explicit retry.
        return true;
    }

    internal void Reset()
    {
        pending = null;
        Target = null;
        SetPlaying(false);
    }
}
