using System.Security;
using System.Text;
using System.Text.Json;
using System.Xml.Linq;
using RevAMPed;

internal static class HomeChecks
{
    private static void Require(bool condition) { if (!condition) throw new InvalidOperationException(); }

    private static async Task Denied(Task work, PlexFault reason)
    {
        try { await work; }
        catch (PlexException ex)
        {
            Require(ex.Fault == reason && ex.InnerException == null && !ex.Message.Contains("fixture") &&
                !ex.Message.Contains("0318") && !ex.Message.Contains("http") && !ex.Message.Contains("Dawn"));
            return;
        }
        throw new InvalidOperationException();
    }

    private static async Task Cancelled(Task work)
    {
        try { await work; }
        catch (OperationCanceledException) { return; }
        throw new InvalidOperationException();
    }

    private static bool Disposed(SecureString pin)
    {
        try { _ = pin.Length; return false; }
        catch (ObjectDisposedException) { return true; }
    }

    private static void Cleared(HomeTransport gateway)
    {
        Require(gateway.LastBody.Length == 8 && gateway.LastBody.Span.IndexOfAnyExcept((byte)0) == -1);
        var record = Encoding.UTF8.GetString(gateway.Store.Data[PlexDevice.Slot]);
        Require(!record.Contains("home.fixture") && !record.Contains("Dawn") && !record.Contains("pin="));
    }

    private static async Task Retired(PlexReadStream reader)
    {
        var bytes = new byte[17];
        int count = 0;
        try { count = await reader.ReadAsync(bytes); }
        catch (Exception e) when (e is IOException or OperationCanceledException) { }
        Require(count == 0 && bytes.All(x => x == 0));
    }

