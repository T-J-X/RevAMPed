using System.Windows;
using System.Windows.Controls;
using Microsoft.Win32;

namespace RevAMPed;

public partial class MainWindow
{
    private async void ImportFiles()
    {
        if (study || !ready) return;
        if (serviceWork != null) { Inform("Finish or cancel the connection first."); return; }
        if (job != null) { Inform("Finish or cancel the current operation first."); return; }
        var picker = new OpenFileDialog
        {
            Title = "Add unprotected music files", Multiselect = true, CheckFileExists = true,
            Filter = "Audio files|" + string.Join(';', Vault.Extensions.Select(ext => "*" + ext)),
            AddToRecent = false
        };
        if (picker.ShowDialog(this) != true) return;
        var paths = picker.FileNames;
        await RunJob(async token =>
        {
            int added = 0, existing = 0, failed = 0;
            for (int i = 0; i < paths.Length; ++i)
            {
                token.ThrowIfCancellationRequested();
                Inform($"Checking original {i + 1} of {paths.Length}…");
                try
                {
                    var path = paths[i];
                    var known = state.Tracks;
                    var track = await Task.Run(() => vault.Import(path, MediaProbe.Inspect, token, known), token);
                    token.ThrowIfCancellationRequested();
                    if (!ReferenceEquals(known, state.Tracks))
                        return $"Saved {added} songs. The library changed. Select the remaining files again.";
                    if (catalog.TryGetValue(track.Id, out var current))
                    {
                        // The vault reuses the exact object for an unchanged
                        // original, or returns a verified repair or tag refresh.
                        if (!ReferenceEquals(track, current) &&
                            !Save(state with { Tracks = state.Tracks.Select(t => t.Id == track.Id ? track : t).ToArray() }))
                            return $"Saved {added} songs. Couldn’t save the updated original. Check free space and try again.";
                        var edition = catalog[track.Id];
                        bool valid = await vault.Verify(edition, token);
                        if (!Vault.ApplyVerification(verified, catalog, edition, valid)) { ++failed; continue; }
                        ++existing;
                        continue;
                    }
                    if (!Save(state with { Tracks = [.. state.Tracks, track] }))
                        return $"Saved {added} songs. Couldn’t save the next file. Check free space and try again.";
                    Vault.ApplyVerification(verified, catalog, track, true);
                    ++added;
                }
                catch (OperationCanceledException) when (token.IsCancellationRequested) { throw; }
                catch (Exception) { ++failed; }
            }
            return $"{added} added   ·   {existing} already in library" + (failed > 0
                ? $"   ·   {failed} unavailable. Check file access, free space and Windows format support." : "");
        });
    }

    private async Task RunJob(Func<CancellationToken, Task<string>> action)
    {
        if (job != null) { Inform("Finish or cancel the current operation first."); return; }
        job = CancellationTokenSource.CreateLinkedTokenSource(lifetime.Token);
        CancelJob.Visibility = Visibility.Visible;
        try { Inform(await action(job.Token)); }
        catch (OperationCanceledException) { Inform("Cancelled. Previously saved originals are unchanged."); }
        catch (Exception) { Inform("The operation failed. Check folder permissions and free space, then try again."); }
        finally
        {
            job.Dispose();
            job = null;
            CancelJob.Visibility = Visibility.Collapsed;
            if (!closed) Render();
        }
    }

    private async void KeepOffline(string name, string[] ids)
    {
        if (job != null) { Inform("Finish or cancel the current operation first."); return; }
        if (ids.Any(id => !catalog.TryGetValue(id, out var track) || track.Remote))
        { Inform("Only local originals can be saved offline."); return; }
        var openingView = connected;
        var authority = openingView == null ? lifetime.Token : service!.Lifetime;
        bool CurrentView() => !closed && ConnectedLibrary.SameView(openingView, connected, authority);
        if (state.Saved.Any(s => s.Name == name && s.TrackIDs.SequenceEqual(ids)))
        { Inform("This exact selection is already saved in Downloads."); return; }
        if (MessageBox.Show(this,
            $"Keep “{name}” in Downloads?\n\nRevAMPed will check {ids.Distinct().Count()} local original(s) and save this exact order. It reuses the files on this device.",
            "Save offline snapshot", MessageBoxButton.OKCancel) != MessageBoxResult.OK) return;
        if (!CurrentView()) return;
        await RunJob(async runToken =>
        {
            using var operation = CancellationTokenSource.CreateLinkedTokenSource(runToken, authority);
            var token = operation.Token;
            var unique = ids.Distinct().ToArray();
            for (int i = 0; i < unique.Length; ++i)
            {
                token.ThrowIfCancellationRequested();
                Inform($"Verifying original {i + 1} of {unique.Length}…");
                string key = unique[i];
                var edition = catalog[key];
                bool valid = await vault.Verify(edition, token);
                token.ThrowIfCancellationRequested();
                if (!CurrentView()) throw new OperationCanceledException();
                if (!Vault.ApplyVerification(verified, catalog, edition, valid))
                    return "An original is missing or changed. Add the matching file again before saving this snapshot.";
            }
            token.ThrowIfCancellationRequested();
            if (!CurrentView()) throw new OperationCanceledException();
            return Save(state.Pin(name, ids)) ? openingView == null ? "Snapshot saved in Downloads."
                : "Snapshot saved privately for this connected library." : "Couldn’t save the snapshot. Check free space.";
        });
    }

