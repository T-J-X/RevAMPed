using System.Windows;
using System.Windows.Automation;
using System.Windows.Controls;
using System.Windows.Input;
using System.Windows.Media;

namespace RevAMPed;

public partial class MainWindow
{
    private (Location Place, ConnectedLibrary? Listener, Playlist[] Before, RowState Rows)? playlistReturn;

    private bool EditLists(Library next)
    {
        var before = state.Playlists;
        if (!Save(next)) return false;
        previousPlaylists = before;
        return true;
    }

    private void UndoPlaylists()
    {
        if (previousPlaylists == null) return;
        if (!Save(state with { Playlists = previousPlaylists })) return;
        previousPlaylists = null;
        if (location.Screen == Screen.Playlist && !state.Playlists.Any(x => x.Id.ToString() == location.Key))
            Navigate(new(Screen.Playlists), false);
        else Render();
    }

    private FrameworkElement Playlists()
    {
        var create = ActionButton("New playlist", () => AddDialog([]), true);
        var header = Bar(create);
        if (connected != null) header.Children.Add(ActionButton("Import playlist…", ImportPlaylist));
        if (previousPlaylists != null) header.Children.Add(ActionButton("Undo edit", UndoPlaylists));
        if (state.Playlists.Length == 0)
            return Empty("Start a playlist", "Create an empty list or add songs from your library.", header);
        var stack = Column(header);
        foreach (var playlist in state.Playlists)
        {
            var button = ActionButton(playlist.Name, () => Navigate(new(Screen.Playlist, playlist.Id.ToString())), quiet: true);
            button.HorizontalContentAlignment = HorizontalAlignment.Stretch;
            var grid = new Grid { Width = 70, Height = 70, Margin = new Thickness(0, 0, 14, 0) };
            var art = playlist.Entries.Select(x => catalog[x.TrackID]).DistinctBy(x => x.AlbumKey).Take(4).ToArray();
            if (art.Length >= 4)
            {
                for (int i = 0; i < 4; ++i)
                {
                    var piece = Cover(art[i], 34);
                    piece.HorizontalAlignment = i % 2 == 0 ? HorizontalAlignment.Left : HorizontalAlignment.Right;
                    piece.VerticalAlignment = i < 2 ? VerticalAlignment.Top : VerticalAlignment.Bottom;
                    grid.Children.Add(piece);
                }
            }
            else if (art.Length > 0) grid.Children.Add(Cover(art[0], 70));
            else grid.Children.Add(new Border { CornerRadius = new CornerRadius(8), Background = new ImageBrush(Icon) });
            var detail = Column(Label(playlist.Name, 18), Label($"{playlist.Entries.Length} songs   ·   This device", 13, true));
            detail.VerticalAlignment = VerticalAlignment.Center;
            button.Content = Fill(new DockPanel(), grid, detail);
            stack.Children.Add(button);
        }
        return Scroll(stack);
    }

    private FrameworkElement PlaylistPage(Location place)
    {
        var playlist = state.Playlists.FirstOrDefault(x => x.Id.ToString() == place.Key);
        if (playlist == null) return Empty("Playlist unavailable", "This list has changed.", ActionButton("Open playlists", () => Navigate(new(Screen.Playlists))));
        Heading.Text = playlist.Name;
        var ids = playlist.Entries.Select(x => x.TrackID).ToArray();
        var editingScope = connected;
        var tools = Bar(
            ActionButton("Rename", () => AddDialog([], rename: playlist)),
            ActionButton("Add songs", () => Navigate(new(Screen.Library))),
            ActionButton("Remove playlist", () =>
            {
                if (MessageBox.Show(this, $"Remove “{playlist.Name}” from this device? The library and saved snapshots will stay intact.",
                    "Remove playlist", MessageBoxButton.OKCancel, MessageBoxImage.Warning, MessageBoxResult.Cancel) == MessageBoxResult.OK &&
                    editingScope == connected && EditLists(state with { Playlists = state.Playlists.Where(x => x.Id != playlist.Id).ToArray() }))
                    Navigate(new(Screen.Playlists), false);
            }, quiet: true));
        if (previousPlaylists != null) tools.Children.Add(ActionButton("Undo", UndoPlaylists));
        var header = Column();
        if (ids.Length > 0) header.Children.Add(CollectionActions(ids, playlist.Name));
        header.Children.Add(tools);
        if (ids.Length > 0)
            header.Children.Add(ActionButton("Suggestions for this playlist", () =>
                Navigate(new(Screen.Mix, Mix: new(PlaylistID: playlist.Id))), quiet: true));
        void Modify(int step) => WithSelection(chosen =>
        {
            var target = chosen.Select(x => x.OccurrenceID!.Value).ToHashSet();
            var changed = step == 0 ? playlist.Remove(target) : playlist.Move(target, step);
            if (!EditLists(state.Save(changed))) return;
            Render();
        });
        var footer = ids.Length == 0 ? null : Bar(
            ActionButton("Move up", () => Modify(-1)),
            ActionButton("Move down", () => Modify(1)),
            ActionButton("Remove", () => Modify(0)),
            ActionButton("Add to playlist", () => WithSelection(chosen => AddDialog(chosen.Select(x => x.Track.Id).ToArray()))));
        return Table(playlist.Entries.Select(x => Row(x.TrackID, x.Id)), playlist.Name, header,
            "Select Add songs, then use + on a track to choose this playlist.", footer);
    }

