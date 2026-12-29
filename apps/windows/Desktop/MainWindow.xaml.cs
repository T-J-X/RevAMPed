using System.Windows;
using System.Windows.Automation;
using System.Windows.Automation.Peers;
using System.Windows.Controls;
using System.Windows.Controls.Primitives;
using System.Windows.Input;
using System.Windows.Media;
using System.Windows.Threading;
using Windows.Media;

namespace RevAMPed;

public partial class MainWindow : Window
{
    private enum Screen { Listen, Library, Playlists, Downloads, UpNext, NowPlaying, Settings, Services, Playlist, Album, Artist, Snapshot, Mix, Search }
    private sealed record Location(Screen Screen, string Key = "", bool Offline = false,
        MusicScope SearchScope = default, int PageIndex = 0, MixRequest? Mix = null);
    private static readonly (Screen Screen, string Glyph, string Title)[] Navigation =
    [
        (Screen.Listen, "\uE80F", "Listen"), (Screen.Library, "\uE8F1", "Library"),
        (Screen.Playlists, "\uE8FD", "Playlists"), (Screen.Downloads, "\uE896", "Downloads"),
        (Screen.UpNext, "\uE8B1", "Up Next"), (Screen.NowPlaying, "\uE768", "Now Playing"),
        (Screen.Settings, "\uE713", "Settings")
    ];
    private readonly Stack<Location> back = new();
    private Location location = new(Screen.Listen);
    private readonly Dictionary<Location, double> offsets = [];
    private Dictionary<string, Track> catalog = [];
    private HashSet<string> favouriteIDs = [];
    private Dictionary<string, int> starsByID = [];
    private readonly HashSet<string> verified = [];
    private readonly CancellationTokenSource lifetime = new();
    private readonly AppearanceController appearance;
    private readonly DispatcherTimer debounce = new() { Interval = TimeSpan.FromMilliseconds(130) };
    private readonly DispatcherTimer ticker = new() { Interval = TimeSpan.FromMilliseconds(300) };
    private readonly DispatcherTimer volumeSave = new() { Interval = TimeSpan.FromMilliseconds(350) };
    private readonly WindowsLaunch launch;
    private bool study => launch.Study;
    private Library state;
    private LibraryStore? store;
    private MediaBackend player = null!;
    private Vault vault = null!;
    private CoverCache covers = null!;
    private CancellationTokenSource? job;
    private readonly QueueEdits queueEdits = new();
    private Playlist[]? previousPlaylists;
    private Track? focus;
    private bool ready, compact, narrow, closed, settingControls;
    private bool checking;
    private int groupColumns;
    private Location? renderedLocation;
    private readonly Dictionary<Screen, (Button Button, TextBlock Title, Border Band)> navigationButtons = [];
    private (Screen Screen, bool Compact)? lastNavigation;
    private string libraryGroup = "Albums", downloadsGroup = "Saved";
    private ListBox? rows;
    private string Query => Search.Text;
    private Track? CurrentTrack => state.Queue.Current is { } entry ? catalog.GetValueOrDefault(entry.TrackID) : null;
    private DateOnly UtcToday => DateOnly.FromDateTime(DateTime.UtcNow);

