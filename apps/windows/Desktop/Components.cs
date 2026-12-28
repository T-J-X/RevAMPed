using System.Windows;
using System.Windows.Automation;
using System.Windows.Automation.Peers;
using System.Windows.Controls;
using System.Windows.Controls.Primitives;
using System.Windows.Input;
using System.Windows.Media;

namespace RevAMPed;

public partial class MainWindow
{
    private static TextBlock Label(string text, double size = 14, bool muted = false, Thickness margin = default)
    {
        var label = new TextBlock
        {
            Text = text,
            TextWrapping = TextWrapping.Wrap,
            FontSize = size,
            Margin = margin,
            VerticalAlignment = VerticalAlignment.Center
        };
        label.SetResourceReference(ForegroundProperty, muted ? "Muted" : "Ink");
        if (size >= 20)
        {
            label.FontWeight = FontWeights.Bold;
            label.SetResourceReference(FontFamilyProperty, "DisplayFace");
            AutomationProperties.SetHeadingLevel(label, AutomationHeadingLevel.Level2);
        }
        return label;
    }

    private static T Fill<T>(T panel, params UIElement[] children) where T : Panel
    {
        foreach (var child in children) panel.Children.Add(child);
        return panel;
    }

    private static StackPanel Column(params UIElement[] children) => Fill(new StackPanel(), children);
    private static WrapPanel Bar(params UIElement[] children) => Fill(new WrapPanel { Margin = new Thickness(0, 6, 0, 10) }, children);

    private static ScrollViewer Scroll(UIElement content) => new()
    {
        Content = content, VerticalScrollBarVisibility = ScrollBarVisibility.Auto,
        HorizontalScrollBarVisibility = ScrollBarVisibility.Disabled, Padding = new Thickness(0, 0, 8, 16),
        HorizontalContentAlignment = HorizontalAlignment.Stretch
    };

    private Button ActionButton(string label, Action action, bool primary = false, bool quiet = false, string? automationId = null)
    {
        var button = new Button
        {
            Style = (Style)FindResource(primary ? "Primary" : quiet ? "Quiet" : "Action"),
            Content = new TextBlock { Text = label, MaxWidth = 260, TextWrapping = TextWrapping.Wrap }
        };
        AutomationProperties.SetName(button, label);
        if (automationId != null) AutomationProperties.SetAutomationId(button, automationId);
        button.Click += (_, _) => action();
        return button;
    }

    private static FrameworkElement Empty(string title, string message, params UIElement[] actions)
    {
        var content = Column(Label(title, 24), Label(message, 15, true, new Thickness(0, 8, 0, 10)), Bar(actions));
        content.MaxWidth = 500;
        content.HorizontalAlignment = HorizontalAlignment.Left;
        content.Margin = new Thickness(12, 32, 12, 16);
        return Scroll(content);
    }

    private Border Cover(Track track, double size, bool large = false)
    {
        var art = new Border
        {
            Width = size, Height = size, CornerRadius = new CornerRadius(Math.Max(4, size * .055)),
            Background = new ImageBrush(covers.For(track, large)) { Stretch = Stretch.Uniform }
        };
        AutomationProperties.SetName(art, track.ToneHz != null ? "Study illustration" : "Album artwork or abstract fallback");
        return art;
    }

    private UIElement Header(Track track, string title, string detail, UIElement controls)
    {
        focus = track;
        var art = Cover(track, narrow ? 92 : 132, true);
        art.Margin = new Thickness(0, 0, 20, 6);
        var panel = new DockPanel { Margin = new Thickness(0, 4, 0, 10) };
        var info = Column(Label(title, narrow ? 23 : 28), Label(detail, 14, true, new Thickness(0, 4, 0, 0)), controls);
        info.VerticalAlignment = VerticalAlignment.Center;
        panel.SizeChanged += (_, e) =>
        {
            if (!e.WidthChanged) return;
            var width = e.NewSize.Width;
            DockPanel.SetDock(art, width < 405 ? System.Windows.Controls.Dock.Top : System.Windows.Controls.Dock.Left);
            art.Width = art.Height = width < 700 ? 92 : 132;
        };
        return Fill(panel, art, info);
    }

    private sealed record TrackRow(Track Track, Guid? OccurrenceID, CoverCache Cache, string Note)
    {
        internal MusicResults? Results { get; init; }
        internal int ResultIndex { get; init; }
        internal MixBatch? Suggestions { get; init; }
        internal SongLabels Labels { get; init; }
        public string LabelText => Labels.Text;
        public string LabelSpeech => Labels.Spoken;
        internal string? PlaybackHelp { get; init; }
        public bool CanPlay => PlaybackHelp == null;
        public string PlayHint => PlaybackHelp ?? "Play now";
        public ImageSource Image => Cache.For(Track, localOnly: Results != null);
        public string Subtitle => $"{Track.DisplayArtist}   ·   {Track.DisplayAlbum}";
        public int Position { get; set; }
        public int Total { get; set; }
        public RowAnchor Anchor => RowAnchor.For(Track.Id, OccurrenceID, Position);
        public string Description => Labels.After(ListeningLabels.Row(Track, Position, Total, Note));
        public string PlayLabel => CanPlay ? $"Play {Description}" : $"Playback unavailable, {Description}";
        public string AddLabel => $"Add to playlist, {Description}";
        public string MenuLabel => $"More actions for {Description}";
    }

