using System.Windows;
using System.Windows.Automation;
using System.Windows.Automation.Peers;
using System.Windows.Controls;
using System.Windows.Media;
using System.Windows.Threading;

namespace RevAMPed;

public partial class MainWindow
{
    private readonly SemaphoreSlim mixLane = new(1, 1);
    private readonly DispatcherTimer dayChange = new() { Interval = TimeSpan.FromMinutes(1) };
    private CancellationTokenSource? mixWork;
    private MixBatch? activeMix;
    private string? RankingScope => service?.Route != null ? connected?.Scope : null;

    private bool CanMakeSongMix(Track track) =>
        catalog.TryGetValue(track.Id, out var actual) && ReferenceEquals(actual, track) &&
        (connected == null || service?.Lifetime.IsCancellationRequested == false) &&
        Discovery.Playable(track, state.Scope, Discovery.ServerPrefix(RankingScope), verified) &&
        (!location.Offline || !track.Remote && state.Saved.Any(set => set.TrackIDs.Contains(track.Id)));

    private void OpenSongMix(Track track)
    {
        if (!CanMakeSongMix(track)) { Inform("That song is no longer available here."); return; }
        Navigate(new(Screen.Mix, Offline: location.Offline, Mix: new(Song: track, SavedOnly: location.Offline)));
    }

    private void EndMix()
    {
        dayChange.Stop();
        mixWork?.Cancel();
        mixWork = null;
        if (activeMix != null && openMenu != null) { openMenu.IsOpen = false; openMenu = null; }
        activeMix = null;
    }

    private bool IsLiveMix(MixBatch batch) => !closed && ReferenceEquals(activeMix, batch) &&
        batch.Current(state, RankingScope, UtcToday);

    private void AddRows(TrackRow[] chosen)
    {
        if (chosen.Length == 0 || chosen.Any(row => !IsLive(row))) return;
        if (chosen[0].Suggestions is { } batch) UseMix(batch, chosen.Select(x => x.Track).ToArray(), null);
        else AddDialog(chosen.Select(x => x.Track.Id).ToArray());
    }

    private void UseMix(MixBatch batch, Track[] songs, Placement? placement)
    {
        if (!IsLiveMix(batch)) return;
        if (!batch.CanUse(state, RankingScope, verified, UtcToday, songs, placement != null))
        {
            Inform("These suggestions are no longer available together. Check your library and the space in Up Next.");
            Render();
            return;
        }
        var ids = songs.Select(t => t.Id).ToArray();
        if (placement is { } destination) AddToQueue(ids, destination, mix: batch);
        else AddDialog(ids);
    }

    // Never queue work against a mutable view or publish a completed ranking
    // to a replacement listener, even when that listener opened the same IDs.
    private async void PrepareMix(MixRequest request, Action<MixBatch> display)
    {
        var library = state;
        var session = connected;
        var listener = session == null ? lifetime.Token : service?.Lifetime ?? new CancellationToken(true);
        using var work = CancellationTokenSource.CreateLinkedTokenSource(listener, lifetime.Token);
        mixWork = work;
        var today = UtcToday;
        var scope = RankingScope;
        var page = location;
        bool Here() => !closed && mixWork == work && !work.IsCancellationRequested && page == location &&
            ConnectedLibrary.SameView(session, connected, listener);
        try
        {
            await Dispatcher.Yield(DispatcherPriority.Background);
            if (!Here()) return;
            var readyFiles = new HashSet<string>(verified, StringComparer.Ordinal);
            var evidence = LocalEvidence();
            await mixLane.WaitAsync(work.Token);
            MixBatch batch;
            try
            {
                batch = await Task.Run(() => new MixBatch(library, scope, readyFiles, today, evidence,
                    request, listener, work.Token), work.Token);
            }
            finally { mixLane.Release(); }
            if (!Here()) return;
            if (!batch.Current(state, RankingScope, UtcToday))
            {
                Render();
                return;
            }
            activeMix = batch;
            dayChange.Start();
            display(batch);
        }
        catch (OperationCanceledException) when (work.IsCancellationRequested) { }
        catch (Exception)
        {
            if (!Here()) return;
            activeMix = null;
            rows = null;
            Page.Content = Empty("Couldn’t prepare suggestions", "Your library and queue are unchanged.",
                ActionButton("Try again", Render), ActionButton("Browse library", () => Navigate(new(Screen.Library))));
        }
        finally { if (mixWork == work) mixWork = null; }
    }