    internal MainWindow(WindowsLaunch launch)
    {
        this.launch = launch;
        state = Library.Empty(launch.Scope);
        InitializeComponent();
        appearance = new(this, ApplyAppearance);
        ApplyAppearance();
        StudyLabel.Visibility = study ? Visibility.Visible : Visibility.Collapsed;
        Heading.Text = "Listen";
        Page.Content = Label("Opening your library…", 16, true);
        Dock.Visibility = Visibility.Collapsed;
        Search.IsEnabled = BackButton.IsEnabled = false;
        Timeline.LostMouseCapture += (_, _) =>
        {
            if (ready && scrubbing != null && scrubbing == player.EntryID)
            {
                playbackSelection.Cancel();
                player.Seek(ListeningLabels.Milliseconds(Timeline.Value));
            }
            scrubbing = null;
            if (ready) UpdateTime();
        };
        Timeline.GotMouseCapture += (_, _) => { if (ready) scrubbing = player.EntryID; };
        debounce.Tick += (_, _) => { debounce.Stop(); if (ready) Render(); };
        dayChange.Tick += (_, _) =>
        {
            if (activeMix != null && !IsLiveMix(activeMix) && !closed) Render();
        };
        ticker.Tick += (_, _) => UpdateTime();
        volumeSave.Tick += (_, _) =>
        {
            volumeSave.Stop();
            if (ready) Save(state with { Options = state.Options with { Volume = Volume.Value / 100 } });
        };
        Loaded += async (_, _) => await Open();
        Viewport.SizeChanged += (_, _) => LayoutShell();
        Activated += (_, _) => Motion();
        Deactivated += (_, _) => Motion();
        StateChanged += (_, _) => Motion();
        Closed += (_, _) => Shutdown();
    }

    private async Task Open()
    {
        try
        {
            string root = Path.Combine(Environment.GetFolderPath(Environment.SpecialFolder.LocalApplicationData),
                "RevAMPed", "Windows");
            var scope = state.Scope;
            store = new(root, scope);
            vault = new(root, scope);
            covers = new(vault);
            var token = lifetime.Token;
            var loaded = await Task.Run(async () =>
            {
                var saved = store.Read();
                if (saved != null) return Vault.RefreshStudy(saved, token);
                return study ? await vault.CreateStudy(token) : Library.Empty(scope);
            }, token);
            if (closed) return;
            if (study && store.Read() == null) store.Commit(loaded);
            state = loaded;
            Reindex();
            secureStore = new WindowsPrivateStore(Path.Combine(root, scope, "Private"));
            localHistory = OpenHistory(scope);
            player = new MediaBackend(Dispatcher, vault);
            player.Discontinuity += meter.Interrupt;
            player.Changed += RefreshDock;
            player.Ended += () => { CompletedListen(); Step(1, completed: true); };
            player.Problem += Inform;
            player.Command += (issued, opened, readable, command) =>
            {
                if (!PlaybackGeneration.CanDispatch(issued, opened, state.Queue.Current, CurrentTrack, readable)) return;
                switch (command)
                {
                    case SystemMediaTransportControlsButton.Next: Step(1); break;
                    case SystemMediaTransportControlsButton.Previous: Step(-1); break;
                    case SystemMediaTransportControlsButton.Play: SetPlaying(true); break;
                    case SystemMediaTransportControlsButton.Pause: SetPlaying(false); break;
                }
            };
            Volume.Value = state.Options.Volume * 100;
            player.Volume(state.Options.Volume);
            ready = true;
            checking = catalog.Count > 0;
            Search.IsEnabled = true;
            ApplyAppearance();
            Render();
            foreach (var track in loaded.Tracks)
            {
                bool valid = await vault.Verify(track, token);
                if (closed) return;
                Vault.ApplyVerification(verified, catalog, track, valid);
            }
            checking = false;
            int unavailable = state.Tracks.Count(track => !track.Remote && !verified.Contains(track.Id));
            if (unavailable != 0)
                Inform(study ? "Some study recordings are unavailable. Choose another song."
                    : $"{unavailable} original(s) unavailable. Choose Library → Add music (Ctrl+O) and select the same files again.");
            // A visible table may have captured "Checking original" at launch.
            if (rows != null || location.Screen is Screen.Listen or Screen.Playlist or Screen.Mix or Screen.Search or
                Screen.NowPlaying or Screen.UpNext || location.Offline) Render();
            else RefreshDock();
        }
        catch (OperationCanceledException) when (closed) { }
        catch (Exception) when (!ready)
        {
            store?.Dispose(); store = null;
            Heading.Text = "Library unavailable";
            Page.Content = Empty("Your files are unchanged",
                "Close any other copy of this library. If it still won’t open, preserve the local library folder for recovery.",
                ActionButton("Try again", async () => await Open(), true));
        }
    }

