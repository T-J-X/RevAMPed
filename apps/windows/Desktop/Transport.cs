using System.Windows;
using System.Windows.Automation;
using System.Windows.Automation.Peers;
using System.Windows.Controls;
using System.Windows.Controls.Primitives;
using System.Windows.Input;
using System.Windows.Media;
using System.Windows.Media.Animation;

namespace RevAMPed;

public partial class MainWindow
{
    private DateTime? stopAtUtc;
    private Guid? stopAtEnd;
    private Guid? scrubbing;
    private TranslateTransform? stageMotion;
    private bool drifting;

    private ListeningQueue Checkpoint() =>
        player.EntryID == state.Queue.CurrentID && player.EntryID != null
            ? state.Queue with
            {
                PositionMs = Math.Max(0, player.PositionMs),
                ResumeFingerprint = player.State == Transport.Opening ? state.Queue.ResumeFingerprint : player.ResumeFingerprint
            } : state.Queue;

    private readonly PlaybackSelection playbackSelection = new();
    private CancellationToken PlaybackAuthority =>
        connected == null ? lifetime.Token : service?.Lifetime ?? new CancellationToken(true);

    private void FinishSelection()
    {
        if (playbackSelection.TakeEnd(state.Queue.CurrentID, PlaybackAuthority) && player.EntryID == null)
            Step(1, completed: true);
        else RefreshDock();
    }

    // Prepare first. A refused source must not move the queue, invalidate
    // undo, clear a sleep timer or tear down an existing playback session.
    private async Task PlaySelection(ListeningQueue next, bool navigation = false, bool resume = false,
        QueueSelection? selection = null)
    {
        if (next.Current is not { } entry || !catalog.TryGetValue(entry.TrackID, out var track)) return;
        var before = state.Queue;
        var listener = connected;
        var authority = PlaybackAuthority;
        bool Current() => !closed && ConnectedLibrary.SameView(listener, connected, authority) &&
            ReferenceEquals(before, state.Queue) && ReferenceEquals(track, catalog.GetValueOrDefault(entry.TrackID)) &&
            (selection == null || selection.Current(state, catalog, verified, RankingScope, UtcToday, LocalEvidence));

        bool accepted = false;
        bool Start(Stream input, CancellationTokenSource operation)
        {
            if (!resume && !SaveQueue(next, navigation)) return false;
            if (!track.Remote) Vault.ApplyVerification(verified, catalog, track, true);
            _ = player.Start(entry, track, next.PositionMs, next.ResumeFingerprint, input, operation);
            accepted = true;
            return true;
        }

        var work = playbackSelection.TryStart(track, verified.Contains(track.Id), checking,
            vault, service, authority, Current, Start, selection);
        if (!work.IsCompleted) RefreshDock();
        var refusal = await work;
        if (closed || playbackSelection.Pending) return;
        if (accepted) { QueueChanged(); return; }
        if (refusal != null && Current())
        {
            MarkUnavailable(selection?.Failed ?? track);
            Inform(refusal);
        }
        FinishSelection();
    }

    private void MarkUnavailable(Track track)
    {
        if (track.Remote || !verified.Contains(track.Id)) return;
        Vault.ApplyVerification(verified, catalog, track, false);
        Render();
    }

    private void SetPlaying(bool play)
    {
        playbackSelection.Cancel();
        player.SetPlaying(play);
    }

    private void TogglePlay()
    {
        if (CurrentTrack == null) { Navigate(new(Screen.Library)); return; }
        // The dock and Space always control the current occurrence. A new
        // Play supersedes a pending check through the same selection owner.
        if (player.EntryID != null) SetPlaying(!player.WantsPlay);
        else _ = PlaySelection(state.Queue, resume: true);
    }

    private void Step(int step, bool completed = false)
    {
        if (CurrentTrack == null) return;
        var current = state.Queue;
        bool shouldStop = completed && (stopAtEnd == current.CurrentID || stopAtUtc <= DateTime.UtcNow);
        // An explicit selection can be waiting on disk or server access
        // when the outgoing track ends. Do not replace it with auto-advance.
        if (completed && !shouldStop && playbackSelection.DeferEnd(current.CurrentID, PlaybackAuthority))
        { RefreshDock(); return; }
        var changed = shouldStop ? null : current.Advance(step, completed);
        if (changed != null) { _ = PlaySelection(changed, navigation: true); return; }
        if (!completed) return;
        playbackSelection.Cancel();
        Save(state with { Queue = current with { PositionMs = 0, ResumeFingerprint = null } });
        stopAtEnd = null;
        stopAtUtc = null;
        if (shouldStop) Inform("Sleep timer finished.");
        QueueChanged();
    }

