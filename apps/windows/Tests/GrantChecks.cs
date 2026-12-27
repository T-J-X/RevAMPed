using System.Net;
using RevAMPed;

// C11c regressions. An injected transport supplies synthetic responses,
// including completed error headers delivered concurrently with cancellation.
internal static class GrantChecks
{
    private const string Discovery = "/api/v2/resources";
    private const string Sections = "/library/sections";
    private const string Catalogue = "/library/sections/9/all";
    private const string Metadata = "/library/metadata/14";
    private const string Decision = "/music/:/transcode/universal/decision";
    private const string Art = "/library/metadata/19/thumb/11";
    private const string Audio = "/library/parts/17/1234/file.wav";
    private const string Lists = "/playlists";
    private const string Playlist = "/playlists/90/items";
    private static readonly TimeSpan Timeout = TimeSpan.FromSeconds(6);

    private sealed class Transport(SyntheticPlex inner) : DelegatingHandler(inner)
    {
        internal string? RejectPath;
        internal int Status = 401;
        internal Action? OnRejection;
        internal Action? DuringLookup;
        internal int Refused, FailedLookups, AuthorizedRequests;
        internal bool Outage;
        internal bool HoldRange;
        internal bool CancelOnRelease;
        internal TaskCompletionSource Held = new(TaskCreationOptions.RunContinuationsAsynchronously);
        internal TaskCompletionSource Release = new(TaskCreationOptions.RunContinuationsAsynchronously);
        internal Action? CancelHeld;

        protected override async Task<HttpResponseMessage> SendAsync(HttpRequestMessage request, CancellationToken ct)
        {
            HttpResponseMessage Reply(int status) => new((HttpStatusCode)status) { RequestMessage = request };
            string path = request.RequestUri!.AbsolutePath;
            bool server = request.RequestUri.Host == "studio.example.invalid";
            if (server && request.Headers.Contains("X-Plex-Token"))
            {
                Interlocked.Increment(ref AuthorizedRequests);
                if (GrantFence.For(request) == null) throw new InvalidOperationException();
            }
            if (path == Discovery && Outage)
            {
                Interlocked.Increment(ref FailedLookups);
                DuringLookup?.Invoke();
                ct.ThrowIfCancellationRequested();
                return Reply(503);
            }
            if (path == Audio && HoldRange)
            {
                HoldRange = false;
                Held.TrySetResult();
                await Release.Task.WaitAsync(Timeout);
                if (CancelOnRelease) CancelHeld?.Invoke();
                return Reply(Status);
            }
            if (server && path == RejectPath)
            {
                RejectPath = null;
                Interlocked.Increment(ref Refused);
                OnRejection?.Invoke();
                return Reply(Status);
            }
            return await base.SendAsync(request, ct);
        }
    }

    private static void Require(bool ok)
    {
        if (!ok) throw new InvalidOperationException();
    }

    private static async Task Cancelled(Task job)
    {
        try { await job.WaitAsync(Timeout); }
        catch (OperationCanceledException) { return; }
        throw new InvalidOperationException();
    }

    private static async Task Denied(PlexFault expected, Task job)
    {
        try { await job.WaitAsync(Timeout); }
        catch (PlexException error) when (error.Fault == expected) { return; }
        throw new InvalidOperationException();
    }

