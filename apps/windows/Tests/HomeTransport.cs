using System.Net;
using System.Net.Http.Headers;
using System.Security;
using System.Text;
using System.Text.Json;
using RevAMPed;

// The same hosted-device, catalogue and generated-audio fixture as the
// personal-account tests. Only Home operations are intercepted here.
internal sealed class HomeTransport : HttpMessageHandler
{
    internal readonly ScratchSecrets Store;
    internal readonly TrialClock Clock;
    internal readonly SyntheticPlex Gateway;
    private readonly HttpMessageInvoker ordinary;
    internal string? Fault;
    internal bool Json;
    internal bool Plain;
    internal int Directories, Switches, Checks, Queries, Requests;
    internal string? Selected;
    internal Func<string, Task>? BeforeReply;
    internal ReadOnlyMemory<byte> LastBody => capture.Payload;
    private readonly Probe capture = new();
    private string? account;
    private string Credential => "home.fixture." + Selected;

    private sealed class Probe : MemoryStream
    {
        internal ReadOnlyMemory<byte> Payload { get; private set; }
        public override Task WriteAsync(byte[] buffer, int offset, int count, CancellationToken token)
        {
            Payload = buffer.AsMemory(offset, count);
            return Task.CompletedTask;
        }
        public override ValueTask WriteAsync(ReadOnlyMemory<byte> data, CancellationToken token = default)
        {
            Payload = data;
            return ValueTask.CompletedTask;
        }
    }

    internal HomeTransport(ScratchSecrets? store = null, TrialClock? clock = null)
    {
        Store = store ?? new();
        Clock = clock ?? new();
        Gateway = new(Store, Clock);
        ordinary = new(Gateway);
    }

    internal PlexSession Session() => new WindowsLaunch([]).Connection(Store, this, Clock, Clock.Pause)!;

    internal static SecureString Pin(params char[] digits)
    {
        var pin = new SecureString();
        foreach (var digit in digits) pin.AppendChar(digit);
        pin.MakeReadOnly();
        Array.Clear(digits);
        return pin;
    }

    internal static SecureString Input() => Pin('0', '3', '1', '8');

    internal async Task<HomeMember[]> Picker(PlexSession session, bool fresh = true)
    {
        await session.Connect(fresh, Gateway.OpenBrowser, default);
        Check(session.AccountName == "Studio" && session.PersonName == null && session.NeedsProfile);
        var people = await session.HomeProfiles(default);
        Check(people.Length == 3 && people[0].Protected && people[1].Protected && !people[2].Protected);
        return people;
    }

    internal async Task<ConnectedCatalog> Library(PlexSession session, int position = 1, bool fresh = true)
    {
        var people = await Picker(session, fresh);
        var person = people[position];
        await session.SelectProfile(person, person.Protected ? Input() : null, default);
        Check(session.PersonName == person.Name && session.ListeningAsProfile && !session.NeedsProfile);
        var server = (await session.Servers(default)).Single();
        var section = (await session.Libraries(server.ID, default)).Single();
        return await session.OpenLibrary(section.ID, default);
    }

    private static void Check(bool value)
    {
        if (!value) throw new InvalidDataException();
    }