    private void Reindex()
    {
        var updated = state.Tracks.ToDictionary(track => track.Id);
        verified.RemoveWhere(id => !Vault.SameOriginal(catalog.GetValueOrDefault(id), updated.GetValueOrDefault(id)));
        catalog = updated;
        IndexCuration();
    }

    private void IndexCuration()
    {
        favouriteIDs = state.Favourites.ToHashSet();
        starsByID = state.Ratings.ToDictionary(r => r.TrackID, r => r.HalfStars);
    }

    private bool Save(Library candidate)
    {
        if (!ready || closed || store == null) return false;
        try
        {
            if (connected != null)
            {
                if (service?.Lifetime.IsCancellationRequested != false) return false;
                connected.Commit(candidate, store.Commit);
            }
            else store.Commit(candidate);
            if (!ReferenceEquals(candidate.Queue, state.Queue)) playbackSelection.QueueChanged(candidate.Queue.CurrentID);
            else if (!ReferenceEquals(candidate.Saved, state.Saved)) playbackSelection.SavedChanged(candidate, verified);
            bool changed = !ReferenceEquals(candidate.Tracks, state.Tracks);
            bool curated = candidate.Favourites != state.Favourites || candidate.Ratings != state.Ratings;
            state = candidate;
            if (changed) Reindex();
            else if (curated) IndexCuration();
            return true;
        }
        catch (Exception ex) when (ex is IOException or UnauthorizedAccessException or InvalidDataException or System.Security.Cryptography.CryptographicException)
        {
            Inform("Couldn’t save changes. Check free space and folder access, then try again.");
            return false;
        }
    }

    private void Shutdown()
    {
        if (closed) return;
        ticker.Stop(); EndSearch(release: true); EndMix(); volumeSave.Stop(); queueEdits.Clear();
        if (ready)
        {
            if (!Save(state with { Queue = Checkpoint(), Options = state.Options with { Volume = Volume.Value / 100 } }))
                MessageBox.Show("Playback position could not be saved. Your previous library remains intact.", "RevAMPed");
            playbackSelection.Cancel();
            player.Dispose();
            CloseHistory(localHistory);
            CloseHistory(connectedHistory);
        }
        closed = true;
        lifetime.Cancel();
        ReleaseConnection();
        job?.Cancel();
        store?.Dispose();
        appearance.Dispose();
    }

    private void ApplyAppearance()
    {
        UpdateColour();
        double size = appearance.TextScale(state.Options);
        Root.LayoutTransform = new ScaleTransform(size, size);
        var area = SystemParameters.WorkArea;
        (MinWidth, MinHeight) = WindowFit.Minimum(area.Width, area.Height);
        if (!IsLoaded)
        {
            Width = Math.Min(Width, area.Width * .96);
            Height = Math.Min(Height, area.Height * .96);
        }
        LayoutShell();
        Motion();
    }