    private TrackRow Row(string id, Guid? occurrence = null, string note = "",
        MusicResults? results = null, int index = 0, MixBatch? suggestions = null)
    {
        var details = new List<string>();
        if (note != "") details.Add(note);
        var availability = PlaybackAvailability.For(catalog[id], verified.Contains(id), checking);
        if (availability.Status.Length > 0) details.Add(availability.Status);
        string? help = availability.Recovery;
        if (results != null && !results.Songs[index].Playable)
            help ??= checking ? "Wait for the original to be checked, then try again." : "Choose an available search result.";
        if (favouriteIDs.Contains(id)) details.Add("Favourite");
        if (starsByID.TryGetValue(id, out int halfStars)) details.Add($"{halfStars / 2.0:0.#} stars");
        return new(catalog[id], occurrence, covers, string.Join("   ·   ", details))
            { Results = results, ResultIndex = index, Suggestions = suggestions, PlaybackHelp = help,
                Labels = SongLabels.For(catalog[id], state.Options) };
    }

    private FrameworkElement Table(IEnumerable<TrackRow> input, string name, UIElement? header = null,
        string empty = "No tracks here yet.", UIElement? footer = null, int offset = 0, int? total = null)
    {
        var items = input.ToArray();
        if (items.Length == 0)
        {
            var content = Column();
            if (header != null) content.Children.Add(header);
            content.Children.Add(Label(empty, 15, true, new Thickness(4, 10, 4, 10)));
            return Scroll(content);
        }
        for (int index = 0; index < items.Length; index++)
        {
            items[index].Position = index + offset + 1;
            items[index].Total = total ?? items.Length;
        }
        var dock = new DockPanel();
        void Attach(UIElement content, System.Windows.Controls.Dock edge, Func<double, double> cap)
        {
            var scroll = Scroll(content);
            scroll.Padding = new Thickness(0);
            scroll.MaxHeight = cap(Page.ActualHeight);
            dock.SizeChanged += (_, e) => scroll.MaxHeight = cap(e.NewSize.Height);
            DockPanel.SetDock(scroll, edge);
            dock.Children.Add(scroll);
        }
        if (header != null) Attach(header, System.Windows.Controls.Dock.Top, WindowFit.HeaderCap);
        if (footer is Panel actions)
        {
            Button overflow = null!;
            overflow = ActionButton("Selected songs…", ShowOverflow, automationId: "SelectionMenu");
            overflow.Margin = new Thickness(0);
            overflow.Visibility = Visibility.Collapsed;
            void ShowOverflow()
            {
                var menu = new ContextMenu { Placement = PlacementMode.Top, PlacementTarget = overflow };
                foreach (var action in actions.Children.OfType<Button>())
                {
                    var item = new MenuItem { Header = AutomationProperties.GetName(action) };
                    item.Click += (_, _) => action.RaiseEvent(new RoutedEventArgs(Button.ClickEvent, action));
                    menu.Items.Add(item);
                }
                openMenu = menu;
                menu.Closed += (_, _) => { if (openMenu == menu) openMenu = null; };
                menu.IsOpen = true;
            }
            dock.SizeChanged += (_, e) =>
            {
                var small = e.NewSize.Width < 540 || e.NewSize.Height < 260;
                if (small)
                {
                    overflow.Visibility = Visibility.Visible;
                    if (actions.IsKeyboardFocusWithin) overflow.Focus();
                    actions.Visibility = Visibility.Collapsed;
                }
                else
                {
                    actions.Visibility = Visibility.Visible;
                    if (overflow.IsKeyboardFocusWithin) actions.Children.OfType<Button>().FirstOrDefault()?.Focus();
                    overflow.Visibility = Visibility.Collapsed;
                }
            };
            Attach(Fill(new Grid(), actions, overflow), System.Windows.Controls.Dock.Bottom, WindowFit.FooterCap);
        }
        else if (footer != null) Attach(footer, System.Windows.Controls.Dock.Bottom, WindowFit.FooterCap);
        var list = new ListBox
        {
            ItemsSource = items, SelectionMode = SelectionMode.Extended, Background = Brushes.Transparent, BorderThickness = new Thickness(0),
            ItemTemplate = (DataTemplate)FindResource("TrackTemplate"), ItemContainerStyle = (Style)FindResource("TrackItem"),
            HorizontalContentAlignment = HorizontalAlignment.Stretch, Padding = new Thickness(0)
        };
        rows = list;
        AutomationProperties.SetName(list, name);
        VirtualizingPanel.SetIsVirtualizing(list, true);
        VirtualizingPanel.SetVirtualizationMode(list, VirtualizationMode.Recycling);
        ScrollViewer.SetHorizontalScrollBarVisibility(list, ScrollBarVisibility.Disabled);
        ScrollViewer.SetVerticalScrollBarVisibility(list, ScrollBarVisibility.Auto);
        ScrollViewer.SetCanContentScroll(list, true);
        list.MouseDoubleClick += (_, args) =>
        {
            if (args.OriginalSource is not DependencyObject origin || Ancestor<ButtonBase>(origin) != null) return;
            if (ItemsControl.ContainerFromElement(list, origin) is ListBoxItem { DataContext: TrackRow item })
            { Play(item); args.Handled = true; }
        };
        list.PreviewKeyDown += (_, args) =>
        {
            if (args.OriginalSource is ButtonBase) return;
            if (args.Key == Key.Enter && list.SelectedItem is TrackRow item) { Play(item); args.Handled = true; }
            if (args.Key == Key.P && Keyboard.Modifiers == ModifierKeys.Control && Selected().Length != 0)
            { WithSelection(AddRows); args.Handled = true; }
        };
        dock.Children.Add(list);
        return dock;
    }