    private static async Task Exercise(int status, string origin, string interruption)
    {
        var storage = new ScratchSecrets();
        var time = new TrialClock();
        var fake = new SyntheticPlex(storage, time);
        var wire = new Transport(fake) { Status = status };
        using var session = new PlexSession(storage, wire, time, time.Pause);
        using var source = new CancellationTokenSource();
        var token = source.Token;
        await session.Authorize(true, fake.OpenBrowser, default);
        string server = (await session.Servers(default)).Single().ID;
        string? section = origin == Sections ? null : (await session.Libraries(server, default)).Single().ID;
        string? id = origin is Sections or Catalogue ? null : (await session.OpenLibrary(section!, default)).Tracks[0].Id;
        var choice = origin == Playlist ? (await session.ListPlaylists(default)).Single() : null;
        using var buffered = id == null ? null : await session.OpenStream(id, default);
        if (buffered != null) await buffered.ReadExactlyAsync(new byte[22]);
        using var first = origin == Audio ? await session.OpenStream(id!, default) : null;
        var exposed = new byte[65];
        Task OnServer(CancellationToken ct) => origin switch
        {
            Sections => session.Libraries(server, ct),
            Catalogue => session.OpenLibrary(section!, ct),
            Metadata or Decision => session.OpenStream(id!, ct),
            Lists => session.ListPlaylists(ct),
            Playlist => session.PlaylistOrder(choice!, ct),
            Art => session.Artwork(id!, ct),
            Audio => first!.ReadExactlyAsync(exposed, ct).AsTask(),
            _ => throw new InvalidOperationException()
        };
        Task OnRetry() => id == null ? OnServer(default) : session.Artwork(id, default);
        wire.Outage = true;
        wire.RejectPath = origin;
        if (interruption == "headers") wire.OnRejection = source.Cancel;
        if (interruption == "lookup") wire.DuringLookup = source.Cancel;
        if (interruption == "outage")
        {
            if (first == null) await Denied(PlexFault.Unavailable, OnServer(token));
            else
            {
                try { await OnServer(token); throw new InvalidOperationException(); }
                catch (IOException) { Require(first.Failure?.Fault == PlexFault.Unavailable); }
            }
        }
        else
        {
            await Cancelled(OnServer(token));
            Require(source.IsCancellationRequested);
        }
        Require(wire.Refused == 1 && wire.FailedLookups == (interruption == "headers" ? 0 : 1));
        Require(exposed.All(x => x == 0) && !session.Lifetime.IsCancellationRequested && session.Route == null);
        int requests = wire.AuthorizedRequests;
        int identities = fake.Identities, lookups = wire.FailedLookups, decisions = fake.Decisions;
        wire.DuringLookup = null;
        // Even two consecutive failed retries cannot resuscitate old access.
        await Denied(PlexFault.Unavailable, OnRetry());
        await Denied(PlexFault.Unavailable, OnRetry());
        Require(wire.FailedLookups == lookups + 2 && fake.Identities == identities &&
            wire.AuthorizedRequests == requests && fake.Refreshes == 0 && PlexDevice.HasAccount(storage));
        wire.Outage = false;
        if (buffered != null)
        {
            await buffered.ReadExactlyAsync(exposed);
            Require(exposed.SequenceEqual(fake.Sound.Skip(22).Take(exposed.Length)));
            Require(fake.Decisions == decisions + 1 && fake.ConditionalRanges == 1 && fake.Ranges == 2);
        }
        else await OnRetry();
        Require(fake.Identities == identities + 1 && fake.Resources == 2 && wire.AuthorizedRequests > requests &&
            session.Route == "Local HTTPS");
    }

    internal static async Task Run(Func<string, Func<Task>, Task> test)
    {
        foreach (int status in new[] { 401, 498 })
        foreach (string interruption in new[] { "headers", "lookup", "outage" })
            await test($"review.W13.server-{status}-{interruption}-eight-entry-points", async () =>
            {
                foreach (var origin in new[] { Sections, Catalogue, Metadata, Decision, Lists, Playlist, Art, Audio })
                    await Exercise(status, origin, interruption);
            });

        foreach (bool cancel in new[] { true, false })
        foreach (bool same in new[] { false, true })
            await test($"review.W13.superseded-{(cancel ? "cancel" : "reject")}-{(same ? "same" : "rotated")}", async () =>
            {
                var storage = new ScratchSecrets();
                var time = new TrialClock();
                var fake = new SyntheticPlex(storage, time) { Issue = same ? "same-owned" : null };
                var wire = new Transport(fake) { Status = 498 };
                using var session = new PlexSession(storage, wire, time, time.Pause);
                string id = (await fake.Load(session)).Tracks.First().Id;
                using var old = await session.OpenStream(id, default);
                using var caller = new CancellationTokenSource();
                wire.HoldRange = true;
                wire.CancelOnRelease = cancel;
                wire.CancelHeld = caller.Cancel;
                var target = new byte[83];
                var pending = old.ReadAsync(target, caller.Token).AsTask();
                await wire.Held.Task.WaitAsync(Timeout);
                try
                {
                    wire.RejectPath = Art;
                    Require((await session.Artwork(id, default))?.Length == 4 && fake.Resources == 2);
                }
                finally { wire.Release.TrySetResult(); }
                if (cancel)
                {
                    await Cancelled(pending);
                    Require(target.All(b => b == 0));
                }
                else
                {
                    Require(await pending.WaitAsync(Timeout) == target.Length);
                    Require(target.SequenceEqual(fake.Sound.Take(target.Length)) && fake.Decisions == 2);
                }
                Require((await session.Artwork(id, default))?.Length == 4);
                Require(fake.Resources == 2 && fake.Identities == 2 && !session.Lifetime.IsCancellationRequested);
            });

        await test("review.W13.cancelled-song-forbidden-preserves-unrelated-stream", async () =>
        {
            var storage = new ScratchSecrets();
            var time = new TrialClock();
            var fake = new SyntheticPlex(storage, time);
            var wire = new Transport(fake) { Status = 403 };
            using var session = new PlexSession(storage, wire, time, time.Pause);
            var id = (await fake.Load(session)).Tracks.First().Id;
            using var stream = await session.OpenStream(id, default);
            await stream.ReadExactlyAsync(new byte[51]);
            using var cancel = new CancellationTokenSource();
            wire.RejectPath = Art;
            wire.OnRejection = cancel.Cancel;
            await Cancelled(session.Artwork(id, cancel.Token));
            var target = new byte[75];
            await stream.ReadExactlyAsync(target);
            Require(target.SequenceEqual(fake.Sound.Skip(51).Take(target.Length)) && fake.Ranges == 1 &&
                fake.Decisions == 1 && fake.Resources == 1 && fake.Identities == 1 && !session.Lifetime.IsCancellationRequested);
        });
    }
}
