using System.Windows;
using System.Windows.Controls;
using System.Windows.Media;
using System.Windows.Shapes;

namespace RevAMPed;

public partial class MainWindow
{
    private Action? repaintStage;

    private void UpdateColour()
    {
        var target = focus ?? CurrentTrack;
        appearance.Apply(state.Options, covers?.Themed(target) ?? target);
        repaintStage?.Invoke();
    }

    private void PaletteReady(CoverCache source, string key, CancellationToken token)
    {
        if (ready && !closed && ArtworkPalette.CanApply(focus ?? CurrentTrack, key, appearance.Policy,
            ReferenceEquals(source, covers), token)) UpdateColour();
    }

    private FrameworkElement NowPlaying()
    {
        if (CurrentTrack is not { } track)
            return Empty("Choose a song", "Select an album, track or playlist to start listening.",
                ActionButton("Open library", () => Navigate(new(Screen.Library)), true));
        focus = track;
        var stage = new Grid { Height = narrow ? 245 : Math.Clamp(ActualHeight * .43, 258, 455),
            ClipToBounds = true, Margin = new Thickness(0, 0, 0, 16) };
        stageMotion = new TranslateTransform();
        var path = new System.Windows.Shapes.Path
        {
            Data = Geometry.Parse("M-70 293 C146 -44 254 462 511 129 C728 -104 770 320 1072 83 L1072 215 C794 459 703 36 522 255 C257 561 136 96 -70 430 Z"),
            Stroke = new SolidColorBrush(AppearanceController.Alpha(Colors.White, 145)),
            StrokeThickness = 1.4,
            RenderTransform = stageMotion
        };
        stage.Children.Add(new Viewbox { Stretch = Stretch.Fill, Child = Fill(new Canvas { Width = 1000, Height = 480 }, path) });
        repaintStage = () =>
        {
            if (CurrentTrack?.Id != track.Id || location.Screen != Screen.NowPlaying) return;
            if (SystemParameters.HighContrast)
            {
                path.Visibility = Visibility.Collapsed;
                stage.Background = null;
                return;
            }
            path.Visibility = Visibility.Visible;
            string[] colours = appearance.Policy.Colour ? covers.Themed(track)!.Art : [Prism.Tokens.Azure, Prism.Tokens.Orchid];
            var first = AppearanceController.Parse(colours[0]);
            var second = AppearanceController.Parse(colours[1]);
            path.Fill = new LinearGradientBrush(first, second, 12)
            {
                GradientStops = new GradientStopCollection
                {
                    new(first, 0), new(AppearanceController.Parse(Prism.Tokens.Glacier), .23),
                    new(first, .39), new(second, .67), new(AppearanceController.Parse(Prism.Tokens.Amber), .87), new(second, 1)
                }
            };
            stage.Background = new RadialGradientBrush(AppearanceController.Alpha(first, 160),
                AppearanceController.Alpha(second, 0)) { RadiusX = .56, RadiusY = .5 };
        };
        stage.SizeChanged += (_, e) =>
        {
            if (e.WidthChanged) stage.Height = Math.Clamp(e.NewSize.Width * .48, 190, 455);
        };
        stage.Children.Add(new Viewbox { Child = Cover(track, 420, true), Margin = new Thickness(8) });
        var description = Column(Label(track.Title, narrow ? 26 : 34),
            Label($"{track.DisplayArtist}   ·   {track.DisplayAlbum}", 17, true, new Thickness(0, 4, 0, 6)));
        AppendSongLabels(description, track);
        description.MaxWidth = 750;
        description.HorizontalAlignment = HorizontalAlignment.Center;
        foreach (var text in description.Children.OfType<TextBlock>()) text.TextAlignment = TextAlignment.Center;
        var actions = Bar(ActionButton("Add to playlist", () => AddDialog([track.Id])),
            ActionButton("Audio details", () => AudioDetails(track)),
            ActionButton("Up Next", () => Navigate(new(Screen.UpNext))));
        if (CanMakeSongMix(track))
            actions.Children.Insert(0, ActionButton("Make a Song Mix", () => OpenSongMix(track)));
        if (!track.Remote) actions.Children.Insert(1, ActionButton("Keep offline", () => KeepOffline(track.Title, [track.Id])));
        actions.HorizontalAlignment = HorizontalAlignment.Center;
        WrapPanel timer;
        if (stopAtUtc != null || stopAtEnd != null)
        {
            timer = Bar(Label(stopAtEnd != null ? "Stops after this song" : $"Stops at {stopAtUtc?.ToLocalTime():t}"),
                ActionButton("Cancel timer", () => { stopAtEnd = null; stopAtUtc = null; Render(); }, quiet: true));
        }
        else
        {
            timer = Bar(Label("Sleep timer", 14, true, new Thickness(0, 0, 8, 0)),
                ActionButton("15 min", () => { stopAtUtc = DateTime.UtcNow.AddMinutes(15); Render(); }, quiet: true),
                ActionButton("30 min", () => { stopAtUtc = DateTime.UtcNow.AddMinutes(30); Render(); }, quiet: true),
                ActionButton("End of song", () => { stopAtEnd = state.Queue.CurrentID; Render(); }, quiet: true));
        }
        timer.HorizontalAlignment = HorizontalAlignment.Center;
        return Scroll(Column(stage, description, actions, timer));
    }

    private void AudioDetails(Track track)
    {
        string source = track.Format is { Length: > 0 } inspected ? inspected : "Format unavailable";
        string delivery = track.Remote ? track.Bytes == 0 ? "Unavailable for direct playback" :
            player.EntryID != null && CurrentTrack?.Id == track.Id && player.State is Transport.Playing or Transport.Paused or Transport.Buffering
                ? service?.Route is { } route ? $"{route} · Direct Play · memory buffer only" : "Server access needs verification"
                : "Online source · server approval required"
            : verified.Contains(track.Id) ? $"Local original · {track.Bytes:N0} bytes verified" : "Original not verified";
        string processing = player.EntryID == state.Queue.CurrentID && CurrentTrack?.Id == track.Id && player.EntryID != null
            ? $"Windows media playback · player volume {Volume.Value:0}%"
            : "Playback is inactive for this song";
        MessageBox.Show(this,
            $"{track.Title}\n\nSource\n{source}\n\nDelivery\n{delivery}\n\nProcessing\n{processing}\n\nOutput\nWindows default. Device format and resampling are unknown.",
            "Audio details", MessageBoxButton.OK, MessageBoxImage.Information);
    }
}
