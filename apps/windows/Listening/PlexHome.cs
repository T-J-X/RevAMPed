using System.Net.Http.Headers;
using System.Security;
using System.Security.Cryptography;
using System.Text.Json;

namespace RevAMPed;

internal sealed partial class PlexSession
{
    private static readonly Uri HomeDirectory = new("https://plex.tv/api/home/users");
    private bool allowProfiles, requestPicker;
    private HomeMember[] members = [];
    private volatile bool profileRejected;
    private volatile Profile? profile;
    private long profileDeadline;

    // Only the selected person's credential may discover resources. A Home
    // device token is valid for the directory and switch, never for listening.
    private sealed class Profile(string account, HomeMember member, string token)
    {
        internal string Account { get; } = account;
        internal HomeMember Member { get; } = member;
        internal string Token { get; } = token;
    }

    internal bool NeedsProfile => device is { Current: true, RequiresSelection: true, Account: not null } &&
        AccountName != null && profile == null && !profileRejected && !life.IsCancellationRequested;
    internal bool ListeningAsProfile => profile != null && HasAuthority;
    internal bool PersonalPicker { get; private set; }
    internal Closure CloseReason { get; private set; }
    internal string Explain(PlexException error) => PersonalPicker && error.Fault == PlexFault.HomeUnsupported
        ? ServiceRecovery.ManualRecovery : error.Message;

    private bool HasAuthority
    {
        get
        {
            var current = profile;
            if (profileRejected || life.IsCancellationRequested || verifiedPerson == null ||
                device is not { Current: true, Account: not null, Token: not null }) return false;
            if (!device.RequiresSelection) return current == null && device.Account == verifiedPerson;
            return current != null && current.Account == device.Account && current.Member.ID == verifiedPerson &&
                current.Token != device.Token;
        }
    }

    private bool ProfileDue => profile != null && clock.GetUtcNow().UtcTicks >= Interlocked.Read(ref profileDeadline);

    private void RejectProfile() => LockProfile(Closure.ProfileDenied);

    private void LockProfile(Closure reason)
    {
        CloseReason = reason;
        profileRejected = true;
        active?.Fence.Reject();
    }

    private async Task EnsurePerson(CancellationToken ct)
    {
        if (NeedsProfile) throw new PlexException(PlexFault.ProfileRequired);
        if (!HasAuthority) throw new PlexException(PlexFault.Account);
        if (profile == null)
        {
            if (expiry <= clock.GetUtcNow().AddMinutes(5)) await Refresh(ct);
        }
        else if (ProfileDue) await CheckProfile(ct);
    }

    private async Task<JsonElement> DiscoverForPerson(Uri url, CancellationToken ct)
    {
        if (!HasAuthority) throw new PlexException(PlexFault.Account);
        if (profile is { } current)
        {
            try
            {
                return await Check(HomeStep.Discovery, () => Account(url, ct, current.Token, personRejected: RejectProfile));
            }
            catch (PlexException) when (profileRejected) { throw new PlexException(PlexFault.HomeLocked); }
        }
        try { return await Account(url, ct, device.Token); }
        catch (PlexException error) when (error.Fault == PlexFault.Account)
        {
            await Refresh(ct);
            return await Account(url, ct, device.Token);
        }
    }

    private async Task<T> HomeRequest<T>(HomeMember? member, byte[]? body, Func<byte[], bool, T> decode,
        CancellationToken ct)
    {
        if (!NeedsProfile || device.Token == null) throw new PlexException(PlexFault.ProfileRequired);
        if (expiry <= clock.GetUtcNow().AddMinutes(5)) await Refresh(ct);
        if (member != null && (!Wire.IsID(member.ID) || !members.Contains(member)))
            throw new PlexException(PlexFault.ProfileRequired);
        var url = member == null ? HomeDirectory : new Uri(HomeDirectory.AbsoluteUri + "/" + member.ID + "/switch");
        using var request = Request(url, device.Token, "application/xml");
        if (member != null)
        {
            request.Method = HttpMethod.Post;
            if (body is { Length: > 0 })
            {
                request.Content = new ByteArrayContent(body);
                request.Content.Headers.ContentType = new MediaTypeHeaderValue("application/x-www-form-urlencoded");
            }
        }
        bool xml = false;
        var reply = await pipe.Send(request, HomeWire.Limit, true, ct, homeResponse: value => xml = value);
        try
        {
            ct.ThrowIfCancellationRequested();
            if (!NeedsProfile) throw new PlexException(PlexFault.Account);
            return decode(reply, xml);
        }
        finally { CryptographicOperations.ZeroMemory(reply); }
    }