    internal static async Task Run(Func<string, Func<Task>, Task> test)
    {
        await test("home.launch.study-and-device-no-startup-access", () =>
        {
            var offline = new NoNetwork();
            var secrets = new ScratchSecrets();
            foreach (string arg in new[] { "--study", "--STUDY" })
            {
                var launch = new WindowsLaunch(["--connect", arg]);
                Require(launch.Scope == Library.Study && launch.Connection(secrets, offline) == null);
            }
            var device = new WindowsLaunch([]);
            using var session = device.Connection(secrets, offline);
            Require(device.Scope == Library.Device && session != null && session.AccountName == null &&
                session.PersonName == null && offline.Requests == 0 && secrets.Data.Count == 0);
            return Task.CompletedTask;
        });

        await test("source.home.pin-field-no-text-binding-and-escape", () =>
        {
            using var bytes = typeof(HomeChecks).Assembly.GetManifestResourceStream("HomePinPrompt.xaml");
            var tree = XDocument.Load(bytes!);
            var entry = tree.Descendants().Single(e => e.Name.LocalName == "PasswordBox");
            Require((string?)entry.Attribute("MaxLength") == "5" && entry.Attribute("Password") == null &&
                (string?)entry.Attribute("AutomationProperties.Name") == "Plex Home PIN" &&
                tree.Descendants().All(e => e.Name.LocalName != "TextBox") &&
                tree.Descendants().Any(e => (string?)e.Attribute("IsCancel") == "True") &&
                tree.Descendants().Any(e => (string?)e.Attribute("IsDefault") == "True" && (string?)e.Attribute("IsEnabled") == "False"));
            return Task.CompletedTask;
        });

        foreach (var (name, index) in new[] { ("protected", 1), ("unprotected", 2), ("administrator", 0) })
            await test("home.journey." + name, async () =>
            {
                foreach (bool json in new[] { true, false })
                {
                    var home = new HomeTransport { Json = json };
                    using var session = home.Session();
                    var library = await home.Library(session, index);
                    Require(home.Directories == 1 && home.Switches == 1 && home.Checks == 1 && home.Queries == 1);
                    Require(session.AccountName == "Studio" && session.PersonName != session.AccountName &&
                        home.Store.Data.Count == 1 && session.Route != null);
                    var song = library.Tracks[0];
                    using var audio = await session.OpenStream(song.Id, default);
                    byte[] target = new byte[172];
                    await audio.ReadExactlyAsync(target);
                    Require(target.SequenceEqual(home.Gateway.Sound.Take(target.Length)));
                    var playlist = (await session.ListPlaylists(default)).Single();
                    Require((await session.PlaylistOrder(playlist, default)).SequenceEqual(
                        [song.Id, library.Tracks[1].Id, song.Id]));
                    Require(home.Checks == 3 && home.Gateway.Ranges == 1 && home.Gateway.Refreshes == 0);
                    if (index != 2) Cleared(home);
                    else Require(home.LastBody.Length == 0);
                }
            });

        await test("home.journey.account-never-opens-a-server", async () =>
        {
            var home = new HomeTransport();
            using var s = home.Session();
            await s.Connect(true, home.Gateway.OpenBrowser, default);
            await Denied(s.Servers(default), PlexFault.ProfileRequired);
            await Denied(s.Libraries("studio", default), PlexFault.Denied);
            await Denied(s.OpenStream("scope", default), PlexFault.Denied);
            await Denied(s.ListPlaylists(default), PlexFault.Denied);
            var choices = await s.HomeProfiles(default);
            await Denied(s.Servers(default), PlexFault.ProfileRequired);
            Require(s.NeedsProfile && choices.Length == 3 && home.Queries == 0 && home.Switches == 0);
        });

        await test("home.journey.non-home-requires-confirmation-before-discovery", async () =>
        {
            var home = new HomeTransport { Plain = true };
            using var s = home.Session();
            await s.Connect(true, home.Gateway.OpenBrowser, default);
            Require(s.AccountName == s.PersonName && !s.NeedsProfile && !s.ListeningAsProfile && home.Queries == 0);
            await Denied(s.HomeProfiles(default), PlexFault.ProfileRequired);
            Require(home.Directories == 0);
        });

        await test("home.journey.manual-choice-persists-without-a-person", async () =>
        {
            var home = new HomeTransport { Plain = true };
            using (var first = home.Session())
            {
                await first.Connect(true, home.Gateway.OpenBrowser, default, requireChoice: true);
                Require(first.NeedsProfile && first.PersonName == null && home.Queries == 0);
            }
            var other = new HomeTransport(home.Store) { Plain = true };
            using var restored = other.Session();
            await restored.Connect(false, other.Gateway.OpenBrowser, default);
            Require(restored.NeedsProfile && other.Gateway.BrowserLaunches == 0);
            await Denied(restored.Servers(default), PlexFault.ProfileRequired);
            Require(other.Queries == 0);
        });

        await test("home.journey.stale-or-forged-directory-never-switches", async () =>
        {
            var home = new HomeTransport();
            using var session = home.Session();
            var first = await home.Picker(session);
            var current = await session.HomeProfiles(default);
            foreach (var invalid in new[] { first[1], new HomeMember("72", "Dawn", false), new HomeMember("../", "Dawn", true) })
                await Denied(session.SelectProfile(invalid, null, default), PlexFault.ProfileRequired);
            Require(home.Switches == 0 && home.Queries == 0 && session.NeedsProfile);
            await session.SelectProfile(current[2], null, default);
            await Denied(session.SelectProfile(current[1], HomeTransport.Input(), default), PlexFault.ProfileRequired);
            Require(home.Switches == 1 && session.PersonName == "Dusk");
        });

        await test("home.pin.exact-ascii-and-no-reuse", async () =>
        {
            var home = new HomeTransport();
            using var session = home.Session();
            var choices = await home.Picker(session);
            await Denied(session.SelectProfile(choices[1], null, default), PlexFault.HomePin);
            foreach (var value in new[] { "", "031", "03188", "03 8", "03０8", "0\0" + "18", "+318", "٣١٨٠" })
            {
                using var pin = HomeTransport.Pin(value.ToCharArray());
                Require(!HomePin.Valid(pin));
                await Denied(session.SelectProfile(choices[1], pin, default), PlexFault.HomePin);
                Require(Disposed(pin));
            }
            await Denied(session.SelectProfile(choices[2], HomeTransport.Input(), default), PlexFault.HomeRejected);
            Require(home.Switches == 0 && session.NeedsProfile);
            using var cancelled = HomeTransport.Input();
            await Cancelled(session.SelectProfile(choices[1], cancelled, new(true)));
            Require(Disposed(cancelled) && home.Switches == 0);
            using var actual = HomeTransport.Input();
            Require(HomePin.Valid(actual));
            await session.SelectProfile(choices[1], actual, default);
            Require(Disposed(actual));
            Cleared(home);
        });

        foreach (string failure in new[] { "directory-expired", "directory-unavailable", "directory-unsupported",
            "directory-empty", "directory-duplicate", "directory-flag", "directory-count", "directory-path",
            "directory-dtd", "directory-ambiguous" })
            await test("home.directory." + failure[10..], async () =>
            {
                var home = new HomeTransport { Fault = failure };
                using var session = home.Session();
                await session.Connect(true, home.Gateway.OpenBrowser, default);
                await Denied(session.HomeProfiles(default), failure switch
                {
                    "directory-expired" => PlexFault.Account,
                    "directory-unsupported" => PlexFault.HomeUnsupported,
                    _ => PlexFault.Directory
                });
                Require(PlexDevice.HasAccount(home.Store) && home.Queries == 0 && home.Switches == 0 && home.Directories == 1);
                if (failure == "directory-expired") Require(session.Lifetime.IsCancellationRequested);
                else
                {
                    home.Fault = null;
                    Require((await session.HomeProfiles(default)).Length == 3 && session.NeedsProfile);
                }
            });

        foreach (var (failure, fault) in new[] { ("switch-rejected", PlexFault.HomeRejected),
            ("switch-unsupported", PlexFault.HomeUnsupported), ("switch-busy", PlexFault.RateLimit),
            ("switch-redirect", PlexFault.Unsafe), ("switch-missing", PlexFault.HomeVerification),
            ("switch-conflict", PlexFault.HomeMismatch), ("switch-ambiguous", PlexFault.HomeVerification),
            ("switch-echo", PlexFault.HomeMismatch), ("verify-denied", PlexFault.HomeVerification),
            ("verify-malformed", PlexFault.HomeVerification), ("verify-changed", PlexFault.HomeMismatch),
            ("verify-contradiction", PlexFault.HomeMismatch), ("verify-failed", PlexFault.HomeVerification) })
            await test("home.failure." + failure, async () =>
            {
                var home = new HomeTransport { Fault = failure };
                using var session = home.Session();
                var member = (await home.Picker(session))[1];
                await Denied(session.SelectProfile(member, HomeTransport.Input(), default), fault);
                Require(session.NeedsProfile && session.PersonName == null && home.Switches == 1 && home.Queries == 0 &&
                    home.Checks == (failure.StartsWith("verify") ? 1 : 0) && home.Gateway.Refreshes == 0);
                Cleared(home);
                await Denied(session.Servers(default), PlexFault.ProfileRequired);
                home.Fault = null;
                await session.SelectProfile((await session.HomeProfiles(default))[1], HomeTransport.Input(), default);
                Require(session.PersonName == "Dawn" && home.Queries == 0 && home.Switches == 2);
            });

        await test("home.verify.identity-endpoint-required-even-without-switch-id", async () =>
        {
            var home = new HomeTransport { Fault = "switch-no-id" };
            using var session = home.Session();
            var choices = await home.Picker(session);
            await session.SelectProfile(choices[1], HomeTransport.Input(), default);
            Require(home.Checks == 1 && session.ListeningAsProfile && session.PersonName == "Dawn");
        });

        await test("home.verify.pin-added-after-listing", async () =>
        {
            var home = new HomeTransport { Fault = "verify-pin-change" };
            using var session = home.Session();
            var choices = await home.Picker(session);
            await Denied(session.SelectProfile(choices[2], null, default), PlexFault.HomeMismatch);
            Require(home.Checks == 1 && home.Queries == 0 && session.NeedsProfile);
        });

        await test("home.privacy.bounded-checks-and-retirement", async () =>
        {
            var home = new HomeTransport();
            using var session = home.Session();
            var person = (await home.Picker(session))[1];
            home.Fault = "switch-rejected";
            await Denied(session.SelectProfile(person, HomeTransport.Input(), default), PlexFault.HomeRejected);
            Require(session.Checks.SequenceEqual([
                new HomeReceipt(HomeStep.Directory, HomeResult.Accepted, null),
                new HomeReceipt(HomeStep.Switch, HomeResult.Failed, PlexFault.HomeRejected)
            ]));
            home.Fault = null;
            for (int i = 0; i < PlexSession.CheckLimit; ++i) await session.HomeProfiles(default);
            var entries = session.Checks;
            Require(entries.Length == PlexSession.CheckLimit && entries.All(x => x.Step == HomeStep.Directory));
            Require(typeof(HomeReceipt).GetProperties().All(p =>
                (Nullable.GetUnderlyingType(p.PropertyType) ?? p.PropertyType).IsEnum));
            session.Dispose();
            Require(session.Checks.Length == 0);
        });

        await Isolation(test);
    }

