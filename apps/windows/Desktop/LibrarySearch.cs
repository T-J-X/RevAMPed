using System.Windows;
using System.Windows.Automation;
using System.Windows.Automation.Peers;
using System.Windows.Controls;
using System.Windows.Controls.Primitives;
using System.Windows.Input;
using System.Windows.Threading;

namespace RevAMPed;

public partial class MainWindow
{
    private MusicSearch? matching;
    private MusicResults? visibleSearch;
    private long searchSequence;
    private bool focusAfterSearch;
    private const int ResultPageSize = 160;

    private static MusicScope SearchScope(Location place) => place.Screen switch
    {
        Screen.Search => place.SearchScope,
        Screen.Playlist => new(MusicArea.Playlist, place.Key),
        Screen.Album => new(MusicArea.Album, place.Key, place.Offline),
        Screen.Artist => new(MusicArea.Artist, place.Key, place.Offline),
        Screen.Snapshot => new(MusicArea.Snapshot, place.Key, true),
        _ => new(MusicArea.Library, SavedOnly: place.Offline)
    };

    private static string ScopeName(MusicScope scope) => scope.Area switch
    {
        MusicArea.Playlist => "this playlist",
        MusicArea.Snapshot => "this saved copy",
        MusicArea.Album => scope.SavedOnly ? "this saved album" : "this album",
        MusicArea.Artist => scope.SavedOnly ? "this artist in Downloads" : "this artist",
        _ => scope.SavedOnly ? "Downloads" : "music"
    };

    // Invalidate actions as soon as the edit arrives, before the debounce.
    private void EndSearch(bool release)
    {
        ++searchSequence;
        debounce.Stop();
        visibleSearch = null;
        focusAfterSearch = false;
        if (openMenu != null) { openMenu.IsOpen = false; openMenu = null; }
        if (release) { matching?.Dispose(); matching = null; }
        else matching?.Cancel();
    }

    private bool IsCurrent(MusicResults found) => !closed && location.Screen == Screen.Search &&
        ReferenceEquals(visibleSearch, found) && found.Current(state, connected?.Scope);

    private bool IsLive(TrackRow row)
    {
        if (!catalog.TryGetValue(row.Track.Id, out var known) || !ReferenceEquals(known, row.Track)) return false;
        if (row.Suggestions is { } batch) return IsLiveMix(batch);
        if (row.Results is not { } found)
            return location.Screen != Screen.Search && rows is { } table && row.Position > 0 &&
                row.Position <= table.Items.Count && ReferenceEquals(table.Items[row.Position - 1], row);
        int position = row.ResultIndex - location.PageIndex * ResultPageSize;
        return IsCurrent(found) && rows is { } displayed && position >= 0 && position < displayed.Items.Count &&
            ReferenceEquals(displayed.Items[position], row);
    }

    private void QueueRows(TrackRow[] chosen, Placement placement)
    {
        if (chosen.Length == 0 || chosen.Any(row => !IsLive(row))) return;
        if (chosen[0].Suggestions is { } mix)
            UseMix(mix, chosen.Select(row => row.Track).ToArray(), placement);
        else if (chosen[0].Results is { } found)
            QueueMatches(found, chosen.Select(x => x.ResultIndex), placement);
        else AddToQueue(chosen.Select(x => x.Track.Id), placement);
    }

    private void QueueMatches(MusicResults found, IEnumerable<int> selected, Placement placement)
    {
        if (!IsCurrent(found)) return;
        if (found.TryQueue(state, connected?.Scope, verified, selected, out var ids)) AddToQueue(ids, placement);
        else Inform("Choose available songs that fit in Up Next. Your queue is unchanged.");
    }

