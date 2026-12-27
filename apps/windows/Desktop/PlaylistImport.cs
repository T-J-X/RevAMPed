using System.Windows;
using System.Windows.Automation;
using System.Windows.Controls;

namespace RevAMPed;

public partial class MainWindow
{
    private void ImportPlaylist()
    {
        if (connected == null || service is not { } session) return;
        using var operation = CancellationTokenSource.CreateLinkedTokenSource(session.Lifetime, lifetime.Token);
        var token = operation.Token;
        var sheet = Sheet("Import a playlist");
        sheet.Closed += (_, _) => operation.Cancel();
        var list = new ListBox { MaxHeight = 260, DisplayMemberPath = nameof(RemotePlaylist.Label) };
        AutomationProperties.SetName(list, "Regular audio playlists");
        var status = Label("Reading regular playlists…", 15, true);
        string[]? result = null;
        RemotePlaylist? chosen = null;
        Button preview = null!;
        preview = ActionButton("Review songs", Review, true);
        preview.IsEnabled = false;
        list.SelectionChanged += (_, _) => preview.IsEnabled = list.SelectedItem is RemotePlaylist;
        var form = Column(Label("Import a playlist", 24),
            Label("Review the order before saving a local copy. Every song must be in this connected library. The server playlist stays unchanged.", 14, true,
                new Thickness(0, 8, 0, 14)), list, status,
            Bar(preview, ActionButton("Cancel", sheet.Close, quiet: true)));
        form.Margin = new Thickness(22);
        sheet.Content = Scroll(form);
        sheet.Loaded += async (_, _) =>
        {
            try
            {
                var choices = await session.ListPlaylists(token);
                if (token.IsCancellationRequested) return;
                list.ItemsSource = choices;
                status.Text = choices.Length > 0 ? "Choose a playlist to preview." : "No regular audio playlists are available.";
                list.Focus();
            }
            catch (Exception ex) { Explain(ex); }
        };
        sheet.ShowDialog();
        if (result != null && chosen != null && service == session && !session.Lifetime.IsCancellationRequested)
            AddDialog(result, importedName: chosen.Title);

        async void Review()
        {
            if (list.SelectedItem is not RemotePlaylist value) return;
            list.IsEnabled = preview.IsEnabled = false;
            status.Text = "Checking membership and order…";
            try
            {
                var entries = await session.PlaylistOrder(value, token);
                if (token.IsCancellationRequested) return;
                result = entries;
                chosen = value;
                sheet.Close();
            }
            catch (Exception ex) { Explain(ex); }
        }

        void Explain(Exception ex)
        {
            if (token.IsCancellationRequested) return;
            list.IsEnabled = true;
            preview.IsEnabled = list.SelectedItem != null;
            status.Text = ex is PlexException failure ? failure.Message : "This playlist couldn’t be checked. No music was added.";
        }
    }
}