    private void AddToQueue(IEnumerable<string> trackIDs, Placement placement, OfflineSet? whole = null,
        MixBatch? mix = null)
    {
        var ids = trackIDs.ToArray();
        if (ids.Length == 0) return;
        if (ids.Length > 100_000 - state.Queue.Entries.Length)
        { Inform("Up Next has room for fewer songs. Select a smaller group or remove songs from the queue."); return; }
        var selection = QueueSelection.Capture(state, catalog, verified, ids, SearchScope(location), whole, mix);
        if (selection == null) { Inform("The library changed. Choose the songs again."); return; }
        if (placement != Placement.Now)
        {
            foreach (var song in selection.Editions)
                if (PlaybackAvailability.For(song, verified.Contains(song.Id), checking).Recovery is { } reason)
                { Inform(reason); return; }
            _ = AppendSelection(selection, placement);
            return;
        }
        _ = PlaySelection(Checkpoint().Enqueue(selection.IDs, placement), selection: selection);
    }

    private async Task AppendSelection(QueueSelection selection, Placement placement)
    {
        var listener = connected;
        var authority = PlaybackAuthority;
        bool Current() => !closed && ConnectedLibrary.SameView(listener, connected, authority) &&
            selection.Current(state, catalog, verified, RankingScope, UtcToday, LocalEvidence);
        void Commit()
        {
            // Keep the current position earned while the files were checked.
            if (ChangeQueue(Checkpoint().Enqueue(selection.IDs, placement)))
                Inform($"{selection.IDs.Length} added to Up Next." + (queueEdits.Available
                    ? " Use Undo in Up Next to restore the previous order." : ""));
        }
        var work = playbackSelection.TryAppend(selection, vault, authority, Current, Commit);
        if (!work.IsCompleted) RefreshDock();
        var refusal = await work;
        if (closed || playbackSelection.Pending) return;
        if (refusal != null && Current())
        {
            if (selection.Failed is { } failed) MarkUnavailable(failed);
            Inform(refusal);
        }
        FinishSelection();
    }

    private bool SaveQueue(ListeningQueue next, bool navigation)
    {
        var prior = Checkpoint();
        if (!Save(state with { Queue = next })) return false;
        if (navigation) queueEdits.Navigated(next);
        else queueEdits.Edited(prior, next);
        if (next.CurrentID != prior.CurrentID) stopAtEnd = null;
        return true;
    }

    private bool ChangeQueue(ListeningQueue next)
    {
        if (!SaveQueue(next, navigation: false)) return false;
        QueueChanged();
        return true;
    }

    private void QueueChanged()
    {
        if (location.Screen is Screen.UpNext or Screen.Mix or Screen.Listen or Screen.Playlist or Screen.NowPlaying) Render();
        else { UpdateColour(); RefreshDock(); }
    }

    private void UndoQueue()
    {
        if (!queueEdits.Available) return;
        // Only the order and queue modes change. Keep the active player,
        // occurrence, listening meter, pause state and timers untouched.
        if (queueEdits.Restore(Checkpoint()) is { } restored && Save(state with { Queue = restored }))
            queueEdits.Clear();
        Render();
    }

    private CancellationToken shownRequest;

    private void RefreshSelectionProgress()
    {
        var request = playbackSelection.PendingRequest;
        if (request == shownRequest) return;
        shownRequest = request;
        bool focused = SelectionCancel.IsKeyboardFocusWithin;
        if (!request.CanBeCanceled)
        {
            SelectionProgress.Visibility = Visibility.Collapsed;
            SelectionCancel.Content = null;
            SelectionMessage.Text = "";
            if (focused) Search.Focus();
            return;
        }

        bool play = playbackSelection.PendingPlay;
        SelectionMessage.Text = play ? "Preparing playback…" : "Checking songs for Up Next…";
        var cancel = ActionButton("Cancel", () =>
        {
            if (playbackSelection.TryCancel(request)) RefreshDock();
        }, automationId: "CancelSelection");
        cancel.MinHeight = 44;
        string label = play ? "Cancel playback request" : "Cancel adding songs";
        cancel.ToolTip = label + " (Esc)";
        AutomationProperties.SetName(cancel, label);
        AutomationProperties.SetAcceleratorKey(cancel, "Esc");
        SelectionCancel.Content = cancel;
        SelectionProgress.Visibility = Visibility.Visible;
        if (focused) cancel.Focus();

        // Announce once after layout, skipping work that already finished.
        _ = Dispatcher.InvokeAsync(() =>
        {
            if (closed || request != playbackSelection.PendingRequest || !SelectionProgress.IsVisible) return;
            var peer = UIElementAutomationPeer.FromElement(SelectionMessage) ??
                UIElementAutomationPeer.CreatePeerForElement(SelectionMessage);
            peer?.RaiseAutomationEvent(AutomationEvents.LiveRegionChanged);
        }, System.Windows.Threading.DispatcherPriority.Loaded);
    }

