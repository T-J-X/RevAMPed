using System.Windows;
using System.Windows.Automation;
using System.Windows.Controls;
using System.Windows.Controls.Primitives;
using System.Windows.Media;

namespace RevAMPed;

public partial class MainWindow
{

    private FrameworkElement Home()
    {
        if (state.Tracks.Length == 0)
        {
            var start = Column();
            var mark = new Border
            {
                Width = 96, Height = 96, CornerRadius = new CornerRadius(21),
                HorizontalAlignment = HorizontalAlignment.Left, Background = new ImageBrush(Icon)
            };
            start.Children.Add(mark);
            start.Children.Add(Label("Your music, here", 31, margin: new Thickness(0, 18, 0, 6)));
            start.Children.Add(Label("Choose your own audio files. RevAMPed keeps a local copy for listening offline.", 16, true));
            start.Children.Add(Bar(ActionButton("Add music", ImportFiles, true),
                ActionButton("Connected Services", () => Navigate(new(Screen.Services)), quiet: true)));
            start.MaxWidth = 460;
            start.Margin = new Thickness(20, 30, 20, 18);
            start.HorizontalAlignment = HorizontalAlignment.Left;
            return Scroll(start);
        }

        var hero = Column(Label("Preparing today’s mix…", 15, true));
        var content = Column(hero);
        PrepareMix(new(), batch => DailyHero(hero, batch));
        content.Children.Add(Section("Albums", () => Navigate(new(Screen.Library))));
        content.Children.Add(Gallery(state.Tracks, false, false, groupColumns));
        if (state.Favourites.Length != 0)
        {
            content.Children.Add(Section("Favourites", () => { libraryGroup = "Favourites"; Navigate(new(Screen.Library)); }));
            foreach (var id in state.Favourites.Take(4))
            {
                var song = catalog[id];
                var button = ActionButton(SongLabels.For(song, state.Options).After($"Play {song.Title} by {song.DisplayArtist}"), () => AddToQueue([id], Placement.Now), quiet: true);
                var art = Cover(song, 42);
                art.Margin = new Thickness(0, 0, 12, 0);
                var information = Column(Label(song.Title, 15), Label(song.DisplayArtist, 13, true));
                AppendSongLabels(information, song);
                information.VerticalAlignment = VerticalAlignment.Center;
                button.HorizontalContentAlignment = HorizontalAlignment.Stretch;
                button.Content = Fill(new DockPanel(), art, information);
                content.Children.Add(button);
            }
        }
        return Scroll(content);
    }

    private FrameworkElement Section(string title, Action seeAll)
    {
        var more = ActionButton("See all", seeAll, quiet: true);
        DockPanel.SetDock(more, System.Windows.Controls.Dock.Right);
        return Fill(new DockPanel { Margin = new Thickness(2, 12, 0, 6) }, more, Label(title, 21));
    }

    private FrameworkElement Gallery(IEnumerable<Track> source, bool artists, bool offline, int limit = 0)
    {
        var groups = source.GroupBy(x => artists ? x.ArtistID ?? x.Id : x.AlbumKey)
            .OrderBy(x => artists ? x.First().DisplayArtist : x.First().DisplayAlbum, StringComparer.CurrentCultureIgnoreCase)
            .ToArray();
        var outer = Column();
        var grid = new UniformGrid { Columns = groupColumns };
        grid.SizeChanged += (_, e) =>
        {
            if (e.WidthChanged) grid.Columns = WindowFit.Columns(e.NewSize.Width);
        };
        outer.Children.Add(grid);
        int index = 0;
        Button? showMore = null;
        void Load()
        {
            int stop = Math.Min(groups.Length, index + (limit > 0 ? limit : 36));
            for (; index < stop; ++index)
            {
                var group = groups[index];
                var track = group.First();
                string title = artists ? track.DisplayArtist : track.DisplayAlbum;
                string detail = artists ? $"{group.Count()} songs" : track.DisplayArtist;
                var tile = ActionButton($"{title}, {detail}", () => Navigate(new(artists ? Screen.Artist : Screen.Album, group.Key, offline)),
                    quiet: true);
                tile.Padding = new Thickness(4);
                tile.VerticalContentAlignment = VerticalAlignment.Top;
                tile.HorizontalContentAlignment = HorizontalAlignment.Stretch;
                var art = new Viewbox { Child = Cover(track, 192, true), Stretch = Stretch.Uniform };
                var caption = Label(title, 15, margin: new Thickness(0, 8, 0, 2));
                caption.FontWeight = FontWeights.SemiBold;
                tile.Content = Column(art, caption, Label(detail, 13, true));
                grid.Children.Add(tile);
            }
            if (index >= groups.Length && showMore != null) outer.Children.Remove(showMore);
        }
        Load();
        if (index < groups.Length && limit == 0)
        {
            showMore = ActionButton("Show more", Load);
            outer.Children.Add(showMore);
        }
        return outer;
    }

