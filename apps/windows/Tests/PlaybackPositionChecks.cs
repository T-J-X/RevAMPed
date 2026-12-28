using RevAMPed;

// Shared with the WPF player. These supply controlled positions and callback
// identities. Windows qualification still owns decoder and output timing.
internal static class PlaybackPositionChecks
{
    private static void Require(bool condition)
    {
        if (!condition) throw new InvalidOperationException();
    }

    private static PlaybackPosition.Request Start(PlaybackPosition p, long target = 575, long from = 0,
        bool play = true) => p.Begin(target, from, play) ?? throw new InvalidOperationException();

    internal static async Task Run(Func<string, Action, Task> check)
    {
        await check("position.resume-checkpoint-before-arrival", () =>
        {
            var p = new PlaybackPosition();
            var queue = new ListeningQueue().Enqueue(["A", "B", "A"], Placement.Now) with
                { PositionMs = 575, Repeat = RepeatMode.All, ResumeFingerprint = "retained" };
            var ticket = Start(p, queue.PositionMs);
            var checkpoint = queue with { PositionMs = p.Target ?? 0 };
            Require(checkpoint == queue && p.WantsPlay && !p.CanPlay && !p.NeedsRetry);
            Require(p.Confirm(ticket, 575, out var next) && next == null);
            Require(p.CanPlay && p.Target == null && p.Pending == null);
            Require(!p.Confirm(ticket, 575, out _) && !p.Reject(ticket) && p.CanPlay);
        });

        await check("position.pause-before-confirmation", () =>
        {
            var p = new PlaybackPosition();
            var ticket = Start(p);
            p.SetPlaying(false);
            Require(!p.CanPlay && !p.WantsPlay && p.Target == 575);
            Require(p.Confirm(ticket, 575, out _) && !p.CanPlay && !p.NeedsRetry);
            p.SetPlaying(true);
            Require(p.CanPlay);
        });

        await check("position.play-while-paused-scrub-still-held", () =>
        {
            var p = new PlaybackPosition();
            var ticket = Start(p, 881, 235, play: false);
            p.SetPlaying(true);
            Require(p.WantsPlay && !p.CanPlay && p.Target == 881);
            Require(!p.Confirm(ticket, 235, out _) && !p.CanPlay);
            Require(p.Confirm(ticket, 881, out _) && p.CanPlay);
        });

        await check("position.latest-destination-one-native-request", () =>
        {
            var p = new PlaybackPosition();
            var first = Start(p);
            Require(p.Begin(801, 0, true) == null && p.Begin(1234, 0, true) == null);
            Require(p.Pending == first && p.Target == 1234 && !p.CanPlay);
            Require(p.Confirm(first, 575, out var follow) && follow?.Target == 1234);
            Require(!p.CanPlay && !p.Confirm(first, 1234, out _) && !p.Reject(first));
            Require(!p.Confirm(follow!, 575, out _) && p.Target == 1234);
            Require(p.Confirm(follow!, 1234, out _) && p.CanPlay);
        });

        await check("position.pause-between-queued-destinations", () =>
        {
            var p = new PlaybackPosition();
            var first = Start(p);
            Require(p.Begin(1210, 0, true) == null);
            p.SetPlaying(false);
            Require(p.Confirm(first, 575, out var follow) && !p.WantsPlay);
            Require(p.Confirm(follow!, 1210, out _) && !p.CanPlay && p.Target == null);
        });

        await check("position.rejection-retains-latest-for-explicit-retry", () =>
        {
            var p = new PlaybackPosition();
            var first = Start(p);
            Require(p.Begin(1234, 0, true) == null);
            Require(p.Reject(first) && p.NeedsRetry && !p.WantsPlay && p.Target == 1234);
            Require(!p.Confirm(first, 575, out _) && !p.Reject(first));
            p.SetPlaying(true);
            Require(!p.CanPlay);
            var retry = Start(p, p.Target!.Value);
            Require(retry != first && !p.Reject(first) && !p.NeedsRetry);
            Require(p.Confirm(retry, 1234, out _) && p.CanPlay);
        });

        await check("position.replaced-or-reopened-same-occurrence", () =>
        {
            var p = new PlaybackPosition();
            var prior = Start(p);
            var cycle = p.Cycle;
            p.Reset();
            Require(!p.WantsPlay && p.Target == null && !p.NeedsRetry);
            var current = Start(p);
            Require(!p.Confirm(prior, 575, out _) && !p.Reject(prior) && !p.CanFinish(cycle));
            Require(p.Confirm(current, 575, out _) && !p.CanFinish(cycle) && p.CanPlay);
        });

        await check("position.end-only-in-live-play-cycle", () =>
        {
            var p = new PlaybackPosition();
            p.SetPlaying(true);
            var opening = p.Cycle;
            Require(p.CanPlay && !p.CanFinish(opening));
            Require(p.TryStart() && !p.CanFinish(opening));
            var first = p.Cycle;
            Require(p.CanFinish(first));
            var ticket = Start(p, 0, 900);
            var held = p.Cycle;
            Require(!p.CanFinish(first) && !p.CanFinish(held));
            Require(p.Confirm(ticket, 0, out _) && !p.CanFinish(held));
            var confirmed = p.Cycle;
            Require(!p.CanFinish(confirmed) && p.TryStart() && !p.CanFinish(confirmed));
            var active = p.Cycle;
            Require(p.CanFinish(active));
            p.SetPlaying(false);
            p.SetPlaying(true);
            Require(!p.CanFinish(active) && p.TryStart() && p.CanFinish(p.Cycle));
        });

        await check("position.dock-pause-before-playing-notification", () =>
        {
            var p = new PlaybackPosition();
            var ticket = Start(p);
            Require(!p.TryStart() && p.Confirm(ticket, 575, out _) && p.TryStart());
            var playing = p.Cycle;
            p.ObservePlayback(false); // The pause before the seek is still visible.
            Require(p.WantsPlay && !p.TryStart());
            p.SetPlaying(!p.WantsPlay);
            p.ObservePlayback(true);
            Require(!p.WantsPlay && !p.CanFinish(playing) && !p.TryStart());
        });

        await check("position.second-scrub-before-playing-notification", () =>
        {
            var p = new PlaybackPosition();
            var first = Start(p);
            Require(p.Confirm(first, 575, out _) && p.TryStart());
            var prior = p.Cycle;
            var second = Start(p, 1280, 575, p.WantsPlay);
            p.ObservePlayback(false);
            Require(!p.CanFinish(prior) && p.WantsPlay && !p.TryStart());
            Require(p.Confirm(second, 1280, out _) && p.TryStart() && !p.TryStart());
        });

        await check("position.repeated-play-before-and-after-notification", () =>
        {
            var p = new PlaybackPosition();
            p.SetPlaying(true);
            Require(p.TryStart());
            p.SetPlaying(true);
            Require(!p.TryStart());
            p.ObservePlayback(true);
            p.SetPlaying(true);
            Require(!p.TryStart());
            p.Reset();
            p.SetPlaying(true);
            Require(p.TryStart());
        });

        await check("position.native-pause-after-playing", () =>
        {
            var p = new PlaybackPosition();
            p.SetPlaying(true);
            Require(p.TryStart());
            var active = p.Cycle;
            p.ObservePlayback(true);
            p.ObservePlayback(false);
            Require(!p.WantsPlay && !p.CanPlay && !p.TryStart());
            p.SetPlaying(true);
            Require(p.TryStart() && !p.CanFinish(active));
        });

        await check("position.native-pause-preserves-issued-end", () =>
        {
            var p = new PlaybackPosition();
            p.SetPlaying(true);
            Require(p.TryStart());
            var active = p.Cycle;
            p.ObservePlayback(true);
            p.ObservePlayback(false);
            p.ObservePlayback(false);
            Require(!p.WantsPlay && !p.CanPlay && !p.TryStart());
            Require(p.CanFinish(active) && p.CanFinish(p.Cycle));
            p.Reset();
            Require(!p.CanFinish(active));
        });

        await check("position.pause-command-after-native-pause", () =>
        {
            var p = new PlaybackPosition();
            p.SetPlaying(true);
            Require(p.TryStart());
            p.ObservePlayback(true);
            p.ObservePlayback(false);
            var queued = p.Cycle;
            p.SetPlaying(false);
            p.ObservePlayback(true);
            Require(!p.CanFinish(queued) && !p.CanFinish(p.Cycle) && !p.WantsPlay);
        });

        await check("position.native-pause-and-resume-without-second-play", () =>
        {
            var p = new PlaybackPosition();
            p.SetPlaying(true);
            Require(p.TryStart());
            p.ObservePlayback(true);
            var active = p.Cycle;
            p.ObservePlayback(false);
            p.ObservePlayback(true);
            Require(p.WantsPlay && p.CanPlay && !p.TryStart() && p.CanFinish(active));
        });

        await check("position.native-pause-scrub-retires-earlier-end", () =>
        {
            var p = new PlaybackPosition();
            p.SetPlaying(true);
            Require(p.TryStart());
            p.ObservePlayback(true);
            p.ObservePlayback(false);
            var prior = p.Cycle;
            var ticket = Start(p, 880, 575, p.WantsPlay);
            Require(!p.CanFinish(prior) && !p.WantsPlay);
            Require(p.Confirm(ticket, 880, out _) && !p.TryStart() && !p.CanFinish(prior));
            p.SetPlaying(true);
            Require(p.TryStart() && p.CanFinish(p.Cycle) && !p.CanFinish(prior));
        });

        foreach (var (name, origin, target, observed, accept) in new[]
        {
            ("unchanged", 100, 110, 100, false),
            ("short-move", 100, 110, 105, true),
            ("zero-for-short-resume", 0, 1, 0, false),
            ("wrong-side-of-rewind", 900, 0, 1, false),
            ("invalid-clock", 0, 10, -1, false),
            ("frame-early", 0, 1000, 950, true),
            ("frame-late", 0, 1000, 1050, true),
            ("outside-tolerance", 0, 1000, 1051, false)
        })
        {
            await check("position.observed-" + name, () =>
            {
                var p = new PlaybackPosition();
                var ticket = Start(p, target, origin);
                Require(p.Confirm(ticket, observed, out _) == accept && p.CanPlay == accept);
                if (!accept) Require(p.Target == target && p.Reject(ticket) && p.NeedsRetry);
            });
        }
    }
}
