using System.Security.Cryptography;
using System.Xml.Linq;
using RevAMPed;

// These exercise the actual pre-play decision. The commit callback stands
// in for the WPF save and player handoff, neither of which runs on Linux.
internal static class PlaybackSelectionChecks
{
    private static void Require(bool value) { if (!value) throw new InvalidOperationException(); }
    private static bool Unexpected(Stream stream, CancellationTokenSource operation) => throw new InvalidOperationException();

    internal static async Task Run(Func<string, Func<Task>, Task> test, string folder)
    {
        var vault = new Vault(folder, Library.Device);
        var bytes = Vault.DiagnosticTone(310, 450);
        string digest = Convert.ToHexStringLower(SHA256.HashData(bytes));
        var song = new Track(digest, "Local", null, null, null, null, null, null, null, 450,
            ["#101426", "#7FE5E0", "#D936AA"], Digest: digest, Bytes: bytes.Length);
        var queue = new ListeningQueue().Enqueue([digest, digest], Placement.Now) with { PositionMs = 221 };
        var device = Library.Empty(Library.Device) with { Tracks = [song], Queue = queue };
        var wait = TimeSpan.FromSeconds(8);

        await test("play.selection.restored-unavailable-occurrences", async () =>
        {
            var store = new ScratchSecrets();
            string scope = new('c', 64), id = $"plex-{scope}-14";
            var before = new ConnectedLibrary(store, device, new(scope, [song with { Id = id }]));
            var saved = queue.Enqueue([id, id], Placement.Next);
            before.Commit(before.View with { Queue = saved }, _ => throw new InvalidOperationException());
            var restored = new ConnectedLibrary(store, device, new(scope, []));
            var missing = restored.View.Tracks.Single(t => t.Id == id);
            var select = new PlaybackSelection();
            Require(missing.Bytes == 0 && missing.Remote);
            var why = await select.TryStart(missing, true, true, vault, null, default, () => true, Unexpected);
            var again = new ConnectedLibrary(store, device, new(scope, [])).View.Queue;
            Require(!select.Pending && why == PlaybackAvailability.RemoteRecovery && why.Contains("Connected Services"));
            Require(again.Entries.SequenceEqual(saved.Entries) && again.CurrentID == saved.CurrentID &&
                again.PositionMs == 221 && again.Upcoming[0].Id != again.Upcoming[1].Id);
        });

        foreach (string failure in new[] { "known-missing", "vanished", "same-size-change", "truncated" })
            await test("play.selection.local-" + failure, async () =>
            {
                var local = new Vault(Path.Combine(folder, failure), Library.Device);
                if (failure is "same-size-change" or "truncated")
                {
                    var damaged = failure == "truncated" ? bytes[..^2] : bytes.ToArray();
                    damaged[^1] ^= 1;
                    await File.WriteAllBytesAsync(local.PathFor(song), damaged);
                }
                var select = new PlaybackSelection();
                var why = await select.TryStart(song, failure != "known-missing", false, local, null, default,
                    () => true, Unexpected);
                Require(!select.Pending && why?.Contains("Ctrl+O") == true && !why.Contains(digest));
            });

        await File.WriteAllBytesAsync(vault.PathFor(song), bytes);
        await SavedSelections(test, vault, device, song);
        foreach (string action in new[] { "checking", "verified", "failed-save", "replaced" })
            await test("play.selection.local-" + action, async () =>
            {
                var select = new PlaybackSelection();
                var next = queue.Jump(queue.Upcoming.Single().Id);
                int checks = 0, commits = 0;
                Stream? received = null;
                CancellationTokenSource? owner = null;
                bool Current() => ++checks == 1 || action != "replaced";
                bool Commit(Stream input, CancellationTokenSource cancellation)
                {
                    ++commits;
                    received = input;
                    owner = cancellation;
                    Require(!select.Pending && input is FileStream { Position: 0 } && input.Length == bytes.Length);
                    return action != "failed-save";
                }
                var why = await select.TryStart(song, action != "checking", action == "checking", vault,
                    null, default, Current, Commit);
                using (received)
                using (owner)
                {
                    Require(why == null && !select.Pending && checks >= 2 && commits == (action == "replaced" ? 0 : 1));
                    if (action == "failed-save") Require(received is { CanRead: false });
                    if (action is "checking" or "verified")
                    {
                        select.Cancel();
                        Require(next.CurrentID != queue.CurrentID && next.Current?.TrackID == queue.Current?.TrackID);
                        Require(received is { CanRead: true } && owner?.IsCancellationRequested == false);
                        byte[] readback = new byte[bytes.Length];
                        await received!.ReadExactlyAsync(readback);
                        Require(readback.SequenceEqual(bytes));
                    }
                }
            });

        await test("play.selection.placeholder-no-request", async () =>
        {
            var fixture = new SyntheticPlex(new(), new());
            using var session = fixture.Session();
            var songOnServer = (await fixture.Load(session)).Tracks[0];
            int before = fixture.Requests;
            var select = new PlaybackSelection();
            string? why = await select.TryStart(songOnServer with { Bytes = 0 }, true, true,
                vault, session, session.Lifetime, () => true, Unexpected);
            Require(why == PlaybackAvailability.RemoteRecovery && fixture.Requests == before && !select.Pending);
        });

        foreach (string refusal in new[] { "transcode", "wrong-part", "wrong-key" })
            await test("play.selection.remote-" + refusal, async () =>
            {
                var fixture = new SyntheticPlex(new(), new());
                using var session = fixture.Session();
                var track = (await fixture.Load(session)).Tracks[0];
                using var playing = await session.OpenStream(track.Id, default);
                fixture.Issue = refusal;
                var select = new PlaybackSelection();
                var why = await select.TryStart(track, false, false, vault, session, session.Lifetime, () => true, Unexpected);
                string expected = refusal == "wrong-key" ? PlaybackAvailability.ChangedRecording : PlaybackAvailability.RemoteRecovery;
                Require(!select.Pending && why == expected && why.Contains("Connected Services") && fixture.Ranges == 0 && playing.CanDispatch);
                var block = new byte[32];
                await playing.ReadExactlyAsync(block);
                Require(fixture.Ranges == 1 && block.SequenceEqual(fixture.Sound.Take(block.Length)));
            });

        await test("play.selection.remote-one-decision-no-prefetch", async () =>
        {
            var fixture = new SyntheticPlex(new(), new());
            using var session = fixture.Session();
            var track = (await fixture.Load(session)).Tracks[0];
            var select = new PlaybackSelection();
            PlexReadStream? received = null;
            CancellationTokenSource? owner = null;
            string? why = await select.TryStart(track, false, false, vault, session, session.Lifetime,
                () => true, (input, cancellation) => { received = (PlexReadStream)input; owner = cancellation; return true; });
            using (received)
            using (owner)
            {
                Require(!select.Pending && why == null && received?.CanDispatch == true &&
                    fixture.Decisions == 1 && fixture.Ranges == 0);
                var block = new byte[32];
                await received!.ReadExactlyAsync(block);
                Require(fixture.Decisions == 1 && fixture.Ranges == 1 && block.SequenceEqual(fixture.Sound.Take(block.Length)));
                owner!.Cancel();
                Require(!received.CanRead);
            }
        });

        foreach (string action in new[] { "cancel", "retire", "supersede" })
            await test("play.selection.pending-" + action, async () =>
            {
                var fixture = new SyntheticPlex(new(), new());
                using var session = fixture.Session();
                var track = (await fixture.Load(session)).Tracks[0];
                var select = new PlaybackSelection();
                using var lifetime = CancellationTokenSource.CreateLinkedTokenSource(session.Lifetime);
                var entered = new TaskCompletionSource(TaskCreationOptions.RunContinuationsAsynchronously);
                fixture.Suspend = async (_, token) =>
                {
                    entered.TrySetResult();
                    await Task.Delay(wait, token);
                };
                var work = select.TryStart(track, false, false, vault, session, lifetime.Token, () => true, Unexpected);
                await entered.Task.WaitAsync(wait);
                Require(select.Pending);
                if (action == "cancel") select.Cancel();
                else if (action == "retire") lifetime.Cancel();
                else Require(await select.TryStart(song, false, false, vault, null, default, () => true, Unexpected) != null);
                Require(await work.WaitAsync(wait) == null && !select.Pending && fixture.Ranges == 0);
            });

        await test("play.selection.row-status-and-recovery", () =>
        {
            Require(PlaybackAvailability.For(song, false, true) is { Status: "Checking original", Recovery: null });
            Require(PlaybackAvailability.For(song, true, false) is { Status: "", Recovery: null });
            Require(PlaybackAvailability.For(song, false, false).Recovery?.Contains("Add music") == true);
            Require(PlaybackAvailability.For(song with { ToneHz = 310 }, false, false).Recovery?.Contains("Up Next") == true);
            using var stream = typeof(PlaybackSelectionChecks).Assembly.GetManifestResourceStream("MainWindow.xaml");
            var elements = XDocument.Load(stream!).Descendants().ToArray();
            var play = elements.Single(x => (string?)x.Attribute("AutomationProperties.AutomationId") == "PlayRow");
            Require((string?)play.Attribute("IsEnabled") == "{Binding CanPlay}" &&
                (string?)play.Attribute("AutomationProperties.HelpText") == "{Binding PlayHint}" &&
                (string?)play.Attribute("ToolTipService.ShowOnDisabled") == "True");
            XNamespace names = "http://schemas.microsoft.com/winfx/2006/xaml";
            var notice = elements.Single(x => (string?)x.Attribute(names + "Name") == "NoticeText");
            Require((string?)notice.Attribute("AutomationProperties.LiveSetting") == "Polite");
            return Task.CompletedTask;
        });
    }