    private FrameworkElement SnapshotPage(Location place)
    {
        var set = state.Saved.FirstOrDefault(x => x.Id.ToString() == place.Key);
        if (set == null) return Empty("Snapshot unavailable", "This snapshot has been removed.");
        Heading.Text = set.Name;
        var available = set.TrackIDs.Where(verified.Contains).ToArray();
        var openingView = connected;
        var authority = openingView == null ? lifetime.Token : service!.Lifetime;
        var bar = Bar();
        if (available.Length != 0)
            bar.Children.Add(ActionButton(available.Length == set.TrackIDs.Length ? "Play" : "Play verified songs",
                () =>
                {
                    if (!closed && ReferenceEquals(location, place) && ConnectedLibrary.SameView(openingView, connected, authority))
                        AddToQueue(available, Placement.Now, set);
                }, true));
        bar.Children.Add(ActionButton("Remove snapshot", () =>
        {
            if (MessageBox.Show(this, "Remove only this snapshot from Downloads? The local originals will remain in your library.",
                "Remove snapshot", MessageBoxButton.OKCancel, MessageBoxImage.Question, MessageBoxResult.Cancel) == MessageBoxResult.OK &&
                ConnectedLibrary.SameView(openingView, connected, authority) &&
                state.Saved.Any(current => ReferenceEquals(current, set)) && Save(state.Unpin(set.Id)))
                Navigate(new(Screen.Downloads, Offline: true), false);
        }));
        var title = $"{available.Length} of {set.TrackIDs.Length} originals verified   ·   Saved {set.SavedAt.LocalDateTime:d}";
        if (openingView?.PrivateSnapshot(set.Id) == true) title += "   ·   Private to this connected library";
        return Table(set.TrackIDs.Select(id => Row(id)), set.Name, Header(catalog[set.TrackIDs[0]], "Offline snapshot", title, bar));
    }

    private FrameworkElement SettingsPage()
    {
        var page = Column(
            Label("Library", 21),
            Bar(ActionButton("Connected Services", () => Navigate(new(Screen.Services)), true)),
            Label("Appearance", 21, margin: new Thickness(0, 12, 0, 6)));
        var themes = Bar();
        foreach (var mode in Enum.GetValues<Appearance>())
            themes.Children.Add(ActionButton(mode.ToString(), () => Change(state.Options with { Theme = mode }),
                primary: mode == state.Options.Theme));
        page.Children.Add(themes);
        void Choice(string caption, bool enabled, Func<Preferences, bool, Preferences> change)
        {
            var check = new CheckBox { Content = caption, IsChecked = enabled, Margin = new Thickness(0, 6, 4, 6) };
            check.Click += (_, _) => Change(change(state.Options, check.IsChecked == true));
            page.Children.Add(check);
        }
        Choice("Use artwork colours", state.Options.ArtworkColour, (x, value) => x with { ArtworkColour = value });
        Choice("Glass navigation and player", state.Options.Transparent, (x, value) => x with { Transparent = value });
        Choice("Animate the Now Playing ribbon", state.Options.Motion, (x, value) => x with { Motion = value });
        Choice("Larger text and controls", state.Options.LargeText, (x, value) => x with { LargeText = value });
        page.Children.Add(Label("Windows accessibility, graphics and power settings take priority.", 14, true));
        SongLabelSettings(page);
        page.Children.Add(Label("Listening", 21, margin: new Thickness(0, 22, 0, 6)));
        page.Children.Add(Label("Your queue reopens paused. Favourites, ratings and playlists stay on this device.", 14, true));
        page.Children.Add(Label("Keyboard", 21, margin: new Thickness(0, 22, 0, 6)));
        page.Children.Add(Label("Ctrl+1 to 7   ·   Destinations in sidebar order\nCtrl+F   ·   Search music\nAlt+Left   ·   Go back\nCtrl+Left / Right   ·   Previous or next\nEnter   ·   Play selected song\nCtrl+P   ·   Add selection to a playlist\nCtrl+Z   ·   Undo in Playlists or Up Next" +
            (study ? "" : "\nCtrl+O   ·   Add music"), 14, true));
        HistorySettings(page);
        if (!study) page.Children.Add(Label("Opening connected music sends requests to your authorized server. Private history stays on this device.", 14, true));
        return Scroll(page);

        void Change(Preferences updated)
        {
            if (Save(state with { Options = updated })) ApplyAppearance();
            Render();
        }
    }
}