    private FrameworkElement QueuePage()
    {
        var queue = state.Queue;
        var current = CurrentTrack;
        if (current == null)
        {
            var actions = Bar(ActionButton("Open library", () => Navigate(new(Screen.Library)), true));
            if (queueEdits.Available) actions.Children.Add(ActionButton("Undo", UndoQueue));
            return Empty("Your queue is empty", "Use Play next or Add to queue on a song.", actions);
        }
        var controls = Bar(ActionButton("Save as playlist", () => AddDialog([], queue: queue)));
        if (queue.Upcoming.Length > 0)
            controls.Children.Add(ActionButton("Clear upcoming", () => ChangeQueue(
                Checkpoint().RemoveUpcoming(queue.Upcoming.Select(x => x.Id).ToHashSet()))));
        if (queueEdits.Available) controls.Children.Add(ActionButton("Undo", UndoQueue));
        var header = Column(Header(current, current.Title, $"Current   ·   {current.DisplayArtist}", controls),
            Label($"{queue.Upcoming.Length} upcoming", 16, true, new Thickness(0, 0, 0, 6)));
        void Modify(int direction) => WithSelection(chosen =>
        {
            var target = chosen.Select(x => x.OccurrenceID!.Value).ToHashSet();
            var snapshot = Checkpoint();
            ChangeQueue(direction == 0 ? snapshot.RemoveUpcoming(target) : snapshot.MoveUpcoming(target, direction));
        });
        var footer = queue.Upcoming.Length == 0 ? null : Bar(
            ActionButton("Move up", () => Modify(-1)), ActionButton("Move down", () => Modify(1)),
            ActionButton("Remove", () => Modify(0)),
            ActionButton("Add to playlist", () => WithSelection(chosen => AddDialog(chosen.Select(x => x.Track.Id).ToArray()))));
        return Table(queue.Upcoming.Select((x, n) => Row(x.TrackID, x.Id, n == 0 ? "Next" : "")), "Upcoming songs",
            header, "Nothing follows this song yet.", footer);
    }

    private Window Sheet(string title)
    {
        double scale = appearance.TextScale(state.Options);
        var area = SystemParameters.WorkArea;
        var sheet = new Window
        {
            Title = title, Owner = this, Icon = Icon, Width = Math.Min(530 * scale, ActualWidth - 24),
            Height = Math.Min(640 * scale, ActualHeight - 24),
            MinHeight = Math.Min(360, area.Height * .8), MinWidth = Math.Min(360, area.Width * .8),
            FontFamily = FontFamily, FontSize = FontSize, WindowStartupLocation = WindowStartupLocation.CenterOwner,
            ShowInTaskbar = false
        };
        sheet.Loaded += (_, _) =>
        {
            if (sheet.Content is not ScrollViewer { Content: FrameworkElement content } viewport) return;
            viewport.HorizontalScrollBarVisibility = ScrollBarVisibility.Auto;
            content.LayoutTransform = new ScaleTransform(scale, scale);
            void Fit() => content.Width = Math.Max(296, (viewport.ActualWidth - 32 -
                content.Margin.Left - content.Margin.Right) / scale);
            viewport.SizeChanged += (_, _) => Fit();
            Fit();
        };
        sheet.SetResourceReference(BackgroundProperty, "Paper");
        sheet.SetResourceReference(ForegroundProperty, "Ink");
        sheet.PreviewKeyDown += (_, e) => { if (e.Key == Key.Escape) sheet.Close(); };
        return sheet;
    }

