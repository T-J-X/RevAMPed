namespace RevAMPed;

// These cases carry no service details. A temporary verification failure and
// a confirmed identity change use the same lock but have different recovery.
internal enum Closure { Unconfirmed, ProfileDenied, ProfileChanged, VerificationFailed, ServerDenied }

internal static class ServiceRecovery
{
    internal const string ChoiceNotice = "Choosing Plex Home makes profile selection mandatory on this device until you disconnect Plex. To return to a personal account, disconnect and sign in again.";
    internal const string ManualRecovery = "Plex Home isn’t available on this connection. To return to a personal account, choose Disconnect Plex, then sign in again. Required Home protection still applies.";

    internal static string Notice(Closure reason) => reason switch
    {
        Closure.VerificationFailed => "We couldn’t finish checking this profile. The library is locked. Check your connection and retry verification.",
        Closure.ProfileChanged => "Plex returned a different profile identity or protection setting. The library is locked. Choose your profile again.",
        Closure.ProfileDenied => "Plex rejected this profile’s access. The library is locked. Choose your profile again or reconnect.",
        Closure.ServerDenied => "The music server denied access. The library closed. Check sharing permissions and reopen it.",
        _ => "The connected library closed because access could not be confirmed. Verify the saved account to reopen it."
    };

    internal static string Retry(Closure? reason) => reason switch
    {
        Closure.VerificationFailed => "Retry verification",
        Closure.ProfileChanged or Closure.ProfileDenied => "Choose profile again",
        _ => "Open saved account"
    };
}
