using System.Net.Http.Headers;
using System.Text.Json;

namespace RevAMPed;

internal sealed partial class PlexSession : IDisposable
{
    private static readonly Uri Clients = new("https://clients.plex.tv");
    private static readonly Uri User = new("https://plex.tv/api/v2/user");
    private readonly IPrivateStore vault;
    private readonly PlexPipe pipe;
    private readonly TimeProvider clock;
    private readonly Func<CancellationToken, Task> wait;
    private readonly CancellationTokenSource life = new();
    private readonly SemaphoreSlim lane = new(1, 1);
    private readonly SemaphoreSlim audioLane = new(2, 2);
    private int retired;
    private PlexDevice device = null!;
    private DateTimeOffset expiry;
    private string? verifiedPerson;
    private bool started;
    internal string? Route
    {
        get
        {
            var current = active;
            if (current == null || current.Rejected || life.IsCancellationRequested || !HasAuthority) return null;
            return current.Target.Relay ? "HTTPS relay" : current.Target.Local ? "Local HTTPS" : "Remote HTTPS";
        }
    }

    internal PlexSession(IPrivateStore store, HttpMessageHandler? injected = null,
        TimeProvider? clock = null, Func<CancellationToken, Task>? wait = null)
    {
        vault = store;
        pipe = new(injected);
        this.clock = clock ?? TimeProvider.System;
        this.wait = wait ?? (ct => Task.Delay(TimeSpan.FromSeconds(1), ct));
    }

    internal CancellationToken Lifetime => life.Token;
    internal string? PersonName { get; private set; }
    internal string? AccountName { get; private set; }

    // Credential changes, discovery and catalogue work share one cancellable
    // lane. Already-admitted byte ranges have a separate, bounded fast path.
    private async Task<T> Run<T>(Func<CancellationToken, Task<T>> work, CancellationToken caller, bool authorization = false)
    {
        using var guard = CancellationTokenSource.CreateLinkedTokenSource(caller, life.Token);
        var token = guard.Token;
        await lane.WaitAsync(token).ConfigureAwait(false);
        try
        {
            token.ThrowIfCancellationRequested();
            if (device != null && !device.Current) throw new PlexException(PlexFault.Account);
            var result = await Task.Run(() => work(token), token).ConfigureAwait(false);
            // Authorization checks cancellation at its durable commit point.
            if (!authorization)
            {
                token.ThrowIfCancellationRequested();
                if (device?.Current != true) throw new PlexException(PlexFault.Account);
            }
            return result;
        }
        catch (OperationCanceledException) when (token.IsCancellationRequested)
        { throw new OperationCanceledException(token); }
        catch (PlexException error)
        {
            if (error.Fault == PlexFault.HomeMismatch) members = [];
            if (error.Fault is PlexFault.GrantLost or PlexFault.ServerRejected)
                CloseReason = Closure.ServerDenied;
            if (error.Fault is PlexFault.HomeLocked or PlexFault.Account or PlexFault.PersonChanged or PlexFault.GrantLost or PlexFault.Recovery ||
                (library != null && error.Fault is PlexFault.Identity or PlexFault.ServerRejected)) Dispose();
            throw;
        }
        catch (Exception e) when (e is DllNotFoundException or FileNotFoundException or FileLoadException or
            TypeInitializationException or EntryPointNotFoundException or BadImageFormatException)
        { throw new PlexException(PlexFault.Signer); }
        catch (Exception) { throw Wire.Invalid(); }
        finally
        {
            // A received profile denial is binding even if the caller cancels.
            if (profileRejected) Dispose();
            lane.Release();
        }
    }

    // A personal-only caller must never treat a bootstrap Home grant as a
    // verified listener. Connected Services also handles the locked state.
    internal Task<string> Authorize(bool hostedLogin, Action<Uri> openBrowser, CancellationToken caller) =>
        AuthorizeCore(hostedLogin, openBrowser, caller, canChoose: false, requireChoice: false);