    private void AddDialog(string[] ids, Playlist? rename = null, ListeningQueue? queue = null, string? importedName = null)
    {
        // Capture the exact submitted membership before opening. Playback may
        // advance while a modal sheet is up, but the reviewed list cannot shift.
        string title = importedName != null ? "Review local copy" : rename != null ? "Rename playlist" : queue != null ? "Save queue" : ids.Length == 0 ? "New playlist" : "Add to playlist";
        var sheet = Sheet(title);
        var editingScope = connected;
        var form = Column(Label(title, 23), Label(connected == null ? "On this device" : "On this device · Connected library", 14, true, new Thickness(0, 2, 0, 14)));
        form.Margin = new Thickness(22, 20, 20, 18);
        var error = Label("", 14);
        var name = new TextBox { Text = rename?.Name ?? (importedName is { Length: <= 100 } ? importedName : ""), MaxLength = 100, Margin = new Thickness(0, 4, 0, 10) };
        AutomationProperties.SetName(name, "Playlist name");
        if (rename == null && (ids.Length > 0 || queue != null))
        {
            var preview = new ListBox { MaxHeight = 152, Margin = new Thickness(0, 6, 0, 10) };
            AutomationProperties.SetName(preview, "Order of songs to add");
            var count = Label("", 15);
            var include = new CheckBox { Content = "Include current song", IsChecked = true };
            var passed = new CheckBox { Content = "Include earlier queue entries", IsChecked = false };
            void Preview()
            {
                if (queue != null)
                    ids = queue.Preview(include.IsChecked == true, passed.IsChecked == true);
                count.Text = $"{ids.Length} songs in order";
                preview.ItemsSource = ids.Select((x, n) => $"{n + 1}.  {catalog[x].Title}  ·  {catalog[x].DisplayArtist}").ToArray();
            }
            if (queue != null)
            {
                form.Children.Add(include); form.Children.Add(passed);
                include.Click += (_, _) => Preview();
                passed.Click += (_, _) => Preview();
            }
            Preview();
            form.Children.Add(count);
            form.Children.Add(preview);
            var filter = new TextBox { MaxLength = 100, Margin = new Thickness(0, 4, 0, 6) };
            AutomationProperties.SetName(filter, "Find playlist");
            var targets = new StackPanel();
            void Choices()
            {
                targets.Children.Clear();
                foreach (var dest in state.Playlists.Where(p => p.Name.Contains(filter.Text.Trim(), StringComparison.CurrentCultureIgnoreCase)))
                    targets.Children.Add(ActionButton(dest.Name, () => Commit(dest), quiet: true));
            }
            if (state.Playlists.Length > 0)
            {
                form.Children.Add(Label("Find a playlist"));
                form.Children.Add(filter);
                filter.TextChanged += (_, _) => Choices();
                Choices();
                var recent = Scroll(targets);
                recent.MaxHeight = 140;
                form.Children.Add(recent);
            }
        }
        form.Children.Add(Label(rename != null ? "Playlist name" : "New playlist name"));
        form.Children.Add(name);
        form.Children.Add(error);
        var done = ActionButton(rename != null ? "Rename" : "Create", () => Commit(null), true);
        form.Children.Add(Bar(done, ActionButton("Cancel", sheet.Close, quiet: true)));
        sheet.Content = Scroll(form);
        if (ids.Length == 0 && queue == null) sheet.Loaded += (_, _) => { name.Focus(); name.SelectAll(); };
        // Keep the initiating control and occurrence selection before the
        // modal dialog moves keyboard focus away from the current results.
        if (location.Screen is Screen.Search or Screen.Mix && RememberRows(forPlaylist: true) is { } prior)
            playlistReturn = (location, editingScope, state.Playlists, prior);
        try { sheet.ShowDialog(); }
        finally { playlistReturn = null; }

        void Commit(Playlist? existing)
        {
            if (editingScope != connected) { sheet.Close(); return; }
            if (ids.Length == 0 && (queue != null || existing != null)) { error.Text = "Include a song to continue."; return; }
            Playlist destination;
            try
            {
                destination = existing ?? (rename != null ? rename with { Name = Playlist.CheckName(name.Text) } : Playlist.New(name.Text));
            }
            catch (ArgumentException e) { error.Text = e.Message; name.Focus(); return; }
            if (state.Playlists.Any(p => p.Id != destination.Id && string.Equals(p.Name, destination.Name, StringComparison.CurrentCultureIgnoreCase)))
            { error.Text = "Choose a different name or add to the existing list."; return; }
            int repeats = destination.RepeatCount(ids);
            if (repeats > 0)
            {
                var choice = DuplicateChoice(sheet, repeats);
                if (choice == null) return;
                destination = destination.Add(ids, choice.Value);
            }
            else destination = destination.Add(ids, Duplicates.Keep);
            if (editingScope != connected) return;
            if (!EditLists(state.Save(destination))) { error.Text = "Couldn’t save. Check free space and try again."; return; }
            sheet.Close();
            // Search and mix batches include the playlist snapshot. Rebuild
            // in place without navigating or resetting the query and page.
            if (location.Screen is Screen.Playlists or Screen.Playlist or Screen.Search or Screen.Mix or Screen.Listen)
                Render();
            Inform($"Saved “{destination.Name}” on this device.");
        }
    }

    private Duplicates? DuplicateChoice(Window owner, int count)
    {
        Duplicates? result = null;
        var sheet = Sheet("Repeated songs");
        sheet.Owner = owner;
        sheet.Height = 290;
        sheet.MinHeight = 245;
        var content = Column(Label($"{count} repeated song(s)", 21),
            Label("Keep intentional repeats, or skip songs already in the list or this selection.", 15, true),
            Bar(ActionButton("Add again", () => { result = Duplicates.Keep; sheet.Close(); }, true),
                ActionButton("Skip existing", () => { result = Duplicates.Skip; sheet.Close(); }),
                ActionButton("Cancel", sheet.Close, quiet: true)));
        content.Margin = new Thickness(22);
        sheet.Content = Scroll(content);
        sheet.ShowDialog();
        return result;
    }
}