    private FrameworkElement SearchPage(RowState? prior)
    {
        debounce.Stop();
        var place = location;
        var version = ++searchSequence;
        visibleSearch = null;
        if (openMenu != null) { openMenu.IsOpen = false; openMenu = null; }
        if (matching != null && !matching.SameLibrary(state, connected?.Scope))
        { matching.Dispose(); matching = null; }
        var worker = matching ??= new MusicSearch(state, connected?.Scope,
            connected == null ? lifetime.Token : service?.Lifetime ?? new CancellationToken(true));
        var host = new ContentControl
        {
            HorizontalContentAlignment = HorizontalAlignment.Stretch,
            VerticalContentAlignment = VerticalAlignment.Stretch, Focusable = false,
            Content = Label("Searching…", 15, true)
        };
        bool Here() => !closed && version == searchSequence && place == location && Page.Content == host;
        async Task Populate()
        {
            try
            {
                if (!Here()) return;
                var result = await worker.Find(place.Key, place.SearchScope, verified);
                if (!Here() || !result.Current(state, connected?.Scope)) return;
                visibleSearch = result;
                host.Content = ResultTable(result, place.PageIndex);
                if (focusAfterSearch && Search.IsKeyboardFocusWithin) FocusMatches();
                else if (prior != null) RestoreRows(prior);
                focusAfterSearch = false;
            }
            catch (OperationCanceledException) { }
            catch (Exception)
            {
                if (!Here()) return;
                rows = null;
                visibleSearch = null;
                host.Content = Empty("Couldn’t finish the search", "Your library is unchanged.",
                    ActionButton("Search again", Render, true), ActionButton("Search tips", SearchTips));
            }
        }
        _ = Dispatcher.InvokeAsync(Populate, DispatcherPriority.Background);
        return host;
    }

    private void FocusMatches()
    {
        if (visibleSearch == null) { focusAfterSearch = true; return; }
        if (!IsCurrent(visibleSearch) || rows is not { } list || list.Items.Count == 0) return;
        if (list.SelectedIndex < 0) list.SelectedIndex = 0;
        list.ScrollIntoView(list.SelectedItem);
        _ = Dispatcher.InvokeAsync(() =>
        {
            if (rows == list && list.IsVisible && list.ItemContainerGenerator.ContainerFromIndex(list.SelectedIndex)
                is ListBoxItem item) item.Focus();
        }, DispatcherPriority.Loaded);
    }

    private FrameworkElement ResultTable(MusicResults result, int page)
    {
        var scope = result.Scope;
        var count = result.Songs.Length;
        int start = Math.Clamp(page, 0, Math.Max(0, count - 1) / ResultPageSize) * ResultPageSize;
        if (location.PageIndex != start / ResultPageSize)
            renderedLocation = location = location with { PageIndex = start / ResultPageSize };
        int end = Math.Min(start + ResultPageSize, count);
        var where = scope.Area == MusicArea.Library && !scope.SavedOnly ? "All music" : "In " + ScopeName(scope);
        var summary = result.Problem ?? $"{where}   ·   {count:N0} {(count == 1 ? "match" : "matches")}" +
            (result.Playable < count ? $"   ·   {result.Playable:N0} available" : "") +
            (count > ResultPageSize ? $"   ·   Showing {start + 1:N0}–{end:N0}" : "");
        var status = Label(summary, 15, true);
        AutomationProperties.SetLiveSetting(status, AutomationLiveSetting.Polite);
        status.Loaded += (_, _) =>
        {
            if (!IsCurrent(result)) return;
            var peer = UIElementAutomationPeer.FromElement(status) ?? UIElementAutomationPeer.CreatePeerForElement(status);
            peer?.RaiseAutomationEvent(AutomationEvents.LiveRegionChanged);
        };
        var tools = Bar();
        if (result.Playable > 0 && result.Playable <= 100_000 - state.Queue.Entries.Length)
            tools.Children.Add(ActionButton(result.Playable == count ? "Play all" : $"Play {result.Playable:N0} available",
                () => QueueMatches(result, Enumerable.Range(0, count).Where(i => result.Songs[i].Playable), Placement.Now), true));
        if (scope.Area != MusicArea.Library)
            tools.Children.Add(ActionButton(scope.SavedOnly ? "All downloads" : "All music", () =>
            {
                if (!IsCurrent(result)) return;
                location = location with { SearchScope = new(MusicArea.Library, SavedOnly: scope.SavedOnly), PageIndex = 0 };
                Render();
                Search.Focus();
            }));
        if (result.Links.Length > 0) tools.Children.Add(CollectionLinks(result));
        tools.Children.Add(ActionButton("Search tips", SearchTips, quiet: true));
        void MovePage(int delta)
        {
            if (!IsCurrent(result)) return;
            location = location with { PageIndex = start / ResultPageSize + delta };
            renderedLocation = location;
            rows = null;
            Page.Content = ResultTable(result, location.PageIndex);
            FocusMatches();
        }
        if (start > 0) tools.Children.Add(ActionButton("Previous results", () => MovePage(-1)));
        if (end < count) tools.Children.Add(ActionButton("Next results", () => MovePage(1)));

        TrackRow Match(int index)
        {
            var hit = result.Songs[index];
            var song = hit.Track;
            var tags = new List<string>();
            if (song.Year is >= 1 and <= 9999) tags.Add(song.Year.Value.ToString());
            if (song.Genre != null)
                tags.Add(song.AdditionalGenres is { Length: > 0 } more ? $"{song.Genre} +{more.Length}" : song.Genre);
            return Row(song.Id, hit.Occurrence, string.Join("   ·   ", tags), result, index);
        }

        return Table(Enumerable.Range(start, end - start).Select(Match), "Search results, " + summary,
            Column(status, tools), result.Problem != null ? "" : scope.SavedOnly && checking
            ? "Checking saved originals. Results will update automatically."
            : "No songs match. Try fewer words or remove a filter.", SelectionActions(), start, count);
    }

