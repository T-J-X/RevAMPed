using System.Text.Json;
using RevAMPed;

internal static class PlaylistRepairChecks
{
    private static void Require(bool condition)
    {
        if (!condition) throw new InvalidOperationException();
    }

    internal static async Task Run(Func<string, Func<Task>, Task> test, Library study, string directory)
    {
        var token = CancellationToken.None;
        var vault = new Vault(directory, Library.Device);
        var path = Path.Combine(directory, "original.wav");
        var bytes = Vault.DiagnosticTone(359, 120);
        await File.WriteAllBytesAsync(path, bytes);
        var tags = new MediaInfo("First title", "Original credit", "Album", "Album credit", "Genre",
            2026, 120, null, 4, 2, [10, 11, 12])
        {
            Advisory = ContentAdvisory.Explicit, Codec = "pcm", Container = "wav",
            Quality = new(16, 48000, 768), AdditionalGenres = ["Second genre"]
        };
        var first = await vault.Import(path, (_, _) => Task.FromResult(tags), token);
        var stale = first with { Bytes = first.Bytes + 2 };
        static Task<MediaInfo> NoProbe(string _, CancellationToken __) => throw new InvalidOperationException();
        var repeats = new[] { first.Id, first.Id };
        static string Snapshot(Library library) => JsonSerializer.Serialize(library);
        Library Curate(Library library, string title) =>
            library.Pin(title, repeats).Favourite(first.Id).Rate(first.Id, 9)
                .Save(Playlist.New(title).Add(repeats, Duplicates.Keep)) with
            {
                Queue = new ListeningQueue().Enqueue(repeats, Placement.Now) with { PositionMs = 40 }
            };

        await test("repair.W16.inspected-byte-count-only", async () =>
        {
            foreach (bool tagged in new[] { true, false })
            foreach (long delta in new long[] { -2, 2 })
            {
                var old = first with { TitleFromTag = tagged, Bytes = first.Bytes + delta, Title = "Retained" };
                Require(!await vault.Verify(old, token));
                var restored = await vault.Import(path, NoProbe, token, [old]);
                Require(restored == (old with { Bytes = first.Bytes }) && await vault.Verify(restored, token));
                Require(ReferenceEquals(restored, await vault.Import(path, NoProbe, token, [restored])));
                Require((await File.ReadAllBytesAsync(vault.CoverFor(restored))).SequenceEqual(tags.Thumbnail!));
            }
        });

        await test("repair.W16.reopen-keeps-private-order-and-device-pins", async () =>
        {
            var device = Curate(Library.Empty(Library.Device) with { Tracks = [stale] }, "Device order");
            var listener = new ConnectedCatalog(new string('d', 64), []) { ProfileScoped = true };
            var secrets = new ScratchSecrets();
            var profile = new ConnectedLibrary(secrets, device, listener);
            var privateState = Curate(profile.View, "Listener order");
            profile.Commit(privateState, _ => throw new InvalidOperationException());
            var restored = await vault.Import(path, NoProbe, token, [stale]);
            var correction = privateState with { Tracks = [restored] };
            try
            {
                profile.Commit(correction, _ => throw new IOException());
                throw new InvalidOperationException();
            }
            catch (IOException) { Require(profile.Device == device && profile.View == privateState); }
            using (var store = new LibraryStore(directory, Library.Device))
            {
                store.Commit(device);
                profile.Commit(correction, store.Commit);
            }
            using var reopened = new LibraryStore(directory, Library.Device);
            var saved = reopened.Read()!;
            Require(Snapshot(saved) == Snapshot(device with { Tracks = [first] }));
            Require(saved.UniqueSavedBytes() == bytes.Length && await vault.Verify(saved.Tracks.Single(), token));
            var same = new ConnectedLibrary(secrets, saved, listener);
            Require(Snapshot(same.View) == Snapshot(correction));
            var other = new ConnectedLibrary(secrets, saved, listener with { Scope = new string('e', 64) });
            Require(other.View.Playlists.Length == 0 && other.View.Saved.Length == 0 && other.View.Queue.Entries.Length == 0);
        });

        await test("repair.W16.damaged-copy-and-different-digest", async () =>
        {
            var altered = bytes.ToArray();
            altered[^4] ^= 1;
            var other = Path.Combine(directory, "other.wav");
            await File.WriteAllBytesAsync(other, altered);
            var newTags = tags with { Title = "Other", Thumbnail = [1, 2, 3] };
            var different = await vault.Import(other, (_, _) => Task.FromResult(newTags), token, [stale]);
            Require(different.Id != first.Id && different.Title == newTags.Title);
            await File.WriteAllBytesAsync(vault.PathFor(first), altered);
            Require(!await vault.Verify(first, token));
            var fixedCopy = await vault.Import(path, (_, _) => Task.FromResult(newTags), token, [stale]);
            Require(fixedCopy == first && await vault.Verify(fixedCopy, token));
            Require((await File.ReadAllBytesAsync(vault.CoverFor(first))).SequenceEqual(tags.Thumbnail!));
            Require((await File.ReadAllBytesAsync(path)).SequenceEqual(bytes));
        });

        var verified = study.Tracks.Select(x => x.Id).ToHashSet();
        await test("repair.W17.search-second-page-repeated-selection", async () =>
        {
            var list = Playlist.New("Entries").Add(Enumerable.Range(0, 332)
                .Select(i => study.Tracks[i % 3].Id), Duplicates.Keep);
            var library = study.Save(list);
            var scope = new MusicScope(MusicArea.Playlist, list.Id.ToString());
            const string query = "codec:pcm";
            using var worker = new MusicSearch(library, null, token);
            var before = await worker.Find(query, scope, verified);
            int[] selected = [160, 163, 164];
            static RowAnchor Anchor(MusicHit row, int index) => RowAnchor.For(row.Track.Id, row.Occurrence, index + 1);
            var anchors = selected.Select(i => Anchor(before.Songs[i], i)).ToArray();
            Require(anchors.Distinct().Count() == 3 && anchors[0].TrackID == anchors[1].TrackID);
            Require(before.TryQueue(library, null, verified, selected, out var ids));
            foreach (var destination in new[] { Playlist.New("New"), list })
            {
                var saved = library.Save(destination.Add(ids, Duplicates.Keep));
                Require(!before.TryQueue(saved, null, verified, selected, out _));
                using var refresh = new MusicSearch(saved, null, token);
                var after = await refresh.Find(query, scope, verified);
                Require(after.Current(saved, null) && after.Scope == scope);
                Require(selected.Select(i => Anchor(after.Songs[i], i)).SequenceEqual(anchors));
                Require(after.TryQueue(saved, null, verified, selected, out var current) && current.SequenceEqual(ids));
            }
        });

        foreach (bool daily in new[] { false, true })
            await test("repair.W17." + (daily ? "listen" : "song-mix") + "-after-save", () =>
            {
                var date = new DateOnly(2026, 12, 26);
                var request = new MixRequest(Song: daily ? null : study.Tracks[0]);
                MixBatch Present(Library library) => new(library, null, verified, date,
                    new Dictionary<string, ListeningEvidence>(), request, token);
                var prior = Present(study);
                var songs = prior.Selection.Items.Select(x => x.Track).ToArray();
                Require(prior.CanUse(study, null, verified, date, songs, false));
                var saved = study.Save(Playlist.New("Picks").Add(songs.Select(t => t.Id), Duplicates.Keep));
                Require(!prior.CanUse(saved, null, verified, date, songs, true));
                var current = Present(saved);
                var refreshed = current.Selection.Items.Select(x => x.Track).ToArray();
                Require(current.CanUse(saved, null, verified, date, refreshed, true));
                Require(refreshed.SequenceEqual(songs) && ReferenceEquals(study.Queue, saved.Queue));
                return Task.CompletedTask;
            });
    }
}
