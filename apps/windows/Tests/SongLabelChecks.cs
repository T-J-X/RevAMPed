using System.Globalization;
using System.Text;
using System.Text.Json;
using System.Text.Json.Nodes;
using System.Xml.Linq;
using RevAMPed;

internal static class SongLabelChecks
{
    private static void Require(bool value) { if (!value) throw new InvalidOperationException(); }

    private sealed class Tags(SyntheticPlex gateway) : DelegatingHandler(gateway)
    {
        protected override async Task<HttpResponseMessage> SendAsync(HttpRequestMessage request, CancellationToken ct)
        {
            var reply = await base.SendAsync(request, ct);
            if (request.RequestUri!.AbsolutePath != "/library/sections/9/all") return reply;
            var json = JsonNode.Parse(await reply.Content.ReadAsByteArrayAsync(ct))!;
            var item = json["MediaContainer"]!["Metadata"]![0]!;
            bool first = item["ratingKey"]!.ToString() == "14";
            var media = item["Media"]![0]!;
            item["originalTitle"] = first ? "First credit" : "Different credit";
            item["parentRatingKey"] = first ? 19 : 20;
            item["contentRating"] = first ? " Explicit " : "TV-MA";
            item["userRating"] = first ? 9.0 : 1.5;
            media["bitrate"] = 192;
            media["Part"]![0]!["Stream"] = first
                ? JsonNode.Parse("""[{"streamType":2,"codec":"pcm_s16le","samplingRate":"48000","bitDepth":16,"bitrate":768}]""")
                : JsonNode.Parse("""[{"streamType":2,"codec":"unsupported","samplingRate":"unknown","bitDepth":0}]""");
            reply.Content.Dispose();
            reply.Content = new StringContent(json.ToJsonString(), Encoding.UTF8, "application/json");
            return reply;
        }
    }