    private void LayoutShell()
    {
        // Keep all live controls in place, including keyboard focus, list
        // selection, preview dialogs and the current gallery page.
        double scale = appearance.TextScale(state.Options);
        var fit = WindowFit.Measure(Viewport.ActualWidth > 0 ? Viewport.ActualWidth : Width,
            Viewport.ActualHeight > 0 ? Viewport.ActualHeight : Height, scale,
            SystemParameters.VerticalScrollBarWidth, SystemParameters.HorizontalScrollBarHeight);
        Root.Width = fit.Width;
        Root.Height = fit.Height;
        compact = fit.Compact;
        narrow = fit.Narrow;
        Rail.Width = compact ? 70 : 206;
        Rail.Padding = compact ? new Thickness(4, 8, 4, 4) : new Thickness(10, 14, 10, 14);
        Rail.Margin = fit.Small ? new Thickness(4, 6, 2, 0) : new Thickness(16, 16, 4, 0);
        Body.Margin = fit.Small ? new Thickness(6, 6, 8, 0) : new Thickness(18, 16, 18, 0);
        Page.Margin = new Thickness(2, fit.Small ? 5 : 16, 0, 4);
        Brand.Visibility = compact ? Visibility.Collapsed : Visibility.Visible;
        BrandBlock.Visibility = fit.Height < 515 && compact ? Visibility.Collapsed : Visibility.Visible;
        Search.Width = fit.Small ? 88 : narrow ? 110 : 185;
        VolumeIcon.Visibility = narrow ? Visibility.Collapsed : Visibility.Visible;
        Volume.Width = fit.Small ? 40 : narrow ? 54 : 86;
        Timeline.Width = fit.Small ? 106 : narrow ? 158 : 234;
        DockImage.Visibility = fit.Width < 640 ? Visibility.Collapsed : Visibility.Visible;
        Dock.Margin = fit.Small ? new Thickness(4, 3, 4, 4) : new Thickness(16, 12, 16, 16);
        Dock.Padding = fit.Small ? new Thickness(3, 4, 3, 4) : new Thickness(12, 8, 12, 8);
        Heading.FontSize = fit.Small ? 20 : narrow ? 23 : 28;
        NoticeViewport.MaxHeight = fit.Small ? 40 : 96;
        StudyLabel.Text = fit.Small ? "Study   ·   Generated test tones" : "Study library   ·   Fictional albums and generated test tones";
        StudyLabel.Margin = new Thickness(4, fit.Small ? 2 : 10, 4, 0);
        groupColumns = WindowFit.Columns(fit.Width - Rail.Width - (fit.Small ? 46 : 76));
        if (ready) DrawNavigation();
    }

    private void DrawNavigation()
    {
        Screen active = location.Screen switch
        {
            Screen.Album or Screen.Artist or Screen.Search or Screen.Mix when location.Offline => Screen.Downloads,
            Screen.Search when location.SearchScope.Area == MusicArea.Playlist => Screen.Playlists,
            Screen.Album or Screen.Artist or Screen.Search => Screen.Library,
            Screen.Playlist => Screen.Playlists, Screen.Snapshot => Screen.Downloads,
            Screen.Mix => Screen.Listen, Screen.Services => Screen.Settings, _ => location.Screen
        };
        if (lastNavigation == (active, compact)) return;
        for (int i = 0; i < Navigation.Length; ++i)
        {
            var (screen, glyph, title) = Navigation[i];
            if (!navigationButtons.TryGetValue(screen, out var item))
            {
                var control = ActionButton(title, () => Navigate(new(screen, Offline: screen == Screen.Downloads)),
                    quiet: true);
                control.ToolTip = $"{title}   Ctrl+{i + 1}";
                control.MinHeight = 44;
                control.Margin = new Thickness(0, 2, 0, 2);
                var symbol = new TextBlock { Text = glyph, FontSize = 18, VerticalAlignment = VerticalAlignment.Center,
                    FontFamily = (FontFamily)FindResource("GlyphFace") };
                var caption = new TextBlock { Text = title, FontSize = 15, VerticalAlignment = VerticalAlignment.Center,
                    Margin = new Thickness(12, 0, 0, 0) };
                var band = new Border { CornerRadius = new CornerRadius(2), Height = 3, Width = 14,
                    Margin = new Thickness(0, 0, 0, -5), HorizontalAlignment = HorizontalAlignment.Center,
                    VerticalAlignment = VerticalAlignment.Bottom };
                band.SetResourceReference(BackgroundProperty, "OnSelected");
                var content = Fill(new StackPanel { Orientation = Orientation.Horizontal },
                    Fill(new Grid(), symbol, band), caption);
                control.Content = content;
                (screen == Screen.Settings ? Utilities : Destinations).Children.Add(control);
                navigationButtons.Add(screen, item = (control, caption, band));
            }
            var button = item.Button;
            button.Padding = new Thickness(compact ? 4 : 10, 6, 4, 6);
            button.HorizontalContentAlignment = compact ? HorizontalAlignment.Center : HorizontalAlignment.Left;
            item.Title.Visibility = compact ? Visibility.Collapsed : Visibility.Visible;
            item.Band.Visibility = screen == active ? Visibility.Visible : Visibility.Collapsed;
            if (screen == active)
            {
                button.SetResourceReference(BackgroundProperty, "Selected");
                button.SetResourceReference(ForegroundProperty, "OnSelected");
            }
            else
            {
                button.ClearValue(BackgroundProperty);
                button.ClearValue(ForegroundProperty);
            }
            AutomationProperties.SetItemStatus(button, screen == active ? "Selected" : "");
        }
        lastNavigation = (active, compact);
    }