    internal Task<HomeMember[]> HomeProfiles(CancellationToken caller) =>
        Run(async ct =>
        {
            if (!NeedsProfile) throw new PlexException(PlexFault.ProfileRequired);
            members = [];
            device.EnterPicker(ct);
            try
            {
                var people = await Check(HomeStep.Directory, () => HomeRequest(null, null, HomeWire.Directory, ct));
                ct.ThrowIfCancellationRequested();
                members = people;
                return people.ToArray();
            }
            catch (PlexException e) when (e.Fault is PlexFault.Incompatible or PlexFault.Unavailable)
            { throw new PlexException(PlexFault.Directory); }
        }, caller);

    private async Task<string> VerifyPerson(Profile pending, CancellationToken ct, bool renewing)
    {
        try
        {
            var user = await Account(User, ct, pending.Token, personRejected: renewing ? RejectProfile : null);
            var member = pending.Member;
            if (user.NumberID("id") != member.ID || pending.Account != device.Account ||
                user.Flag("home") == false || (!member.Protected &&
                    (user.Flag("protected") == true || user.Flag("hasPin") == true ||
                    user.Field("pin").ValueKind is not (JsonValueKind.Undefined or JsonValueKind.Null))))
                throw new PlexException(PlexFault.HomeMismatch);
            var label = user.Optional("title", 256) ?? user.Optional("friendlyName", 256) ??
                user.Optional("username", 256) ?? member.Name;
            ct.ThrowIfCancellationRequested();
            if (!device.Current) throw new PlexException(PlexFault.Account);
            return label;
        }
        catch (PlexException e)
        {
            if (renewing)
            {
                LockProfile(e.Fault switch
                {
                    PlexFault.Account => Closure.ProfileDenied,
                    PlexFault.HomeMismatch => Closure.ProfileChanged,
                    _ => Closure.VerificationFailed
                });
                throw new PlexException(PlexFault.HomeLocked);
            }
            if (e.Fault is PlexFault.HomeMismatch or PlexFault.RateLimit or PlexFault.Unsafe) throw;
            throw new PlexException(PlexFault.HomeVerification);
        }
    }

    private async Task CheckProfile(CancellationToken ct)
    {
        if (!HasAuthority || profile is not { } current) throw new PlexException(PlexFault.HomeLocked);
        await Check(HomeStep.Renewal, () => VerifyPerson(current, ct, renewing: true));
        Interlocked.Exchange(ref profileDeadline, clock.GetUtcNow().AddMinutes(1).UtcTicks);
    }

    // The picker passes ownership of a one-use PasswordBox copy. No PIN is
    // stored, retried, appended to a URL or sent during identity verification.
    internal async Task SelectProfile(HomeMember member, SecureString? pin, CancellationToken caller)
    {
        bool published = false;
        using (pin)
        {
            try
            {
                await Run(async ct =>
                {
                    if (!NeedsProfile || !members.Contains(member)) throw new PlexException(PlexFault.ProfileRequired);
                    string credential;
                    var body = HomePin.Body(member, pin);
                    pin?.Dispose();
                    try
                    {
                        credential = await Check(HomeStep.Switch, () => HomeRequest(member, body, (data, xml) =>
                        {
                            var returned = HomeWire.Token(data, xml, member.ID);
                            if (returned == device.Token) throw new PlexException(PlexFault.HomeMismatch);
                            return returned;
                        }, ct));
                    }
                    catch (PlexException e) when (e.Fault == PlexFault.Incompatible)
                    { throw new PlexException(PlexFault.HomeVerification); }
                    finally { CryptographicOperations.ZeroMemory(body); }
                    var pending = new Profile(device.Account!, member, credential);
                    string name = await Check(HomeStep.Verify, () => VerifyPerson(pending, ct, renewing: false));
                    ct.ThrowIfCancellationRequested();
                    members = [];
                    PersonName = name;
                    verifiedPerson = member.ID;
                    Interlocked.Exchange(ref profileDeadline, clock.GetUtcNow().AddMinutes(1).UtcTicks);
                    profile = pending;
                    published = true;
                    return true;
                }, caller);
            }
            catch
            {
                // Cancellation between the final identity proof and delivery
                // must leave no active authority in a caller's abandoned session.
                if (published) Dispose();
                throw;
            }
        }
    }
}