    private HashSet<string> SavedIDs() => state.Saved.SelectMany(x => x.TrackIDs).ToHashSet();
    private Track[] Scope(bool offline) => !offline ? state.Tracks : SavedIDs().Where(verified.Contains).Select(id => catalog[id]).ToArray();

    private FrameworkElement Browse(bool offline)
    {
        var group = offline ? downloadsGroup : libraryGroup;
        var filters = Bar();
        foreach (string item in offline ? new[] { "Saved", "Albums", "Artists", "Songs" } : ["Albums", "Artists", "Songs", "Favourites"])
        {
            var filter = ActionButton(item, () =>
            {
                if (offline) downloadsGroup = item; else libraryGroup = item;
                Render();
            }, primary: group == item, quiet: group != item);
            if (group == item) AutomationProperties.SetItemStatus(filter, "Selected");
            filters.Children.Add(filter);
        }
        if (!offline && !study) filters.Children.Add(ActionButton("Add music", ImportFiles));
        if (offline && state.Saved.Length == 0)
            return Empty("Keep music close", "Use Keep offline on a local song, album or playlist to save a snapshot here. Local originals stay in your library.",
                ActionButton("Browse library", () => Navigate(new(Screen.Library)), true));
        var header = Column(filters);
        if (offline)
        {
            header.Children.Add(Label(checking ? "Checking originals…" :
                $"Saved originals   ·   {state.UniqueSavedBytes() / 1048576.0:N1} MiB referenced   ·   No streaming cache", 13, true));
            if (group == "Saved")
            {
                foreach (var set in state.Saved)
                {
                    int count = set.TrackIDs.Count(verified.Contains);
                    var song = catalog[set.TrackIDs[0]];
                    var tile = ActionButton(set.Name, () => Navigate(new(Screen.Snapshot, set.Id.ToString(), true)), quiet: true);
                    var art = Cover(song, 76);
                    art.Margin = new Thickness(0, 0, 14, 0);
                    var info = Column(Label(set.Name, 19),
                        Label($"{count} of {set.TrackIDs.Length} verified   ·   Saved {set.SavedAt.LocalDateTime:d}", 14, true));
                    info.VerticalAlignment = VerticalAlignment.Center;
                    tile.HorizontalContentAlignment = HorizontalAlignment.Stretch;
                    tile.Content = Fill(new DockPanel(), art, info);
                    header.Children.Add(tile);
                }
                return Scroll(header);
            }
        }
        var tracks = Scope(offline);
        if (group == "Favourites") tracks = state.Favourites.Select(id => catalog[id]).ToArray();
        if (group is "Albums" or "Artists")
        {
            header.Children.Add(tracks.Length > 0 ? Gallery(tracks, group == "Artists", offline) :
                Label(offline ? "No saved originals have been verified yet." : "Add music to start your collection.", 15, true));
            return Scroll(header);
        }
        return Table(tracks.OrderBy(x => x.Title, StringComparer.CurrentCultureIgnoreCase).Select(x => Row(x.Id)), group,
            header, group == "Favourites" ? "Choose Add to favourites on a song." : "No songs in this view.", SelectionActions());
    }

    private FrameworkElement Detail(Location place)
    {
        var tracks = Scope(place.Offline).Where(t =>
                (place.Screen == Screen.Album ? t.AlbumKey : t.ArtistID ?? t.Id) == place.Key)
            .OrderBy(x => x.Album).ThenBy(x => x.Disc).ThenBy(x => x.Number).ToArray();
        if (tracks.Length == 0) return Empty("Collection unavailable", "Check the saved originals in Downloads.");
        var first = tracks[0];
        var name = place.Screen == Screen.Album ? first.DisplayAlbum : first.DisplayArtist;
        string meta = place.Screen == Screen.Album
            ? string.Join("   ·   ", new[] { first.DisplayArtist, first.Year?.ToString(), first.Genre }.Where(x => x != null))
            : $"{tracks.Length} songs";
        return Table(tracks.Select(x => Row(x.Id)), name,
            Header(first, name, meta, CollectionActions(tracks.Select(x => x.Id).ToArray(), name)), footer: SelectionActions());
    }

    private FrameworkElement SelectionActions() => Bar(
        ActionButton("Play next", () => WithSelection(x => QueueRows(x, Placement.Next))),
        ActionButton("Add to playlist", () => WithSelection(AddRows), automationId: "AddSelectedSongs"),
        ActionButton("Add to queue", () => WithSelection(x => QueueRows(x, Placement.End))));
}
