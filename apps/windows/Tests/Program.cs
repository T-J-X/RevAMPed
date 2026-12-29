using System.Buffers.Binary;
using System.Reflection;
using System.Reflection.Metadata;
using System.Reflection.PortableExecutable;
using System.Resources;
using System.Security.Cryptography;
using System.Text.Json;
using RevAMPed;

if (args is ["--export-sleeves", var destination]) { StudyArtwork.Export(destination); return 0; }

var folder = Path.Combine(Path.GetTempPath(), $"revamped-test-{Guid.NewGuid():N}");
var date = new DateOnly(2026, 12, 26);
var token = CancellationToken.None;
var wave = Guid.NewGuid().ToString("N");
int passes = 0, failures = 0;
string build = Convert.ToHexStringLower(SHA256.HashData(File.ReadAllBytes(typeof(Library).Assembly.Location)))[..16];
void Result(string test, string status, string? fault = null) => Console.WriteLine(JsonSerializer.Serialize(new
{
    schema = 1, wave, utc = DateTime.UtcNow, platform = "windows", host = OperatingSystem.IsWindows() ? "windows" : "portable",
    build, scope = "synthetic-v1", test, status, fault, stage = test.Split('.')[0],
    expected = "assertions-pass", actual = status == "PASS" ? "assertions-pass" : "assertions-failed"
}));
async Task Test(string name, Func<Task> run)
{
    try { await run(); ++passes; Result(name, "PASS"); }
    catch (Exception e)
    {
        ++failures;
        // Fixed test names and exception class only, no paths, metadata or log payloads.
        Result(name, "FAILED", e is PlexException p ? p.Fault.ToString() : e.GetType().Name);
    }
}
Task Check(string name, Action run) => Test(name, () => { run(); return Task.CompletedTask; });
void Require(bool condition) { if (!condition) throw new InvalidOperationException(); }
async Task Reject<T>(Func<Task> run) where T : Exception
{
    try { await run(); }
    catch (T) { return; }
    throw new InvalidOperationException("Expected rejection");
}