    internal Task Connect(bool hostedLogin, Action<Uri> openBrowser, CancellationToken caller,
        bool requireChoice = false) =>
        AuthorizeCore(hostedLogin, openBrowser, caller, canChoose: true, requireChoice);

    private Task<string> AuthorizeCore(bool hostedLogin, Action<Uri> openBrowser, CancellationToken caller,
        bool canChoose, bool requireChoice) =>
        Run(async ct =>
        {
            if (started) throw Wire.Invalid();
            started = true;
            allowProfiles = canChoose;
            requestPicker = requireChoice;
            device = PlexDevice.Open(vault, hostedLogin, ct);
            if (hostedLogin)
            {
                var credential = await HostedSignIn(openBrowser, ct);
                await Verify(credential, ct);
            }
            else
            {
                if (device.Token == null || device.Account == null) throw new PlexException(PlexFault.Account);
                expiry = PlexDevice.Expiry(device.Token);
                await Revalidate(ct);
            }
            return AccountName ?? throw Wire.Invalid();
        }, caller, authorization: true);

    private async Task<string> HostedSignIn(Action<Uri> openBrowser, CancellationToken ct)
    {
        var pin = await Account(new(Clients, "/api/v2/pins"), ct, body: new { jwk = device.PublicJwk(), strong = true });
        string id = pin.NumberID("id"), code = pin.Text("code", 256);
        if (code.Length <= 4 || !Wire.IsSecret(code) || pin.Flag("strong") == false) throw Wire.Invalid();
        var now = clock.GetUtcNow();
        var until = now.AddMinutes(30);
        if (pin.Field("expiresAt").ValueKind == JsonValueKind.String &&
            pin.Field("expiresAt").TryGetDateTimeOffset(out var time))
            until = time < until ? time : until;
        else if (pin.Integer("expiresIn") is long seconds && seconds > 0)
            until = now.AddSeconds(Math.Min(seconds, 1800));
        else throw Wire.Invalid();
        if (until <= now) throw new PlexException(PlexFault.Expired);
        var browser = new Uri("https://app.plex.tv/auth#?clientID=" + device.Client + "&code=" +
            Uri.EscapeDataString(code) + "&context%5Bdevice%5D%5Bproduct%5D=RevAMPed");
        ct.ThrowIfCancellationRequested();
        try { openBrowser(browser); }
        catch (Exception) { throw new PlexException(PlexFault.Browser); }

        for (int polls = 0; polls < 1800; ++polls)
        {
            await wait(ct);
            ct.ThrowIfCancellationRequested();
            if (clock.GetUtcNow() >= until) break;
            var url = new Uri(Clients, "/api/v2/pins/" + id + "?deviceJWT=" + device.Sign(clock.GetUtcNow()));
            var poll = await Account(url, ct);
            if (clock.GetUtcNow() >= until) break;
            if (poll.Field("id").ValueKind != JsonValueKind.Undefined && poll.NumberID("id") != id) throw Wire.Invalid();
            if (poll.Optional("code") is string echoed && code != echoed) throw Wire.Invalid();
            if (poll.Field("authToken").ValueKind == JsonValueKind.Null) continue;
            return poll.Secret("authToken");
        }
        throw new PlexException(PlexFault.Expired);
    }

    private async Task Verify(string credential, CancellationToken ct)
    {
        var expires = PlexDevice.Expiry(credential);
        if (expires <= clock.GetUtcNow().AddSeconds(30)) throw new PlexException(PlexFault.Account);
        var user = await Account(User, ct, credential);
        var accountID = user.NumberID("id");
        if (device.Account != null && device.Account != accountID)
            throw new PlexException(PlexFault.PersonChanged);
        // An ambiguous or previously locked account cannot downgrade to a
        // personal library, including after cold restart or token rotation.
        bool reportedHome = user.Flag("home") != false || user.Flag("restricted") != false ||
            user.Flag("homeAdmin") == true || user.Flag("protected") == true || user.Flag("hasPin") == true ||
            user.Integer("homeSize") > 1 || user.Field("pin").ValueKind is not (JsonValueKind.Undefined or JsonValueKind.Null);
        bool requiresSelection = requestPicker || device.RequiresSelection || reportedHome;
        if (requiresSelection && (!allowProfiles || verifiedPerson != null))
            throw new PlexException(PlexFault.HomeLocked);
        var label = user.Optional("title") ?? user.Optional("friendlyName") ?? user.Optional("username")
            ?? throw Wire.Invalid();
        ct.ThrowIfCancellationRequested();
        device.Accept(vault, accountID, credential, ct, requiresSelection);
        AccountName = label;
        PersonalPicker = requiresSelection && !reportedHome;
        if (!requiresSelection)
        {
            verifiedPerson = accountID;
            PersonName = label;
        }
        expiry = expires;
    }