    private void DailyHero(StackPanel content, MixBatch batch)
    {
        content.Children.Clear();
        var recommendation = batch.Selection;
        if (recommendation.Items.Length > 0)
        {
            var tracks = recommendation.Items.Select(x => x.Track).ToArray();
            var info = Column(Label(batch.Request.Title, narrow ? 28 : 35),
                Label(recommendation.Summary, 15, true, new Thickness(0, 4, 0, 8)),
                Bar(ActionButton("Play mix", () => UseMix(batch, tracks, Placement.Now), true),
                    ActionButton("See songs", () =>
                    {
                        if (IsLiveMix(batch)) Navigate(new(Screen.Mix, Mix: batch.Request));
                    })));
            info.VerticalAlignment = VerticalAlignment.Center;
            var pile = new Grid { Width = narrow ? 172 : 282, Height = narrow ? 175 : 236,
                Margin = new Thickness(8, 0, 14, 0) };
            var covers = tracks.DistinctBy(x => x.AlbumKey).Take(3).ToArray();
            for (int i = covers.Length - 1; i >= 0; --i)
            {
                var cover = Cover(covers[i], narrow ? 119 : 183, true);
                cover.RenderTransformOrigin = new Point(.5, .5);
                var transform = new TransformGroup();
                transform.Children.Add(new RotateTransform((i - .5 * (covers.Length - 1)) * 7));
                transform.Children.Add(new TranslateTransform((i - .5 * (covers.Length - 1)) * (narrow ? 18 : 29), 0));
                cover.RenderTransform = transform;
                pile.Children.Add(cover);
            }
            var hero = Fill(new DockPanel(), pile, info);
            hero.SizeChanged += (_, size) =>
            {
                if (size.WidthChanged)
                    DockPanel.SetDock(pile, size.NewSize.Width < 530 ? System.Windows.Controls.Dock.Top : System.Windows.Controls.Dock.Left);
            };
            content.Children.Add(hero);
        }
        else if (CurrentTrack is { } current)
            content.Children.Add(Header(current, current.Title, current.DisplayArtist,
                Bar(ActionButton("Now Playing", () => Navigate(new(Screen.NowPlaying)), true),
                    ActionButton("Up Next", () => Navigate(new(Screen.UpNext))))));
        if (recommendation.Problem != null) content.Children.Add(Label(recommendation.Problem, 14, true));
        else if (checking) content.Children.Add(Label("Checking local originals…", 14, true));
        else if (recommendation.Items.Length == 0)
            content.Children.Add(Label("Try a Song Mix from a track’s menu, or mark songs as favourites to shape your picks.", 15, true));
    }

    private FrameworkElement MixPage(RowState? prior)
    {
        var request = location.Mix ?? new MixRequest(SavedOnly: location.Offline);
        Heading.Text = request.Title;
        var host = new ContentControl
        {
            Content = Label("Finding songs…", 15, true), HorizontalContentAlignment = HorizontalAlignment.Stretch,
            VerticalContentAlignment = VerticalAlignment.Stretch, Focusable = false
        };
        PrepareMix(request, batch =>
        {
            if (Page.Content != host) return;
            host.Content = MixContents(batch);
            if (prior != null) RestoreRows(prior);
        });
        return host;
    }

    private FrameworkElement MixContents(MixBatch batch)
    {
        var request = batch.Request;
        var selection = batch.Selection;
        var actions = Bar();
        var tracks = selection.Items.Select(pick => pick.Track).ToArray();
        if (tracks.Length > 0)
        {
            actions.Children.Add(ActionButton("Play mix", () => UseMix(batch, tracks, Placement.Now), true));
            actions.Children.Add(ActionButton("Play next", () => UseMix(batch, tracks, Placement.Next)));
            actions.Children.Add(ActionButton("Add to playlist", () => UseMix(batch, tracks, null), automationId: "AddWholeMix"));
        }
        // A request originating in Downloads can only browse saved editions.
        if (!request.SavedOnly && state.Saved.Length != 0 && (request.Song == null ||
            state.Saved.Any(s => s.TrackIDs.Contains(request.Song.Id))))
            actions.Children.Add(ActionButton("Saved only", () =>
            {
                if (IsLiveMix(batch)) Navigate(new(Screen.Mix, Offline: true, Mix: request with { SavedOnly = true }));
            }, quiet: true));
        var context = request.SavedOnly ? "Verified downloads" : "Your library";
        string title = selection.Summary.Length == 0 ? "No suggestions yet" : selection.Summary;
        var detail = Label($"{tracks.Length} {(tracks.Length == 1 ? "song" : "songs")}   ·   {context}   ·   No repeats from your queue", 13, true);
        AutomationProperties.SetLiveSetting(detail, AutomationLiveSetting.Polite);
        detail.Loaded += (_, _) =>
        {
            if (!IsLiveMix(batch)) return;
            var peer = UIElementAutomationPeer.FromElement(detail) ?? UIElementAutomationPeer.CreatePeerForElement(detail);
            peer?.RaiseAutomationEvent(AutomationEvents.LiveRegionChanged);
        };
        var byline = Column(Label(title, 18), detail);
        var heading = new DockPanel();
        if (tracks.Length > 0)
        {
            var cover = Cover(request.Song ?? tracks[0], 52);
            cover.Margin = new Thickness(0, 0, 12, 0);
            heading.Children.Add(cover);
        }
        heading.Children.Add(byline);
        if (tracks.Length == 0)
        {
            var reply = selection.Problem ?? (checking ? "Checking local originals. Suggestions will refresh automatically."
                : request.Song != null ? "No other available songs share a known artist, album or genre outside your queue."
                : "There are no more matching songs outside the queue. Try a different collection.");
            actions.Children.Add(ActionButton("Go back", GoBack, true));
            return Scroll(Column(heading, Label(reply, 15, true, new Thickness(0, 12, 0, 8)), actions));
        }
        return Table(selection.Items.Select(p => Row(p.Track.Id, note: p.Reason, suggestions: batch)),
            request.Title, Column(heading, actions), footer: SelectionActions());
    }
}