try
{
    var study = new Vault(folder, Library.Study);
    var device = new Vault(folder, Library.Device);
    var original = await study.CreateStudy(token);
    var ids = original.Tracks.Select(x => x.Id).ToHashSet();
    var initial = original.Playlists.Single();
    var sample = original.Tracks[0];
    var queue = original.Queue;

    if (args is ["--missing-core"])
    {
        await Check("discovery.native-unavailable", () =>
        {
            var mix = Discovery.Create(original, ids, date);
            Require(mix.Items.Length == 0 && mix.Problem != null);
        });
        return failures;
    }

    if (args is ["--missing-signer"])
    {
        await Test("plex.signer-absent-preserves-local-library", async () =>
        {
            var offline = new NoNetwork();
            using var session = new PlexSession(new ScratchSecrets(), offline);
            try { await session.Authorize(true, _ => throw new InvalidOperationException(), token); }
            catch (PlexException ex) when (ex.Fault == PlexFault.Signer)
            {
                Require(offline.Requests == 0 && await study.Verify(sample, token));
                Require(Discovery.Create(original, ids, date).Items.Length > 0);
                return;
            }
            throw new InvalidOperationException();
        });
        return failures;
    }

    await PlexChecks.Run(Test);
    await ReviewChecks.Run(Test);
    await AdmissionChecks.Run(Test);
    await ProtectedAccountChecks.Run(Test);
    await GrantChecks.Run(Test);
    await TransferChecks.Run(Test);
    await HomeChecks.Run(Test);
    await RecoveryChecks.Run(Test);
    await MusicSearchChecks.Run(Test, original, Path.Combine(folder, "search"));
    await QueueUndoChecks.Run(Check, queue);
    await PlaybackSelectionChecks.Run(Test, Path.Combine(folder, "play-selection"));
    await PlaybackPositionChecks.Run(Check);
    await SongLabelChecks.Run(Test, original, Path.Combine(folder, "labels"));
    await MixChecks.Run(Check, Test, original);
    await PlaylistRepairChecks.Run(Test, original, Path.Combine(folder, "reimport"));
    await PresentationChecks.Run(Check, original);
    await HistoryChecks.Run(Check, original, ids, date);

    await Check("contract.study-and-palette", () =>
    {
        var prism = Prism.Tokens;
        Require(prism.SchemaVersion == 1 && prism.Name == "Prism Pulse");
        Require(prism.Motion is { DriftSeconds: 18, ReducedMotionDrift: false });
        Require(original.Scope == Library.Study && ids.Count == 18 && original.Tracks.GroupBy(t => t.AlbumID).Count() == 6);
        Require(original.Tracks.GroupBy(t => t.ArtistID).Count() == 5 && original.Favourites.Length == 3);
        Require(original.Playlists[0].Entries.Select(x => x.TrackID).SequenceEqual(["t01", "t07", "t01", "t10"]));
        foreach (var album in original.Tracks.DistinctBy(x => x.AlbumID)) Require(Sleeve.Compose(album).Count() >= 6);
    });

    await Test("fixture.wav-structure-amplitude-and-frequency", async () =>
    {
        foreach (var track in original.Tracks)
        {
            var bytes = await File.ReadAllBytesAsync(study.PathFor(track));
            Require(bytes.Length == 44 + 48000 * 12 * 2 && bytes.Length == track.Bytes);
            Require(bytes.AsSpan(0, 4).SequenceEqual("RIFF"u8) && bytes.AsSpan(8, 4).SequenceEqual("WAVE"u8));
            Require(BinaryPrimitives.ReadInt32LittleEndian(bytes.AsSpan(24, 4)) == 48000);
            Require(BinaryPrimitives.ReadInt16LittleEndian(bytes.AsSpan(34, 2)) == 16);
            int peaks = 0, previous = 0;
            for (int i = 44; i < bytes.Length; i += 2)
            {
                int value = BinaryPrimitives.ReadInt16LittleEndian(bytes.AsSpan(i, 2));
                if (i == 44 || i == bytes.Length - 2) Require(value == 0);
                Require(Math.Abs(value) <= 1500);
                if (previous <= 0 && value > 0) ++peaks;
                previous = value;
            }
            Require(Math.Abs(peaks / 12.0 - track.ToneHz!.Value) < .15);
            Require(await study.Verify(track, token));
        }
    });

    await Check("discovery.native-day-and-explainability", () =>
    {
        var first = Discovery.Create(original, ids, date);
        var second = Discovery.Create(original, ids, date);
        Require(first.Problem == null && first.Items.Length == 8 && first.Items.SequenceEqual(second.Items));
        var queued = original.Queue.Entries.Select(x => x.TrackID).ToHashSet();
        Require(first.Items.All(x => !queued.Contains(x.Track.Id) && original.Favourites.Contains(x.Evidence.Id) &&
            x.Reason.Length > 0 && ids.Contains(x.Track.Id)));
        Require(first.Items.DistinctBy(x => x.Track.Id).Count() == first.Items.Length);
        Require(!first.Items.SequenceEqual(Discovery.Create(original, ids, date.AddDays(1)).Items));
    });

    await Check("discovery.no-signal-no-hits", () =>
    {
        var empty = Discovery.Create(original with { Favourites = [] }, ids, date);
        Require(empty.Items.Length == 0 && empty.Problem == null);
        Require(Discovery.Create(original, new HashSet<string>(), date).Items.Length == 0);
        Require(Discovery.Create(original, ids, date, limit: 51).Problem != null);
    });

    await Check("discovery.playlist-context-and-revocation", () =>
    {
        var candidates = ids.Except(["t03", "t05", "t07"]).ToHashSet();
        var hits = Discovery.Create(original, candidates, date, initial.Id).Items;
        Require(hits.Length > 0 && hits.All(h => candidates.Contains(h.Track.Id) && candidates.Contains(h.Evidence.Id) &&
            initial.Entries.Any(x => x.TrackID == h.Evidence.Id) && initial.Entries.All(x => x.TrackID != h.Track.Id)));
        var stale = Discovery.Create(Library.Empty(Library.Device), ids, date, initial.Id);
        Require(stale.Problem != null && stale.Items.Length == 0);
        Require(Discovery.Create(original with { Playlists = [] }, ids, date, initial.Id).Problem != null);
    });

    await Check("playlist.duplicate-intent-and-queue-isolation", () =>
    {
        var repeat = initial.Entries[2];
        Require(initial.RepeatCount(["t01", "t02", "t02"]) == 2);
        Require(initial.Add(["t01", "t02", "t02"], Duplicates.Skip).Entries.Length == 5);
        Require(initial.Add(["t01", "t02", "t02"], Duplicates.Keep).Entries.Length == 7);
        var trimmed = initial.Remove(new HashSet<Guid> { repeat.Id });
        Require(trimmed.Entries[0].Id == initial.Entries[0].Id && trimmed.Entries.Length == 3);
        var changed = original.Save(trimmed);
        Require(changed.Queue.Entries.SequenceEqual(queue.Entries));
        Require(queue.Entries.All(x => !initial.Entries.Any(y => y.Id == x.Id)));
    });

    await Check("playlist.seed-7438-stable-block-moves", () =>
    {
        var random = new Random(7438);
        for (int pass = 0; pass < 500; ++pass)
        {
            var list = Playlist.New("Fixture").Add(Enumerable.Range(0, random.Next(1, 60))
                .Select(_ => original.Tracks[random.Next(0, 4)].Id), Duplicates.Keep);
            var set = list.Entries.Where(_ => random.Next(0, 2) == 0).Select(x => x.Id).ToHashSet();
            int step = pass % 2 == 0 ? 1 : -1;
            var actual = list.Move(set, step).Entries;
            Require(actual.Length == list.Entries.Length && actual.Select(x => x.Id).Distinct().Count() == actual.Length);
            foreach (bool chosen in new[] { true, false })
                Require(actual.Where(x => set.Contains(x.Id) == chosen).SequenceEqual(list.Entries.Where(x => set.Contains(x.Id) == chosen)));
            foreach (var x in actual.Where(x => set.Contains(x.Id)))
            {
                int distance = Array.IndexOf(actual, x) - Array.IndexOf(list.Entries, x);
                Require(distance == 0 || distance == step);
            }
        }
    });

    await Check("queue.batch-order-duplicate-restore", () =>
    {
        var changed = queue.Enqueue(["t03", "t04", "t03"], Placement.Next);
        Require(changed.Current == queue.Current && changed.Upcoming.Take(3).Select(x => x.TrackID).SequenceEqual(["t03", "t04", "t03"]));
        var now = changed.Enqueue(["t02", "t05"], Placement.Now);
        Require(now.Current?.TrackID == "t02" && now.Upcoming.First().TrackID == "t05");
        Require(now.Upcoming.Skip(1).SequenceEqual(changed.Upcoming));
        var removed = changed.RemoveUpcoming(new HashSet<Guid> { changed.CurrentID!.Value, changed.Upcoming[2].Id });
        Require(removed.CurrentID == changed.CurrentID && removed.Upcoming.First().TrackID == "t03");
        var shifted = removed.MoveUpcoming(new HashSet<Guid> { removed.Upcoming[1].Id }, -1);
        Require(shifted.CurrentID == removed.CurrentID && shifted.Upcoming[0].Id == removed.Upcoming[1].Id);
    });

    await Check("queue.shuffle-repeat-and-pass-boundary", () =>
    {
        var random = new Random(805);
        var shuffled = queue.Shuffle(random);
        Require(shuffled.Shuffle(random).Entries.SequenceEqual(queue.Entries));
        var advanced = shuffled.Advance(1)!.Enqueue(["t06", "t07"], Placement.Next);
        var restored = advanced.Shuffle(random);
        Require(restored.Current == advanced.Current && restored.Upcoming.Take(2).Select(x => x.TrackID).SequenceEqual(["t06", "t07"]));
        Require(restored.Entries.Take(2).SequenceEqual(advanced.Entries.Take(2)));
        var one = queue with { Repeat = RepeatMode.One };
        Require(one.Advance(1, completed: true)!.CurrentID == queue.CurrentID);
        Require(one.Advance(1)!.CurrentID != queue.CurrentID);
        var last = queue.Jump(queue.Entries.Last().Id);
        Require(last.Advance(1) == null);
        Require((last with { Repeat = RepeatMode.All }).Advance(1)!.CurrentID == queue.CurrentID);
    });

    await Check("transport.old-completion-and-aba", () =>
    {
        var guard = new PlaybackGeneration();
        var a = queue.Entries[0].Id;
        var secondA = queue.Entries[2].Id;
        var first = guard.Bind(a);
        var second = guard.Bind(secondA);
        Require(!guard.Accept(first, a) && guard.Accept(second, secondA) && !guard.Accept(second, a));
        var latest = guard.Bind(a);
        Require(!guard.Accept(first, a) && guard.Accept(latest, a));
        guard.Bind(null);
        Require(!guard.Accept(latest, a));
    });

    await Check("library.diacritics-rating-and-favourites", () =>
    {
        Require((sample with { Title = "Été à Tokyo" }).Matches("ete TOKYO"));
        Require((sample with { Year = null }).Matches("Electronic"));
        var rated = original.Rate(sample.Id, 7).Favourite(sample.Id);
        Require(rated.Ratings.Single().HalfStars == 7 && !rated.Favourites.Contains(sample.Id));
        Require(rated.Rate(sample.Id, null).Ratings.Length == 0);
    });

    await Test("state.cold-start-persistence-and-single-writer", async () =>
    {
        var first = original.Pin("Fixture", ["t01", "t02", "t01"]);
        var second = first.Pin("Other", ["t02"]);
        Require(first.UniqueSavedBytes() == second.UniqueSavedBytes());
        Require(second.Unpin(first.Saved[0].Id).UniqueSavedBytes() == sample.Bytes);
        var session = second with { Queue = queue.Shuffle(new Random(1)) with { PositionMs = 5100, Repeat = RepeatMode.All } };
        using (var store = new LibraryStore(folder, Library.Study))
        {
            store.Commit(original);
            store.Commit(session);
            await Reject<IOException>(() =>
            {
                using var duplicate = new LibraryStore(folder, Library.Study);
                return Task.CompletedTask;
            });
        }
        using var reopened = new LibraryStore(folder, Library.Study);
        var read = reopened.Read()!;
        Require(read.Queue.Entries.SequenceEqual(session.Queue.Entries) && read.Queue.PositionMs == 5100);
        Require(read.Queue.BeforeShuffle!.SequenceEqual(session.Queue.BeforeShuffle!) && read.Queue.Repeat == RepeatMode.All);
        Require(read.Saved.Last().TrackIDs.SequenceEqual(["t01", "t02", "t01"]));
        Require(!JsonSerializer.Serialize(read).Contains("IsPlaying", StringComparison.OrdinalIgnoreCase));
        using var separate = new LibraryStore(folder, Library.Device);
        Require(separate.Read() == null);
        await Reject<InvalidDataException>(() => { separate.Commit(read); return Task.CompletedTask; });
    });

    await Test("state.corrupt-scope-and-version-rejection", async () =>
    {
        using var store = new LibraryStore(folder, Library.Study);
        var path = Path.Combine(folder, Library.Study, "library.json");
        foreach (var rejected in new[]
        {
            original with { SchemaVersion = 2 }, original with { Scope = Library.Device },
            original with { Tracks = [sample with { Digest = "../other" }] },
            original with { Queue = queue with { CurrentID = Guid.NewGuid() } },
            original with { Queue = queue with { BeforeShuffle = [Guid.NewGuid()] } },
            original with { Playlists = [new(Guid.NewGuid(), "Broken", [initial.Entries[0], initial.Entries[0]])] }
        })
            await Reject<InvalidDataException>(() => { store.Commit(rejected); return Task.CompletedTask; });
        Require(store.Read()!.Queue.PositionMs == 5100);
        await File.WriteAllTextAsync(path, "{broken");
        await Reject<InvalidDataException>(() => Task.FromResult(store.Read()));
        Require(await File.ReadAllTextAsync(path) == "{broken");
    });

    await Test("original.integrity-and-repair", async () =>
    {
        var sourcePath = study.PathFor(sample);
        var before = SHA256.HashData(await File.ReadAllBytesAsync(sourcePath));
        Task<MediaInfo> Probe(string _, CancellationToken ct) => Task.FromResult(new MediaInfo(
            "Local fixture", null, null, null, null, null, null, null, null, null));
        var imported = await device.Import(sourcePath, Probe, token);
        Require(imported.Digest == sample.Digest && imported.Artist == null && imported.DurationMs == null);
        Require(await device.Verify(imported, token));
        var duplicate = await device.Import(sourcePath, Probe, token);
        Require(imported.Id == duplicate.Id && device.PathFor(duplicate) == device.PathFor(imported));
        var anotherName = Path.Combine(folder, "same-content.aiff");
        File.Copy(sourcePath, anotherName);
        var reused = await device.Import(anotherName, (_, _) => throw new InvalidOperationException(), token, [imported]);
        Require(device.PathFor(imported) == device.PathFor(reused));
        Require(Directory.EnumerateFiles(Path.Combine(folder, Library.Device, "Originals")).Count() == 1);
        var tampered = await File.ReadAllBytesAsync(device.PathFor(imported));
        tampered[^1] ^= 1;
        await File.WriteAllBytesAsync(device.PathFor(imported), tampered);
        Require(!await device.Verify(imported, token));
        await device.Import(sourcePath, Probe, token);
        Require(await device.Verify(imported, token));
        var after = SHA256.HashData(await File.ReadAllBytesAsync(sourcePath));
        Require(before.SequenceEqual(after));
        Require(!await device.Verify(sample, token));
    });

    await Test("original.measured-edition-and-stale-completion", async () =>
    {
        // A valid, short piece of the diagnostic tone. The decoder probe
        // reports no size. The vault must measure its own retained copy.
        var bytes = (await File.ReadAllBytesAsync(study.PathFor(sample), token))[..8864];
        BinaryPrimitives.WriteInt32LittleEndian(bytes.AsSpan(4), bytes.Length - 8);
        BinaryPrimitives.WriteInt32LittleEndian(bytes.AsSpan(40), bytes.Length - 44);
        string path = Path.Combine(folder, "short.wav");
        await File.WriteAllBytesAsync(path, bytes, token);
        var track = await device.Import(path, (_, _) => Task.FromResult(new MediaInfo(
            "Edition", null, null, null, null, null, null, null, null, null)), token);
        var updated = track with { Bytes = 8866 };
        Require(track.Bytes == 8864 && device.PathFor(updated) == device.PathFor(track));
        Require(await device.Verify(track, token) && !await device.Verify(updated, token));
        Require(!Vault.SameOriginal(track, updated) && !Vault.SameOriginal(track, track with { Bytes = 0 }));
        var catalog = new Dictionary<string, Track> { [track.Id] = updated };
        var verified = new HashSet<string>();
        Require(!Vault.ApplyVerification(verified, catalog, track, true) && verified.Count == 0);
        Require(!Discovery.Playable(updated, Library.Device, null, verified));
        catalog[track.Id] = track;
        Require(Vault.ApplyVerification(verified, catalog, track, true));
        Require(!Vault.ApplyVerification(verified, catalog, updated, false) && verified.Contains(track.Id));
        var library = Library.Empty(Library.Device) with { Tracks = [track] };
        var pinned = library.Pin("Edition", [track.Id]);
        Require(pinned.Unpin(pinned.Saved[0].Id).Saved.Length == 0 && await device.Verify(track, token));
        await File.WriteAllBytesAsync(device.PathFor(track), [.. bytes, 0, 0], token);
        Require(!await device.Verify(track, token) && !await device.Verify(updated, token));
        Require(!Vault.ApplyVerification(verified, catalog, track, false) && verified.Count == 0);
    });

    await Check("transport.command-current-edition-and-readable-lease", () =>
    {
        var current = new Occurrence(Guid.NewGuid(), sample.Id);
        bool Admit(Track? latest, bool readable = true) =>
            PlaybackGeneration.CanDispatch(current, sample, current, latest, readable);
        Require(Admit(sample) && Admit(sample with { Title = "New tags" }));
        Require(!Admit(null) && !Admit(sample, false) && !Admit(sample with { Bytes = sample.Bytes + 2 }));
        Require(!Admit(sample with { Extension = ".m4a" }) && !Admit(sample with { Digest = new string('f', 64) }));
        Require(!PlaybackGeneration.CanDispatch(current, sample, current with { Id = Guid.NewGuid() }, sample, true));
        var remote = sample with { Id = "plex-example", ToneHz = null };
        var issued = current with { TrackID = remote.Id };
        Require(PlaybackGeneration.CanDispatch(issued, remote, issued, remote, true));
        Require(!PlaybackGeneration.CanDispatch(issued, remote, issued, remote with { }, true));
        bool active = true;
        using var stream = new PlexReadStream(1, "audio/wav", token, token, (_, _, _) => throw new InvalidOperationException(),
            () => active, new StreamEntity());
        Require(stream.CanDispatch);
        active = false;
        Require(!stream.CanDispatch && !PlaybackGeneration.CanDispatch(issued, remote, issued, remote, stream.CanDispatch));
    });

    await Test("original.cancellation-and-format-rejection", async () =>
    {
        var path = study.PathFor(sample);
        using var interrupted = new CancellationTokenSource();
        await Reject<OperationCanceledException>(() => device.Import(path, (_, _) =>
        {
            interrupted.Cancel();
            return Task.FromResult(new MediaInfo("Discard", null, null, null, null, null, null, null, null, null));
        }, interrupted.Token));
        await Reject<NotSupportedException>(() => device.Import(path, (_, _) => throw new NotSupportedException(), token));
        Require(!Directory.EnumerateFiles(Path.Combine(folder, Library.Device, "Originals"), "*.part*").Any());
        Require(await study.Verify(sample, token));
    });

    await Check("appearance.system-priority-and-semantic-contrast", () =>
    {
        double L(string hex)
        {
            double Channel(int i)
            {
                double c = Convert.ToByte(hex.Substring(i, 2), 16) / 255.0;
                return c <= .04045 ? c / 12.92 : Math.Pow((c + .055) / 1.055, 2.4);
            }
            return Channel(1) * .2126 + Channel(3) * .7152 + Channel(5) * .0722;
        }
        double Ratio(string a, string b) => (Math.Max(L(a), L(b)) + .05) / (Math.Min(L(a), L(b)) + .05);
        foreach (bool dark in new[] { true, false })
        {
            var palette = Palette.For(dark);
            foreach (string ink in new[] { palette.Ink, palette.Muted, palette.Accent })
                Require(Ratio(ink, palette.Canvas) >= Prism.Tokens.Contrast.BodyMinimum);
            Require(Ratio(palette.Emphasis, palette.OnEmphasis) >= Prism.Tokens.Contrast.BodyMinimum);
        }
        Require(EffectPolicy.Resolve(new(), true, true, true, true, false) == new EffectPolicy(false, false, false));
        Require(EffectPolicy.Resolve(new(), false, false, false, true, false) == new EffectPolicy(false, false, true));
        Require(!EffectPolicy.Resolve(new(), false, true, true, false, false).Glass);
        Require(!EffectPolicy.Resolve(new(), false, true, true, true, true).Motion);
    });

    if (args is ["--package", var output, var icon])
    {
        await Check("windows.package-c17-mix-and-label-links", () =>
        {
            using var desktop = new PEReader(File.OpenRead(Path.Combine(output, "RevAMPed.Windows.dll")));
            var metadata = desktop.GetMetadataReader();
            var controller = metadata.TypeDefinitions.Select(h => metadata.GetTypeDefinition(h))
                .Single(t => metadata.GetString(t.Name) == "MainWindow" && metadata.GetString(t.Namespace) == "RevAMPed");
            var methods = controller.GetMethods().Select(h => metadata.GetString(metadata.GetMethodDefinition(h).Name)).ToHashSet();
            Require(methods.IsSupersetOf(["SongLabelSettings", "AppendSongLabels", "OpenSongMix", "CanMakeSongMix",
                "PrepareMix", "DailyHero", "MixContents", "UseMix", "EndMix"]));
            var references = new HashSet<string>();
            foreach (var handle in metadata.MemberReferences)
            {
                var member = metadata.GetMemberReference(handle);
                if (member.Parent.Kind != HandleKind.TypeReference) continue;
                var type = metadata.GetTypeReference((TypeReferenceHandle)member.Parent);
                if (metadata.GetString(type.Namespace) == "RevAMPed")
                    references.Add(metadata.GetString(type.Name) + "." + metadata.GetString(member.Name));
            }
            Require(references.IsSupersetOf(["MixBatch.CanUse", "MixBatch.Current", "Discovery.Playable",
                "Vault.SameOriginal", "Vault.ApplyVerification", "PlaybackGeneration.CanDispatch", "PlexReadStream.get_CanDispatch",
                "SongLabels.For", "SongLabels.After", "SourceQuality.FromWindows", "ListeningHistory.MixEvidence"]));
        });
        await Check("windows.package-search-recovery-queue-links", () =>
        {
            // Binary linkage only. Executing the WPF event handlers needs
            // the Windows desktop runtime and is separately qualified.
            var listening = File.ReadAllBytes(Path.Combine(output, "RevAMPed.Listening.dll"));
            Require(SHA256.HashData(listening).SequenceEqual(SHA256.HashData(
                File.ReadAllBytes(typeof(MusicSearch).Assembly.Location))));
            using var binary = new PEReader(File.OpenRead(Path.Combine(output, "RevAMPed.Windows.dll")));
            var metadata = binary.GetMetadataReader();
            var calls = new HashSet<string>();
            foreach (var handle in metadata.MemberReferences)
            {
                var member = metadata.GetMemberReference(handle);
                if (member.Parent.Kind != HandleKind.TypeReference) continue;
                var type = metadata.GetTypeReference((TypeReferenceHandle)member.Parent);
                if (metadata.GetString(type.Namespace) != "RevAMPed") continue;
                calls.Add(metadata.GetString(type.Name) + "." + metadata.GetString(member.Name));
            }
            Require(calls.IsSupersetOf(["MusicSearch.Find", "MusicSearch.Cancel", "MusicResults.TryQueue",
                "MusicResults.Current", "ServiceRecovery.Notice", "ServiceRecovery.Retry",
                "QueueEdits.Edited", "QueueEdits.Navigated", "QueueEdits.Clear", "QueueEdits.Restore",
                "PlaybackSelection.TryStart", "PlaybackSelection.Cancel", "PlaybackAvailability.For",
                "QueueSelection.Capture", "QueueSelection.Current", "PlaybackSelection.TryAppend", "PlaybackSelection.SavedChanged",
                "PlaybackSelection.get_PendingRequest", "PlaybackSelection.TryCancel",
                "PlaybackSelection.DeferEnd", "PlaybackSelection.TakeEnd", "PlaybackSelection.QueueChanged",
                "PlaybackPosition.Begin", "PlaybackPosition.Confirm", "PlaybackPosition.Reject",
                "PlaybackPosition.get_Target", "PlaybackPosition.get_CanPlay", "PlaybackPosition.CanFinish",
                "PlaybackPosition.TryStart", "PlaybackPosition.ObservePlayback"]));
        });
        await Check("windows.package-home-prompt-compiled", () =>
        {
            var application = Assembly.LoadFile(Path.GetFullPath(Path.Combine(output, "RevAMPed.Windows.dll")));
            using var stream = application.GetManifestResourceStream("RevAMPed.Windows.g.resources")!;
            using var reader = new ResourceReader(stream);
            var entries = reader.GetEnumerator();
            while (entries.MoveNext()) if ((string)entries.Key == "homepinprompt.baml") return;
            throw new InvalidDataException();
        });
        await Check("windows.package-pinned-crypto-x64", () =>
        {
            using var native = new PEReader(File.OpenRead(Path.Combine(output, "libsodium.dll")));
            Require(native.PEHeaders.CoffHeader.Machine == Machine.Amd64 && native.PEHeaders.IsDll);
            var signing = Path.Combine(output, "NSec.Cryptography.dll");
            Require(SHA256.HashData(File.ReadAllBytes(signing)).SequenceEqual(
                SHA256.HashData(File.ReadAllBytes(typeof(NSec.Cryptography.SignatureAlgorithm).Assembly.Location))));
            var deps = File.ReadAllText(Path.Combine(output, "RevAMPed.Windows.deps.json"));
            Require(deps.Contains("NSec.Cryptography/26.4.0") && deps.Contains("libsodium/1.0.22"));
        });
        await Check("windows.package-identity-entrypoint-and-art", () =>
        {
            using var host = new PEReader(File.OpenRead(Path.Combine(output, "RevAMPed.Windows.exe")));
            using var core = new PEReader(File.OpenRead(Path.Combine(output, "PrismCore.dll")));
            Require(host.PEHeaders.CoffHeader.Machine == Machine.Amd64 && core.PEHeaders.CoffHeader.Machine == Machine.Amd64);
            Require(host.PEHeaders.PEHeader?.Subsystem == Subsystem.WindowsGui && core.PEHeaders.IsDll);
            var assembly = Assembly.LoadFile(Path.GetFullPath(Path.Combine(output, "RevAMPed.Windows.dll")));
            using var stream = assembly.GetManifestResourceStream("RevAMPed.Windows.g.resources")!;
            using var resources = new ResourceReader(stream);
            var entries = resources.GetEnumerator();
            var keys = new HashSet<string>();
            while (entries.MoveNext())
            {
                keys.Add((string)entries.Key);
                if ((string)entries.Key == "brand.png")
                {
                    using var embedded = (Stream)entries.Value!;
                    Require(SHA256.HashData(embedded).SequenceEqual(SHA256.HashData(File.ReadAllBytes(icon))));
                }
            }
            Require(keys.IsSupersetOf(["app.baml", "mainwindow.baml", "brand.png"]));
        });
    }
}
catch (Exception e)
{
    failures++;
    Result("harness", "FAILED", e.GetType().Name);
}
finally
{
    if (Directory.Exists(folder)) Directory.Delete(folder, true);
    Console.WriteLine(JsonSerializer.Serialize(new { schema = 1, wave, utc = DateTime.UtcNow, passes, failures }));
}
return failures == 0 ? 0 : 1;