    protected override async Task<HttpResponseMessage> SendAsync(HttpRequestMessage request, CancellationToken ct)
    {
        ++Requests;
        var url = request.RequestUri!;
        string? token = request.Headers.TryGetValues("X-Plex-Token", out var h) ? h.Single() : null;
        Check(url.Scheme == "https" && url.UserInfo == "" && url.Fragment == "" &&
            request.Headers.CacheControl is { NoStore: true, NoCache: true } && !url.Query.Contains("download"));
        HttpResponseMessage Text(string text, int status = 200, string type = "application/xml")
        {
            var content = new ByteArrayContent(Encoding.UTF8.GetBytes(text));
            content.Headers.ContentType = new MediaTypeHeaderValue(type);
            return new((HttpStatusCode)status) { Content = content, RequestMessage = request };
        }
        HttpResponseMessage Data(object value, int status = 200) =>
            Text(JsonSerializer.Serialize(value), status, "application/json");

        async Task<HttpResponseMessage> Hold(string stage, HttpResponseMessage response)
        {
            if (BeforeReply != null) await BeforeReply(stage);
            return response;
        }

        if (url.Host == "plex.tv")
        {
            Check(url.IsDefaultPort && url.Query == "");
            if (url.AbsolutePath == "/api/v2/user")
            {
                Check(request.Method == HttpMethod.Get && request.Content == null &&
                    request.Headers.Accept.Single().MediaType == "application/json");
                if (token == Credential && Selected != null)
                {
                    ++Checks;
                    return await Hold("verify", Fault switch
                    {
                        "verify-denied" => Data(new { }, 401),
                        "verify-malformed" => Data(new { data = "unverified" }),
                        "verify-changed" => Data(new { id = "98" }),
                        "verify-contradiction" => Data(new { id = Selected, home = false }),
                        "verify-pin-change" => Data(new { id = Selected, hasPin = true }),
                        "verify-failed" => Data(new { }, 503),
                        _ => Data(new { id = Selected, home = true, restricted = Selected != "42" })
                    });
                }
                account = token;
                Gateway.Issue = Plain ? null : "home";
                return await Hold("account", await ordinary.SendAsync(request, ct));
            }
            Check(account != null && token == account && request.Headers.Accept.Single().MediaType == "application/xml");
            if (url.AbsolutePath == "/api/home/users")
            {
                ++Directories;
                Check(request.Method == HttpMethod.Get && request.Content == null);
                const string row = "<User id='72' title='Dawn' protected='1' restricted='1'/>";
                return await Hold("directory", Fault switch
                {
                    "directory-expired" => Data(new { }, 401),
                    "directory-unavailable" => Data(new { }, 503),
                    "directory-unsupported" => Data(new { }, 404),
                    "directory-empty" => Text("<MediaContainer size='0'/>"),
                    "directory-duplicate" => Text("<MediaContainer>" + row + row + "</MediaContainer>"),
                    "directory-flag" => Text("<MediaContainer><User id='72'/></MediaContainer>"),
                    "directory-count" => Text("<MediaContainer size='2'>" + row + "</MediaContainer>"),
                    "directory-path" => Text("<MediaContainer><User id='1/2' protected='0'/></MediaContainer>"),
                    "directory-dtd" => Text("<!DOCTYPE list [<!ENTITY value 'Dawn'>]><MediaContainer>" + row + "</MediaContainer>"),
                    "directory-ambiguous" => Data(new { users = new[] { new { id = 72, @protected = true } }, User = new object[0] }),
                    _ when Json => Data(new { MediaContainer = new { size = 3, User = new object[]
                    {
                        new { id = 42, title = "Owner", @protected = true }, new { id = "72", friendlyName = "Dawn", @protected = "1" },
                        new { id = 73, username = "Dusk", @protected = 0 }
                    } } }),
                    _ => Text("<MediaContainer size='3'><User id='42' title='Owner' protected='1' admin='1'/>" +
                        row + "<User id='73' title='Dusk' protected='0'/></MediaContainer>")
                });
            }
            ++Switches;
            Selected = url.AbsolutePath switch
            {
                "/api/home/users/42/switch" => "42", "/api/home/users/72/switch" => "72",
                "/api/home/users/73/switch" => "73", _ => throw new InvalidOperationException()
            };
            Check(request.Method == HttpMethod.Post);
            if (Selected == "73") Check(request.Content == null);
            else
            {
                Check(request.Content?.Headers.ContentType?.MediaType == "application/x-www-form-urlencoded");
                await request.Content!.CopyToAsync(capture, ct);
                Check(capture.Payload.Span.SequenceEqual("pin=0318"u8));
            }
            var response = Fault switch
            {
                "switch-rejected" => Data(new { }, 403),
                "switch-unsupported" => Data(new { }, 415),
                "switch-busy" => Data(new { }, 429),
                "switch-redirect" => Data(new { }, 302),
                "switch-missing" => Text("<user id='72'/>", 201),
                "switch-conflict" => Text("<user id='71' authenticationToken='fixture'/>", 201),
                "switch-ambiguous" => Text("<user id='72' authenticationToken='fixture'><User id='72'/></user>", 201),
                "switch-echo" => Data(new { id = Selected, authenticationToken = account }, 201),
                "switch-no-id" => Text("<user authenticationToken='" + Credential + "'/>", 201),
                _ when Json => Data(new { user = new { id = Selected, authenticationToken = Credential } }),
                _ => Text("<user id='" + Selected + "' authenticationToken='" + Credential + "'><subscription/></user>", 201)
            };
            return await Hold("switch", response);
        }
        if (url.Host == "clients.plex.tv" && url.AbsolutePath == "/api/v2/resources")
        {
            ++Queries;
            Check(Selected != null && token == Credential && account != token && Checks != 0);
            if (Fault is "resources-401" or "resources-403" or "resources-498")
                return await Hold("resources", Data(new { }, int.Parse(Fault[10..])));
            if (Fault == "resources-account")
                return Data(new[] { new { provides = "server", owned = true, clientIdentifier = "studio", accessToken = account,
                    connections = new[] { new { uri = Gateway.Host } } } });
        }
        if (url.Host == "studio.example.invalid") Check(token != account && token != Credential);
        return await ordinary.SendAsync(request, ct);
    }

    protected override void Dispose(bool disposing)
    {
        if (disposing) { ordinary.Dispose(); capture.Dispose(); }
        base.Dispose(disposing);
    }
}
