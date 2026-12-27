using RevAMPed;

internal static class PlexChecks
{
    private static void Require(bool result) { if (!result) throw new InvalidOperationException(); }
    private static async Task Expect(PlexFault fault, Func<Task> action)
    {
        try { await action(); }
        catch (PlexException ex)
        {
            Require(ex.Fault == fault && ex.InnerException == null && !ex.Message.Contains("http") &&
                !ex.Message.Contains("never put") && !ex.Message.Contains("test-server"));
            return;
        }
        throw new InvalidOperationException();
    }

    private static async Task Cancelled(Func<Task> action)
    {
        try { await action(); }
        catch (OperationCanceledException) { return; }
        throw new InvalidOperationException();
    }

    internal static async Task Run(Func<string, Func<Task>, Task> test)
    {
        var ct = CancellationToken.None;
        await test("plex.hosted-pin-signed-jwt-and-profile-scoped-pages", async () =>
        {
            var secrets = new ScratchSecrets();
            var gateway = new SyntheticPlex(secrets, new());
            using var session = gateway.Session();
            var catalog = await gateway.Load(session);
            Require(gateway.BrowserLaunches == 1 && gateway.Polls == 2 && gateway.Sections == 1 && gateway.Identities == 1);
            Require(catalog.Tracks.Length == 2 && catalog.Tracks.All(x => x.Remote && x.Bytes == gateway.Sound.Length));
            Require(PlexDevice.HasAccount(secrets) && secrets.Data.Count == 1 &&
                !System.Text.Encoding.UTF8.GetString(secrets.Data.Values.Single()).Contains("test-server-"));
            Require((await session.Artwork(catalog.Tracks[0].Id, ct))?.Length == 4 && gateway.Images == 1);
            await Expect(PlexFault.Denied, () => session.OpenStream("another-scope", ct));
            using var restored = new SyntheticPlex(secrets, new()).Session();
            Require(await restored.Authorize(false, _ => throw new InvalidOperationException(), ct) == "Studio");
        });

        foreach (var (issue, fault) in new (string, PlexFault)[]
        {
            ("home", PlexFault.HomeLocked), ("missing-home", PlexFault.HomeLocked), ("protected", PlexFault.HomeLocked),
            ("restricted", PlexFault.HomeLocked), ("expired", PlexFault.Expired), ("opaque", PlexFault.Account),
            ("weak", PlexFault.Incompatible), ("wrong-final", PlexFault.Unsafe), ("duplicate", PlexFault.Incompatible),
            ("timeout", PlexFault.Unavailable)
        })
            await test("plex.signin-refusal." + issue, async () =>
            {
                var secrets = new ScratchSecrets();
                var gateway = new SyntheticPlex(secrets, new()) { Issue = issue };
                using var session = gateway.Session();
                await Expect(fault, () => gateway.Load(session));
                Require(!PlexDevice.HasAccount(secrets) && gateway.Resources == 0);
            });

        await test("plex.no-browser-after-key-storage-failure", async () =>
        {
            var gateway = new SyntheticPlex(new() { FailWrites = true }, new());
            using var session = gateway.Session();
            await Expect(PlexFault.Storage, () => gateway.Load(session));
            Require(gateway.Requests == 0 && gateway.BrowserLaunches == 0);
        });

        await test("plex.pre-cancel-and-late-poll-do-not-enroll", async () =>
        {
            var storage = new ScratchSecrets();
            var gateway = new SyntheticPlex(storage, new());
            using var session = gateway.Session();
            await Cancelled(() => session.Authorize(true, gateway.OpenBrowser, new(true)));
            Require(gateway.Requests == 0);
            using var cancel = new CancellationTokenSource();
            gateway.Suspend = (request, _) =>
            {
                if (request.RequestUri!.AbsolutePath.EndsWith("/10", StringComparison.Ordinal)) cancel.Cancel();
                return Task.CompletedTask;
            };
            await Cancelled(() => session.Authorize(true, gateway.OpenBrowser, cancel.Token));
            Require(!PlexDevice.HasAccount(storage));
        });

        await test("plex.disconnect-during-verification-fences-storage", async () =>
        {
            var storage = new ScratchSecrets();
            var gateway = new SyntheticPlex(storage, new());
            using var session = gateway.Session();
            gateway.Suspend = (request, _) =>
            {
                if (request.RequestUri!.Host == "plex.tv") { session.Dispose(); PlexDevice.Forget(storage); }
                return Task.CompletedTask;
            };
            await Cancelled(() => gateway.Load(session));
            Require(storage.Data.Count == 0 && session.Lifetime.IsCancellationRequested);
        });

        await test("plex.nonce-refresh-after-account-rejection", async () =>
        {
            var gateway = new SyntheticPlex(new(), new()) { Issue = "expired-once" };
            using var session = gateway.Session();
            await gateway.Load(session);
            Require(gateway.Resources == 2 && gateway.Refreshes == 1 && gateway.Nonces == 1);
        });

        await test("plex.coalesces-expiry-for-concurrent-readers", async () =>
        {
            var clock = new TrialClock();
            var gateway = new SyntheticPlex(new(), clock);
            using var session = gateway.Session();
            await session.Authorize(true, gateway.OpenBrowser, ct);
            clock.Advance(TimeSpan.FromDays(7));
            var readers = await Task.WhenAll(Enumerable.Range(0, 6).Select(_ => session.Servers(ct)));
            Require(gateway.Refreshes == 1 && gateway.Nonces == 1 && readers.All(x => x.Single().ID == "studio"));
        });

        await test("plex.identity-change-never-borrows-stored-access", async () =>
        {
            var storage = new ScratchSecrets();
            var first = new SyntheticPlex(storage, new());
            using (var authorized = first.Session()) await first.Load(authorized);
            var other = new SyntheticPlex(storage, new()) { Person = "89" };
            using var restored = other.Session();
            await Expect(PlexFault.PersonChanged, () => other.Load(restored, false));
            Require(other.Resources == 0 && other.BrowserLaunches == 0 && other.Identities == 0);
        });

        await test("plex.https-root-and-machine-gate", async () =>
        {
            foreach (var host in new[] { "http://example.invalid", "https://name@example.invalid", "https://example.invalid?x",
                "https://example.invalid/../", "https://localhost", "https://example.invalid:0", "https://clients.plex.tv" })
            {
                var gateway = new SyntheticPlex(new(), new()) { Host = host };
                using var bad = gateway.Session();
                await Expect(PlexFault.Unsafe, () => gateway.Load(bad));
                Require(gateway.Identities == 0 && gateway.Sections == 0);
            }
            var server = new SyntheticPlex(new(), new()) { ExpectedMachine = "different" };
            using var session = server.Session();
            await Expect(PlexFault.Identity, () => server.Load(session));
            Require(server.Identities == 1 && server.Sections == 0);
        });

        foreach (var (issue, fault) in new (string, PlexFault)[]
        {
            ("revoked", PlexFault.Account), ("oversized", PlexFault.Incompatible), ("redirect", PlexFault.Unsafe),
            ("denied", PlexFault.Denied), ("bad-page", PlexFault.Denied), ("repeated", PlexFault.CatalogueChanged),
            ("changed", PlexFault.CatalogueChanged)
        })
            await test("plex.catalogue-refusal." + issue, async () =>
            {
                var gateway = new SyntheticPlex(new(), new()) { Issue = issue };
                using var session = gateway.Session();
                await Expect(fault, () => gateway.Load(session));
                Require(gateway.Decisions == 0 && gateway.Ranges == 0);
                if (fault == PlexFault.Account) Require(session.Lifetime.IsCancellationRequested);
            });

        await test("plex.empty-library-and-invalid-art", async () =>
        {
            var empty = new SyntheticPlex(new(), new()) { Issue = "empty" };
            using var first = empty.Session();
            Require((await empty.Load(first)).Tracks.Length == 0);
            var gateway = new SyntheticPlex(new(), new()) { Issue = "bad-image" };
            using var session = gateway.Session();
            var catalog = await gateway.Load(session);
            Require(await session.Artwork(catalog.Tracks[0].Id, ct) == null && gateway.Images == 0);
        });

        await test("plex.one-server-rediscovery-no-account-substitution", async () =>
        {
            foreach (int failures in new[] { 1, 2 })
            {
                var gateway = new SyntheticPlex(new(), new()) { DeniedServerReads = failures };
                using var session = gateway.Session();
                if (failures == 1) await gateway.Load(session);
                else await Expect(PlexFault.ServerRejected, () => gateway.Load(session));
                Require(gateway.Identities == 2 && gateway.Resources == 2 && gateway.Refreshes == 0);
            }
        });

        await test("plex.direct-read-seek-renew-and-disconnect", async () =>
        {
            var clock = new TrialClock();
            var gateway = new SyntheticPlex(new(), clock);
            using var session = gateway.Session();
            var source = await gateway.Load(session);
            using var stream = await session.OpenStream(source.Tracks[0].Id, ct);
            Require(stream.CanSeek && !stream.CanWrite && stream.Mime == "audio/wav" && gateway.Ranges == 0);
            var data = new byte[2048];
            await stream.ReadExactlyAsync(data);
            Require(data.SequenceEqual(gateway.Sound.Take(data.Length)));
            stream.Seek(-data.Length, SeekOrigin.End);
            clock.Advance(TimeSpan.FromSeconds(65));
            await stream.ReadExactlyAsync(data);
            Require(data.SequenceEqual(gateway.Sound.TakeLast(data.Length)));
            Require(gateway.Ranges == 2 && gateway.Decisions == 2 && stream.ReadByte() < 0);
            stream.Position = 0;
            gateway.DeniedServerReads = 1;
            await stream.ReadExactlyAsync(data);
            Require(gateway.Resources == 2 && gateway.Decisions == 3 && gateway.Identities == 2);
            session.Dispose();
            await Cancelled(() => stream.ReadAsync(data.AsMemory()).AsTask());
            Require(!stream.CanRead);
        });

        foreach (var (issue, fault) in new (string, PlexFault)[]
        {
            ("wrong-section", PlexFault.Denied), ("bad-parent", PlexFault.Denied), ("wrong-key", PlexFault.CatalogueChanged),
            ("wrong-size", PlexFault.CatalogueChanged), ("wrong-part", PlexFault.Unsupported), ("transcode", PlexFault.Unsupported),
            ("transcode-only", PlexFault.Unsupported)
        })
            await test("plex.media-refusal." + issue, async () =>
            {
                var gateway = new SyntheticPlex(new(), new());
                using var session = gateway.Session();
                var source = await gateway.Load(session);
                gateway.Issue = issue;
                if (issue == "transcode-only") gateway.Decision = "transcode";
                await Expect(fault, () => session.OpenStream(source.Tracks[0].Id, ct));
                Require(gateway.Ranges == 0);
            });

        await test("plex.no-query-or-external-part", async () =>
        {
            foreach (var key in new[] { "//elsewhere.invalid/file.wav", "/library/parts/17/1234/%2e%2e.wav",
                "/library/parts/17/1234/file.wav?download=1", "/library/parts/18/1234/file.wav" })
            {
                var gateway = new SyntheticPlex(new(), new()) { PartKey = key };
                using var session = gateway.Session();
                var source = await gateway.Load(session);
                await Expect(PlexFault.Unsupported, () => session.OpenStream(source.Tracks[0].Id, ct));
                Require(gateway.Ranges == 0 && gateway.Decisions == 0);
            }
        });

        foreach (string issue in new[] { "encoded", "full", "truncated", "length" })
            await test("plex.range-refusal." + issue, async () =>
            {
                var gateway = new SyntheticPlex(new(), new()) { Issue = issue };
                using var session = gateway.Session();
                var source = await gateway.Load(session);
                using var stream = await session.OpenStream(source.Tracks[0].Id, ct);
                var target = new byte[128];
                try { await stream.ReadExactlyAsync(target); }
                catch (IOException) { Require(!stream.CanRead && target.All(x => x == 0)); return; }
                throw new InvalidOperationException();
            });

        await test("plex.reselect-server-does-not-inherit-section", async () =>
        {
            var gateway = new SyntheticPlex(new(), new());
            using var session = gateway.Session();
            await session.Authorize(true, gateway.OpenBrowser, ct);
            await session.Servers(ct);
            await session.Libraries("studio", ct);
            await session.Servers(ct);
            await Expect(PlexFault.Denied, () => session.OpenLibrary("9", ct));
            await session.Libraries("studio", ct);
            Require((await session.OpenLibrary("9", ct)).Tracks.Length == 2);
        });

        await test("plex.playlist-preview-repeats-preserved-no-write", async () =>
        {
            var gateway = new SyntheticPlex(new(), new());
            using var session = gateway.Session();
            var source = await gateway.Load(session);
            var selected = (await session.ListPlaylists(ct)).Single();
            await Expect(PlexFault.Denied, () => session.PlaylistOrder(selected with { }, ct));
            var ids = await session.PlaylistOrder(selected, ct);
            Require(ids.SequenceEqual([source.Tracks[0].Id, source.Tracks[1].Id, source.Tracks[0].Id]));
            Require(gateway.PlaylistReads == 2 && gateway.RevisionReads == 2);
            await session.ListPlaylists(ct);
            await Expect(PlexFault.Denied, () => session.PlaylistOrder(selected, ct));
        });

        foreach (var issue in new[] { "reorder", "duplicate-occurrence", "revision", "other-library" })
            await test("plex.playlist-preview-refuses." + issue, async () =>
            {
                var gateway = new SyntheticPlex(new(), new()) { Issue = issue };
                using var session = gateway.Session();
                await gateway.Load(session);
                var selected = (await session.ListPlaylists(ct)).Single();
                var fault = issue == "other-library" ? PlexFault.Denied : PlexFault.CatalogueChanged;
                await Expect(fault, () => session.PlaylistOrder(selected, ct));
            });

        await test("plex.changed-person-on-renewal-closes-active-reader", async () =>
        {
            var clock = new TrialClock();
            var gateway = new SyntheticPlex(new(), clock);
            using var session = gateway.Session();
            var source = await gateway.Load(session);
            using var stream = await session.OpenStream(source.Tracks[0].Id, ct);
            gateway.Person = "77";
            clock.Advance(TimeSpan.FromMinutes(2));
            try { await stream.ReadExactlyAsync(new byte[512]); }
            catch (IOException)
            {
                Require(session.Lifetime.IsCancellationRequested && !stream.CanRead && gateway.Ranges == 0);
                return;
            }
            throw new InvalidOperationException();
        });

        await test("plex.cancel-range-before-content-publish", async () =>
        {
            var gateway = new SyntheticPlex(new(), new());
            using var session = gateway.Session();
            var source = await gateway.Load(session);
            using var stop = new CancellationTokenSource();
            using var stream = await session.OpenStream(source.Tracks[0].Id, stop.Token);
            var output = new byte[128];
            gateway.Suspend = (message, _) =>
            {
                if (message.Headers.Range != null) stop.Cancel();
                return Task.CompletedTask;
            };
            await Cancelled(() => stream.ReadAsync(output.AsMemory()).AsTask());
            Require(!stream.CanRead && output.All(x => x == 0));
        });

        await test("plex.profile-edits-never-in-device-manifest", async () =>
        {
            var vault = new ScratchSecrets();
            var local = Library.Empty(Library.Device);
            var gateway = new SyntheticPlex(vault, new());
            using var session = gateway.Session();
            var source = await gateway.Load(session);
            var branch = new ConnectedLibrary(vault, local, source);
            string id = source.Tracks[0].Id;
            var list = Playlist.New("Private").Add([id, id], Duplicates.Keep);
            var changed = branch.View.Save(list).Favourite(id) with { Queue = new ListeningQueue().Enqueue([id], Placement.Now) };
            branch.Commit(changed, _ => throw new InvalidOperationException());
            Require(branch.Device == local);
            var cold = new ConnectedLibrary(vault, local, source with { Tracks = [] });
            Require(cold.View.Playlists.Single().Entries.Length == 2 && cold.View.Tracks.Single().Bytes == 0);
            var other = new ConnectedLibrary(vault, local, new(new string('a', 64), []));
            Require(other.View.Playlists.Length == 0 && other.View.Queue.Current == null);
            try { branch.Commit(changed.Pin("Rejected", [id]), x => x.Validate(Library.Device)); }
            catch (InvalidDataException) { return; }
            throw new InvalidOperationException();
        });
    }
}
