using RevAMPed;

// Deterministic barriers on the app-private store. Synthetic data only.
// Compare the retained state in memory and never send its contents to logs.
internal static class ProtectedAccountChecks
{
    private static readonly TimeSpan Timeout = TimeSpan.FromSeconds(10);

    private sealed class ProbeStore(ScratchSecrets inner) : IPrivateStore
    {
        internal readonly TaskCompletionSource Entered = new(TaskCreationOptions.RunContinuationsAsynchronously);
        internal readonly TaskCompletionSource Release = new(TaskCreationOptions.RunContinuationsAsynchronously);
        internal bool Hold, RefuseRollback, ThrowAfterWrite;
        internal Action? AfterWrite, AfterCommit;

        public byte[]? Read(string slot) => inner.Read(slot);
        public void Write(string slot, byte[] value)
        {
            if (slot != PlexDevice.Slot) { inner.Write(slot, value); return; }
            bool candidate = Wire.Parse(value).Optional("Token", 16384) != null;
            if (Hold && candidate)
            {
                Hold = false;
                Entered.TrySetResult();
                Release.Task.WaitAsync(Timeout).GetAwaiter().GetResult();
            }
            if (RefuseRollback && !candidate) throw new IOException();
            inner.Write(slot, value);
            if (!candidate) return;
            if (ThrowAfterWrite) { ThrowAfterWrite = false; throw new IOException(); }
            var callback = AfterWrite;
            AfterWrite = null;
            callback?.Invoke();
        }

        public void Delete(string slot)
        {
            inner.Delete(slot);
            if (slot != PlexDevice.Slot)
            {
                var callback = AfterCommit;
                AfterCommit = null;
                callback?.Invoke();
            }
        }
    }

    private static void Require(bool value)
    {
        if (!value) throw new InvalidOperationException();
    }

    private static async Task Cancelled(Task work)
    {
        try { await work.WaitAsync(Timeout); }
        catch (OperationCanceledException) { return; }
        throw new InvalidOperationException();
    }

    private static async Task Refused(PlexFault expected, Func<Task> work)
    {
        try { await work().WaitAsync(Timeout); }
        catch (PlexException e) when (e.Fault == expected && e.InnerException == null) { return; }
        throw new InvalidOperationException();
    }

    private static async Task Reopen(ScratchSecrets source, bool expected)
    {
        var copy = new ScratchSecrets { Data = source.Data.ToDictionary(x => x.Key, x => x.Value.ToArray()) };
        Require(PlexDevice.HasAccount(copy) == expected);
        var gateway = new SyntheticPlex(copy, new());
        using var fresh = gateway.Session();
        Task<string> Enter() => fresh.Authorize(false, gateway.OpenBrowser, default);
        if (expected) Require(await Enter() == "Studio");
        else
        {
            await Refused(PlexFault.Account, Enter);
            Require(gateway.Requests == 0);
        }
        Require(gateway.BrowserLaunches == 0);
    }

