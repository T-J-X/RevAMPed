using System.Security;
using System.Windows;
using System.Windows.Automation;
using System.Windows.Controls;
using System.Windows.Media;

namespace RevAMPed;

public partial class MainWindow
{
    private HomeMember[] profiles = [];
    private HomeMember? attemptedProfile;

    private void ShowListener(StackPanel content)
    {
        if (service is not { PersonName: { } name } session) return;
        if (session.ListeningAsProfile)
        {
            content.Children.Add(Label("Authorized account   ·   " + session.AccountName, 14, true));
            content.Children.Add(Label("Listening as   ·   " + name, 17));
        }
        else content.Children.Add(Label("Verified account   ·   " + name, 16));
    }

    private void ShowChecks(StackPanel content)
    {
        if (connecting != null || service?.Checks is not { Length: > 0 } recent) return;
        var details = Column(Label("Recent checks on this device. Closing the connection clears this list.", 14, true));
        foreach (var item in recent.Reverse())
        {
            string stage = item.Step switch
            {
                HomeStep.Directory => "Profile list", HomeStep.Switch => "Switch request",
                HomeStep.Verify => "Profile verification", HomeStep.Renewal => "Profile renewal",
                _ => "Server discovery request"
            };
            string outcome = item.Result switch
            {
                HomeResult.Accepted => "Accepted", HomeResult.Cancelled => "Cancelled",
                _ when item.Fault == PlexFault.HomeMismatch => "Identity mismatch",
                _ => "Failed"
            };
            details.Children.Add(Label(stage + "   ·   " + outcome, 14, margin: new Thickness(0, 5, 0, 0)));
        }
        var expander = new Expander { Header = "Plex Home checks", Content = details, Margin = new Thickness(0, 8, 0, 12) };
        expander.SetResourceReference(ForegroundProperty, "Ink");
        AutomationProperties.SetName(expander, "Plex Home checks, latest first");
        content.Children.Add(expander);
    }

    private void ShowProfiles(StackPanel content)
    {
        if (service is not { NeedsProfile: true } session) return;
        content.Children.Add(Label("Authorized account   ·   " + session.AccountName, 14, true));
        content.Children.Add(Label("Plex Home", 22, margin: new Thickness(0, 16, 0, 4)));
        content.Children.Add(Label(profiles.Length == 0
            ? "No profiles are open. Reload to check your Plex Home."
            : "Choose who’s listening. Your queue, playlists and private history follow that profile and music library.", 15, true));
        var list = Column();
        list.MaxWidth = 580;
        list.Margin = new Thickness(0, 12, 0, 6);
        for (var i = 0; i < profiles.Length; i++)
        {
            var person = profiles[i];
            var verb = person.Protected ? "Unlock" : "Select";
            var action = ActionButton(verb + " " + person.Name, () => ChooseProfile(session, person));
            action.Margin = new Thickness(0, 3, 0, 3);
            action.HorizontalContentAlignment = HorizontalAlignment.Stretch;
            var icon = Label(person.Protected ? "\uE72E" : "\uE77B", 19);
            icon.FontFamily = (FontFamily)FindResource("GlyphFace");
            var avatar = new Border { Width = 42, Height = 42, CornerRadius = new CornerRadius(21),
                Margin = new Thickness(0, 0, 12, 0), Child = icon, VerticalAlignment = VerticalAlignment.Center };
            avatar.SetResourceReference(BackgroundProperty, "RibbonColour");
            icon.HorizontalAlignment = HorizontalAlignment.Center;
            var intent = Label(verb, 14, margin: new Thickness(8, 0, 0, 0));
            DockPanel.SetDock(intent, System.Windows.Controls.Dock.Right);
            action.Content = Fill(new DockPanel(), avatar, intent,
                Column(Label(person.Name, 17), Label(person.Protected ? "PIN required" : "No PIN required", 13, true)));
            AutomationProperties.SetAutomationId(action, $"HomeChoice{i + 1}");
            AutomationProperties.SetName(action, $"{verb} {person.Name}, {(person.Protected ? "PIN required" : "no PIN required")}, profile {i + 1} of {profiles.Length}");
            if (returnFocus == null || person == attemptedProfile) returnFocus = action;
            list.Children.Add(action);
        }
        content.Children.Add(list);
        var reload = ActionButton("Reload profiles", () =>
        {
            if (service == session) ConnectStep("Opening Plex Home…", token => LoadProfiles(session, token));
        });
        returnFocus ??= reload;
        content.Children.Add(Bar(reload, ActionButton("Close connection", () => CloseLibrary())));
    }

    private async Task LoadProfiles(PlexSession session, CancellationToken token)
    {
        profiles = [];
        attemptedProfile = null;
        var choices = await session.HomeProfiles(token);
        token.ThrowIfCancellationRequested();
        if (!closed && service == session && session.NeedsProfile) profiles = choices;
    }

    private async Task ReadServers(PlexSession session, CancellationToken token)
    {
        var choices = await session.Servers(token);
        token.ThrowIfCancellationRequested();
        if (!closed && service == session) servers = choices;
    }

    private void ChooseProfile(PlexSession session, HomeMember member)
    {
        bool Current() => !closed && !study && location.Screen == Screen.Services && service == session &&
            serviceWork == null && connected == null && session.NeedsProfile && profiles.Contains(member);
        if (!Current()) return;
        attemptedProfile = member;
        SecureString? pin = null;
        if (member.Protected)
        {
            var dialog = Sheet("Plex Home");
            dialog.Height = Math.Min(dialog.Height, 425 * appearance.TextScale(state.Options));
            var prompt = new HomePinPrompt { Margin = new Thickness(10) };
            dialog.Content = Scroll(prompt);
            pin = prompt.Ask(dialog, member.Name);
            if (pin == null || !Current())
            {
                pin?.Dispose();
                if (Current()) Inform("Profile selection cancelled. No profile was opened.");
                return;
            }
        }
        ConnectStep("Verifying the selected profile…", async token =>
        {
            using (pin) await session.SelectProfile(member, pin, token);
            token.ThrowIfCancellationRequested();
            if (closed || service != session) return;
            profiles = [];
            attemptedProfile = null;
            connecting = "Finding authorized servers…";
            Render();
            await ReadServers(session, token);
        }, choosingProfile: true);
    }

    private void ChangeProfile()
    {
        if (study || serviceWork != null || service == null) return;
        if (!service.ListeningAsProfile && MessageBox.Show(this,
            ServiceRecovery.ChoiceNotice + "\n\nContinue to Plex Home?", "Choose a Plex Home profile",
            MessageBoxButton.OKCancel, MessageBoxImage.Information, MessageBoxResult.Cancel) != MessageBoxResult.OK) return;
        // Retire media, pending cover art and all previous view state before
        // preparing the next picker, even when this account has only one member.
        CloseLibrary();
        BeginConnection(false, requireChoice: true);
    }

    private void LeaveServicePicker()
    {
        if (location.Screen != Screen.Services || connected != null) return;
        serviceWork?.Cancel();
        ReleaseConnection();
        connectionError = null;
        returnFocus = null;
    }
}
