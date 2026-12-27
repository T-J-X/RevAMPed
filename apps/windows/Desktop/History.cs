using System.Windows;
using System.Windows.Controls;
using Microsoft.Win32;

namespace RevAMPed;

public partial class MainWindow
{
    private readonly ListenMeter meter = new();
    private ListeningHistory localHistory = null!;
    private ListeningHistory? connectedHistory;
    private readonly HashSet<ListeningHistory> historyErrors = [];

    private ListeningHistory OpenHistory(string scope, bool includeLocal = false)
    {
        var history = new ListeningHistory(secureStore, scope, null, includeLocal);
        try { history.Load(); }
        catch (Exception) { historyErrors.Add(history); }
        return history;
    }

    private void CloseHistory(ListeningHistory? history)
    {
        if (history == null || historyErrors.Contains(history)) return;
        try { history.Close(); }
        catch (Exception) { Inform("History is off. Turn it on again after checking protected storage."); }
    }

    private void CompletedListen()
    {
        meter.Reset();
        var history = CurrentTrack?.Remote == true || connected?.ProfileScoped == true ? connectedHistory : localHistory;
        if (history == null || historyErrors.Contains(history)) return;
        try { history.Completed(state.Queue.CurrentID); }
        catch (Exception) { historyErrors.Add(history); Inform("Listening history is paused. Check protected storage in Settings."); }
    }

    private void ObserveHistory()
    {
        var song = CurrentTrack;
        if (song == null || player.EntryID is not Guid entry || entry != state.Queue.CurrentID)
        { meter.Interrupt(); return; }
        var history = song.Remote || connected?.ProfileScoped == true ? connectedHistory : localHistory;
        if (history?.Enabled != true || historyErrors.Contains(history)) { meter.Interrupt(); return; }
        if (!meter.Observe(entry, player.Advancing && !Timeline.IsMouseCaptureWithin,
            player.PositionMs, player.DurationMs, Environment.TickCount64)) return;
        try
        {
            history.Log(song.Id, entry);
            if (location.Screen is Screen.Listen or Screen.Mix)
                Dispatcher.InvokeAsync(() => { if (!closed && location.Screen is Screen.Listen or Screen.Mix) Render(); });
        }
        catch (Exception)
        {
            historyErrors.Add(history);
            Inform("Listening history is paused. Check protected storage in Settings.");
        }
    }

    private Dictionary<string, ListeningEvidence> LocalEvidence()
    {
        var result = connected?.ProfileScoped == true || historyErrors.Contains(localHistory) ? [] : localHistory.MixEvidence();
        if (connectedHistory != null && !historyErrors.Contains(connectedHistory))
            foreach (var hit in connectedHistory.MixEvidence()) result.Add(hit.Key, hit.Value);
        return result;
    }

    private void HistorySettings(StackPanel page)
    {
        page.Children.Add(Label("Private listening history", 21, margin: new Thickness(0, 22, 0, 6)));
        page.Children.Add(Label("Let your listening shape suggestions. A play counts after half a track or four minutes, whichever comes first. Skips and seeks add no time.", 14, true));
        page.Children.Add(Label("Up to 10,000 plays per library for 365 days, protected by your Windows account. Turning history off also clears it. Your history is never sent to a service.", 14, true));
        page.Children.Add(Label("An interrupted shutdown turns history off. After a restart, clear any unconfirmed records before turning it back on.", 14, true));
        if (connected?.ProfileScoped != true) Add(localHistory, study ? "Study library" : "Local originals");
        if (connectedHistory is { } selected)
            Add(selected, connected?.ProfileScoped == true ? "This profile and library, including local songs" : "Connected library");

        void Add(ListeningHistory history, string title)
        {
            bool unavailable = historyErrors.Contains(history);
            bool enabled = history.Enabled;
            var header = Label(title + (unavailable ? "   ·   Storage unavailable" : enabled ? "   ·   On" : "   ·   Off"),
                16, margin: new Thickness(0, 10, 0, 0));
            if (!enabled && history.HasUnconfirmedData)
                page.Children.Add(Label("History is off. Earlier records need clearing before starting fresh.", 14, true));
            if (history.RestartUncertain)
                page.Children.Add(Label("Windows couldn’t update consent. Your earlier setting may return on restart. Retry clearing history.", 14, true));
            var actions = Bar();
            if (!unavailable && !history.HasUnconfirmedData)
            {
                actions.Children.Add(ActionButton(enabled ? "Turn off" : "Turn on",
                    () => Change(history, title, enabled ? "Turn off" : "Turn on")));
                if (enabled && history.Evidence().Count != 0)
                    actions.Children.Add(ActionButton("Export private JSON…", () => ExportHistory(history)));
            }
            if (enabled || unavailable || history.HasUnconfirmedData)
                actions.Children.Add(ActionButton("Clear history…", () => Change(history, title, "Clear history")));
            page.Children.Add(header);
            page.Children.Add(actions);
        }

        void Change(ListeningHistory history, string title, string action)
        {
            if (action != "Turn on" && MessageBox.Show(this,
                $"Clear all recorded plays for {title.ToLowerInvariant()}? This can’t be undone. Your playlists and favourites will stay.",
                action, MessageBoxButton.OKCancel, MessageBoxImage.Question, MessageBoxResult.Cancel) != MessageBoxResult.OK) return;
            if (history != localHistory && history != connectedHistory) return;
            try
            {
                if (action == "Clear history") history.Clear();
                else history.Enable(action == "Turn on");
                historyErrors.Remove(history);
                meter.Reset();
                EndMix();
            }
            catch (Exception)
            {
                historyErrors.Add(history);
                Inform(history.RestartUncertain
                    ? "Windows couldn’t update consent. The previous setting may return on restart. Retry clearing history."
                    : "History is paused. Check storage, then retry clearing the records.");
            }
            Render();
        }
    }

    private void ExportHistory(ListeningHistory history)
    {
        var save = new SaveFileDialog
        {
            Title = "Export play dates and numbered songs only", FileName = "RevAMPed plays.json", DefaultExt = ".json",
            Filter = "JSON file|*.json", AddToRecent = false, OverwritePrompt = true
        };
        if (save.ShowDialog(this) != true || (history != localHistory && history != connectedHistory)) return;
        try
        {
            string appData = Path.Combine(Environment.GetFolderPath(Environment.SpecialFolder.LocalApplicationData),
                "RevAMPed", "Windows") + Path.DirectorySeparatorChar;
            if (Path.GetFullPath(save.FileName).StartsWith(appData, StringComparison.OrdinalIgnoreCase) ||
                !Path.GetExtension(save.FileName).Equals(".json", StringComparison.OrdinalIgnoreCase) ||
                new Uri(save.FileName).IsUnc || new DriveInfo(Path.GetPathRoot(save.FileName)!).DriveType == DriveType.Network)
            { Inform("Choose a local JSON file outside RevAMPed’s app data folder."); return; }
            byte[] summary = history.Export();
            string staging = save.FileName + "." + Guid.NewGuid().ToString("N") + ".part";
            try
            {
                using (var file = new FileStream(staging, FileMode.CreateNew, FileAccess.Write, FileShare.None))
                { file.Write(summary); file.Flush(true); }
                File.Move(staging, save.FileName, true);
            }
            finally { File.Delete(staging); }
            Inform("Exported play dates and numbered songs. Names and library identifiers were omitted.");
        }
        catch (Exception) { Inform("Couldn’t save the export. Choose a writable local folder and try again."); }
    }
}