    private sealed record RowState(HashSet<RowAnchor> Selected, RowAnchor? Focused, string Action, int? ReturnIndex);

    private RowState? RememberRows(bool forPlaylist = false)
    {
        if (rows == null) return null;
        var focused = rows.IsKeyboardFocusWithin ? Keyboard.FocusedElement as DependencyObject : null;
        if (forPlaylist) focused ??= openMenu?.PlacementTarget ??
            (Page.IsKeyboardFocusWithin ? Keyboard.FocusedElement as DependencyObject : null);
        var item = Ancestor<ListBoxItem>(focused)?.DataContext as TrackRow;
        var selected = rows.SelectedItems.Cast<TrackRow>().Select(x => x.Anchor).ToHashSet();
        int? nearby = Page.IsKeyboardFocusWithin && rows.SelectedIndex >= 0 ? rows.SelectedIndex : null;
        string action = focused is Button ? AutomationProperties.GetAutomationId(focused) : "";
        return selected.Count == 0 && item == null && action == "" ? null :
            new(selected, item?.Anchor, action, nearby);
    }

    private void RestoreRows(RowState prior)
    {
        if (rows is not { } list) return;
        TrackRow? focused = null;
        foreach (var item in list.Items.Cast<TrackRow>())
        {
            if (item.Anchor == prior.Focused) focused = item;
            if (prior.Selected.Contains(item.Anchor)) list.SelectedItems.Add(item);
        }
        if (focused == null && prior.ReturnIndex is int nearby && list.Items.Count > 0)
            focused = list.SelectedItem as TrackRow ?? list.Items[Math.Min(nearby, list.Items.Count - 1)] as TrackRow;
        bool toolbar = prior.Focused == null && prior.Action is "AddWholeMix" or "AddSelectedSongs" or "SelectionMenu";
        if (focused != null || list.SelectedItem != null) list.ScrollIntoView(focused ?? list.SelectedItem);
        if (focused == null && !toolbar) return;
        Dispatcher.InvokeAsync(() =>
        {
            if (closed || rows != list || !list.IsVisible || Search.IsKeyboardFocusWithin) return;
            if (toolbar && FindButton(Page, prior.Action) is { IsVisible: true, IsEnabled: true } control)
            {
                control.Focus();
                return;
            }
            if (focused == null ||
                list.ItemContainerGenerator.ContainerFromItem(focused) is not ListBoxItem target) return;
            if (!toolbar && prior.Action != "" && FindButton(target, prior.Action) is { IsEnabled: true } button) button.Focus();
            else target.Focus();
        }, System.Windows.Threading.DispatcherPriority.Loaded);
        static Button? FindButton(DependencyObject node, string id)
        {
            if (node is Button button && AutomationProperties.GetAutomationId(button) == id) return button;
            for (int n = 0; n < VisualTreeHelper.GetChildrenCount(node); ++n)
                if (FindButton(VisualTreeHelper.GetChild(node, n), id) is { } match) return match;
            return null;
        }
    }

    private static T? Ancestor<T>(DependencyObject? node) where T : class
    {
        while (node is Visual)
        {
            if (node is T match) return match;
            node = VisualTreeHelper.GetParent(node);
        }
        return null;
    }