    private static async Task Isolation(Func<string, Func<Task>, Task> test)
    {
        await test("home.scope.device-queue-and-history-stay-private", async () =>
        {
            var home = new HomeTransport();
            using var session = home.Session();
            var catalog = await home.Library(session);
            string id = new string('f', 64);
            var local = new Track(id, "Local", null, null, null, null, null, null, null, 12000,
                ["#101426", "#7FE5E0", "#D936AA"], Digest: id, Bytes: 100);
            var device = (Library.Empty(Library.Device) with {
                Tracks = [local], Queue = new ListeningQueue().Enqueue([id], Placement.Now)
            }).Save(Playlist.New("Device order").Add([id], Duplicates.Keep)).Favourite(id).Rate(id, 4).Pin("Device", [id]);
            var snapshot = JsonSerializer.Serialize(device);
            var view = new ConnectedLibrary(home.Store, device, catalog);
            var original = view.View;
            Require(view.ProfileScoped && original.Tracks.Contains(local) && original.Queue.Entries.Length == 0 &&
                original.Playlists.Length == 0 && original.Saved.Length == 0 && original.Favourites.Length == 0 &&
                original.Ratings.Length == 0);
            var mixed = new ListeningQueue().Enqueue([catalog.Tracks[0].Id, id], Placement.Now);
            view.Commit(original.Pin("Dawn order", [id, id]) with { Queue = mixed }, _ => throw new InvalidOperationException());
            var restored = new ConnectedLibrary(home.Store, device, catalog);
            Require(restored.View.Saved.Single().Name == "Dawn order" && restored.View.Queue.Entries.SequenceEqual(mixed.Entries) &&
                JsonSerializer.Serialize(view.Device) == snapshot);
            var history = new ListeningHistory(home.Store, catalog.Scope, home.Clock, includeLocal: true);
            history.Enable(true);
            history.Log(id, Guid.NewGuid());
            history.Log(catalog.Tracks[0].Id, Guid.NewGuid());
            history.Log("plex-" + new string('0', 64) + "-14", Guid.NewGuid());
            history.Close();
            var deviceHistory = new ListeningHistory(home.Store, Library.Device, home.Clock);
            deviceHistory.Load();
            Require(!deviceHistory.Enabled && deviceHistory.Evidence().Count == 0);
            history.Load();
            Require(history.Evidence().Count == 2 && history.Evidence()[id].Count == 1);
        });

        await test("home.scope.owner-profile-state-requires-a-verified-selection", async () =>
        {
            var home = new HomeTransport();
            string scope;
            using (var session = home.Session()) scope = (await home.Library(session, position: 0)).Scope;
            PlexDevice.Forget(home.Store);
            var direct = new SyntheticPlex(home.Store, home.Clock);
            using var single = direct.Session();
            var library = await direct.Load(single);
            Require(!library.ProfileScoped && library.Scope != scope);
        });

        await test("home.verify.bootstrap-rotation-before-switch", async () =>
        {
            var home = new HomeTransport();
            using var session = home.Session();
            var choice = (await home.Picker(session))[1];
            home.Clock.Advance(TimeSpan.FromDays(7));
            await session.SelectProfile(choice, HomeTransport.Input(), default);
            Require(home.Gateway.Refreshes == 1 && home.Gateway.Nonces == 1 && home.Switches == 1 &&
                session.ListeningAsProfile && session.AccountName == "Studio" && session.PersonName == "Dawn");
            Cleared(home);
        });

        await test("home.cancel.denial-during-identity-renewal-locks", async () =>
        {
            var home = new HomeTransport();
            using var session = home.Session();
            var id = (await home.Library(session)).Tracks[0].Id;
            using var old = await session.OpenStream(id, default);
            await old.ReadExactlyAsync(new byte[35]);
            using var cancel = new CancellationTokenSource();
            home.Fault = "verify-denied";
            home.BeforeReply = stage => { if (stage == "verify") cancel.Cancel(); return Task.CompletedTask; };
            await Cancelled(session.OpenStream(id, cancel.Token));
            await Retired(old);
            Require(session.Lifetime.IsCancellationRequested && !session.ListeningAsProfile &&
                home.Gateway.Ranges == 1 && home.Gateway.Refreshes == 0);
        });

        await test("home.cancel.disconnect-while-switching", async () =>
        {
            var home = new HomeTransport();
            using var session = home.Session();
            var member = (await home.Picker(session))[1];
            home.BeforeReply = stage => { if (stage == "switch") PlexDevice.Forget(home.Store); return Task.CompletedTask; };
            await Denied(session.SelectProfile(member, HomeTransport.Input(), default), PlexFault.Account);
            Require(home.Switches == 1 && home.Checks == 0 && home.Queries == 0 && home.Store.Data.Count == 0 &&
                session.Lifetime.IsCancellationRequested && home.LastBody.Span.IndexOfAnyExcept((byte)0) == -1);
        });

        await test("home.scope.switch-cold-restore-and-local-library", async () =>
        {
            var home = new HomeTransport();
            var local = Library.Empty(Library.Device);
            string title = "Dawn only";
            ConnectedCatalog a;
            ListeningQueue queue;
            using (var first = home.Session())
            {
                a = await home.Library(first);
                var view = new ConnectedLibrary(home.Store, local, a);
                string id = a.Tracks[0].Id;
                queue = new ListeningQueue().Enqueue([id, id], Placement.Now);
                var playlist = Playlist.New(title).Add([id, id], Duplicates.Keep);
                view.Commit(view.View.Save(playlist).Favourite(id).Rate(id, 8) with { Queue = queue },
                    _ => throw new InvalidOperationException());
                var history = new ListeningHistory(home.Store, a.Scope, home.Clock);
                history.Enable(true);
                history.Log(id, queue.CurrentID!.Value);
                history.Close();
                Require(view.Device == local && !JsonSerializer.Serialize(local).Contains(title));
            }
            var dusk = new HomeTransport(home.Store, home.Clock) { Plain = true };
            using (var second = dusk.Session())
            {
                var b = await dusk.Library(second, position: 2, fresh: false);
                Require(dusk.Gateway.BrowserLaunches == 0 && second.PersonName == "Dusk" && a.Scope != b.Scope);
                Require(a.Tracks[0].Id != b.Tracks[0].Id);
                var other = new ConnectedLibrary(home.Store, local, b);
                var history = new ListeningHistory(home.Store, b.Scope, dusk.Clock);
                history.Load();
                Require(!history.Enabled && other.View.Queue.Entries.Length == 0 && other.View.Playlists.Length == 0 &&
                    other.View.Favourites.Length == 0 && other.View.Ratings.Length == 0);
                await Denied(second.OpenStream(a.Tracks[0].Id, default), PlexFault.Denied);
                Require(dusk.Gateway.Ranges == 0);
            }
            var again = new HomeTransport(home.Store, home.Clock);
            using var third = again.Session();
            var fresh = await again.Library(third, fresh: false);
            var restored = new ConnectedLibrary(home.Store, local, fresh);
            var plays = new ListeningHistory(home.Store, fresh.Scope, again.Clock);
            plays.Load();
            Require(fresh.Scope == a.Scope && restored.View.Queue.Entries.SequenceEqual(queue.Entries) &&
                restored.View.Playlists.Single().Name == title && restored.View.Favourites.Single() == a.Tracks[0].Id &&
                restored.View.Ratings.Single().HalfStars == 8 && plays.Evidence().Single().Value.Count == 1);
        });

        foreach (string stage in new[] { "directory", "switch", "verify" })
            await test("home.cancel." + stage, async () =>
            {
                using var cancel = new CancellationTokenSource();
                var home = new HomeTransport();
                using var session = home.Session();
                await session.Connect(true, home.Gateway.OpenBrowser, default);
                home.BeforeReply = key => { if (stage == key) cancel.Cancel(); return Task.CompletedTask; };
                if (stage == "directory") await Cancelled(session.HomeProfiles(cancel.Token));
                else
                {
                    var person = (await session.HomeProfiles(default))[1];
                    await Cancelled(session.SelectProfile(person, HomeTransport.Input(), cancel.Token));
                    Cleared(home);
                }
                Require(session.NeedsProfile && session.PersonName == null && home.Queries == 0 &&
                    home.Checks == (stage == "verify" ? 1 : 0));
                home.BeforeReply = null;
                var current = (await session.HomeProfiles(default))[2];
                await session.SelectProfile(current, null, default);
                Require(session.PersonName == "Dusk" && session.AccountName == "Studio");
            });

        foreach (var entry in new[] { "switch", "verify" })
            await test("home.cancel.superseded-" + entry, async () =>
            {
                var old = new HomeTransport();
                using var first = old.Session();
                var member = (await old.Picker(first))[1];
                var entered = new TaskCompletionSource(TaskCreationOptions.RunContinuationsAsynchronously);
                var release = new TaskCompletionSource(TaskCreationOptions.RunContinuationsAsynchronously);
                old.BeforeReply = stage =>
                {
                    if (entry != stage) return Task.CompletedTask;
                    entered.TrySetResult();
                    return release.Task;
                };
                var pending = first.SelectProfile(member, HomeTransport.Input(), default);
                var newer = new HomeTransport(old.Store);
                using var next = newer.Session();
                ConnectedCatalog library;
                try
                {
                    await entered.Task.WaitAsync(TimeSpan.FromSeconds(15));
                    library = await newer.Library(next, position: 2, fresh: false);
                }
                finally { release.TrySetResult(); }
                try { await pending; }
                catch (PlexException e) when (e.Fault is PlexFault.Account or PlexFault.HomeVerification) { }
                Require(first.PersonName == null && !first.ListeningAsProfile && old.Queries == 0 &&
                    next.PersonName == "Dusk" && next.Route != null);
                using var active = await next.OpenStream(library.Tracks[0].Id, default);
                await active.ReadExactlyAsync(new byte[42]);
            });

        foreach (string change in new[] { "disconnect", "picker", "dispose" })
            await test("home.scope.buffer-retired-on-" + change, async () =>
            {
                var home = new HomeTransport();
                using var old = home.Session();
                var id = (await home.Library(old)).Tracks[0].Id;
                using var reader = await old.OpenStream(id, default);
                await reader.ReadExactlyAsync(new byte[55]);
                if (change == "disconnect") PlexDevice.Forget(home.Store);
                if (change == "dispose") old.Dispose();
                if (change == "picker")
                {
                    var other = new HomeTransport(home.Store);
                    using var session = other.Session();
                    await other.Picker(session, fresh: false);
                    Require(session.NeedsProfile && other.Queries == 0);
                }
                await Retired(reader);
                Require(old.Route == null && !old.ListeningAsProfile && home.Gateway.Ranges == 1 &&
                    PlexDevice.HasAccount(home.Store) == (change != "disconnect"));
            });

        foreach (string fault in new[] { "verify-changed", "verify-denied", "verify-malformed", "verify-failed" })
            await test("home.scope.renewal-" + fault, async () =>
            {
                var home = new HomeTransport();
                using var session = home.Session();
                var library = await home.Library(session);
                using var audio = await session.OpenStream(library.Tracks[0].Id, default);
                await audio.ReadExactlyAsync(new byte[37]);
                home.Fault = fault;
                home.Clock.Advance(TimeSpan.FromSeconds(62));
                await Retired(audio);
                Require(session.Lifetime.IsCancellationRequested && home.Gateway.Ranges == 1 && home.Gateway.Refreshes == 0 &&
                    home.Checks == 3 && PlexDevice.HasAccount(home.Store) && home.Gateway.Decisions == 1);
            });

        foreach (string failure in new[] { "resources-401", "resources-403", "resources-498" })
            await test("home.scope.no-bootstrap-fallback-" + failure, async () =>
            {
                foreach (var interrupted in new[] { true, false })
                {
                    using var cancel = new CancellationTokenSource();
                    var home = new HomeTransport();
                    using var session = home.Session();
                    string id = (await home.Library(session)).Tracks[0].Id;
                    using var active = await session.OpenStream(id, default);
                    await active.ReadExactlyAsync(new byte[37]);
                    home.Gateway.DeniedServerReads = 1;
                    home.Fault = failure;
                    home.BeforeReply = stage =>
                    {
                        if (interrupted && stage == "resources") cancel.Cancel();
                        return Task.CompletedTask;
                    };
                    var refresh = session.Artwork(id, cancel.Token);
                    if (interrupted) await Cancelled(refresh);
                    else await Denied(refresh, PlexFault.HomeLocked);
                    await Retired(active);
                    Require(home.Queries == 2 && home.Gateway.Refreshes == 0 && home.Gateway.Nonces == 0 &&
                        session.Lifetime.IsCancellationRequested && session.Route == null && home.Gateway.Ranges == 1);
                }
            });

        await test("home.scope.server-cannot-borrow-account-even-when-owned", async () =>
        {
            var home = new HomeTransport { Fault = "resources-account" };
            using var session = home.Session();
            var selection = await home.Picker(session);
            await session.SelectProfile(selection[2], null, default);
            var server = (await session.Servers(default)).Single();
            await Denied(session.Libraries(server.ID, default), PlexFault.GrantUnverified);
            Require(home.Gateway.Identities == 0 && home.Gateway.Sections == 0 && home.Gateway.Refreshes == 0);
        });

        await test("home.scope.declined-song-does-not-remove-access", async () =>
        {
            var home = new HomeTransport();
            using var session = home.Session();
            string id = (await home.Library(session)).Tracks[0].Id;
            home.Gateway.Issue = "song-denied";
            await Denied(session.Artwork(id, default), PlexFault.Denied);
            Require(session.ListeningAsProfile && home.Gateway.Refreshes == 0 && home.Queries == 1);
            using var active = await session.OpenStream(id, default);
            await active.ReadExactlyAsync(new byte[37]);
            Require(home.Gateway.Ranges == 1);
        });
    }
}
