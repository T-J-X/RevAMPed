using System.Text.Json;
using System.Xml.Linq;
using RevAMPed;

internal static class MusicSearchChecks
{
    private static void Require(bool condition) { if (!condition) throw new InvalidOperationException(); }

    private static Track Tag(int id, string title) => new(id.ToString("x64"), title, null, null, null, null,
        null, null, null, null, ["#1256AA", "#000000", "#FFFFFF"], Digest: id.ToString("x64"), Bytes: 12)
        { TitleFromTag = true };

    internal static async Task Run(Func<string, Func<Task>, Task> test, Library original, string folder)
    {
        var device = new Vault(folder, Library.Device);
        var assembly = typeof(MusicSearchChecks).Assembly;
        using var data = assembly.GetManifestResourceStream("search-v1.json") ?? throw new InvalidDataException();
        using var doc = JsonDocument.Parse(data);
        var contract = doc.RootElement;
        var mappings = contract.GetProperty("tracks").EnumerateArray().ToArray();
        string Key(JsonElement row) => row.GetProperty("id").GetString()!;
        string? Optional(JsonElement row, string key) => row.TryGetProperty(key, out var field) ? field.GetString() : null;
        var tracks = mappings.Select((row, i) => Tag(i + 1, row.GetProperty("title").GetString()!) with
        {
            Artist = Optional(row, "artist"), Album = Optional(row, "album"), Genre = Optional(row, "genre"),
            Year = row.TryGetProperty("year", out var year) ? year.GetInt32() : null,
            Codec = Optional(row, "codec"), Container = Optional(row, "container")
        }).ToArray();
        var idMap = mappings.Select((x, i) => (id: Key(x), row: tracks[i].Id)).ToDictionary(x => x.id, x => x.row);
        var deviceState = Library.Empty(Library.Device) with { Tracks = tracks };
        var ready = tracks.Select(x => x.Id).ToHashSet();
        using var filter = new MusicSearch(deviceState, null, default);
        var vectors = contract.GetProperty("vectors").EnumerateArray().ToArray();
        await test("search.contract.schema", () =>
        {
            deviceState.Validate(Library.Device);
            Require(contract.GetProperty("schemaVersion").GetInt32() == 1 &&
                contract.GetProperty("maxTerms").GetInt32() == MusicQuery.MaxTerms &&
                contract.GetProperty("maxUTF8Bytes").GetInt32() == MusicQuery.MaxBytes && vectors.Length == 24);
            return Task.CompletedTask;
        });
        int number = 0;
        foreach (var row in vectors)
            await test($"search.vector.{++number:00}", async () =>
            {
                var text = row.GetProperty("query").GetString()!;
                var expected = row.GetProperty("matches").EnumerateArray().Select(x => idMap[x.GetString()!]).ToArray();
                Require(tracks.Where(t => t.Matches(text)).Select(x => x.Id).SequenceEqual(expected));
                var result = await filter.Find(text, default, ready);
                Require(result.Songs.Select(x => x.Track.Id).SequenceEqual(expected) && result.Playable == expected.Length);
                bool playable = result.TryQueue(deviceState, null, ready, Enumerable.Range(0, result.Songs.Length), out var ids);
                Require(playable == (expected.Length != 0) && ids.SequenceEqual(expected));
            });

        await test("search.boundary.raw-byte-and-term-limit", async () =>
        {
            foreach (var q in new[] { new string(' ', 513), new string('é', 257), new string('é', 256) + " ",
                string.Join(' ', Enumerable.Repeat("snow", 33)), "\ud800" })
            {
                var result = await filter.Find(q, default, ready);
                Require(result.Problem != null && result.Songs.Length == 0 && result.Links.Length == 0);
            }
            foreach (var q in new[] { new string('é', 256), new string(' ', 512), string.Join(' ', Enumerable.Repeat("snow", 32)) })
                Require((await filter.Find(q, default, ready)).Problem == null);
            Require((await filter.Find("   \n  ", default, ready)).Songs.Select(x => x.Track).SequenceEqual(tracks));
        });

        await test("search.boundary.whole-years-only", () =>
        {
            var tag = Tag(5, "Date") with { Year = 9999 };
            foreach (var value in new[] { "0", "10000", "-2", "9999-", "x", "+9999", "1--9999", "1-9999.0" })
                Require(!tag.Matches("year:" + value) && new MusicQuery("year:" + value).InvalidYear);
            Require(tag.Matches("year:1-9999") && tag.Matches("year:９９９９") && !tag.Matches("year:999"));
            return Task.CompletedTask;
        });

        await test("search.tags.multiple-genres-and-phrases", () =>
        {
            var tag = Tag(6, "Straße   d’Été") with { Genre = "Jazz", AdditionalGenres = ["Modern\tclassical", "Ambient"] };
            Require(tag.Matches("genre:ambient genre:jazz title:STRASSE genre:\"Modern   classical\" d’ete"));
            Require(!tag.Matches("genre:\"jazz modern\"") && !tag.Matches("genre:\"classical ambient\""));
            Require((tag with { Title = "missing:Snow" }).Matches("missing:Snow"));
            return Task.CompletedTask;
        });

        await test("search.tags.suppress-unproven-display-values", () =>
        {
            var tag = Tag(7, "Unavailable recording") with
            {
                TitleFromTag = false, Artist = "Unknown Artist", Album = "Unknown album", Format = "FLAC · 44 kHz",
                Genre = "https://fixture.invalid/tag", Extension = ".ogg"
            };
            foreach (string term in new[] { "unavailable", "artist:unknown", "album:unknown", "format:ogg",
                "codec:flac", "44", "fixture", tag.Id })
                Require(!tag.Matches(term));
            Require(!(tag with { TitleFromTag = null, Title = "Untitled" }).Matches("untitled"));
            Require(!(tag with { TitleFromTag = true, Title = @"C:\private\folder\song" }).Matches("private"));
            Require((tag with { ArtistID = "artist", AlbumID = "album" }).Matches("artist:unknown album:unknown"));
            return Task.CompletedTask;
        });

        await test("search.entry.native-binding-and-keyboard-help", () =>
        {
            using var stream = assembly.GetManifestResourceStream("MainWindow.xaml")!;
            var xml = XDocument.Load(stream).Descendants().ToArray();
            XNamespace x = "http://schemas.microsoft.com/winfx/2006/xaml";
            var field = xml.Single(t => (string?)t.Attribute(x + "Name") == "Search");
            Require(field.Name.LocalName == "TextBox" && (string?)field.Attribute("TextChanged") == "SearchChanged" &&
                (int?)field.Attribute("MaxLength") == MusicQuery.MaxBytes + 1 &&
                (string?)field.Attribute("SpellCheck.IsEnabled") == "False" &&
                ((string?)field.Attribute("AutomationProperties.HelpText"))?.Contains("F1") == true);
            var play = xml.Single(t => (string?)t.Attribute("AutomationProperties.AutomationId") == "PlayRow");
            Require((string?)play.Attribute("Click") == "PlayRow" && (string?)play.Attribute("IsEnabled") == "{Binding CanPlay}");
            return Task.CompletedTask;
        });

        await test("search.entry.local-import-without-title-tag", async () =>
        {
            var path = Path.Combine(folder, "HiddenSourceName.wav");
            await File.WriteAllBytesAsync(path, Vault.DiagnosticTone(580, 600));
            var imported = await device.Import(path, (_, _) => Task.FromResult(new MediaInfo(
                null, "Studio", null, null, null, null, 600, "16 bit", null, null)), default);
            Require(imported.Title == "HiddenSourceName" && imported.TitleFromTag == false && imported.Matches("artist:studio"));
            Require(!imported.Matches("hidden") && !imported.Matches("format:wav") && !imported.Matches("16"));
            var manifest = Library.Empty(Library.Device) with { Tracks = [imported] };
            using var store = new LibraryStore(Path.Combine(folder, "index"), Library.Device);
            store.Commit(manifest);
            var restored = store.Read()!.Tracks.Single();
            Require(!restored.Matches("hiddensourcename") && await device.Verify(restored, default));
        });

        await test("search.entry.saved-edition-playback-by-digest", async () =>
        {
            var local = new List<Track>();
            foreach (var frequency in new[] { 370, 410 })
            {
                var path = Path.Combine(folder, $"test-{frequency}.wav");
                await File.WriteAllBytesAsync(path, Vault.DiagnosticTone(frequency, 750));
                local.Add(await device.Import(path, (_, _) => Task.FromResult(new MediaInfo(
                    "Same title", "Same artist", "Same album", null, "Modern", 1999, 750, "16 bit", null, null)
                    { Codec = "PCM", Container = "WAV", AdditionalGenres = ["New"] }), default));
            }
            Require(local[0].Id != local[1].Id);
            var status = local.Select(x => x.Id).ToHashSet();
            var player = new WindowsLaunch([]);
            var app = (Library.Empty(player.Scope) with { Tracks = local.ToArray() }).Pin("Set", [local[1].Id, local[1].Id]);
            using var music = new MusicSearch(app, null, default);
            var hits = await music.Find("genre:new format:wav codec:pcm", new(MusicArea.Library, SavedOnly: true), status);
            Require(hits.Songs.Single().Track == local[1] && hits.TryQueue(app, null, status, [0], out _));
            var saved = await music.Find("title:same", new(MusicArea.Snapshot, app.Saved[0].Id.ToString(), true), status);
            Require(saved.TryQueue(app, null, status, [0, 1], out var ids));
            var queue = app.Queue.Enqueue(ids, Placement.Now);
            Require(queue.Entries.Length == 2 && queue.Entries[0].Id != queue.Entries[1].Id &&
                queue.Entries.All(e => e.TrackID == local[1].Digest));
            await using var bytes = await device.OpenVerified(app.Tracks.Single(x => x.Id == queue.Current!.TrackID), default);
            var actual = new byte[bytes.Length];
            await bytes.ReadExactlyAsync(actual);
            Require(actual.SequenceEqual(Vault.DiagnosticTone(410, 750)));
            Require(!saved.TryQueue(app.Unpin(app.Saved[0].Id), null, status, [0], out _));
            status.Remove(local[1].Id);
            Require(!saved.TryQueue(app, null, status, [0], out _) &&
                (await music.Find("", saved.Scope, status)).Songs.Length == 0);
        });

        await test("search.entry.study-repeated-occurrences", async () =>
        {
            var launch = new WindowsLaunch(["--study"]);
            var offline = new NoNetwork();
            Require(launch.Connection(new ScratchSecrets(), offline) == null && launch.Scope == original.Scope);
            var list = original.Playlists.Single();
            var ids = original.Tracks.Select(t => t.Id).ToHashSet();
            using var engine = new MusicSearch(original, null, default);
            var named = await engine.Find("title:studies", default, ids);
            Require(named.Links.Any(link => link.Area == MusicArea.Playlist && link.ID == list.Id.ToString()));
            var result = await engine.Find("format:wav codec:pcm", new(MusicArea.Playlist, list.Id.ToString()), ids);
            Require(result.Songs.Select(t => t.Occurrence).SequenceEqual(list.Entries.Select(x => (Guid?)x.Id)));
            Require(result.TryQueue(original, null, ids, [0, 2], out var selection));
            Require(selection.SequenceEqual(["t01", "t01"]) && offline.Requests == 0);
            Require(!result.TryQueue(original, null, ids, [1, 0], out _) &&
                !result.TryQueue(original, null, ids, [0, 0], out _) && !result.TryQueue(original, null, ids, [-1], out _) &&
                !result.TryQueue(original, null, ids, [result.Songs.Length], out _));
            Require(!result.TryQueue(original.Save(list with { Entries = [] }), null, ids, [0], out _));
        });

        await test("search.legacy.reinspect-only-user-selected-original", async () =>
        {
            var path = Path.Combine(folder, "legacy.wav");
            await File.WriteAllBytesAsync(path, Vault.DiagnosticTone(840, 850));
            var legacy = (await device.Import(path, (_, _) => Task.FromResult(new MediaInfo(
                null, null, null, null, null, null, 850, null, null, null)), default)) with { TitleFromTag = null };
            Require(!legacy.Matches("legacy") && !legacy.Matches("format:wav"));
            var fresh = await device.Import(path, (_, _) => Task.FromResult(new MediaInfo(
                "Glass", null, null, null, null, null, 850, null, null, null)
                { Codec = "PCM", Container = "WAV" }), default, [legacy]);
            Require(fresh.Matches("title:glass codec:pcm format:wav") && fresh.Digest == legacy.Digest &&
                device.PathFor(fresh) == device.PathFor(legacy) && !fresh.Matches("codec:wav"));
            var unchanged = await device.Import(path, (_, _) => throw new InvalidOperationException(), default, [fresh]);
            Require(unchanged == fresh);
        });

        await test("search.legacy.confirm-study-and-ignore-conflicting-digest", () =>
        {
            var copy = original.Tracks.Take(2).Select(t => t with { Codec = null, Container = null, TitleFromTag = null }).ToArray();
            copy[1] = copy[1] with { Digest = new string('0', 64) };
            var restored = Vault.RefreshStudy(original with { Tracks = copy }, default);
            Require(restored.Tracks[0].Matches("artist:\"Study Ensemble 1\" title:first codec:pcm format:wav"));
            Require(!restored.Tracks[1].Matches("format:wav") && restored.Queue == original.Queue);
            Require(ReferenceEquals(Vault.RefreshStudy(deviceState, default), deviceState));
            return Task.CompletedTask;
        });

        await test("search.context.recheck-source-and-occurrence-before-queue", async () =>
        {
            var list = Playlist.New("Local").Add([tracks[0].Id, tracks[0].Id], Duplicates.Keep);
            var app = (deviceState with { Tracks = [.. tracks] }).Save(list);
            using var music = new MusicSearch(app, null, default);
            var hits = await music.Find("", new(MusicArea.Playlist, list.Id.ToString()), ready);
            Require(hits.TryQueue(app, null, ready, [0], out _));
            list.Entries[0] = Occurrence.New(tracks[0].Id);
            Require(!hits.TryQueue(app, null, ready, [0], out _) && hits.TryQueue(app, null, ready, [1], out _));
            app.Tracks[0] = app.Tracks[0] with { Digest = tracks[1].Digest };
            Require(!hits.TryQueue(app, null, ready, [1], out _));
        });

        await test("search.context.album-artist-and-source-order", async () =>
        {
            var group = tracks.Select((track, i) => track with
                { ArtistID = i == 0 ? "source" : "other", AlbumID = i < 2 ? "record" : "other",
                  Album = i < 2 ? "Record" : "Other", Disc = 1, Number = 4 - i }).ToArray();
            var app = deviceState with { Tracks = group };
            using var music = new MusicSearch(app, null, default);
            var initial = await music.Find("", default, ready);
            Require(initial.Songs.Select(x => x.Track).SequenceEqual(group));
            var album = await music.Find("snow", new(MusicArea.Album, "record"), ready);
            Require(album.Songs.Select(x => x.Track).SequenceEqual([group[1], group[0]]) && album.Links.Length == 0);
            var artist = await music.Find("snow", new(MusicArea.Artist, "source"), ready);
            Require(artist.Songs.Single().Track == group[0] && artist.Links.Length == 0);
            var tags = await music.Find("album:record", default, ready);
            Require(tags.Links.Single() == new MusicLink(MusicArea.Album, "record", "Record"));
            Require(!album.Current(app, null) && !initial.Current(app, null));
        });

        await test("search.context.saved-copies-only-and-no-playlist-fallback", async () =>
        {
            var app = deviceState.Pin("Arcade", [tracks[2].Id, tracks[1].Id, tracks[2].Id])
                .Save(Playlist.New("Arcade").Add([tracks[0].Id], Duplicates.Keep));
            var known = new HashSet<string>(ready);
            known.Remove(tracks[1].Id);
            using var music = new MusicSearch(app, null, default);
            var result = await music.Find("arcade", new(MusicArea.Library, SavedOnly: true), known);
            Require(result.Songs.Single().Track == tracks[2] && result.Links.Single().Area == MusicArea.Snapshot);
            var wrong = await music.Find("", new(MusicArea.Playlist, app.Playlists[0].Id.ToString(), true), known);
            Require(wrong.Songs.Length == 0 && wrong.Links.Length == 0);
            var invalid = await music.Find("", new(MusicArea.Snapshot, app.Saved[0].Id.ToString()), known);
            Require(invalid.Songs.Length == 0 && invalid.Links.Length == 0);
        });

        await test("search.context.unavailable-and-ambiguous-recordings", async () =>
        {
            var conflicting = deviceState with { Tracks = [.. tracks, tracks[1] with { Title = "Conflict" }] };
            using var music = new MusicSearch(conflicting, null, default);
            var hits = await music.Find("snow", default, []);
            Require(hits.Songs.Single().Track == tracks[0] && hits.Playable == 0);
            Require(!hits.TryQueue(conflicting, null, ready, [0], out var selection) && selection.Length == 0);
            var changed = await music.Find("snow", default, ready);
            Require(changed.TryQueue(conflicting, null, ready, [0], out _));
        });

        await test("search.context.connected-person-no-metadata-or-art-fetch", async () =>
        {
            var traffic = new HomeTransport();
            using var session = traffic.Session();
            var live = await traffic.Library(session, 2);
            var combined = new ConnectedLibrary(traffic.Store, deviceState, live);
            int before = traffic.Requests;
            using var music = new MusicSearch(combined.View, live.Scope, session.Lifetime);
            var query = await music.Find("artist:fixture codec:pcm format:wav", default, ready);
            Require(query.Playable == live.Tracks.Length && query.Playable > 0 &&
                query.Songs.Select(x => x.Track.Id).SequenceEqual(live.Tracks.Select(t => t.Id)));
            Require(query.TryQueue(combined.View, live.Scope, ready, [0], out var selected) &&
                selected.Single() == live.Tracks[0].Id &&
                !query.TryQueue(combined.View, new string('0', 64), ready, [0], out _));
            Require((await music.Find("codec:wav", default, ready)).Songs.Length == 0);
            Require((await music.Find("title:synthetic", new(MusicArea.Library, SavedOnly: true), ready)).Songs.Length == 0);
            var current = await music.Find("artist:fixture", default, ready);
            Require(traffic.Requests == before && traffic.Gateway.Ranges == 0 && traffic.Gateway.Images == 0);
            session.Dispose();
            Require(!current.TryQueue(combined.View, live.Scope, ready, [0], out _));
            using var other = new MusicSearch(combined.View, new string('0', 64), default);
            Require((await other.Find("synthetic", default, ready)).Songs.Length == 0);
        });

        await test("search.context.dismissed-view-never-queues", async () =>
        {
            using var authorization = new CancellationTokenSource();
            using var music = new MusicSearch(deviceState, null, authorization.Token);
            var a = await music.Find("snow", default, ready);
            var b = await music.Find("snow", default, ready);
            Require(!a.TryQueue(deviceState, null, ready, [0], out _) && b.Current(deviceState, null));
            Require(!b.Current(deviceState with { Tracks = [.. tracks] }, null));
            music.Cancel();
            Require(!b.Current(deviceState, null));
            var c = await music.Find("snow", default, ready);
            authorization.Cancel();
            Require(!c.Current(deviceState, null));
            music.Dispose();
            Require(music.Cached == 0 && music.Characters == 0);
            try { await music.Find("", default, ready); throw new InvalidOperationException(); }
            catch (OperationCanceledException) { }
        });

        await test("search.context.full-queue-keeps-current-order", async () =>
        {
            var hits = await filter.Find("snow", default, ready);
            var big = new ListeningQueue().Enqueue(Enumerable.Repeat(tracks[2].Id, 99_999), Placement.Now);
            var app = deviceState with { Queue = big };
            Require(hits.TryQueue(app, null, ready, [0], out _) &&
                !hits.TryQueue(app, null, ready, [0, 1], out var conflict) && conflict.Length == 0);
            Require(app.Queue.Entries.Length == 99_999 && app.Queue.Current?.TrackID == tracks[2].Id);
        });

        await test("search.scale.cancel-supersede-and-bound-index-at-100k", async () =>
        {
            var app = deviceState with
            {
                Tracks = Enumerable.Range(1, 100_000).Select(i => Tag(i, $"Room {i}") with
                    { Artist = "Café Studio", Album = "Second light", Codec = "FLAC", Container = "ogg" }).ToArray()
            };
            using var music = new MusicSearch(app, null, default);
            using var stop = new CancellationTokenSource();
            var first = music.Find("room", default, [], stop.Token);
            stop.Cancel();
            var final = music.Find("cafe title:\"room 99999\" format:ogg", default, []);
            try { var old = await first; Require(!old.Current(app, null)); }
            catch (OperationCanceledException) { }
            var match = await final;
            Require(match.Current(app, null) && match.Songs.Single().Track == app.Tracks[99_998]);
            Require(music.Cached == MusicSearch.CacheLimit && music.Characters <= MusicSearch.CharacterLimit);
            var after = await music.Find("codec:ogg", default, []);
            Require(after.Songs.Length == 0 && !match.Current(app, null));
        });

        await test("search.scale.limit-long-tag-retention", async () =>
        {
            var album = new string('a', 512);
            var app = deviceState with { Tracks = Enumerable.Range(1, 8500).Select(i => Tag(i, album)).ToArray() };
            using var music = new MusicSearch(app, null, default);
            var result = await music.Find("zz", default, []);
            Require(result.Songs.Length == 0 && music.Cached < app.Tracks.Length &&
                music.Characters <= MusicSearch.CharacterLimit && music.Characters + album.Length > MusicSearch.CharacterLimit);
        });
    }
}