    private async Task Revalidate(CancellationToken ct)
    {
        if (profile != null)
        {
            await CheckProfile(ct);
            return;
        }
        if (device.Account == null || device.Token == null) throw new PlexException(PlexFault.Account);
        if (expiry > clock.GetUtcNow().AddMinutes(5))
        {
            try { await Verify(device.Token, ct); return; }
            catch (PlexException error) when (error.Fault == PlexFault.Account) { }
        }
        await Refresh(ct);
    }

    private async Task Refresh(CancellationToken ct)
    {
        if (profile != null) throw new PlexException(PlexFault.HomeLocked);
        var challenge = await Account(new(Clients, "/api/v2/auth/nonce"), ct);
        string nonce = challenge.Secret("nonce");
        var signed = device.Sign(clock.GetUtcNow(), nonce);
        var rotated = await Account(new(Clients, "/api/v2/auth/token"), ct, body: new { jwt = signed });
        await Verify(rotated.Secret("auth_token"), ct);
        // An account token is never used as a substitute server grant.
        servers.Clear();
        active = null;
    }

    private HttpRequestMessage Request(Uri url, string? token, string accepts = "application/json", object? body = null)
    {
        if (!device.Current) throw new PlexException(PlexFault.Account);
        var request = new HttpRequestMessage(body == null ? HttpMethod.Get : HttpMethod.Post, url);
        var headers = request.Headers;
        headers.Accept.ParseAdd(accepts);
        headers.Add("X-Plex-Product", "RevAMPed");
        headers.Add("X-Plex-Version", "0.1");
        headers.Add("X-Plex-Platform", "Windows");
        headers.Add("X-Plex-Client-Identifier", device.Client.ToString());
        if (token != null)
        {
            if (!Wire.IsSecret(token)) throw Wire.Invalid();
            headers.Add("X-Plex-Token", token);
        }
        if (body != null)
        {
            request.Content = new ByteArrayContent(JsonSerializer.SerializeToUtf8Bytes(body));
            request.Content.Headers.ContentType = new MediaTypeHeaderValue("application/json");
        }
        return request;
    }

    private async Task<JsonElement> Account(Uri url, CancellationToken ct, string? token = null,
        object? body = null, Action? personRejected = null)
    {
        if (url != User && url.GetLeftPart(UriPartial.Authority) != Clients.GetLeftPart(UriPartial.Authority))
            throw new PlexException(PlexFault.Unsafe);
        using var request = Request(url, token, body: body);
        var data = await pipe.Send(request, 2 * 1024 * 1024, true, ct, personRejected: personRejected);
        try { return Wire.Parse(data); }
        finally { System.Security.Cryptography.CryptographicOperations.ZeroMemory(data); }
    }

    public void Dispose()
    {
        if (Interlocked.Exchange(ref retired, 1) != 0) return;
        life.Cancel();
        lock (checks) checks.Clear();
        pipe.Dispose();
        _ = Retire();
    }

    private async Task Retire()
    {
        await lane.WaitAsync().ConfigureAwait(false);
        try
        {
            device?.Dispose();
            PersonName = null;
            AccountName = null;
            profile = null;
            members = [];
            verifiedPerson = null;
            servers.Clear();
            presentedServers.Clear();
            active = null;
            music.Clear();
            sections.Clear();
            listed = [];
        }
        finally { lane.Release(); }
    }
}
