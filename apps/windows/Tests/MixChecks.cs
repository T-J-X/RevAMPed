using System.Text.Json;
using System.Runtime.InteropServices;
using RevAMPed;

internal static class MixChecks
{
    [DefaultDllImportSearchPaths(DllImportSearchPath.AssemblyDirectory)]
    [DllImport("PrismCore", EntryPoint = "prism_recommend_v1", CallingConvention = CallingConvention.Cdecl)]
    private static extern int ContractRank([In] int[] rows, int count, int options, [Out] int[] result, int limit);

    private static readonly DateOnly Day = new(2026, 12, 26);
    private static readonly string[] Colours = ["#010204", "#E40077", "#FFFFFF"];
    private static void Require(bool value) { if (!value) throw new InvalidOperationException(); }
    private static Track Song(int n, string? artist = null, string? album = null, string? genre = null) =>
        new(n.ToString("x64"), "Study " + n, artist, album, artist, album, genre, null, null, 12000, Colours,
            Digest: n.ToString("x64"), Bytes: 1_152_044) { TitleFromTag = true };
    private static Library Registry(params Track[] tracks) => Library.Empty(Library.Device) with { Tracks = tracks };
    private static HashSet<string> Verified(Library library) => library.Tracks.Where(t => !t.Remote).Select(t => t.Id).ToHashSet();
    private static Mix Get(Library library, MixRequest? request = null, Dictionary<string, ListeningEvidence>? history = null,
        HashSet<string>? available = null, string? connected = null, DateOnly? day = null) =>
        Discovery.Build(library, connected, available ?? Verified(library), day ?? Day, history ?? [], request ?? new());
    private static string[] IDs(Mix mix) => mix.Items.Select(x => x.Track.Id).ToArray();