    private void RefreshDock()
    {
        if (!ready || closed) return;
        RefreshSelectionProgress();
        var current = CurrentTrack;
        Dock.Visibility = current == null ? Visibility.Collapsed : Visibility.Visible;
        if (current == null) { ticker.Stop(); Motion(); return; }
        var queue = state.Queue;
        SongName.Text = current.Title;
        var facts = SongLabels.For(current, state.Options);
        var availability = PlaybackAvailability.For(current, verified.Contains(current.Id), checking);
        string status = player.State switch
        {
            Transport.Opening => "Opening original…",
            _ when player.Positioning => "Seeking…",
            _ when player.NeedsPositionRetry => "Position unavailable. Press Play to retry.",
            Transport.Buffering => "Buffering…",
            Transport.Failed => "Playback unavailable",
            _ when player.EntryID == null && (availability.Recovery != null || (!current.Remote && checking && !verified.Contains(current.Id)))
                => availability.Status,
            _ => current.DisplayArtist
        };
        SongArtist.Text = facts.Text.Length == 0 ? status : status + "   ·   " + facts.Text;
        SongArtist.ToolTip = SongArtist.Text;
        AutomationProperties.SetName(OpenPlayer, facts.After($"Now Playing, {SongName.Text}, {status}"));
        DockImage.Background = new ImageBrush(covers.For(current, localOnly: location.Screen == Screen.Search)) { Stretch = Stretch.Uniform };
        void ButtonState(ButtonBase button, string label, string icon, bool selected = false)
        {
            button.ToolTip = label;
            AutomationProperties.SetName(button, label);
            if (selected)
            {
                button.SetResourceReference(BackgroundProperty, "Selected");
                button.SetResourceReference(ForegroundProperty, "OnSelected");
                var dot = new Border { Width = 12, Height = 3, CornerRadius = new CornerRadius(2),
                    HorizontalAlignment = HorizontalAlignment.Center, VerticalAlignment = VerticalAlignment.Bottom,
                    Margin = new Thickness(0, 0, 0, -4) };
                dot.SetResourceReference(BackgroundProperty, "OnSelected");
                button.Content = Fill(new Grid(), new TextBlock { Text = icon }, dot);
            }
            else
            {
                button.ClearValue(BackgroundProperty);
                button.ClearValue(ForegroundProperty);
                button.Content = icon;
            }
        }
        bool pause = player.EntryID != null && player.WantsPlay;
        ButtonState(Toggle, pause ? "Pause" : "Play", pause ? "\uE769" : "\uE768");
        AutomationProperties.SetHelpText(Toggle, player.EntryID == null ? availability.Recovery ?? "" : "");
        bool favourite = state.Favourites.Contains(current.Id);
        ButtonState(Heart, favourite ? "Remove from favourites" : "Add to favourites", favourite ? "\uEB52" : "\uEB51", favourite);
        bool shuffled = queue.BeforeShuffle != null;
        ButtonState(Shuffle, shuffled ? "Shuffle on. Restore upcoming order" : "Shuffle off. Shuffle upcoming tracks", "\uE8B1", shuffled);
        Shuffle.IsChecked = shuffled;
        AutomationProperties.SetItemStatus(Shuffle, shuffled ? "On" : "Off");
        Shuffle.IsEnabled = shuffled || queue.Entries.Length - queue.Index > 2;
        ButtonState(Repeat, $"Repeat {queue.Repeat}. Change repeat mode", queue.Repeat == RepeatMode.One ? "\uE8ED" : "\uE8EE",
            queue.Repeat != RepeatMode.Off);
        Repeat.IsChecked = queue.Repeat switch { RepeatMode.All => true, RepeatMode.One => null, _ => false };
        AutomationProperties.SetItemStatus(Repeat, $"Repeat {queue.Repeat}");
        Previous.IsEnabled = queue.Index > 0 || queue.Repeat == RepeatMode.All;
        Next.IsEnabled = queue.Index + 1 < queue.Entries.Length || queue.Repeat == RepeatMode.All;
        player.UpdateCommands(Previous.IsEnabled, Next.IsEnabled);
        UpdateTime();
        if (player.WantsPlay || stopAtUtc != null) ticker.Start(); else ticker.Stop();
        Motion();
    }

