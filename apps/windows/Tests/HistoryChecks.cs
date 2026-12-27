using System.Text;
using System.Text.Json;
using RevAMPed;

internal static class HistoryChecks
{
    private static void Require(bool value) { if (!value) throw new InvalidOperationException(); }
    internal static async Task Run(Func<string, Action, Task> test, Library study, HashSet<string> verified, DateOnly today)
    {
        await test("history.no-consent-no-observations", () =>
        {
            var vault = new ScratchSecrets();
            var history = new ListeningHistory(vault, Library.Study);
            history.Load();
            history.Log("t01", Guid.NewGuid());
            Require(!history.Enabled && history.Evidence().Count == 0 && vault.Data.Count == 0);
        });

        await test("history.once-at-half-or-four-minutes", () =>
        {
            var meter = new ListenMeter();
            foreach (var (length, goal) in new[] { (12000, 6000), (480000, 240000), (3600000, 240000) })
            {
                var id = Guid.NewGuid();
                for (int t = 0; t < goal + 1000; t += 250)
                    Require(meter.Observe(id, true, t, length, t) == (t == goal));
            }
        });

        await test("history.excludes-seek-buffer-pause-stall-and-retried-coverage", () =>
        {
            var meter = new ListenMeter();
            var id = Guid.NewGuid();
            bool Tick(int pos, int t, bool active = true) => meter.Observe(id, active, pos, 12000, t);
            for (int t = 0; t <= 3000; t += 500) Require(!Tick(t, t));
            meter.Interrupt();
            for (int t = 0; t <= 3000; t += 500) Require(!Tick(t, t + 4000));
            Require(!Tick(10000, 7500));
            Require(!Tick(10000, 8000));
            Require(!Tick(10500, 8500, false));
            Require(!Tick(11000, 9000, false));
            Require(!Tick(11600, 9500));
            Require(!Tick(12000, 90000));
            meter.Interrupt();
            for (int t = 3000; t <= 6000; t += 500) Require(Tick(t, t + 90000) == (t == 6000));
            Require(!Tick(6500, 96500));
            var different = Guid.NewGuid();
            Require(!meter.Observe(different, true, 7000, 12000, 97000));
            Require(!meter.Observe(different, true, 7200, 0, 97200));
        });

        await test("history.real-progress-bounded-by-monotonic-elapsed", () =>
        {
            var meter = new ListenMeter();
            var id = Guid.NewGuid();
            Require(!meter.Observe(id, true, 0, 1000, 0));
            Require(!meter.Observe(id, true, 250, 1000, 200));
            Require(!meter.Observe(id, true, 500, 1000, 400));
            Require(meter.Observe(id, true, 600, 1000, 500));
        });

        await test("history.retry-cold-reopen-and-genuine-repeat", () =>
        {
            var store = new ScratchSecrets();
            var history = new ListeningHistory(store, Library.Study);
            history.Enable(true);
            Guid occurrence = Guid.NewGuid();
            history.Log("t01", occurrence);
            history.Close();
            var reopened = new ListeningHistory(store, Library.Study);
            reopened.Load();
            reopened.Log("t01", occurrence);
            Require(reopened.Evidence()["t01"].Count == 1);
            reopened.Completed(occurrence);
            reopened.Log("t01", occurrence);
            Require(reopened.Evidence()["t01"].Count == 2);
            reopened.Clear();
            Require(reopened.Enabled && reopened.Evidence().Count == 0);
            reopened.Enable(false);
            history.Load();
            Require(!history.Enabled && store.Data.Count == 0);
        });

        await test("history.max-10000-and-365-day-purge", () =>
        {
            var clock = new TrialClock();
            var store = new ScratchSecrets();
            long now = clock.GetUtcNow().ToUnixTimeSeconds();
            var permit = Guid.NewGuid();
            store.Write("consent-" + Library.Study, new HistoryConsent(Library.Study, permit));
            var full = new HistoryFile(Library.Study, Enumerable.Range(0, 10000)
                .Select(i => new Heard(i == 9999 ? "t02" : "t01", now - i)).ToArray(), Consent: permit);
            const string slot = "history-" + Library.Study;
            store.Write(slot, full);
            var history = new ListeningHistory(store, Library.Study, clock);
            history.Load();
            history.Log("t03", Guid.NewGuid());
            Require(history.Evidence().Values.Sum(x => x.Count) == 10000 && !history.Evidence().ContainsKey("t02"));
            clock.Advance(TimeSpan.FromDays(364));
            Require(history.Evidence()["t03"].DaysAgo == 364);
            clock.Advance(TimeSpan.FromDays(1));
            history.Close();
            history.Load();
            Require(history.Evidence().Count == 0 && store.Read<HistoryFile>(slot)!.Plays.Length == 0);
        });

        await test("history.per-person-only-and-substituted-slot-rejected", () =>
        {
            var store = new ScratchSecrets();
            var a = new string('a', 64);
            var b = new string('b', 64);
            string id = "plex-" + a + "-13";
            var first = new ListeningHistory(store, a);
            var second = new ListeningHistory(store, b);
            first.Enable(true);
            second.Enable(true);
            first.Log(id, Guid.NewGuid());
            second.Log(id, Guid.NewGuid());
            first.Log("t01", Guid.NewGuid());
            Require(first.Evidence().Count == 1 && second.Evidence().Count == 0);
            store.Data["history-" + b] = store.Data["history-" + a];
            try { second.Load(); }
            catch (InvalidDataException) { Require(!second.Enabled); return; }
            throw new InvalidOperationException();
        });

        await test("history.export-day-and-file-local-labels", () =>
        {
            var store = new ScratchSecrets();
            var history = new ListeningHistory(store, Library.Device, new TrialClock());
            string id = new string('a', 64);
            history.Enable(true);
            history.Log(id, Guid.NewGuid());
            history.Log(id, Guid.NewGuid());
            history.Log(new string('b', 64), Guid.NewGuid());
            var export = history.Export();
            Require(!Encoding.UTF8.GetString(export).Contains(id));
            var rows = Wire.Parse(export).Items("plays");
            Require(rows.Length == 3 && rows.Select(x => x.Text("song")).Distinct().Count() == 2);
            Require(rows.All(x => x.EnumerateObject().Count() == 2 && x.Text("dayUtc") == "2026-12-01"));
        });

        await test("history.disabling-fails-closed-on-storage-error", () =>
        {
            var store = new ScratchSecrets();
            var history = new ListeningHistory(store, Library.Study);
            history.Enable(true);
            store.FailWrites = true;
            try { history.Enable(false); }
            catch (IOException) { Require(!history.Enabled && history.Evidence().Count == 0); return; }
            throw new InvalidOperationException();
        });

        await test("history.local-rank-observations-and-reset", () =>
        {
            var history = new ListeningHistory(new ScratchSecrets(), Library.Study, new TrialClock());
            var empty = study with { Favourites = [], Queue = new() };
            Mix Get() => Discovery.Create(empty, verified, today, history.Evidence());
            Require(Get().Items.Length == 0);
            history.Enable(true);
            history.Log("t01", Guid.NewGuid());
            var selected = Get();
            Require(selected.Items.Length > 0 && selected.Items.All(x => x.Evidence.Id == "t01"));
            history.Clear();
            Require(Get().Items.Length == 0);
        });
    }
}