    internal static async Task Run(Func<string, Func<Task>, Task> test, Library study, string folder)
    {
        var defaults = new Preferences();
        var all = defaults with { ShowCodec = true, ShowQuality = true };
        var sample = study.Tracks[0];
        await test("labels.defaults.legacy-settings", () =>
        {
            var before = JsonSerializer.Deserialize<Preferences>("""{"volume":0.19,"motion":false}""", JsonSerializerOptions.Web)!;
            Require(before.ShowExplicit && !before.ShowQuality && !before.ShowCodec && before.Volume == .19 && !before.Motion);
            Require(SongLabels.For(sample, before).Text == "" && SongLabels.For(sample, before).Spoken == "");
            Require(SongLabels.For(sample with { Advisory = ContentAdvisory.Explicit }, before).Text == "Explicit");
            Require(SongLabels.For(sample with { Advisory = ContentAdvisory.Clean }, before).Text == "");
            return Task.CompletedTask;
        });
        await test("labels.advisory.text-only", () =>
        {
            Require(SongLabels.Declared(" explicit \n") == ContentAdvisory.Explicit &&
                SongLabels.Declared("CLEAN") == ContentAdvisory.Clean);
            foreach (var unsupported in new[] { null, "", "1", "2", "E", "yes", "TV-MA", "Explicit lyrics",
                "explicit" + new string(' ', 57) })
                Require(SongLabels.Declared(unsupported) == null);
            foreach (string json in new[] { "{}", """{"contentRating":2}""", """{"contentRating":true}""", """{"contentRating":{}}""" })
                Require(PlexTags.Advisory(Wire.Parse(Encoding.UTF8.GetBytes(json))) == null);
            var none = sample with { Title = "Explicit title", Codec = null, Container = "flac", Quality = null, Format = "24 bit" };
            Require(SongLabels.For(none, all).Text.Length == 0 && SongLabels.For(none, all).After("Play") == "Play");
            var manifest = JsonSerializer.SerializeToNode(sample with { Advisory = ContentAdvisory.Explicit })!;
            Require(manifest["Advisory"]!.GetValue<string>() == "explicit" &&
                manifest.Deserialize<Track>()!.Advisory == ContentAdvisory.Explicit);
            manifest["Advisory"] = 1;
            Require(manifest.Deserialize<Track>()!.Advisory == null);
            return Task.CompletedTask;
        });

        await test("labels.codec.known-identifiers-only", () =>
        {
            string[] raw = ["alac", " FLAC ", "lpcm", "pcm", "pcm_s16le", "pcm_s24le", "pcm_s32le",
                "pcm_s16be", "pcm_s24be", "pcm_s32be", "pcm_f32le", "pcm_f64le", "mp3", ".mp3",
                "AAC", "aac-lc", "he-aac", "aac-eld", "opus", "vorbis", "wavpack", "ape", "tta",
                "ac-3", "ac3", "eac3", "ec-3"];
            var expected = new[] { "ALAC", "FLAC" }.Concat(Enumerable.Repeat("PCM", 10))
                .Concat(["MP3", "MP3", "AAC", "AAC", "HE-AAC", "AAC-ELD", "Opus", "Vorbis", "WavPack",
                    "APE", "TTA", "AC-3", "AC-3", "E-AC-3", "E-AC-3"]);
            Require(raw.Select(SongLabels.CompactCodec).SequenceEqual(expected));
            foreach (var other in new[] { null, "wav", "ogg", "mp4", "aac-something", "codec:flac", ".flac", "file.wav", new string(' ', 34) + "pcm" })
                Require(SongLabels.CompactCodec(other) == null);
            return Task.CompletedTask;
        });

        await test("labels.quality.locales-limits-and-bitrate-fallback", () =>
        {
            string Text(SourceQuality? quality, string locale = "en-US") => SongLabels.For(
                sample with { Quality = quality }, defaults with { ShowQuality = true }, CultureInfo.GetCultureInfo(locale)).Text;
            Require(Text(new(24, 44100, 1200)) == "24-bit · 44.1 kHz");
            Require(Text(new(null, 44123, 192), "fr-FR") == "44,123 kHz");
            Require(Text(new(64, 1536000, 0)) == "64-bit · 1536 kHz" && Text(new(1, 1000, null)) == "1-bit · 1 kHz");
            Require(Text(new(65, 999, 192)) == "192 kbps" && Text(new(0, 1536001, 1000000)) == "1000000 kbps");
            Require(Text(new(null, double.NaN, 0)) == "" && Text(new(-1, double.PositiveInfinity, 1000001)) == "");
            Require(Text(SourceQuality.FromWindows(0, 0, 191900)) == "192 kbps");
            Require(SourceQuality.FromWindows(0, 0, 0) == null && SourceQuality.FromWindows(16, 48000, 768000) == sample.Quality);
            return Task.CompletedTask;
        });

        await test("labels.accessibility.independent-and-spoken", () =>
        {
            foreach (int combination in Enumerable.Range(0, 8))
            {
                var options = new Preferences { ShowExplicit = (combination & 1) != 0, ShowCodec = (combination & 2) != 0,
                    ShowQuality = (combination & 4) != 0 };
                var line = SongLabels.For(sample with { Advisory = ContentAdvisory.Explicit }, options);
                Require(line.Text.Contains("Explicit") == options.ShowExplicit &&
                    line.After("Play").Contains("Explicit content") == options.ShowExplicit &&
                    line.Text.Contains("PCM") == options.ShowCodec && line.Spoken.Contains("Source codec PCM") == options.ShowCodec &&
                    line.Text.Contains("16-bit · 48 kHz") == options.ShowQuality &&
                    line.Spoken.Contains("16 bit, 48 kilohertz") == options.ShowQuality &&
                    !line.Text.Contains("lossless", StringComparison.OrdinalIgnoreCase));
            }
            using var markup = typeof(SongLabelChecks).Assembly.GetManifestResourceStream("MainWindow.xaml")!;
            var nodes = XDocument.Load(markup).Descendants();
            Require(nodes.Any(node => (string?)node.Attribute("Text") == "{Binding LabelText}" &&
                (string?)node.Attribute("AutomationProperties.Name") == "{Binding LabelSpeech}"));
            return Task.CompletedTask;
        });

        await test("labels.entry.generated-local-reopen", async () =>
        {
            var app = new WindowsLaunch([]);
            var vault = new Vault(folder, app.Scope);
            var file = Path.Combine(folder, "Explicit.wav");
            await File.WriteAllBytesAsync(file, Vault.DiagnosticTone(375, 520));
            var original = await vault.Import(file, (_, _) => Task.FromResult(
                new MediaInfo(null, null, null, null, null, null, 520, "Technical details", null, null)
                { Quality = new(16, 48000, 768), Codec = "pcm", Container = "wav" }), default);
            Require(original.Advisory == null && SongLabels.For(original, defaults).Text.Length == 0);
            var options = all with { ShowExplicit = false };
            var state = Library.Empty(app.Scope) with { Tracks = [original], Options = options };
            using (var writer = new LibraryStore(folder, app.Scope)) writer.Commit(state);
            using var reader = new LibraryStore(folder, app.Scope);
            var saved = reader.Read()!;
            Require(saved.Options == options && SongLabels.For(saved.Tracks.Single(), saved.Options).Text == "PCM · 16-bit · 48 kHz");
            Require(await vault.Verify(saved.Tracks.Single(), default));
        });

        await test("labels.entry.plex-structured-tags-and-compilation-credits", async () =>
        {
            var store = new ScratchSecrets();
            var clock = new TrialClock();
            var gateway = new SyntheticPlex(store, clock);
            using var session = new WindowsLaunch([]).Connection(store, new Tags(gateway), clock, clock.Pause)!;
            var library = await gateway.Load(session);
            var first = library.Tracks[0];
            var second = library.Tracks[1];
            Require(first.ProviderHalfStars == 9 && second.ProviderHalfStars == null);
            Require(SongLabels.For(first, all).Text == "Explicit · PCM · 16-bit · 48 kHz");
            Require(SongLabels.For(second, all).Text == "192 kbps" && second.Advisory == null);
            Require(first.ArtistID == second.ArtistID && first.Artist != second.Artist);
            var view = new ConnectedLibrary(store, Library.Empty(Library.Device), library);
            var day = new DateOnly(2026, 12, 26);
            var suggestions = Discovery.Build(view.View, view.Scope, new HashSet<string>(), day,
                new Dictionary<string, ListeningEvidence>(), new());
            Require(suggestions.Items.Single().Track.Id == first.Id && suggestions.Items[0].Reason == "You rated this highly");
            var around = Discovery.Build(view.View, view.Scope, new HashSet<string>(), day,
                new Dictionary<string, ListeningEvidence>(), new(Song: first));
            Require(around.Items.Length == 0 && gateway.Ranges == 0 && gateway.Images == 0);
        });
    }
}
