using RevAMPed;

internal static class TransferChecks
{
    // Retain views only inside the synthetic handler, to verify the production
    // staging buffer was actually cleared on abandonment and on disconnect.
    private sealed class Fragments(byte[] data, string fault, Action cancel) : MemoryStream(data, false)
    {
        internal Memory<byte> First { get; private set; }
        internal Memory<byte> Extra { get; private set; }
        internal int Reads;
        public override ValueTask<int> ReadAsync(Memory<byte> destination, CancellationToken ct = default)
        {
            ++Reads;
            if (Reads == 1) First = destination;
            if (Reads == 2 && fault == "truncated") return ValueTask.FromResult(0);
            if (Reads == 2 && fault == "transport") throw new IOException();
            if (Position == Length && fault == "overrun")
            {
                Extra = destination;
                destination.Span[0] = 17;
                return ValueTask.FromResult(1);
            }
            int n = Read(destination.Span[..Math.Min(destination.Length, 1013)]);
            if (Reads == 2 && fault == "interrupted") cancel();
            return ValueTask.FromResult(n);
        }
    }

    private sealed class FragmentedHandler(SyntheticPlex fake, string fault, Action cancel) : DelegatingHandler(fake)
    {
        internal Fragments? Body;
        protected override async Task<HttpResponseMessage> SendAsync(HttpRequestMessage request, CancellationToken ct)
        {
            var response = await base.SendAsync(request, ct);
            if (request.Headers.Range == null) return response;
            using var content = response.Content;
            var payload = await content.ReadAsByteArrayAsync(ct);
            Body = new Fragments(payload, fault, cancel);
            response.Content = new StreamContent(Body);
            response.Content.Headers.ContentType = content.Headers.ContentType;
            response.Content.Headers.ContentRange = content.Headers.ContentRange;
            response.Content.Headers.ContentLength = payload.Length;
            return response;
        }
    }

    private static void Require(bool ok)
    {
        if (!ok) throw new InvalidOperationException();
    }

    internal static async Task Run(Func<string, Func<Task>, Task> test)
    {
        foreach (var fault in new[] { "complete", "truncated", "overrun", "transport", "interrupted" })
            await test("transfer.fragmented-block-" + fault, async () =>
            {
                var store = new ScratchSecrets();
                var clock = new TrialClock();
                var fixture = new SyntheticPlex(store, clock);
                using var caller = new CancellationTokenSource();
                var pipe = new FragmentedHandler(fixture, fault, caller.Cancel);
                using var session = new PlexSession(store, pipe, clock, clock.Pause);
                var catalog = await fixture.Load(session);
                using var stream = await session.OpenStream(catalog.Tracks[0].Id, default);
                var target = new byte[31];
                int count = 0;
                try { count = await stream.ReadAsync(target, caller.Token); }
                catch (OperationCanceledException) when (fault == "interrupted" && caller.IsCancellationRequested) { }
                catch (IOException) when (fault is "truncated" or "overrun" or "transport") { }
                var body = pipe.Body ?? throw new InvalidOperationException();
                Require(body.Reads >= 2 && body.First.Length == 32768);
                if (fault == "complete")
                {
                    Require(count == target.Length && target.SequenceEqual(fixture.Sound.Take(target.Length)));
                    Require(body.First.Span.ContainsAnyExcept((byte)0));
                    session.Dispose();
                }
                else Require(count == 0 && target.All(x => x == 0) && stream.Position == 0);
                if (fault == "overrun") Require(body.Extra.Length == 1 && body.Extra.Span[0] == 0);
                Require(!body.First.Span.ContainsAnyExcept((byte)0));
            });

        foreach (string transition in new[] { "forget", "replace", "cancel-replacement" })
            await test("transfer.active-enrollment-" + transition, async () =>
            {
                var clock = new TrialClock();
                var store = new ScratchSecrets();
                var old = new SyntheticPlex(store, clock);
                using var session = old.Session();
                string id = (await old.Load(session)).Tracks[0].Id;
                using var reader = await session.OpenStream(id, default);
                await reader.ReadExactlyAsync(new byte[75]);
                int requests = old.Requests;
                clock.Advance(TimeSpan.FromSeconds(5));
                var next = new SyntheticPlex(store, clock);
                using var other = next.Session();
                if (transition == "forget") PlexDevice.Forget(store);
                else if (transition == "replace") await next.Load(other);
                else
                {
                    using var cancel = new CancellationTokenSource();
                    next.Suspend = (request, _) =>
                    {
                        if (request.RequestUri!.AbsolutePath == "/api/v2/user") cancel.Cancel();
                        return Task.CompletedTask;
                    };
                    try { await other.Authorize(true, next.OpenBrowser, cancel.Token); throw new InvalidOperationException(); }
                    catch (OperationCanceledException) { Require(cancel.IsCancellationRequested); }
                }
                var target = new byte[32];
                int returned = 0;
                try { returned = await reader.ReadAsync(target); }
                catch (IOException) when (reader.Failure?.Fault == PlexFault.Account) { }
                catch (OperationCanceledException) when (session.Lifetime.IsCancellationRequested) { }
                Require(old.Requests == requests);
                if (transition == "cancel-replacement")
                    Require(returned == target.Length && target.SequenceEqual(old.Sound.Skip(75).Take(target.Length)));
                else Require(returned == 0 && target.All(x => x == 0) && session.Lifetime.IsCancellationRequested);
                Require(PlexDevice.HasAccount(store) == (transition != "forget"));
                if (transition == "replace") Require(!other.Lifetime.IsCancellationRequested && next.Sections == 1);
            });
    }
}