    private Button CollectionLinks(MusicResults result)
    {
        Button button = null!;
        button = ActionButton($"Collections ({result.Links.Length})", () =>
        {
            if (!IsCurrent(result)) return;
            var menu = new ContextMenu { Placement = PlacementMode.Bottom, PlacementTarget = button };
            foreach (var link in result.Links)
            {
                var screen = link.Area switch
                {
                    MusicArea.Playlist => Screen.Playlist, MusicArea.Snapshot => Screen.Snapshot, _ => Screen.Album
                };
                var name = (screen == Screen.Snapshot ? "Saved" : screen.ToString()) + "   ·   " + link.Name;
                var item = new MenuItem { Header = new TextBlock { Text = name, TextWrapping = TextWrapping.Wrap, MaxWidth = 320 } };
                AutomationProperties.SetName(item, name);
                item.Click += (_, _) =>
                {
                    if (IsCurrent(result)) Navigate(new(screen, link.ID, result.Scope.SavedOnly));
                };
                menu.Items.Add(item);
            }
            openMenu = menu;
            menu.Closed += (_, _) => { if (openMenu == menu) openMenu = null; };
            menu.IsOpen = true;
        });
        return button;
    }

    private void SearchTips()
    {
        var sheet = Sheet("Search tips");
        var form = Column(Label("Find a song", 23),
            Label("Combine words from one song. Accents and capital letters are optional. Put a phrase in quotes to keep words together.", 15, true, new Thickness(0, 8, 0, 14)),
            Label("By tag", 18),
            Label("title:first   artist:\"Study Ensemble 1\"\nalbum:light   genre:electronic", 15, false, new Thickness(0, 4, 0, 14)),
            Label("By year", 18), Label("year:2026   or   year:1990-1999", 15, false, new Thickness(0, 4, 0, 14)),
            Label("By audio format", 18), Label("codec:flac   or   format:ogg", 15, false, new Thickness(0, 4, 0, 4)),
            Label("Codec matches the reported audio encoding. Format also matches a container. Both require an exact tag. Missing information stays blank.", 14, true),
            Label("Search stays on your device. In an album, artist or playlist you start there. Downloads searches only verified saved copies.", 14, true, new Thickness(0, 12, 0, 8)),
            Label("Down arrow moves to the first match. Enter plays the selected song. Escape returns to the previous page.", 14, true),
            Bar(ActionButton("Done", sheet.Close, true)));
        form.Margin = new Thickness(22, 20, 20, 18);
        if (study)
            form.Children.Insert(2, Bar(ActionButton("Try an example", () =>
            {
                sheet.Close();
                Search.Text = "artist:\"Study Ensemble 1\" title:first codec:pcm";
                Search.CaretIndex = Search.Text.Length;
            })));
        sheet.Content = Scroll(form);
        sheet.ShowDialog();
        if (!closed && location.Screen == Screen.Search) Search.Focus();
    }
}
