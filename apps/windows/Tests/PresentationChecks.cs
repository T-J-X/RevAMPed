using System.Xml.Linq;
using RevAMPed;

// Portable WPF layout decisions and resource contracts. Actual keyboard,
// text scaling, screen reader and pixel behaviour still require Windows.
internal static class PresentationChecks
{
    private static void Require(bool condition)
    {
        if (!condition) throw new InvalidOperationException();
    }

    internal static async Task Run(Func<string, Action, Task> check, Library original)
    {
        await check("review.W9.work-area-and-extreme-scale", () =>
        {
            foreach (var (width, height) in new[] { (480, 320), (640, 480), (800, 600), (1280, 720), (1920, 1080) })
            {
                var minimum = WindowFit.Minimum(width, height);
                Require(minimum.Width < width && minimum.Width <= 624 &&
                    minimum.Height < height && minimum.Height <= 444);
                foreach (var scale in new[] { 1.0, 1.12, 1.5, 2.25, 2.52 })
                {
                    var fit = WindowFit.Measure(width, height, scale);
                    Require(fit.Width >= 466 && fit.Height >= 340);
                    if (width >= 466 * scale + 19) Require(fit.Width * scale <= width);
                    if (height >= 340 * scale + 19) Require(fit.Height * scale <= height);
                    Require(WindowFit.Columns(fit.Width - 130) is >= 2 and <= 7);
                }
            }
            Require(WindowFit.Measure(800, 600, 2.52) is { Small: true, Narrow: true, Compact: true });
            Require(!WindowFit.Measure(1200, 800, 1).Compact);
        });
        await check("review.W9.reflow-retains-list-viewport", () =>
        {
            foreach (int pixels in new[] { 130, 144, 190, 280, 500, 900 })
            {
                var room = pixels - WindowFit.HeaderCap(pixels) - WindowFit.FooterCap(pixels);
                Require(room >= pixels * .34 && room >= 44);
            }
        });
        await check("review.W9.selection-follows-repeated-occurrence", () =>
        {
            var playlist = original.Playlists.Single();
            var target = playlist.Entries[2];
            var previous = RowAnchor.For(target.TrackID, target.Id, 3);
            var reordered = playlist.Move(new HashSet<Guid> { target.Id }, -1).Entries;
            var selected = reordered.Select((e, i) => RowAnchor.For(e.TrackID, e.Id, i + 1)).ToArray();
            Require(Array.IndexOf(selected, previous) == 1 && selected.Count(x => x == previous) == 1);
            Require(RowAnchor.For(target.TrackID, null, 1) != RowAnchor.For(target.TrackID, null, 3));
        });
        await check("review.W10.admitted-bgra-sample", () =>
        {
            var pixels = new byte[ArtworkPalette.Side * ArtworkPalette.Side * 4];
            for (int i = 0; i < pixels.Length / 4; i++)
            {
                byte[] bgra = i switch
                {
                    < 100 => [255, 0, 0, 0],
                    < 350 => [64, 33, 208, 255],
                    < 450 => [127, 241, 4, 200],
                    _ => [112, 113, 110, 255]
                };
                bgra.CopyTo(pixels, i * 4);
            }
            Require(ArtworkPalette.Sample(pixels).SequenceEqual(["#D02140", "#04F17F", Prism.Tokens.Ink]));
            Array.Fill(pixels, (byte)255);
            Require(ArtworkPalette.Sample(pixels).SequenceEqual([Prism.Tokens.Azure, Prism.Tokens.Orchid, Prism.Tokens.Ink]));
        });
        await check("review.W10.stale-album-scope-colour-and-contrast", () =>
        {
            var local = original.Tracks.First();
            var selected = local with { Id = "plex-synthetic-1" };
            var enabled = EffectPolicy.Resolve(new(), false, true, true, true, false);
            var disabled = EffectPolicy.Resolve(new(ArtworkColour: false), false, true, true, true, false);
            var contrast = EffectPolicy.Resolve(new(), true, true, true, true, false);
            string key = selected.AlbumKey;
            Require(ArtworkPalette.CanApply(selected, key, enabled, true, default));
            Require(!ArtworkPalette.CanApply(local, key, enabled, true, default));
            Require(!ArtworkPalette.CanApply(selected, key, enabled, false, default));
            Require(!ArtworkPalette.CanApply(selected, "other", enabled, true, default));
            Require(!ArtworkPalette.CanApply(selected, key, enabled, true, new CancellationToken(true)));
            Require(!ArtworkPalette.CanApply(selected, key, disabled, true, default));
            Require(!ArtworkPalette.CanApply(selected, key, contrast, true, default));
        });
        await check("review.C12a.occurrence-labels-and-spoken-time", () =>
        {
            var track = original.Tracks[0];
            string first = ListeningLabels.Row(track, 1, 4, "Next");
            string third = ListeningLabels.Row(track, 3, 4, "");
            Require(first.Contains("1 of 4, Next") && third.EndsWith("3 of 4"));
            Require(first.Contains(track.DisplayArtist) && first.Contains(track.DisplayAlbum));
            Require(ListeningLabels.Seek(65_400, 3661000) ==
                "1 minute 5 seconds elapsed of 1 hour 1 minute 1 second");
            Require(ListeningLabels.Seek(0, null) == "0 seconds elapsed, duration unknown");
            foreach (var ms in new[] { 0, 209, 2600, 45_432, 3_702_017 })
                Require(ListeningLabels.Milliseconds(ms / 1000d) == ms);
        });
        await check("source.selection-progress-independent-of-dock-and-import", () =>
        {
            using var stream = typeof(PresentationChecks).Assembly.GetManifestResourceStream("MainWindow.xaml");
            XNamespace x = "http://schemas.microsoft.com/winfx/2006/xaml";
            var main = XDocument.Load(stream!);
            XElement Named(string name) => main.Descendants().Single(el => (string?)el.Attribute(x + "Name") == name);
            var progress = Named("SelectionProgress");
            Require(progress.Parent == Named("Root") && (string?)progress.Attribute("Visibility") == "Collapsed");
            Require(Named("Toggle").Ancestors().Contains(Named("Dock")) &&
                (string?)Named("Toggle").Attribute("Click") == "ToggleClicked");
            foreach (var sibling in new[] { "Dock", "Notice" })
                Require((string?)progress.Attribute("Grid.Row") != (string?)Named(sibling).Attribute("Grid.Row"));
            var message = Named("SelectionMessage");
            Require(message.Ancestors().Contains(progress) && Named("SelectionCancel").Ancestors().Contains(progress) &&
                (string?)message.Attribute("TextWrapping") == "Wrap" &&
                (string?)message.Attribute("AutomationProperties.LiveSetting") == "Polite");
        });
        await check("source.C12a.xaml-focus-toggle-seek-and-automation-contract", () =>
        {
            XNamespace x = "http://schemas.microsoft.com/winfx/2006/xaml";
            XDocument Markup(string resource)
            {
                using var stream = typeof(PresentationChecks).Assembly.GetManifestResourceStream(resource);
                return XDocument.Load(stream!);
            }
            XDocument app = Markup("App.xaml"), main = Markup("MainWindow.xaml");
            XElement Named(XDocument file, string name) =>
                file.Descendants().Single(node => (string?)node.Attribute(x + "Name") == name);
            Require(Named(main, "Viewport").Name.LocalName == "ScrollViewer");
            Require(Named(main, "Shuffle").Name.LocalName == "ToggleButton" &&
                Named(main, "Repeat").Name.LocalName == "ToggleButton" &&
                (string?)Named(main, "Repeat").Attribute("IsThreeState") == "True");
            Require((string?)Named(main, "Timeline").Attribute("SmallChange") == "1");
            Require((string?)Named(app, "FocusInset").Attribute("Stroke") == "{TemplateBinding Foreground}");
            Require((string?)Named(app, "SelectedBand").Attribute("Width") == "4");
            foreach (var action in new[] { "PlayRow", "AddRow", "RowMenu" })
                Require(main.Descendants().Any(e => (string?)e.Attribute("AutomationProperties.AutomationId") == action &&
                    e.Attribute("AutomationProperties.Name") != null));
        });
    }
}
