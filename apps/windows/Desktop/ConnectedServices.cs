using System.Diagnostics;
using System.Windows;
using System.Windows.Automation;
using System.Windows.Automation.Peers;
using System.Windows.Controls;

namespace RevAMPed;

public partial class MainWindow
{
    private IPrivateStore secureStore = null!;
    private ConnectedLibrary? connected;
    private PlexSession? service;
    private CancellationTokenSource? serviceWork;
    private ServiceChoice[]? servers, libraries;
    private string? serverName, libraryName;
    private string? connectionError, connecting;
    private bool? savedAccount;
    private bool storageProblem;
    private ContextMenu? openMenu;
    private Button? returnFocus;
    private bool browserInitiated;
    private Closure? recovery;

    private void InspectConnection()
    {
        if (study) return;
        try { savedAccount = PlexDevice.HasAccount(secureStore); storageProblem = false; }
        catch (PlexException ex) { savedAccount = false; storageProblem = true; connectionError = ex.Message; }
    }

    private FrameworkElement ServicesPage()
    {
        if (savedAccount == null && !study) InspectConnection();
        returnFocus = null;
        bool checkServer = connected != null && service?.Route == null;
        string status = connecting ?? (checkServer ? "Server access needs verification"
            : connected != null ? "Connected" : libraries != null ? "Choose a library"
            : service?.NeedsProfile == true ? "Choose a profile"
            : servers != null ? "Choose a server" : service != null ? "Confirm this person"
            : savedAccount == true ? "Account saved   ·   Library closed" : "Disconnected");
        var label = Label(status, 16, margin: new Thickness(0, 6, 0, 4));
        AutomationProperties.SetLiveSetting(label, AutomationLiveSetting.Polite);
        var content = Column(Label("Plex", 22), label);
        if (study)
        {
            content.Children.Add(Label("Study mode stays offline. Reopen RevAMPed without the study option to connect.", 14, true));
            return Scroll(content);
        }
        if (connectionError != null) content.Children.Add(Label(connectionError, 15));
        if (connecting != null)
            content.Children.Add(Bar(ActionButton("Cancel", () => serviceWork?.Cancel(), true)));
        else if (connected != null)
        {
            ShowListener(content);
            content.Children.Add(Label($"{serverName}   ·   {libraryName}", 16));
            if (service?.Route is { } route) content.Children.Add(Label(route, 14, true));
            else content.Children.Add(Label("Retry playback to check access, or reopen the library. Your saved account and local music remain available.", 14, true));
            content.Children.Add(Label("Local and connected music appear together. Playlist edits, favourites, ratings and Up Next stay on this device, separate for each connected library.", 14, true));
            content.Children.Add(Bar(ActionButton("Open library", () => Navigate(new(Screen.Library)), true),
                ActionButton(checkServer ? "Reopen library" : "Choose another library", ChangeLibrary), ActionButton("Close library", () => CloseLibrary())));
            if (service?.ListeningAsProfile == true)
                content.Children.Add(Bar(ActionButton("Switch profile", ChangeProfile)));
        }
        else if (service?.NeedsProfile == true) ShowProfiles(content);
        else if (service?.PersonName is string person)
        {
            ShowListener(content);
            if (libraries != null)
            {
                content.Children.Add(Label(serverName!, 18, margin: new Thickness(0, 16, 0, 4)));
                if (libraries.Length == 0) content.Children.Add(Label("No music libraries are available on this server.", 14, true));
                foreach (var section in libraries)
                    content.Children.Add(Bar(ActionButton(section.Name, () => SelectLibrary(section), true)));
                content.Children.Add(Bar(ActionButton("Back to servers", () => { libraries = null; connectionError = null; Render(); })));
            }
            else if (servers != null)
            {
                content.Children.Add(Label("Select a secure music server.", 15, true));
                if (servers.Length == 0) content.Children.Add(Label("Plex listed no authorized music servers.", 14, true));
                foreach (var server in servers)
                    content.Children.Add(Bar(ActionButton(server.Name, () => SelectServer(server), true)));
                content.Children.Add(Bar(ActionButton("Refresh servers", LoadServers)));
            }
            else content.Children.Add(Bar(ActionButton("Continue as " + person, LoadServers, true)));
            if (!service.ListeningAsProfile) content.Children.Add(Label(ServiceRecovery.ChoiceNotice, 14, true));
            content.Children.Add(Bar(ActionButton(service.ListeningAsProfile ? "Switch profile" : "Choose a Plex Home profile", ChangeProfile),
                ActionButton("Close connection", () => CloseLibrary())));
        }
        else if (!storageProblem)
        {
            content.Children.Add(Label(savedAccount == true
                ? "Verify this account online and select the music library to open."
                : "Use your browser to authorize RevAMPed. Your account key stays protected by Windows.", 15, true));
            var start = Bar();
            if (savedAccount == true)
            {
                returnFocus = ActionButton(ServiceRecovery.Retry(recovery), () => BeginConnection(false), true);
                start.Children.Add(returnFocus);
            }
            var browser = ActionButton(savedAccount == true ? "Reconnect in browser" : "Sign in with Plex",
                () => BeginConnection(true), savedAccount != true);
            start.Children.Add(browser);
            if (browserInitiated || returnFocus == null) returnFocus = browser;
            content.Children.Add(start);
        }
        else
        {
            returnFocus = ActionButton("Check protected storage", () =>
            {
                connectionError = null; InspectConnection(); Render();
            });
            content.Children.Add(Bar(returnFocus));
        }

        ShowChecks(content);
        if (connecting == null && (savedAccount == true || storageProblem))
            content.Children.Add(Bar(ActionButton("Disconnect Plex…", Disconnect)));
        content.Children.Add(Label("Plex Home selection needs an internet connection. Streaming needs server permission. Plex downloads are unavailable.", 14, true));
        content.Children.Add(Label("On this device", 22, margin: new Thickness(0, 25, 0, 6)));
        content.Children.Add(Label("Add unprotected audio you own. RevAMPed keeps a copy and leaves the original untouched.", 15, true));
        if (connecting == null) content.Children.Add(Bar(ActionButton("Add music", ImportFiles, true)));
        return Scroll(content);
    }