    private void UpdateTime()
    {
        if (closed) return;
        if (stopAtUtc <= DateTime.UtcNow)
        {
            stopAtUtc = null;
            SetPlaying(false);
            Inform("Sleep timer finished.");
            if (location.Screen == Screen.NowPlaying) Render();
        }
        ObserveHistory();
        if (Timeline.IsMouseCaptureWithin) return;
        var length = player.DurationMs > 0 ? player.DurationMs : CurrentTrack?.DurationMs;
        long position = player.EntryID != null ? player.PositionMs : state.Queue.PositionMs;
        settingControls = true;
        Timeline.IsEnabled = player.CanSeek;
        Timeline.Maximum = Math.Max(.001, (length ?? 0) / 1000d);
        Timeline.Value = Math.Clamp(position / 1000d, 0, Timeline.Maximum);
        settingControls = false;
        TimeStatus(position, length);
    }

    private void TimeStatus(long position, long? length)
    {
        Elapsed.Text = Track.Clock(position);
        Duration.Text = length.HasValue ? Track.Clock(length.Value) : "—";
        string spoken = ListeningLabels.Seek(position, length);
        if (AutomationProperties.GetItemStatus(Timeline) == spoken) return;
        AutomationProperties.SetName(Timeline, "Seek in seconds. " + spoken);
        AutomationProperties.SetItemStatus(Timeline, spoken);
    }

    private void Motion()
    {
        if (!ready || closed || stageMotion == null) return;
        bool run = appearance.Policy.Motion && IsActive && WindowState != WindowState.Minimized &&
            location.Screen == Screen.NowPlaying && player.State == Transport.Playing;
        if (run == drifting) return;
        drifting = run;
        stageMotion.BeginAnimation(TranslateTransform.YProperty, null);
        if (!run) { stageMotion.Y = 0; return; }
        var policy = Prism.Tokens.Motion;
        var drift = new DoubleAnimation(0, 11, TimeSpan.FromSeconds(policy.DriftSeconds / 2.0))
        {
            EasingFunction = new SineEase { EasingMode = EasingMode.EaseInOut },
            AutoReverse = true, RepeatBehavior = RepeatBehavior.Forever
        };
        System.Windows.Media.Animation.Timeline.SetDesiredFrameRate(drift, policy.MaxDecorativeFPS);
        stageMotion.BeginAnimation(TranslateTransform.YProperty, drift);
    }

    private void SeekChanged(object sender, RoutedPropertyChangedEventArgs<double> e)
    {
        if (!ready || settingControls || !player.CanSeek) return;
        playbackSelection.Cancel();
        if (Timeline.IsMouseCaptureWithin)
        {
            scrubbing ??= player.EntryID;
            TimeStatus(ListeningLabels.Milliseconds(e.NewValue), player.DurationMs > 0 ? player.DurationMs : CurrentTrack?.DurationMs);
            return;
        }
        player.Seek(ListeningLabels.Milliseconds(e.NewValue));
        UpdateTime();
    }

    private void VolumeChanged(object sender, RoutedPropertyChangedEventArgs<double> e)
    {
        if (!ready) return;
        player.Volume(e.NewValue / 100);
        volumeSave.Stop();
        volumeSave.Start();
    }

    private void Favourite(string id)
    {
        if (Save(state.Favourite(id))) Render();
    }

    private void FavouriteClicked(object sender, RoutedEventArgs e) { if (CurrentTrack != null) Favourite(CurrentTrack.Id); }
    private void ToggleClicked(object sender, RoutedEventArgs e) => TogglePlay();
    private void PreviousClicked(object sender, RoutedEventArgs e) => Step(-1);
    private void NextClicked(object sender, RoutedEventArgs e) => Step(1);
    private void ShuffleClicked(object sender, RoutedEventArgs e)
    {
        if (!ChangeQueue(Checkpoint().Shuffle(Random.Shared))) RefreshDock();
    }
    private void RepeatClicked(object sender, RoutedEventArgs e)
    {
        if (!ChangeQueue(Checkpoint() with { Repeat = (RepeatMode)(((int)state.Queue.Repeat + 1) % 3) })) RefreshDock();
    }
}