    private static async Task SavedSelections(Func<string, Func<Task>, Task> test, Vault vault, Library device, Track a)
    {
        var bytes = Vault.DiagnosticTone(410, 450);
        string digest = Convert.ToHexStringLower(SHA256.HashData(bytes));
        var b = a with { Id = digest, Digest = digest };
        var original = (device with { Tracks = [a, b] }).Pin("Test set", [a.Id, b.Id, a.Id]);
        var catalog = original.Tracks.ToDictionary(t => t.Id);
        var ready = catalog.Keys.ToHashSet();
        var set = original.Saved.Single();
        var scope = new MusicScope(MusicArea.Snapshot, set.Id.ToString(), true);
        QueueSelection Capture() => QueueSelection.Capture(original, catalog, ready, set.TrackIDs, scope, set)!;
        var wait = TimeSpan.FromSeconds(8);

        await test("play.batch.pin-membership-and-disclosed-order", () =>
        {
            var batch = Capture();
            var another = original.Pin("Second", [b.Id, a.Id]);
            var removed = another.Unpin(set.Id);
            Require(batch.Editions.Length == 2 && batch.Current(another, catalog, ready));
            Require(!batch.Current(removed, catalog, ready) && !batch.Current(original with
                { Saved = [set with { TrackIDs = [b.Id, a.Id, a.Id] }] }, catalog, ready));
            Require(!batch.Current(original, catalog, new HashSet<string> { a.Id }));
            Require(QueueSelection.Capture(original, catalog, ready, [b.Id, b.Id], scope) == null);
            Require(QueueSelection.Capture(original, catalog, ready, [a.Id, a.Id], scope, set) == null);
            var all = QueueSelection.Capture(original, catalog, ready, [a.Id], new(MusicArea.Library, SavedOnly: true))!;
            Require(all.Current(removed, catalog, ready) && !all.Current(removed.Unpin(removed.Saved[0].Id), catalog, ready));
            return Task.CompletedTask;
        });

        foreach (var placement in new[] { Placement.Next, Placement.End, Placement.Now })
        foreach (string condition in new[] { "same-size-change", "missing", "valid" })
            await test($"play.batch.{placement}-{condition}", async () =>
            {
                var path = vault.PathFor(b);
                if (condition == "missing") File.Delete(path);
                else
                {
                    var contents = bytes.ToArray();
                    if (condition == "same-size-change") contents[^1] ^= 1;
                    await File.WriteAllBytesAsync(path, contents);
                }
                var select = new PlaybackSelection();
                var batch = Capture();
                var active = original.Queue;
                var undo = new QueueEdits();
                int commits = 0;
                bool Current() => batch.Current(original, catalog, ready);
                void Commit()
                {
                    ++commits;
                    Require(!select.Pending);
                    active = active.Enqueue(batch.IDs, placement);
                    undo.Edited(original.Queue, active);
                }
                string? reason = placement == Placement.Now
                    ? await select.TryStart(a, true, false, vault, null, default, Current, (file, owner) =>
                        {
                            Require(file.CanRead && file.Position == 0 && !owner.IsCancellationRequested);
                            Commit();
                            return false; // No player takes ownership in this test.
                        }, batch).WaitAsync(wait)
                    : await select.TryAppend(batch, vault, default, Current, Commit).WaitAsync(wait);
                Require(!select.Pending);
                if (condition != "valid")
                {
                    Require(ReferenceEquals(active, original.Queue) && !undo.Available && commits == 0 &&
                        batch.Failed == b && reason?.Contains("Ctrl+O") == true && !reason.Contains(digest));
                    return;
                }
                int start = placement == Placement.End ? 2 : 1;
                Require(commits == 1 && reason == null && active.Entries.Length == 5 &&
                    active.Entries.Skip(start).Take(3).Select(row => row.TrackID).SequenceEqual(set.TrackIDs) &&
                    active.Entries.DistinctBy(row => row.Id).Count() == 5);
                if (placement != Placement.Now)
                    Require(active.CurrentID == original.Queue.CurrentID && active.PositionMs == 221 &&
                        undo.Restore(active)?.Entries.SequenceEqual(original.Queue.Entries) == true);
            });

        // The outgoing recording also appears in the next slot. Only the
        // occurrence ID can distinguish an ended item from its successor.
        foreach (string change in new[] { "damaged-later", "stale", "save-failed", "valid", "cancel", "pause",
            "unpin", "edit", "jump", "retire", "different-listener", "append" })
            await test("play.selection.natural-end-" + change, async () =>
            {
                var contents = bytes.ToArray();
                if (change == "damaged-later") contents[^1] ^= 1;
                await File.WriteAllBytesAsync(vault.PathFor(b), contents);
                var select = new PlaybackSelection();
                var batch = Capture();
                using var life = new CancellationTokenSource();
                var queue = original.Queue;
                int checks = 0, starts = 0;
                bool Current()
                {
                    if (++checks != 1) return change is not ("stale" or "different-listener");
                    Require(select.DeferEnd(queue.CurrentID, life.Token) == (change != "append"));
                    Require(!select.TakeEnd(queue.CurrentID, life.Token));
                    if (change == "cancel") Require(select.TryCancel(select.PendingRequest));
                    if (change == "pause") select.Cancel();
                    if (change == "retire") life.Cancel();
                    if (change == "unpin") select.SavedChanged(original.Unpin(set.Id), ready);
                    if (change == "edit") queue = queue.Enqueue([b.Id], Placement.Next);
                    if (change == "jump") queue = queue.Advance(1)!;
                    if (change is "edit" or "jump") select.QueueChanged(queue.CurrentID);
                    return true;
                }
                bool Start(Stream input, CancellationTokenSource owner)
                {
                    if (change == "save-failed") return false;
                    ++starts;
                    input.Dispose();
                    owner.Dispose();
                    return true;
                }
                var reason = change == "append"
                    ? await select.TryAppend(batch, vault, life.Token, Current, () => { }).WaitAsync(wait)
                    : await select.TryStart(a, true, false, vault, null, life.Token, Current, Start, batch).WaitAsync(wait);
                Require(!select.Pending && checks > 0 && starts == (change == "valid" ? 1 : 0));
                Require((reason != null) == (change == "damaged-later"));
                var listener = change == "different-listener" ? default : life.Token;
                bool advance = select.TakeEnd(queue.CurrentID, listener);
                Require(advance == (change is "damaged-later" or "stale" or "save-failed" or "unpin" or "edit"));
                if (advance) Require(queue.Advance(1, completed: true)?.CurrentID == queue.Entries[1].Id);
                Require(!select.TakeEnd(original.Queue.CurrentID, life.Token));
            });

        await File.WriteAllBytesAsync(vault.PathFor(b), bytes);
        foreach (string change in new[] { "source-removed", "source-unliked", "unrelated", "cancelled" })
            await test("play.mix.pending-" + change, async () =>
            {
                var day = new DateOnly(2026, 12, 26);
                var seed = a with { Genre = "Ambient" };
                var pick = b with { Genre = "Ambient" };
                var active = (device with { Tracks = [seed, pick] }).Pin("Source", [a.Id])
                    .Pin("Selection", [b.Id]).Favourite(a.Id);
                var records = active.Tracks.ToDictionary(t => t.Id);
                var mix = new MixBatch(active, null, ready, day, new Dictionary<string, ListeningEvidence>(),
                    new(Song: change == "source-unliked" ? null : seed, SavedOnly: true), default);
                Require(mix.CanUse(active, null, ready, day, [pick], true));
                var batch = QueueSelection.Capture(active, records, ready, [pick.Id],
                    new(MusicArea.Library, SavedOnly: true), mix: mix)!;
                var select = new PlaybackSelection();
                int visits = 0, commits = 0;
                bool Current()
                {
                    if (++visits == 2)
                    {
                        if (change == "source-removed") active = active.Unpin(active.Saved[1].Id);
                        if (change == "source-unliked") active = active.Favourite(a.Id);
                        if (change == "unrelated") active = active.Pin("Extra", [b.Id]);
                        if (change == "cancelled") select.Cancel();
                        select.SavedChanged(active, ready);
                    }
                    return batch.Current(active, records, ready, null, day);
                }
                var refusal = await select.TryAppend(batch, vault, default, Current, () => ++commits).WaitAsync(wait);
                Require(refusal == null && visits == 2 && !select.Pending && commits == (change == "unrelated" ? 1 : 0));
            });

        await test("play.batch.cancel-first-add-and-ignore-stale-click", async () =>
        {
            var empty = original with { Queue = new ListeningQueue() };
            var batch = QueueSelection.Capture(empty, catalog, ready, [a.Id], scope)!;
            var select = new PlaybackSelection();
            CancellationToken prior = default;
            bool CancelFirst()
            {
                prior = select.PendingRequest;
                Require(prior.CanBeCanceled && !select.PendingPlay && select.TryCancel(prior));
                return true;
            }
            Require(await select.TryAppend(batch, vault, default, CancelFirst,
                () => throw new InvalidOperationException()) == null);
            Require(!select.Pending && prior.IsCancellationRequested && !select.TryCancel(prior));
            bool CheckNew()
            {
                Require(select.PendingPlay && !select.TryCancel(prior) && select.PendingRequest != prior);
                return true;
            }
            int starts = 0;
            Require(await select.TryStart(a, true, false, vault, null, default, CheckNew,
                (_, _) => { ++starts; return false; }, batch) == null);
            Require(starts == 1 && !select.PendingRequest.CanBeCanceled && !select.TryCancel(prior));
        });

        foreach (string change in new[] { "cancel", "unpin", "retire", "queue", "edition", "unrelated-pin", "new-play" })
            await test("play.batch.in-flight-" + change, async () =>
            {
                var batch = Capture();
                var active = original;
                var records = new Dictionary<string, Track>(catalog);
                var select = new PlaybackSelection();
                using var lifetime = new CancellationTokenSource();
                int visits = 0, commits = 0;
                Task<string?>? next = null;
                bool Current()
                {
                    if (++visits == 2)
                    {
                        if (change == "cancel") select.Cancel();
                        if (change == "retire") lifetime.Cancel();
                        if (change == "unpin") active = active.Unpin(set.Id);
                        if (change == "unrelated-pin") active = active.Pin("Other", [a.Id]);
                        if (change == "queue") active = active with { Queue = active.Queue with { } };
                        if (change == "edition") records[b.Id] = b with { };
                        if (change == "new-play") next = select.TryStart(a, true, false, vault, null,
                            lifetime.Token, () => true, (_, _) => { commits += 10; return false; });
                        select.SavedChanged(active, ready);
                    }
                    return batch.Current(active, records, ready);
                }
                string? reason = await select.TryAppend(batch, vault, lifetime.Token, Current, () => ++commits).WaitAsync(wait);
                if (next != null) Require(await next.WaitAsync(wait) == null);
                int expected = change switch { "unrelated-pin" => 1, "new-play" => 10, _ => 0 };
                Require(reason == null && visits >= 2 && !select.Pending && commits == expected);
            });

        await test("play.batch.partial-retains-selected-edition", async () =>
        {
            var available = new HashSet<string> { a.Id };
            var partial = QueueSelection.Capture(original, catalog, available, [a.Id, a.Id], scope, set)!;
            Require(partial.Editions.Length == 1 && !partial.Current(original, catalog, ready));
            var select = new PlaybackSelection();
            bool Current() => partial.Current(original, catalog, available);
            int commits = 0;
            string? why = await select.TryStart(b, true, false, vault, null, default, Current, Unexpected, partial);
            Require(why != null && !select.Pending);
            File.Delete(vault.PathFor(b));
            why = await select.TryStart(a, true, false, vault, null, default, Current,
                (_, _) => { ++commits; return false; }, partial);
            Require(why == null && commits == 1 && !select.Pending);
        });
    }
}