    private void BeginConnection(bool signIn, bool requireChoice = false)
    {
        if (study || serviceWork != null || connected != null || service != null) return;
        browserInitiated = signIn;
        recovery = null;
        var session = service = launch.Connection(secureStore);
        if (session == null) return;
        ConnectStep(signIn ? "Connecting   ·   Continue in your browser" : "Verifying account…",
            async token =>
            {
                await session.Connect(signIn, uri =>
                {
                    // Only the fixed Plex hosted fragment from PlexSession is launched.
                    token.ThrowIfCancellationRequested();
                    if (uri.GetLeftPart(UriPartial.Path) != "https://app.plex.tv/auth" || uri.Query != "")
                        throw new InvalidOperationException();
                    using var browser = Process.Start(new ProcessStartInfo(uri.AbsoluteUri) { UseShellExecute = true });
                }, token, requireChoice);
                if (session.NeedsProfile && !token.IsCancellationRequested && service == session)
                {
                    connecting = "Opening Plex Home…";
                    Render();
                    await LoadProfiles(session, token);
                }
            }, authorization: true);
    }

    private void LoadServers()
    {
        if (service is not { } session) return;
        ConnectStep("Finding authorized servers…", token => ReadServers(session, token));
    }

    private void SelectServer(ServiceChoice choice)
    {
        if (service is not { } session) return;
        ConnectStep("Verifying server and reading libraries…", async token =>
        {
            var result = await session.Libraries(choice.ID, token);
            token.ThrowIfCancellationRequested();
            serverName = choice.Name;
            libraries = result;
        });
    }

    private void SelectLibrary(ServiceChoice choice)
    {
        if (service is not { } session) return;
        if (job != null) { Inform("Finish adding local music before opening a connected library."); return; }
        ConnectStep("Opening music library…", async token =>
        {
            var fresh = await session.OpenLibrary(choice.ID, token);
            token.ThrowIfCancellationRequested();
            if (closed || service != session) return;
            if (!Save(state with { Queue = Checkpoint() })) throw new PlexException(PlexFault.Storage);
            var view = new ConnectedLibrary(secureStore, state, fresh);
            RetireView();
            connected = view;
            connectedHistory = OpenHistory(view.Scope, view.ProfileScoped);
            libraryName = choice.Name;
            state = view.View;
            Reindex();
            covers = new(vault, session, PaletteReady);
            session.Lifetime.Register(() =>
            {
                if (Dispatcher.HasShutdownStarted) return;
                Dispatcher.InvokeAsync(() =>
                {
                    if (!closed && service == session)
                    {
                        recovery = session.CloseReason;
                        CloseLibrary(ServiceRecovery.Notice(session.CloseReason));
                    }
                });
            });
            Inform(fresh.Tracks.Length == 0 ? "This music library is empty. Your local files remain available."
                : $"Added {fresh.Tracks.Length:N0} connected songs to this session.");
        });
    }

