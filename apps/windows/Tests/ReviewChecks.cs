using System.Text.Json;
using RevAMPed;

// C11a review regressions. The production client is paired with synthetic HTTP,
// generated waveforms and app-private storage doubles only.
internal static class ReviewChecks
{
    private static void Require(bool value) { if (!value) throw new InvalidOperationException(); }

    private static async Task MustRefuse(PlexFault fault, Func<Task> operation)
    {
        try { await operation(); }
        catch (PlexException ex) when (ex.Fault == fault) { return; }
        throw new InvalidOperationException();
    }

    internal static async Task Run(Func<string, Func<Task>, Task> test)
    {
        var ct = CancellationToken.None;
        foreach (string issue in new[] { "grant-removed", "no-grant" })
            await test("review.W1.purge-buffer-" + issue, async () =>
            {
                var store = new ScratchSecrets();
                var fixture = new SyntheticPlex(store, new());
                using var session = fixture.Session();
                var tracks = (await fixture.Load(session)).Tracks;
                using var reader = await session.OpenStream(tracks[0].Id, ct);
                await reader.ReadExactlyAsync(new byte[128]);
                fixture.DeniedServerReads = 1;
                fixture.Issue = issue;
                await MustRefuse(PlexFault.GrantLost, () => session.Artwork(tracks[0].Id, ct));
                Require(fixture.Resources == 2 && session.Lifetime.IsCancellationRequested && !reader.CanRead);
                var target = new byte[512];
                try { await reader.ReadExactlyAsync(target); }
                catch (OperationCanceledException) { Require(target.All(x => x == 0)); return; }
                throw new InvalidOperationException();
            });

        foreach (string issue in new[] { "song-denied", "outage" })
            await test("review.W1.recoverable-" + issue, async () =>
            {
                var fixture = new SyntheticPlex(new(), new());
                using var session = fixture.Session();
                var id = (await fixture.Load(session)).Tracks[0].Id;
                using var reader = await session.OpenStream(id, ct);
                await reader.ReadExactlyAsync(new byte[20]);
                fixture.Issue = issue;
                await MustRefuse(issue == "song-denied" ? PlexFault.Denied : PlexFault.Unavailable, () => session.Artwork(id, ct));
                var next = new byte[24];
                await reader.ReadExactlyAsync(next);
                Require(next.SequenceEqual(fixture.Sound.Skip(20).Take(next.Length)) &&
                    fixture.Decisions == 1 && fixture.Ranges == 1);
                fixture.Issue = null;
                Require(!session.Lifetime.IsCancellationRequested && (await session.Artwork(id, ct))?.Length > 0);
            });

        await test("review.W2.scoped-local-snapshots", () =>
        {
            var store = new ScratchSecrets();
            var id = new string('a', 64);
            var local = new Track(id, "Local", null, null, null, null, null, null, null, 12000,
                ["#101426","#7FE5E0","#D936AA"], Digest: id, Bytes: 100);
            var device = (Library.Empty(Library.Device) with { Tracks = [local] }).Pin("Device", [id]);
            var a = new ConnectedCatalog(new string('b', 64), []);
            var b = new ConnectedCatalog(new string('c', 64), []);
            var first = new ConnectedLibrary(store, device, a);
            var name = "Private order";
            first.Commit(first.View.Save(Playlist.New(name).Add([id, id], Duplicates.Keep)),
                _ => throw new InvalidOperationException());
            first.Commit(first.View.Pin(name, [id, id]), _ => throw new InvalidOperationException());
            Require(!JsonSerializer.Serialize(first.Device).Contains(name));
            var other = new ConnectedLibrary(store, first.Device, b);
            Require(other.View.Playlists.Length == 0 && other.View.Saved.Single().Name == "Device");
            var restored = new ConnectedLibrary(store, other.Device, a);
            Require(restored.View.Saved.Single(x => x.Name == name).TrackIDs.SequenceEqual([id, id]));
            Require(restored.View.Playlists.Single().Entries.Length == 2 && restored.Device.Tracks.Single() == local);
            Require(!ConnectedLibrary.SameView(first, other, ct) && !ConnectedLibrary.SameView(first, restored, ct));
            Require(!ConnectedLibrary.SameView(first, first, new(true)) && ConnectedLibrary.SameView(first, first, ct));
            return Task.CompletedTask;
        });

        await test("review.W2.disconnect-reconnect-retains-private-curation-only-in-same-scope", async () =>
        {
            var store = new ScratchSecrets();
            var device = Library.Empty(Library.Device);
            var first = new SyntheticPlex(store, new());
            string scope, id;
            var title = "Synthetic curation";
            using (var connected = first.Session())
            {
                var catalog = await first.Load(connected);
                scope = catalog.Scope;
                id = catalog.Tracks[0].Id;
                var view = new ConnectedLibrary(store, device, catalog);
                var queue = new ListeningQueue().Enqueue([id, id], Placement.End);
                var list = Playlist.New(title).Add([id, id], Duplicates.Keep);
                view.Commit(view.View.Save(list).Favourite(id).Rate(id, 9) with
                    { Queue = queue, Options = new(Theme: Appearance.Dark) }, local => device = local);
                Require(!JsonSerializer.Serialize(device).Contains(id) && !JsonSerializer.Serialize(device).Contains(title));
                var history = new ListeningHistory(store, scope);
                history.Enable(true);
                history.Log(id, queue.CurrentID!.Value);
                history.Close();
            }
            PlexDevice.Forget(store);
            Require(!PlexDevice.HasAccount(store) && device.Options.Theme == Appearance.Dark);
            var second = new SyntheticPlex(store, new()) { Person = "43" };
            using (var different = second.Session())
            {
                var catalog = await second.Load(different);
                Require(catalog.Scope != scope);
                var view = new ConnectedLibrary(store, device, catalog).View;
                var history = new ListeningHistory(store, catalog.Scope);
                history.Load();
                Require(view.Playlists.Length == 0 && view.Queue.Current == null && view.Ratings.Length == 0 &&
                    view.Favourites.Length == 0 && !history.Enabled && history.Evidence().Count == 0);
            }
            PlexDevice.Forget(store);
            var original = new SyntheticPlex(store, new());
            using var reopen = original.Session();
            var restored = new ConnectedLibrary(store, device, await original.Load(reopen));
            var data = restored.View;
            Require(restored.Scope == scope && data.Playlists.Single().Name == title &&
                data.Playlists.Single().Entries.Length == 2 && data.Favourites.Single() == id &&
                data.Ratings.Single().HalfStars == 9 && data.Queue.Entries.Length == 2);
            var plays = new ListeningHistory(store, scope);
            plays.Load();
            Require(plays.Enabled && plays.Evidence()[id].Count == 1);
        });

        await test("review.W3.new-process-after-failed-opt-out-delete", () =>
        {
            var store = new ScratchSecrets();
            var first = new ListeningHistory(store, Library.Study);
            first.Enable(true);
            first.Log("t01", Guid.NewGuid());
            first.Close();
            var opened = new ListeningHistory(store, Library.Study);
            opened.Load();
            Require(opened.Enabled);
            store.FailWrites = true;
            bool refused = false;
            try { opened.Enable(false); }
            catch (IOException) { refused = true; }
            Require(refused && !opened.Enabled);
            opened.Close();
            // Simulate a new process with a copied persistent medium, no shared
            // flags or references. Records remain but consent was consumed.
            var fresh = new ScratchSecrets { Data = store.Data.ToDictionary(x => x.Key, x => x.Value.ToArray()) };
            var next = new ListeningHistory(fresh, Library.Study);
            next.Load();
            next.Log("t02", Guid.NewGuid());
            Require(!next.Enabled && next.HasUnconfirmedData && next.Evidence().Count == 0);
            next.Clear();
            Require(!next.HasUnconfirmedData && fresh.Data.Count == 0);
            return Task.CompletedTask;
        });

        await test("review.W3.no-auto-consent-after-crash-or-failed-close", () =>
        {
            var store = new ScratchSecrets();
            var history = new ListeningHistory(store, Library.Study);
            history.Enable(true);
            history.Log("t01", Guid.NewGuid());
            var afterCrash = new ListeningHistory(store, Library.Study);
            afterCrash.Load();
            Require(!afterCrash.Enabled && afterCrash.HasUnconfirmedData);
            store.FailWrites = true;
            try { history.Close(); }
            catch (IOException) { }
            store.FailWrites = false;
            afterCrash.Load();
            Require(!afterCrash.Enabled);
            return Task.CompletedTask;
        });

        foreach (string issue in new[] { "changed-tag", "missing-tag", "weak-tag", "multiple-tags", "precondition" })
            await test("review.W4.second-range-" + issue, async () =>
            {
                var clock = new TrialClock();
                var fixture = new SyntheticPlex(new(), clock);
                using var session = fixture.Session();
                var source = await fixture.Load(session);
                using var reader = await session.OpenStream(source.Tracks[0].Id, ct);
                var first = new byte[256 * 1024];
                await reader.ReadExactlyAsync(first);
                Require(first.SequenceEqual(fixture.Sound.Take(first.Length)));
                fixture.Issue = issue;
                Vault.DiagnosticTone(510, 7500).CopyTo(fixture.Sound, 0);
                clock.Advance(TimeSpan.FromSeconds(63));
                reader.Seek(123, SeekOrigin.Current);
                var next = new byte[128];
                try { await reader.ReadExactlyAsync(next); }
                catch (IOException)
                {
                    Require(next.All(x => x == 0) && !reader.CanRead && fixture.ConditionalRanges == 1 &&
                        fixture.Decisions == 2 && reader.Failure?.Fault is PlexFault.StrongTagRequired or PlexFault.EntityChanged);
                    return;
                }
                throw new InvalidOperationException();
            });

        foreach (string issue in new[] { "missing-tag", "weak-tag" })
            await test("review.W4.first-range-" + issue, async () =>
            {
                var fixture = new SyntheticPlex(new(), new()) { Issue = issue };
                using var session = fixture.Session();
                var source = await fixture.Load(session);
                using var reader = await session.OpenStream(source.Tracks[0].Id, ct);
                var data = new byte[512];
                try { await reader.ReadExactlyAsync(data); }
                catch (IOException) { Require(!reader.CanRead && data.All(x => x == 0)); return; }
                throw new InvalidOperationException();
            });

        foreach (bool changed in new[] { true, false })
            await test("review.W5.resume-" + (changed ? "changed" : "unchanged"), async () =>
            {
                var store = new ScratchSecrets();
                var first = new SyntheticPlex(store, new());
                using var session = first.Session();
                var catalog = await first.Load(session);
                var local = Library.Empty(Library.Device);
                var view = new ConnectedLibrary(store, local, catalog);
                string id = catalog.Tracks[0].Id;
                var queue = new ListeningQueue().Enqueue([id, id], Placement.Now) with { PositionMs = 2200 };
                view.Commit(view.View with { Queue = queue }, _ => throw new InvalidOperationException());
                var another = new SyntheticPlex(store, new());
                if (changed) another.PartKey = "/library/parts/17/9876/file.wav";
                using var next = another.Session();
                var restored = new ConnectedLibrary(store, local, await another.Load(next, false));
                Require(restored.View.Queue.Entries.SequenceEqual(queue.Entries) &&
                    restored.View.Queue.CurrentID == queue.CurrentID &&
                    restored.View.Queue.PositionMs == (changed ? 0 : 2200));
                using var stream = await next.OpenStream(id, ct);
                Require(another.Decisions == 1);
            });

        foreach (bool replacement in new[] { false, true })
            await test("review.W5.same-part-resume-" + (replacement ? "new-entity" : "same-entity"), async () =>
            {
                var store = new ScratchSecrets();
                var first = new SyntheticPlex(store, new());
                var device = Library.Empty(Library.Device);
                using (var session = first.Session())
                {
                    var catalog = await first.Load(session);
                    var view = new ConnectedLibrary(store, device, catalog);
                    string id = catalog.Tracks[0].Id;
                    using var stream = await session.OpenStream(id, ct);
                    await stream.ReadExactlyAsync(new byte[300]);
                    string? fingerprint = stream.Entity.Fingerprint;
                    Require(fingerprint is { Length: 64 });
                    var queue = new ListeningQueue().Enqueue([id, id], Placement.Now) with
                        { PositionMs = 5600, ResumeFingerprint = fingerprint };
                    view.Commit(view.View with { Queue = queue }, _ => throw new InvalidOperationException());
                    Require(queue.Jump(queue.Entries[1].Id).ResumeFingerprint == null);
                    Require(!JsonSerializer.Serialize(queue).Contains(fingerprint!));
                }
                var another = new SyntheticPlex(store, new());
                if (replacement)
                {
                    another.Issue = "changed-tag";
                    Vault.DiagnosticTone(510, 7500).CopyTo(another.Sound, 0);
                }
                using var next = another.Session();
                var restored = new ConnectedLibrary(store, device, await another.Load(next, false));
                var queue2 = restored.View.Queue;
                Require(queue2.PositionMs == 5600 && queue2.ResumeFingerprint != null);
                using var current = await next.OpenStream(queue2.Current!.TrackID, ct);
                long Resume() => current.Entity.Resume(queue2.PositionMs, queue2.ResumeFingerprint);
                Require(Resume() == 0);
                await current.ReadExactlyAsync(new byte[256]);
                Require(Resume() == (replacement ? 0 : 5600) && current.Entity.Resume(5600, null) == 0);
            });

        await test("review.W6.equal-owned-grant-and-isolation", async () =>
        {
            var fixture = new SyntheticPlex(new(), new()) { Issue = "same-owned" };
            using var session = fixture.Session();
            await fixture.Load(session);
            Require(fixture.Sections == 1 && fixture.Identities == 1);
            var missing = new SyntheticPlex(new(), new()) { Issue = "no-grant" };
            using var second = missing.Session();
            await second.Authorize(true, missing.OpenBrowser, ct);
            Require((await second.Servers(ct)).Length == 0 && missing.Identities == 0);
        });

        await test("review.W6.no-owner-proof-no-sending-matching-token", async () =>
        {
            var fixture = new SyntheticPlex(new(), new()) { Issue = "same-unknown" };
            using var session = fixture.Session();
            await session.Authorize(true, fixture.OpenBrowser, ct);
            string id = (await session.Servers(ct)).Single().ID;
            await MustRefuse(PlexFault.GrantUnverified, () => session.Libraries(id, ct));
            Require(fixture.Sections == 0 && fixture.Identities == 0);
        });

        await test("review.W7.range-starts-before-playlist-release", async () =>
        {
            var gateway = new SyntheticPlex(new(), new());
            using var session = gateway.Session();
            var catalog = await gateway.Load(session);
            using var stream = await session.OpenStream(catalog.Tracks[0].Id, ct);
            var pending = new TaskCompletionSource(TaskCreationOptions.RunContinuationsAsynchronously);
            var release = new TaskCompletionSource(TaskCreationOptions.RunContinuationsAsynchronously);
            gateway.Suspend = async (request, token) =>
            {
                if (request.RequestUri?.AbsolutePath != "/playlists") return;
                pending.TrySetResult();
                await release.Task.WaitAsync(token);
            };
            var playlists = session.ListPlaylists(ct);
            await pending.Task.WaitAsync(TimeSpan.FromSeconds(3));
            var target = new byte[512];
            try
            {
                await stream.ReadExactlyAsync(target).AsTask().WaitAsync(TimeSpan.FromSeconds(2));
                Require(gateway.Ranges == 1 && target.SequenceEqual(gateway.Sound.Take(target.Length)) && !playlists.IsCompleted);
            }
            finally { release.TrySetResult(); }
            await playlists;
        });

        await test("review.W8.preview-10000-and-100000-occurrences", () =>
        {
            foreach (int count in new[] { 10_000, 100_000 })
            {
                var queue = new ListeningQueue().Enqueue(Enumerable.Range(0, count).Select(n => "t" + n % 27), Placement.End);
                queue = queue.Jump(queue.Entries[^2].Id);
                Require(queue.Preview(true, false).SequenceEqual(queue.Entries.TakeLast(2).Select(e => e.TrackID)));
                Require(queue.Preview(false, false).Single() == queue.Entries[^1].TrackID);
                Require(queue.Preview(true, true).Length == count && queue.Preview(false, true).Length == count - 1);
            }
            return Task.CompletedTask;
        });
    }
}