    internal static async Task Run(Func<string, Action, Task> check, Func<string, Func<Task>, Task> test, Library study)
    {
        using var stream = typeof(MixChecks).Assembly.GetManifestResourceStream("discovery-vectors-v1.json")!;
        using var document = JsonDocument.Parse(stream);
        var cases = document.RootElement.GetProperty("cases").EnumerateArray().ToArray();
        foreach (var item in cases)
            await check("mix.vector." + item.GetProperty("name").GetString(), () =>
            {
                int[] Packed(string key) => item.GetProperty(key).EnumerateArray()
                    .SelectMany(r => r.EnumerateArray().Select(x => x.GetInt32())).ToArray();
                var rows = Packed("rows");
                int options = item.GetProperty("options").GetInt32();
                int limit = item.GetProperty("limit").GetInt32();
                Require(rows.Length % 8 == 0 && rows.Length is > 0 and <= 2_000_000 && limit is >= 1 and <= 51);
                int[] output = new int[4 * limit], native = new int[4 * limit];
                int hits = Discovery.RankPacked(rows, options, output, limit);
                // The production guard rejects limit 51 before native execution.
                // Also test the C routine directly with safe, exact buffer sizes.
                int direct = ContractRank(rows, rows.Length / 8, options, native, limit);
                Require(hits == direct && output.SequenceEqual(native));
                if (item.TryGetProperty("invalid", out var bad) && bad.GetBoolean()) Require(hits == -1);
                else Require(hits >= 0 && output[..(hits * 4)].SequenceEqual(Packed("expected")));
            });

        await check("mix.vector.managed-array-guards", () =>
        {
            var row = new[] { 1, 2, 3, 4, 2026, 1, 0, -1 };
            Require(cases.Length == 8 && document.RootElement.GetProperty("version").GetInt32() == 1);
            Require(Discovery.RankPacked(row, 0, new int[3], 1) == -1 &&
                Discovery.RankPacked(row, 0, row, 1) == -1 && Discovery.RankPacked(row[..7], 0, new int[4], 1) == -1 &&
                Discovery.RankPacked(row, 0x40000, new int[4], 1) == -1);
        });

        var seed = Song(1, "Anise", "After rain", "Électronic");
        var artist = Song(2, "Anise");
        var album = Song(3, "Other", "After rain");
        var genre = Song(4, genre: "electronic");
        var unrelated = Song(5, "Distant", "Another album", "Folk");
        var noTags = Song(6);
        var collection = Registry(seed, artist, album, genre, unrelated, noTags);
        var around = new MixRequest(Song: seed);
        await check("mix.commit.saved-anchor-and-live-pin", () =>
        {
            var library = collection.Pin("Source", [seed.Id]).Pin("Picks", [artist.Id]);
            var ready = Verified(library);
            var catalog = library.Tracks.ToDictionary(t => t.Id);
            using var lifetime = new CancellationTokenSource();
            var mix = new MixBatch(library, null, ready, Day, new Dictionary<string, ListeningEvidence>(),
                around with { SavedOnly = true }, lifetime.Token);
            Require(mix.CanUse(library, null, ready, Day, [artist], true));
            var scope = new MusicScope(MusicArea.Library, SavedOnly: true);
            QueueSelection? Capture(MusicScope area, params string[] ids) =>
                QueueSelection.Capture(library, catalog, ready, ids, area, mix: mix);
            Require(Capture(default, artist.Id) == null && Capture(scope, artist.Id, artist.Id) == null);
            var selection = Capture(scope, artist.Id)!;
            bool Valid(Library active) => selection.Current(active, catalog, ready, null, Day);
            Require(Valid(library) && !Valid(library.Unpin(library.Saved[0].Id)));
            var unpinned = library.Unpin(library.Saved[1].Id);
            Require(!selection.StillSaved(unpinned, ready) && !Valid(unpinned));
            Require(Valid(library.Pin("Another source", [seed.Id]).Unpin(library.Saved[1].Id)));
            Require(!selection.Current(library, catalog, ready, null, Day.AddDays(1)));
            Require(!selection.Current(library, catalog, ready, new string('a', 64), Day));
            ready.Remove(seed.Id);
            Require(!Valid(library));
            ready.Add(seed.Id);
            catalog[seed.Id] = seed with { };
            Require(!Valid(library));
            catalog[seed.Id] = seed;
            lifetime.Cancel();
            Require(!Valid(library));
        });
        await check("mix.commit.personal-picks-keep-only-relevant-signals", () =>
        {
            var library = collection.Favourite(seed.Id);
            var ready = Verified(library);
            var mix = new MixBatch(library, null, ready, Day, new Dictionary<string, ListeningEvidence>(), new(), default);
            Require(mix.CanUse(library, null, ready, Day, [artist], true));
            var tap = QueueSelection.Capture(library, library.Tracks.ToDictionary(t => t.Id), ready,
                [artist.Id], default, mix: mix)!;
            bool Valid(Library active) => tap.Current(active, active.Tracks.ToDictionary(t => t.Id), ready, null, Day);
            Require(Valid(library) && !Valid(library.Favourite(seed.Id)) && !Valid(library.Rate(artist.Id, 1)));
            Require(!Valid(library with { Queue = library.Queue.Enqueue([artist.Id], Placement.End) }));
            var edited = library.Pin("Elsewhere", [album.Id]).Favourite(unrelated.Id).Rate(noTags.Id, 3)
                .Save(Playlist.New("Unrelated"));
            Require(Valid(edited with { Tracks = [.. edited.Tracks, Song(99)] }));
            Require(!Valid(edited with { Tracks = [seed with { }, .. edited.Tracks.Skip(1)] }));
        });
        await check("mix.commit.history-retirement", () =>
        {
            var files = Verified(collection);
            var catalog = collection.Tracks.ToDictionary(t => t.Id);
            var history = new Dictionary<string, ListeningEvidence> { [seed.Id] = new(2, 45) };
            var mix = new MixBatch(collection, null, files, Day, history, new(), default);
            var choice = QueueSelection.Capture(collection, catalog, files, [artist.Id], default, mix: mix)!;
            bool Valid() => choice.Current(collection, catalog, files, null, Day, () => history);
            Require(Valid());
            history[unrelated.Id] = new(1, 0);
            Require(Valid());
            history.Clear();
            Require(!Valid());
        });
        foreach (bool explicitList in new[] { true, false })
            await check("mix.commit." + (explicitList ? "playlist" : "playlist-fallback"), () =>
            {
                var source = Playlist.New("Source").Add([seed.Id], Duplicates.Keep);
                var library = collection.Save(source);
                var ready = Verified(library);
                var catalog = library.Tracks.ToDictionary(t => t.Id);
                var mix = new MixBatch(library, null, ready, Day, new Dictionary<string, ListeningEvidence>(),
                    new(PlaylistID: explicitList ? source.Id : null), default);
                var choice = QueueSelection.Capture(library, catalog, ready, [artist.Id], default, mix: mix)!;
                bool Valid(Library active) => choice.Current(active, catalog, ready, null, Day);
                Require(Valid(library) && Valid(library.Save(source with { Name = "Renamed" })));
                Require(!Valid(library.Save(source with { Entries = [] })));
                Require(!Valid(library.Save(source.Add([artist.Id], Duplicates.Keep))));
                Require(Valid(library.Save(Playlist.New("Elsewhere").Add([artist.Id], Duplicates.Keep))) == explicitList);
            });
        await check("mix.song.relationships-only-with-known-reasons", () =>
        {
            var library = collection.Favourite(unrelated.Id).Rate(noTags.Id, 10).Rate(seed.Id, 1);
            var mix = Get(library, around, new() { [unrelated.Id] = new(10, 65) });
            Require(mix.Items.Length == 3 && mix.Items.All(hit => hit.Evidence == seed));
            Require(mix.Items.Single(x => x.Track == artist).Reason == "More by Anise");
            Require(mix.Items.Single(x => x.Track == album).Reason == "Also on “After rain”");
            Require(mix.Items.Single(x => x.Track == genre).Reason == "electronic, like “Study 1”");
            Require(library.Favourites.SequenceEqual([unrelated.Id]) && library.Queue.Entries.Length == 0);
        });

        var north = Song(81, "North", genre: "Ambient") with { Title = "Signal" };
        var south = Song(82, "South", genre: "Ambient") with { Title = "Signal" };
        var echo = Song(83, "Echo", genre: "Ambient");
        var signals = Registry(north, south, echo);
        await check("mix.credit.song-menu-keeps-target-and-evidence-separate", () =>
        {
            var files = Verified(signals);
            foreach (var source in new[] { north, south })
            {
                var page = new MixBatch(signals, null, files, Day, new Dictionary<string, ListeningEvidence>(),
                    new(Song: source), default);
                var pick = page.Selection.Items.Single(item => item.Track.Id == echo.Id);
                string credit = $"“Signal” ({source.Artist})";
                Require(page.Selection.Summary == $"Inspired by {credit}" && pick.Reason == $"Ambient, like {credit}");
                Require(ReferenceEquals(pick.Evidence, source) && ReferenceEquals(pick.Track, echo));
                string spoken = ListeningLabels.Row(pick.Track, 1, 2, pick.Reason);
                Require(spoken.StartsWith($"{echo.Title}, Echo,") && spoken.EndsWith(pick.Reason));
                Require(page.CanUse(signals, null, files, Day, [pick.Track], true) &&
                    page.CanUse(signals, null, files, Day, [pick.Track], false) &&
                    !page.CanUse(signals, null, files, Day, [source], true));
                Require(signals.Queue.Enqueue([pick.Track.Id], Placement.Now).Current!.TrackID == echo.Id);
                var sibling = page.Selection.Items.Single(item => item.Track.Title == source.Title);
                var expected = source == north ? south : north;
                Require(ReferenceEquals(sibling.Track, expected) && ReferenceEquals(sibling.Evidence, source) &&
                    page.CanUse(signals, null, files, Day, [sibling.Track], true) &&
                    signals.Queue.Enqueue([sibling.Track.Id], Placement.Now).Current!.TrackID == expected.Id);
            }
        });

        await check("mix.credit.current-song-and-daily-reason", () =>
        {
            var current = signals with { Queue = new ListeningQueue().Enqueue([south.Id], Placement.Now) };
            var daily = Get(current);
            Require(daily.Summary == "Inspired by “Signal” (South)" && daily.Items.All(x => x.Evidence == south));
            var personal = Get(signals.Favourite(north.Id));
            Require(personal.Summary == "Based on your favourites" &&
                personal.Items.Single(x => x.Track == echo).Reason == "Ambient, like “Signal” (North)");
        });

        await check("mix.credit.only-eligible-recordings-can-disambiguate", () =>
        {
            var request = new MixRequest(Song: north);
            var saved = signals.Pin("Here", [north.Id, echo.Id]);
            foreach (var mix in new[] { Get(signals, request, available: [north.Id, echo.Id]),
                         Get(saved, request with { SavedOnly = true }),
                         Get(Registry(north, south with { Artist = " north " }, echo), request) })
            {
                Require(mix.Summary == "Inspired by “Signal”");
                Require(mix.Items.Single(x => x.Track == echo).Reason == "Ambient, like “Signal”");
            }
        });

        await check("mix.credit.no-unsafe-or-placeholder-artist", () =>
        {
            var third = Song(84, "West") with { Title = "Signal" };
            foreach (string? name in new string?[] { null, " ", "Unknown artist", "unknown", "/private/example",
                         @"C:\private\example", "https://example.invalid/synthetic", "two\nlines" })
            {
                var source = north with { Artist = name };
                var mix = Get(Registry(source, south, third, echo), new(Song: source));
                Require(mix.Summary == "Inspired by “Signal”" &&
                    mix.Items.Single(x => x.Track == echo).Reason == "Ambient, like “Signal”");
            }
        });

        await check("mix.credit.order-and-known-title-stay-stable", () =>
        {
            var request = new MixRequest(Song: north);
            var first = Get(signals, request);
            var reordered = Get(Registry(echo, south, north), request);
            var distinct = Get(Registry(north, south with { Title = "Another song" }, echo), request);
            Require(first.Summary == reordered.Summary && first.Items.SequenceEqual(reordered.Items));
            Require(IDs(first).SequenceEqual(IDs(distinct)) && distinct.Summary == "Inspired by “Signal”");
            var credited = north with { Title = "Signal by North" };
            var known = Get(Registry(credited, south with { Title = credited.Title }, echo), new(Song: credited));
            Require(known.Summary == "Inspired by “Signal by North”" &&
                known.Items.Single(x => x.Track == echo).Reason == "Ambient, like “Signal by North”");
        });

        await check("mix.song.stale-foreign-and-unavailable-anchor", () =>
        {
            foreach (var other in new[] { seed with { Title = "Old" }, seed with { Bytes = 99 }, Song(21), seed with { Digest = genre.Id } })
            {
                var result = Get(collection, new(Song: other));
                Require(result.Items.Length == 0 && string.IsNullOrEmpty(result.Summary));
            }
            var ready = Verified(collection);
            ready.Remove(seed.Id);
            Require(Get(collection, around, available: ready).Items.Length == 0);
            Require(Get(collection with { Tracks = [seed, artist, seed with { Artist = "Another artist" }] }, around).Items.Length == 0);
            Require(Get(collection, around, connected: "bad").Items.Length == 0);
        });

        await check("mix.song.earlier-current-upcoming-and-repeated-excluded", () =>
        {
            var queue = new ListeningQueue().Enqueue([artist.Id, seed.Id, genre.Id, seed.Id], Placement.Now).Advance(1)!;
            var active = collection with { Queue = queue };
            var picks = Get(active, around);
            Require(picks.Items.Single().Track == album && picks.Items[0].Evidence == seed);
            Require(active.Queue.Current!.TrackID == seed.Id && active.Queue.Entries.Select(x => x.Id).Distinct().Count() == 4);
        });

        await check("mix.song.negative-low-rating-favourite-override", () =>
        {
            var low = collection.Rate(artist.Id, 2).Rate(genre.Id, 1).Rate(album.Id, 3);
            Require(Get(low, around).Items.Single().Track == album);
            var liked = low.Favourite(artist.Id);
            Require(IDs(Get(liked, around)).ToHashSet().SetEquals([artist.Id, album.Id]));
            var favourite = Registry(artist).Rate(artist.Id, 1).Favourite(artist.Id);
            Require(Get(favourite).Items.Single().Reason == "In your favourites");
            Require(Get(Registry(artist).Rate(artist.Id, 7)).Items.Length == 0);
            Require(Get(Registry(artist).Rate(artist.Id, 8)).Items.Single().Reason == "You rated this highly");
        });

        await check("mix.song.omit-placeholders-and-credit-collisions", () =>
        {
            var fake = Song(11, "Unknown Artist", "UNKNOWN ALBUM", "UNKNOWN genre");
            var other = Song(12, "Unknown Artist", "UNKNOWN ALBUM", "UNKNOWN genre");
            var invalid = Registry(fake, other);
            Require(Get(invalid, new(Song: fake)).Items.Length == 0);
            var missing = seed with { Artist = " ", Album = null, Genre = "unknown", AdditionalGenres = ["electronic"] };
            var mix = Get(Registry(missing, artist, album, genre), new(Song: missing));
            Require(mix.Items.Single().Track == genre);
            Require(Get(Registry(seed, artist with { Artist = "Another credit" }), around).Items.Length == 0);
            Require(Get(Registry(seed, artist with { ArtistID = null }), around).Items.Length == 0);
        });

        await check("mix.song.saved-only-never-substitutes-unverified-edition", () =>
        {
            var other = Song(37, "Anise") with { Title = artist.Title };
            var library = Registry(seed, artist, other, album).Pin("Here", [seed.Id, artist.Id, artist.Id]);
            var local = around with { SavedOnly = true };
            Require(Get(library, local).Items.Single().Track == artist);
            var ready = Verified(library);
            ready.Remove(artist.Id);
            Require(Get(library, local, available: ready).Items.Length == 0);
            var unpinned = library.Unpin(library.Saved[0].Id);
            Require(Get(unpinned.Pin("Changed", [artist.Id]), local).Items.Length == 0);
            Require(Get(library with { Tracks = [seed, artist with { Bytes = 0 }, other] }, local).Items.Length == 0);
        });

        await check("mix.daily.weak-or-denied-evidence-falls-back-to-current", () =>
        {
            var playing = collection with { Queue = new ListeningQueue().Enqueue([seed.Id], Placement.Now) };
            foreach (var library in new[] { playing, playing.Rate(noTags.Id, 1) })
            {
                var mix = Get(library, history: new() { [noTags.Id] = new(1, 1) });
                Require(mix.Items.Length == 3 && mix.Items.All(x => x.Evidence == seed) && mix.Summary.Contains(seed.Title));
            }
            var saved = playing.Favourite(unrelated.Id).Pin("Offline", [seed.Id, artist.Id]);
            Require(Get(saved, new(SavedOnly: true)).Items.Single().Track == artist);
            Require(Get(playing, history: new() { [unrelated.Id] = new(2, 30) }).Items.Single().Track == unrelated);
        });

        await check("mix.daily.authored-playlist-final-fallback-only", () =>
        {
            var list = Playlist.New("Intent").Add([seed.Id, seed.Id], Duplicates.Keep);
            var library = collection.Save(list);
            var results = Get(library);
            Require(results.Items.Length == 3 && results.Items.All(x => x.Evidence == seed) &&
                results.Summary.Contains("playlists") && library.Playlists[0].Entries.Length == 2);
            var explicitList = Get(library.Favourite(unrelated.Id), new(PlaylistID: list.Id));
            Require(explicitList.Items.Length == 3 && explicitList.Items.All(x => x.Evidence == seed));
            Require(Get(collection).Items.Length == 0);
        });

        await check("mix.daily.no-future-stale-or-unavailable-evidence", () =>
        {
            foreach (int days in new[] { -1, -50, 365, 366 })
                Require(Get(collection, history: new() { [seed.Id] = new(2, days) }).Items.Length == 0);
            Require(Get(collection, history: new() { [Song(98).Id] = new(3, 60) }).Items.Length == 0);
            var ready = Verified(collection);
            ready.Remove(seed.Id);
            Require(Get(collection.Favourite(seed.Id), history: new() { [seed.Id] = new(2, 90) }, available: ready).Items.Length == 0);
            Require(Get(Registry(seed with { Bytes = 0 }, artist).Favourite(seed.Id)).Items.Length == 0);
        });

        await check("mix.daily.rediscovery-frozen-at-utc-boundary", () =>
        {
            var clock = new TrialClock();
            var vault = new ScratchSecrets();
            var ledger = new ListeningHistory(vault, Library.Device, clock);
            ledger.Enable(true);
            ledger.Log(noTags.Id, Guid.NewGuid());
            ledger.Log(noTags.Id, Guid.NewGuid());
            clock.Advance(TimeSpan.FromDays(30));
            Require(ledger.Evidence()[noTags.Id].DaysAgo == 30 && ledger.MixEvidence()[noTags.Id].DaysAgo == 29);
            Require(Get(collection, history: ledger.MixEvidence()).Items.Length == 0);
            clock.Advance(TimeSpan.FromHours(13) + TimeSpan.FromMinutes(59));
            Require(ledger.MixEvidence()[noTags.Id].DaysAgo == 29);
            clock.Advance(TimeSpan.FromMinutes(1));
            Require(ledger.MixEvidence()[noTags.Id].DaysAgo == 30);
            var result = Get(collection, history: ledger.MixEvidence());
            Require(result.Items.Single().Reason.Contains("30 days") && result.Items[0].Track == noTags);
            ledger.Enable(false);
            Require(Get(collection, history: ledger.MixEvidence()).Items.Length == 0);
        });

        await check("mix.entry.study-menu-queue-and-snapshot", () =>
        {
            var app = new WindowsLaunch(["--study"]);
            var source = new NoNetwork();
            Require(app.Connection(new ScratchSecrets(), source) == null && study.Scope == app.Scope);
            var anchor = study.Tracks[0];
            var files = Verified(study);
            var request = new MixRequest(Song: anchor);
            var page = new MixBatch(study, null, files, Day, new Dictionary<string, ListeningEvidence>(), request, default);
            var matches = page.Selection.Items.Select(x => x.Track).ToArray();
            Require(matches.Length > 0 && page.CanUse(study, null, files, Day, matches, true));
            var queued = study.Queue.Enqueue(matches.Select(t => t.Id), Placement.Next);
            Require(queued.CurrentID == study.Queue.CurrentID && queued.Upcoming.Take(matches.Length).Select(x => x.TrackID)
                .SequenceEqual(matches.Select(t => t.Id)) && source.Requests == 0);
            Require(!page.CanUse(study with { Queue = queued }, null, files, Day, matches, true));
            var after = Get(study with { Queue = queued }, request);
            Require(!after.Items.Any(item => queued.Entries.Any(e => e.TrackID == item.Track.Id)));
            var pinned = study.Pin("Set", [anchor.Id, matches[0].Id, matches[0].Id]);
            var saved = new MixBatch(pinned, null, files, Day, new Dictionary<string, ListeningEvidence>(),
                request with { SavedOnly = true }, default);
            Require(saved.Selection.Items.Single().Track == matches[0] &&
                saved.CanUse(pinned, null, files, Day, [matches[0]], true));
            Require(!saved.CanUse(pinned.Unpin(pinned.Saved[0].Id), null, files, Day, [matches[0]], false));
            files.Remove(matches[0].Id);
            Require(!saved.CanUse(pinned, null, files, Day, [matches[0]], true));
        });

        await check("mix.entry.stale-view-queue-and-offline-permission", () =>
        {
            using var lifetime = new CancellationTokenSource();
            var ready = Verified(collection);
            var batch = new MixBatch(collection, null, ready, Day, new Dictionary<string, ListeningEvidence>(), around, lifetime.Token);
            var items = batch.Selection.Items.Select(pick => pick.Track).ToArray();
            Require(batch.CanUse(collection, null, ready, Day, items, false));
            Require(!batch.CanUse(collection, null, ready, Day, items.Reverse().ToArray(), true));
            Require(!batch.CanUse(collection, null, ready, Day, [items[0], items[0]], true));
            Require(!batch.CanUse(collection, null, ready, Day, [unrelated], true));
            Require(!batch.CanUse(collection, null, ready, Day.AddDays(1), items, false));
            Require(!batch.CanUse(collection.Rate(artist.Id, 2), null, ready, Day, items, true));
            Require(!batch.CanUse(collection.Favourite(seed.Id), null, ready, Day, items, false));
            Require(!batch.CanUse(collection with { Tracks = [.. collection.Tracks] }, null, ready, Day, items, true));
            ready.Remove(seed.Id);
            Require(!batch.CanUse(collection, null, ready, Day, items, true));
            ready.Add(seed.Id);
            lifetime.Cancel();
            Require(!batch.CanUse(collection, null, ready, Day, items, true));
            try { _ = new MixBatch(collection, null, ready, Day, new Dictionary<string, ListeningEvidence>(), around, lifetime.Token); }
            catch (OperationCanceledException) { return; }
            throw new InvalidOperationException();
        });

        await test("mix.entry.verified-profile-renewal-and-no-fallback", async () =>
        {
            var home = new HomeTransport();
            using var session = home.Session();
            var fresh = await home.Library(session, 2);
            var combined = new ConnectedLibrary(home.Store, collection, fresh);
            int sent = home.Requests;
            var anchor = fresh.Tracks[0];
            var other = fresh.Tracks[1];
            var ready = Verified(collection);
            var request = new MixRequest(Song: anchor);
            var batch = new MixBatch(combined.View, combined.Scope, ready, Day, new Dictionary<string, ListeningEvidence>(),
                request, session.Lifetime);
            Require(batch.Selection.Items.Single().Track == other && batch.CanUse(combined.View, combined.Scope, ready, Day, [other], true));
            var foreign = new string('f', 64);
            Require(!batch.CanUse(combined.View, foreign, ready, Day, [other], true));
            Require(Get(combined.View, request, connected: foreign).Items.Length == 0);
            Require(Get(combined.View, request with { SavedOnly = true }, connected: combined.Scope).Items.Length == 0);
            var bad = combined.View with { Tracks = [anchor, other with { Rendition = null }] };
            Require(Get(bad, request, connected: combined.Scope).Items.Length == 0);
            Require(Get(bad with { Tracks = [anchor, other with { Bytes = 0 }] }, request, connected: combined.Scope).Items.Length == 0);
            Require(home.Requests == sent && home.Gateway.Images == 0 && home.Gateway.Ranges == 0);
            session.Dispose();
            Require(!batch.CanUse(combined.View, combined.Scope, ready, Day, [other], true));
        });

        await check("mix.scale.album-and-credit-diversity", () =>
        {
            foreach (string? credit in new string?[] { "One credit", null })
            {
                var start = Song(1000, genre: "Soul");
                var tracks = Enumerable.Range(1, 80).Select(i =>
                    Song(i, credit, i < 55 ? "Compilation" : "Album " + i, "Soul")).Prepend(start).ToArray();
                var library = Registry(tracks);
                var picks = Get(library, new(Song: start));
                Require(picks.Items.Length == 12 && picks.Items.DistinctBy(x => x.Track.AlbumID).Count() == 12);
                Require(IDs(picks).SequenceEqual(IDs(Get(Registry(tracks.Reverse().ToArray()), new(Song: start)))));
            }
        });

        await check("mix.scale.real-c17-rotation-beyond-first-half", () =>
        {
            var tracks = Enumerable.Range(1, 5001).Select(i => Song(i, "Voice " + i, genre: "Soul")).ToArray();
            var ready = tracks.Select(t => t.Id).ToHashSet();
            var app = Registry(tracks);
            var seen = new HashSet<string>();
            int later = 0;
            var range = tracks.Skip(2501).Select(t => t.Id).ToHashSet();
            var request = new MixRequest(Song: tracks[0]);
            for (int d = 0; d < 30; d++)
            {
                var result = Get(app, request, available: ready, day: Day.AddDays(d));
                Require(result.Items.Length == 12 && result.Items.All(x => x.Evidence == tracks[0]));
                seen.UnionWith(IDs(result));
                later += result.Items.Count(x => range.Contains(x.Track.Id));
            }
            Require(seen.Count > 265 && later is > 100 and < 245);
        });

        await check("mix.scale.large-playlist-catalogue-and-hard-bound", () =>
        {
            var songs = Enumerable.Range(1, 100_000).Select(i => Song(i, "Artist " + (i % 503), "Album " + i / 12, "Soul")).ToArray();
            var list = Playlist.New("Big list").Add(songs.Take(5000).Select(t => t.Id), Duplicates.Keep);
            var app = Registry(songs).Save(list);
            var mix = Get(app, new(PlaylistID: list.Id));
            var member = new HashSet<string>(list.Entries.Select(x => x.TrackID));
            Require(mix.Items.Length == 12 && mix.Items.All(x => member.Contains(x.Evidence.Id) && !member.Contains(x.Track.Id)));
            var excess = Registry(Enumerable.Repeat(seed, 250_001).ToArray());
            Require(Get(excess, around, available: [seed.Id]).Problem != null);
        });
    }
}