    private TrackRow[] Selected()
    {
        if (rows == null) return [];
        var selected = rows.SelectedItems.Cast<TrackRow>().ToHashSet(ReferenceEqualityComparer.Instance);
        return rows.Items.Cast<TrackRow>().Where(selected.Contains).ToArray();
    }

    private void WithSelection(Action<TrackRow[]> operation)
    {
        var chosen = Selected();
        if (chosen.Any(row => !IsLive(row))) return;
        if (chosen.Length > 0) operation(chosen);
        else { Inform("Select one or more songs first."); rows?.Focus(); }
    }

    private void Play(TrackRow row)
    {
        if (!IsLive(row)) return;
        if (row.PlaybackHelp is { } help)
        {
            playbackSelection.Cancel();
            Inform(help);
            RefreshDock();
            return;
        }
        if (location.Screen == Screen.UpNext && row.OccurrenceID is Guid occurrence)
        {
            if (state.Queue.Upcoming.Any(item => item.Id == occurrence && item.TrackID == row.Track.Id))
                _ = PlaySelection(Checkpoint().Jump(occurrence), navigation: true);
        }
        else QueueRows([row], Placement.Now);
    }

    private void PlayRow(object sender, RoutedEventArgs e)
    {
        if (sender is Button { DataContext: TrackRow row }) Play(row);
    }
    private void AddRow(object sender, RoutedEventArgs e)
    {
        if (sender is Button { DataContext: TrackRow row } && IsLive(row)) AddRows([row]);
    }
    private void RowMenu(object sender, RoutedEventArgs e)
    {
        if (sender is Button { DataContext: TrackRow row } button && IsLive(row)) ShowMenu(button, row);
    }

    private void ShowMenu(Button button, TrackRow row)
    {
        var track = row.Track;
        var menu = new ContextMenu { Placement = PlacementMode.Bottom, PlacementTarget = button };
        void Item(string name, Action action)
        {
            var item = new MenuItem { Header = name };
            item.Click += (_, _) => { if (IsLive(row)) action(); };
            menu.Items.Add(item);
        }
        if (row.CanPlay)
        {
            Item("Play next", () => QueueRows([row], Placement.Next));
            Item("Add to end of queue", () => QueueRows([row], Placement.End));
        }
        else Item("Why can’t I play this song?", () => Inform(row.PlayHint));
        if (CanMakeSongMix(track)) Item("Make a Song Mix", () => OpenSongMix(track));
        Item("Add to playlist…", () => AddRows([row]));
        Item(state.Favourites.Contains(track.Id) ? "Remove from favourites" : "Add to favourites", () => Favourite(track.Id));
        var ratings = new MenuItem { Header = "Rate on this device" };
        for (int n = 0; n <= 10; n++)
        {
            int? value = n == 0 ? null : n;
            var rating = new MenuItem { Header = n == 0 ? "Unrated" : $"{n / 2.0:0.#} stars", IsCheckable = true,
                IsChecked = state.Ratings.FirstOrDefault(x => x.TrackID == track.Id)?.HalfStars == value };
            rating.Click += (_, _) => { if (IsLive(row) && Save(state.Rate(track.Id, value))) Render(); };
            ratings.Items.Add(rating);
        }
        menu.Items.Add(ratings);
        if (!track.Remote) Item("Keep offline…", () => KeepOffline(track.Title, [track.Id]));
        Item("Audio details", () => AudioDetails(track));
        if (track.AlbumID != null) Item("Open album", () => Navigate(new(Screen.Album, track.AlbumKey, location.Offline)));
        openMenu = menu; menu.Closed += (_, _) => { if (openMenu == menu) openMenu = null; }; menu.IsOpen = true;
    }

    private FrameworkElement CollectionActions(string[] ids, string name)
    {
        if (ids.Length == 0) return Bar(ActionButton("Browse library", () => Navigate(new(Screen.Library)), true));
        var more = new Button { Style = (Style)FindResource("Action"), Content = "More" };
        AutomationProperties.SetName(more, "More collection actions");
        more.Click += (_, _) =>
        {
            var menu = new ContextMenu { Placement = PlacementMode.Bottom, PlacementTarget = more };
            void Item(string label, Action action)
            {
                var item = new MenuItem { Header = label };
                item.Click += (_, _) => action();
                menu.Items.Add(item);
            }
            Item("Play next", () => AddToQueue(ids, Placement.Next));
            Item("Add to end of queue", () => AddToQueue(ids, Placement.End));
            if (ids.All(id => !catalog[id].Remote)) Item("Keep offline…", () => KeepOffline(name, ids));
            openMenu = menu; menu.Closed += (_, _) => { if (openMenu == menu) openMenu = null; }; menu.IsOpen = true;
        };
        return Bar(ActionButton("Play", () => AddToQueue(ids, Placement.Now), true),
            ActionButton("Add to playlist", () => AddDialog(ids)), more);
    }
}