    private void Navigate(Location next, bool remember = true)
    {
        if (!ready) return;
        if (next.Screen != Screen.Services) LeaveServicePicker();
        if (location.Screen == Screen.Search) EndSearch(release: true);
        else if (Page.Content is ScrollViewer viewer) offsets[location] = viewer.VerticalOffset;
        if (remember && next != location) back.Push(location);
        location = next;
        settingControls = true;
        Search.IsUndoEnabled = false;
        Search.Text = next.Screen == Screen.Search ? next.Key : "";
        Search.IsUndoEnabled = true;
        settingControls = false;
        Render();
        if (Page.Content is ScrollViewer scroll) scroll.ScrollToVerticalOffset(offsets.GetValueOrDefault(next));
    }

    private void Render()
    {
        if (!ready || closed) return;
        EndMix();
        stageMotion?.BeginAnimation(TranslateTransform.YProperty, null);
        stageMotion = null;
        repaintStage = null;
        drifting = false;
        var place = location;
        var prior = place == renderedLocation ? RememberRows() : null;
        if (playlistReturn is { } origin && ReferenceEquals(origin.Place, place) &&
            ReferenceEquals(origin.Listener, connected) && !ReferenceEquals(origin.Before, state.Playlists))
            prior = origin.Rows;
        renderedLocation = place;
        var title = Navigation.FirstOrDefault(n => n.Screen == place.Screen).Title;
        focus = null;
        rows = null;
        Heading.Text = title ?? place.Screen switch
        {
            Screen.Mix => "Today’s mix", Screen.Snapshot => "Saved offline",
            Screen.Services => "Connected Services", _ => place.Screen.ToString()
        };
        Page.Content = place.Screen switch
        {
            Screen.Listen => Home(),
            Screen.Library => Browse(false),
            Screen.Downloads => Browse(true),
            Screen.Playlists => Playlists(),
            Screen.UpNext => QueuePage(),
            Screen.NowPlaying => NowPlaying(),
            Screen.Settings => SettingsPage(),
            Screen.Services => ServicesPage(),
            Screen.Album or Screen.Artist => Detail(place),
            Screen.Playlist => PlaylistPage(place),
            Screen.Snapshot => SnapshotPage(place),
            Screen.Mix => MixPage(prior),
            Screen.Search => SearchPage(prior),
            _ => throw new InvalidOperationException()
        };
        if (prior != null && place.Screen is not (Screen.Search or Screen.Mix)) RestoreRows(prior);
        Heading.ToolTip = Heading.Text;
        BackButton.IsEnabled = back.Count > 0;
        ClearSearch.Visibility = Search.Text.Length > 0 ? Visibility.Visible : Visibility.Collapsed;
        string searchLabel = "Search " + ScopeName(SearchScope(place));
        Search.ToolTip = searchLabel + " (Ctrl+F) · Search tips (F1)";
        AutomationProperties.SetName(Search, searchLabel);
        DrawNavigation();
        UpdateColour();
        RefreshDock();
    }