    private async void ConnectStep(string status, Func<CancellationToken, Task> work, bool authorization = false,
        bool choosingProfile = false)
    {
        if (serviceWork != null || closed || study || connected != null) return;
        using var pending = CancellationTokenSource.CreateLinkedTokenSource(lifetime.Token);
        serviceWork = pending;
        connectionError = null;
        connecting = status;
        Render();
        bool reset = false, cancelled = false, alreadySaved = false;
        try
        {
            await work(pending.Token);
            if (authorization && pending.IsCancellationRequested) reset = alreadySaved = true;
            else pending.Token.ThrowIfCancellationRequested();
        }
        catch (OperationCanceledException)
        {
            reset = !choosingProfile || service?.NeedsProfile != true;
            cancelled = true;
        }
        catch (PlexException e)
        {
            connectionError = service?.Explain(e) ?? e.Message;
            if (e.Fault == PlexFault.HomeMismatch) profiles = [];
            reset = service == null || (service.PersonName == null && !service.NeedsProfile) ||
                service.Lifetime.IsCancellationRequested || e.Fault == PlexFault.Storage;
        }
        catch (Exception) { reset = true; connectionError = "Windows couldn’t open this protected library. Your local library is unchanged."; }
        finally
        {
            serviceWork = null;
            connecting = null;
            if (!closed)
            {
                if (reset) ReleaseConnection();
                InspectConnection();
                Render();
                if (cancelled)
                {
                    Inform(choosingProfile ? "Profile selection cancelled. No profile was opened."
                        : authorization && savedAccount == true ? "Connection cancelled. Your account is still saved."
                        : "Connection cancelled.");
                    if (location.Screen == Screen.Services && returnFocus is { } initiator)
                        _ = Dispatcher.InvokeAsync(() =>
                        {
                            if (location.Screen == Screen.Services && returnFocus == initiator && initiator.IsEnabled && initiator.IsVisible)
                                initiator.Focus();
                        }, System.Windows.Threading.DispatcherPriority.Loaded);
                }
                else if (alreadySaved) Inform("Account saved before cancellation took effect. The library is closed.");
                else if (connectionError != null) Inform(connectionError);
            }
        }
    }

    private void RetireView()
    {
        EndSearch(release: true);
        playbackSelection.Cancel();
        player.Stop();
        meter.Reset();
        if (openMenu != null) { openMenu.IsOpen = false; openMenu = null; }
        foreach (Window child in OwnedWindows.Cast<Window>().ToArray()) child.Close();
        CloseHistory(connectedHistory);
        if (connectedHistory != null) historyErrors.Remove(connectedHistory);
        connectedHistory = null;
        queueEdits.Clear(); previousPlaylists = null; stopAtEnd = null; stopAtUtc = null;
        EndMix();
        back.Clear();
        offsets.Clear();
        focus = null;
        rows = null;
        renderedLocation = null;
        repaintStage = null;
        debounce.Stop();
        settingControls = true;
        Search.IsUndoEnabled = false;
        Search.Clear();
        Search.IsUndoEnabled = true;
        settingControls = false;
        DockImage.Background = null;
        scrubbing = null;
        settingControls = true;
        Timeline.Value = 0;
        Timeline.Maximum = 1;
        settingControls = false;
        Elapsed.Text = Duration.Text = "—";
        AutomationProperties.SetName(Timeline, "Seek in seconds");
        AutomationProperties.SetItemStatus(Timeline, "");
        SongName.Text = SongArtist.Text = "";
        SongArtist.ToolTip = null;
        AutomationProperties.SetName(OpenPlayer, "Now Playing");
        NoticeText.Text = "";
        Notice.Visibility = Visibility.Collapsed;
        covers.Clear();
        covers = new(vault);
        location = new(Screen.Services);
    }

    private void ReleaseConnection()
    {
        var retiring = service;
        service = null;
        retiring?.Dispose();
        profiles = [];
        attemptedProfile = null;
        servers = libraries = null;
        serverName = libraryName = null;
    }

    private void CloseLibrary(string? reason = null)
    {
        if (connected != null)
        {
            if (service?.Lifetime.IsCancellationRequested == false)
                Save(state with { Queue = Checkpoint() });
            RetireView();
            state = connected.Device;
            connected = null;
            Reindex();
        }
        ReleaseConnection();
        connectionError = reason;
        InspectConnection();
        Render();
        if (reason != null) Inform(reason);
    }

    private void ChangeLibrary()
    {
        CloseLibrary();
        BeginConnection(false);
    }

    private void Disconnect()
    {
        if (MessageBox.Show(this, "Close connected music and remove this device’s saved Plex credentials? Private playlists, snapshots, favourites, ratings, queue and any enabled history stay on this device for the same verified library. Clear history in Settings first if you want it removed.",
            "Disconnect Plex", MessageBoxButton.OKCancel, MessageBoxImage.Question, MessageBoxResult.Cancel) != MessageBoxResult.OK) return;
        CloseLibrary();
        recovery = null;
        try { PlexDevice.Forget(secureStore); connectionError = null; }
        catch (PlexException ex) { connectionError = ex.Message; }
        InspectConnection();
        Render();
    }
}
