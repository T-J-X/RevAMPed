using RevAMPed;

internal static class RecoveryChecks
{
    private static void Require(bool value) { if (!value) throw new InvalidOperationException(); }

    internal static async Task Run(Func<string, Func<Task>, Task> test)
    {
        foreach (var manual in new[] { true, false })
            await test("recovery.w14." + (manual ? "personal-choice" : "required-home"), async () =>
            {
                var store = new ScratchSecrets();
                foreach (var fresh in new[] { true, false })
                {
                    var home = new HomeTransport(store) { Plain = manual, Fault = "directory-unsupported" };
                    using var session = home.Session();
                    await session.Connect(fresh, home.Gateway.OpenBrowser, default, requireChoice: fresh && manual);
                    Require(session.NeedsProfile && session.PersonName == null && session.PersonalPicker == manual);
                    try { await session.HomeProfiles(default); throw new InvalidOperationException(); }
                    catch (PlexException failure) when (failure.Fault == PlexFault.HomeUnsupported)
                    {
                        string message = session.Explain(failure);
                        Require(message.Contains("Disconnect Plex") == manual && message.Contains("sign in again") == manual);
                        Require(!message.Contains("Studio") && !message.Contains("http") && !message.Contains("fixture"));
                    }
                    try { await session.Servers(default); throw new InvalidOperationException(); }
                    catch (PlexException e) when (e.Fault == PlexFault.ProfileRequired) { }
                    Require(PlexDevice.HasAccount(store) && home.Gateway.Resources == 0 && home.Switches == 0);
                }
                PlexDevice.Forget(store);
                Require(!PlexDevice.HasAccount(store));
                var reconnect = new HomeTransport(store) { Plain = manual };
                using var next = reconnect.Session();
                await next.Connect(true, reconnect.Gateway.OpenBrowser, default);
                Require(next.NeedsProfile == !manual && (next.PersonName != null) == manual && reconnect.Gateway.Resources == 0);
                Require(ServiceRecovery.ChoiceNotice.Contains("mandatory") &&
                    ServiceRecovery.ChoiceNotice.Contains("disconnect and sign in again"));
            });

        foreach (var (fault, reason, retry) in new[]
        {
            ("verify-failed", Closure.VerificationFailed, "Retry verification"),
            ("verify-malformed", Closure.VerificationFailed, "Retry verification"),
            ("verify-denied", Closure.ProfileDenied, "Choose profile again"),
            ("verify-changed", Closure.ProfileChanged, "Choose profile again"),
            ("verify-pin-change", Closure.ProfileChanged, "Choose profile again")
        })
            await test("recovery.w15." + fault, async () =>
            {
                var home = new HomeTransport();
                using var session = home.Session();
                var library = await home.Library(session, 2);
                using var audio = await session.OpenStream(library.Tracks[0].Id, default);
                await audio.ReadExactlyAsync(new byte[31]);
                home.Fault = fault;
                home.Clock.Advance(TimeSpan.FromSeconds(62));
                var after = new byte[15];
                int delivered = 0;
                try { delivered = await audio.ReadAsync(after); }
                catch (Exception e) when (e is IOException or OperationCanceledException) { }
                Require(delivered == 0 && after.All(x => x == 0) && home.Gateway.Ranges == 1);
                Require(session.Lifetime.IsCancellationRequested && session.CloseReason == reason &&
                    ServiceRecovery.Retry(session.CloseReason) == retry);
                string text = ServiceRecovery.Notice(session.CloseReason);
                Require(text.Contains("locked") && !text.Contains("Studio") && !text.Contains("http"));
                Require(text.Contains("connection") == (reason == Closure.VerificationFailed));
                Require(text.Contains("different profile") == (reason == Closure.ProfileChanged));
                Require(text.Contains("rejected") == (reason == Closure.ProfileDenied));
                var other = new HomeTransport(home.Store, home.Clock);
                using var next = other.Session();
                await other.Picker(next, fresh: false);
                Require(next.NeedsProfile && !next.ListeningAsProfile && other.Gateway.Resources == 0);
            });
    }
}