    internal static async Task Run(Func<string, Func<Task>, Task> test)
    {
        foreach (var point in new[] { "initial", "shutdown", "reconnect", "refresh" })
            await test("review.W12.held-write-" + point, async () =>
            {
                var store = new ScratchSecrets();
                var gate = new ProbeStore(store);
                var clock = new TrialClock();
                bool previous = point is "reconnect" or "refresh";
                if (point == "reconnect")
                {
                    var seed = new SyntheticPlex(store, clock);
                    using var enrollment = seed.Session();
                    await enrollment.Authorize(true, seed.OpenBrowser, default);
                }
                var gateway = new SyntheticPlex(store, clock);
                using var session = new PlexSession(gate, gateway, clock, clock.Pause);
                if (point == "refresh")
                {
                    await session.Authorize(true, gateway.OpenBrowser, default);
                    gateway.Issue = "expired-once";
                }
                var original = store.Data.GetValueOrDefault(PlexDevice.Slot)?.ToArray();
                clock.Advance(TimeSpan.FromMinutes(1));
                using var cancellation = new CancellationTokenSource();
                gate.Hold = true;
                Task task = point == "refresh" ? session.Servers(cancellation.Token) :
                    session.Authorize(true, gateway.OpenBrowser, cancellation.Token);
                try
                {
                    await gate.Entered.Task.WaitAsync(Timeout);
                    if (point == "shutdown") session.Dispose();
                    else cancellation.Cancel();
                }
                finally { gate.Release.TrySetResult(); }
                await Cancelled(task);
                if (previous) Require(original!.SequenceEqual(store.Data[PlexDevice.Slot]));
                else Require(session.PersonName == null);
                if (point == "refresh") Require(gateway.Refreshes == 1);
                Require(store.Data.Count == 1);
                await Reopen(store, previous);
            });

        await test("review.W12.rollback-refused-locks-access-until-recovery", async () =>
        {
            var store = new ScratchSecrets();
            var clock = new TrialClock();
            var gateway = new SyntheticPlex(store, clock);
            using var cancellation = new CancellationTokenSource();
            var gate = new ProbeStore(store);
            gate.AfterWrite = () => { gate.RefuseRollback = true; cancellation.Cancel(); };
            using var session = new PlexSession(gate, gateway, clock, clock.Pause);
            await Refused(PlexFault.Recovery, () => session.Authorize(true, gateway.OpenBrowser, cancellation.Token));
            Require(session.Lifetime.IsCancellationRequested && store.Data.Count == 2);
            var next = new SyntheticPlex(store, clock);
            using var reader = new PlexSession(gate, next, clock, clock.Pause);
            await Refused(PlexFault.Recovery, () => reader.Authorize(false, next.OpenBrowser, default));
            Require(next.Requests == 0);
            gate.RefuseRollback = false;
            Require(!PlexDevice.HasAccount(gate) && store.Data.Count == 1);
            await Reopen(store, false);
        });

        await test("review.W12.write-throws-after-persistence", async () =>
        {
            var store = new ScratchSecrets();
            var clock = new TrialClock();
            var gateway = new SyntheticPlex(store, clock);
            var gate = new ProbeStore(store) { ThrowAfterWrite = true };
            using var session = new PlexSession(gate, gateway, clock, clock.Pause);
            await Refused(PlexFault.Storage, () => session.Authorize(true, gateway.OpenBrowser, default));
            Require(store.Data.Count == 1);
            await Reopen(store, false);
        });

        await test("review.W12.late-cancellation-reports-saved-account", async () =>
        {
            var store = new ScratchSecrets();
            var clock = new TrialClock();
            var gateway = new SyntheticPlex(store, clock);
            using var cancellation = new CancellationTokenSource();
            var gate = new ProbeStore(store) { AfterCommit = cancellation.Cancel };
            using var session = new PlexSession(gate, gateway, clock, clock.Pause);
            Require(await session.Authorize(true, gateway.OpenBrowser, cancellation.Token) == "Studio");
            Require(cancellation.IsCancellationRequested && store.Data.Count == 1);
            await Reopen(store, true);
        });

        foreach (var result in new[] { "superseded", "disconnected" })
            await test("review.W12.dont-replace-" + result, async () =>
            {
                var other = new ScratchSecrets();
                var clock = new TrialClock();
                var replacement = new SyntheticPlex(other, clock);
                using (var newer = replacement.Session())
                    await newer.Authorize(true, replacement.OpenBrowser, default);
                var store = new ScratchSecrets();
                var gateway = new SyntheticPlex(store, clock);
                using var cancellation = new CancellationTokenSource();
                var gate = new ProbeStore(store);
                gate.AfterWrite = () =>
                {
                    if (result == "superseded") store.Write(PlexDevice.Slot, other.Data[PlexDevice.Slot]);
                    else store.Delete(PlexDevice.Slot);
                    cancellation.Cancel();
                };
                using var session = new PlexSession(gate, gateway, clock, clock.Pause);
                await Cancelled(session.Authorize(true, gateway.OpenBrowser, cancellation.Token));
                if (result == "superseded") Require(store.Data[PlexDevice.Slot].SequenceEqual(other.Data[PlexDevice.Slot]));
                else Require(store.Data.Count == 0);
                await Reopen(store, result == "superseded");
            });
    }
}
