using System.Windows;
using System.Windows.Automation;
using System.Windows.Controls;

namespace RevAMPed;

public partial class MainWindow
{
    private void AppendSongLabels(StackPanel panel, Track track)
    {
        var facts = SongLabels.For(track, state.Options);
        if (facts.Text.Length == 0) return;
        var line = Label(facts.Text, 13, true, new Thickness(0, 2, 0, 0));
        AutomationProperties.SetName(line, facts.Spoken);
        panel.Children.Add(line);
    }

    private void SongLabelSettings(StackPanel page)
    {
        page.Children.Add(Label("Song labels", 21, margin: new Thickness(0, 22, 0, 6)));
        page.Children.Add(Label("Show source information beside songs. Missing tags stay hidden. Playback output may differ.", 14, true));
        void ToggleLabel(string name, string description, Func<Preferences, bool> read, Func<Preferences, bool, Preferences> write)
        {
            var caption = new TextBlock { Text = name, TextWrapping = TextWrapping.Wrap };
            var box = new CheckBox { Content = caption, IsChecked = read(state.Options), Margin = new Thickness(0, 6, 4, 6),
                ToolTip = description };
            AutomationProperties.SetName(box, name);
            AutomationProperties.SetHelpText(box, description);
            box.Click += (_, _) =>
            {
                // The active checkbox keeps focus, even on a failed save.
                if (!Save(state with { Options = write(state.Options, box.IsChecked == true) }))
                    box.IsChecked = read(state.Options);
                RefreshDock();
            };
            page.Children.Add(box);
        }
        ToggleLabel("Explicit content", "Show Explicit only for songs marked explicit by their source.",
            o => o.ShowExplicit, (o, enabled) => o with { ShowExplicit = enabled });
        ToggleLabel("Audio codec", "Show recognized source codecs, such as FLAC or AAC.",
            o => o.ShowCodec, (o, enabled) => o with { ShowCodec = enabled });
        ToggleLabel("Source quality", "Show bit depth and sample rate when available, or bitrate when neither is known.",
            o => o.ShowQuality, (o, enabled) => o with { ShowQuality = enabled });
    }
}