    private void SearchChanged(object sender, TextChangedEventArgs e)
    {
        if (settingControls || !ready) return;
        if (location.Screen != Screen.Search && Query.Length > 0)
        {
            LeaveServicePicker();
            back.Push(location);
            location = new(Screen.Search, Query, location.Offline, SearchScope(location));
        }
        else if (location.Screen == Screen.Search)
        {
            if (Query.Length == 0) { GoBack(); return; }
            location = location with { Key = Query, PageIndex = 0 };
        }
        else return;
        EndMix();
        EndSearch(release: false);
        rows = null;
        Page.Content = Label("Searching…", 15, true);
        Heading.Text = "Search";
        BackButton.IsEnabled = true;
        ClearSearch.Visibility = Visibility.Visible;
        debounce.Start();
    }

    private void GoBack()
    {
        if (back.TryPop(out var target)) Navigate(target, false);
    }

    private void Inform(string message)
    {
        if (closed) return;
        NoticeText.Text = message;
        NoticeViewport.ScrollToTop();
        Notice.Visibility = Visibility.Visible;
        var peer = UIElementAutomationPeer.FromElement(NoticeText) ?? UIElementAutomationPeer.CreatePeerForElement(NoticeText);
        peer?.RaiseAutomationEvent(AutomationEvents.LiveRegionChanged);
    }

    private void WindowKeyDown(object sender, KeyEventArgs e)
    {
        if (!ready) return;
        var mods = Keyboard.Modifiers;
        var key = e.Key == Key.System ? e.SystemKey : e.Key;
        if (mods == ModifierKeys.Control && key is Key.F or Key.L)
        { Search.Focus(); Search.SelectAll(); e.Handled = true; return; }
        if (key == Key.Escape && playbackSelection.Pending)
        { playbackSelection.Cancel(); RefreshDock(); e.Handled = true; return; }
        if (key == Key.Escape && Query.Length > 0) { Search.Clear(); e.Handled = true; return; }
        if (Search.IsKeyboardFocusWithin && mods == ModifierKeys.None)
        {
            if (key == Key.F1) { SearchTips(); e.Handled = true; return; }
            if (location.Screen == Screen.Search && key is Key.Down or Key.Enter)
            { FocusMatches(); e.Handled = true; return; }
        }
        if (Keyboard.FocusedElement is TextBoxBase or ComboBox) return;
        if (mods == ModifierKeys.Control && key is >= Key.D1 and <= Key.D7)
        {
            var target = Navigation[key - Key.D1].Screen;
            Navigate(new(target, Offline: target == Screen.Downloads));
        }
        else if (mods == ModifierKeys.Control && key == Key.Left) Step(-1);
        else if (mods == ModifierKeys.Control && key == Key.Right) Step(1);
        else if (mods == ModifierKeys.Control && key == Key.O && !study) ImportFiles();
        else if (mods == ModifierKeys.Control && key == Key.Z && location.Screen == Screen.UpNext) UndoQueue();
        else if (mods == ModifierKeys.Control && key == Key.Z && location.Screen is Screen.Playlists or Screen.Playlist) UndoPlaylists();
        else if (mods == ModifierKeys.Alt && key == Key.Left || key == Key.Escape) GoBack();
        else if (mods == ModifierKeys.None && key == Key.Space && Keyboard.FocusedElement is not (ButtonBase or Slider or ListBoxItem))
            TogglePlay();
        else return;
        e.Handled = true;
    }

    private void BackClicked(object sender, RoutedEventArgs e) => GoBack();
    private void ClearClicked(object sender, RoutedEventArgs e) => Search.Clear();
    private void DismissNotice(object sender, RoutedEventArgs e) => Notice.Visibility = Visibility.Collapsed;
    private void CancelClicked(object sender, RoutedEventArgs e) => job?.Cancel();
    private void PlayerClicked(object sender, RoutedEventArgs e) => Navigate(new(Screen.NowPlaying));
    private void QueueClicked(object sender, RoutedEventArgs e) => Navigate(new(Screen.UpNext));
}
