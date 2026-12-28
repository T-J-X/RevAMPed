using System.Buffers.Text;
using System.Net;
using System.Net.Http.Headers;
using System.Text;
using System.Text.Json;
using NSec.Cryptography;
using RevAMPed;

// No socket, browser port, copied token or external media. These values are
// deliberately fictional. The account-service responses are modeled JSON.
internal sealed class NoNetwork : HttpMessageHandler
{
    internal int Requests;
    protected override Task<HttpResponseMessage> SendAsync(HttpRequestMessage request, CancellationToken ct)
    {
        ++Requests;
        throw new InvalidOperationException();
    }
}

internal sealed class ScratchSecrets : IPrivateStore
{
    internal bool FailWrites;
    internal Dictionary<string, byte[]> Data = [];
    public byte[]? Read(string slot) => Data.GetValueOrDefault(slot)?.ToArray();
    public void Write(string slot, byte[] plaintext)
    {
        if (FailWrites) throw new IOException();
        Data[slot] = plaintext.ToArray();
    }
    public void Delete(string slot) { if (FailWrites) throw new IOException(); Data.Remove(slot); }
}

internal sealed class TrialClock : TimeProvider
{
    private DateTimeOffset now = new(2026, 12, 1, 10, 0, 0, TimeSpan.Zero);
    public override DateTimeOffset GetUtcNow() => now;
    internal void Advance(TimeSpan span) => now = now.Add(span);
    internal Task Pause(CancellationToken ct) { ct.ThrowIfCancellationRequested(); Advance(TimeSpan.FromSeconds(1)); return Task.CompletedTask; }
}

internal sealed class SyntheticPlex(ScratchSecrets storage, TrialClock clock) : HttpMessageHandler
{
    internal int ConditionalRanges;
    private string? explicitGrant;
    internal int Requests, Polls, BrowserLaunches, Nonces, Refreshes, Decisions, Ranges, Images, Identities, Sections, Resources;
    internal string Person = "42", ExpectedMachine = "studio", Host = "https://studio.example.invalid:32400";
    internal string Decision = "directplay", PartKey = "/library/parts/17/1234/file.wav";
    internal string? Issue;
    internal int DeniedServerReads, PlaylistReads, RevisionReads;
    internal Func<int, object>? SectionPage;
    internal Func<int, object, object>? TrackPage;
    internal Func<HttpRequestMessage, CancellationToken, Task>? Suspend;
    internal readonly byte[] Sound = Vault.DiagnosticTone(330, 7500);
    private string? client, kid;
    private PublicKey? signer;

    private string FakeAccount()
    {
        static string Encode(object data) => Base64Url.EncodeToString(JsonSerializer.SerializeToUtf8Bytes(data));
        return Encode(new { alg = "EdDSA" }) + "." +
            Encode(new { exp = clock.GetUtcNow().AddDays(7).ToUnixTimeSeconds(), synthetic = true }) + ".Zml4dHVyZQ";
    }

    internal PlexSession Session() => new(storage, this, clock, clock.Pause);
    internal void OpenBrowser(Uri uri)
    {
        ++BrowserLaunches;
        Ensure(uri.Scheme == "https" && uri.Host == "app.plex.tv" && uri.AbsolutePath == "/auth" &&
            string.IsNullOrEmpty(uri.Query) && uri.Fragment.StartsWith("#?clientID=" + client + "&code=ABCDEF1234&",
                StringComparison.Ordinal) && !uri.Fragment.Contains("deviceJWT"));
    }

    internal async Task<ConnectedCatalog> Load(PlexSession session, bool signIn = true)
    {
        var ct = CancellationToken.None;
        Ensure(await session.Authorize(signIn, OpenBrowser, ct) == "Studio");
        Ensure((await session.Servers(ct)).Single().ID == "studio");
        Ensure((await session.Libraries("studio", ct)).Single().ID == "9");
        return await session.OpenLibrary("9", ct);
    }

    private static void Ensure(bool value) { if (!value) throw new InvalidDataException(); }

    private void VerifySignature(string jwt, bool refreshing)
    {
        string[] pieces = jwt.Split('.');
        Ensure(pieces.Length == 3);
        var header = Wire.Parse(Base64Url.DecodeFromChars(pieces[0]));
        var fields = Wire.Parse(Base64Url.DecodeFromChars(pieces[1]));
        Ensure(header.Text("kid") == kid && header.Text("alg") == "EdDSA" && fields.Text("aud") == "plex.tv" &&
            fields.Text("iss") == client && fields.Integer("iat") == clock.GetUtcNow().ToUnixTimeSeconds() &&
            fields.Integer("exp") - fields.Integer("iat") == 300 && fields.Optional("nonce") == (refreshing ? "single-use" : null) &&
            fields.Optional("scope") == (refreshing ? "username" : null));
        Ensure(SignatureAlgorithm.Ed25519.Verify(signer!, Encoding.ASCII.GetBytes(pieces[0] + "." + pieces[1]),
            Base64Url.DecodeFromChars(pieces[2])));
    }

    protected override async Task<HttpResponseMessage> SendAsync(HttpRequestMessage request, CancellationToken token)
    {
        ++Requests;
        var url = request.RequestUri!;
        var path = url.AbsolutePath;
        var headers = request.Headers;
        string? Header(string key) => headers.TryGetValues(key, out var items) ? items.Single() : null;
        var secret = Header("X-Plex-Token");
        Ensure(url.Scheme == "https" && url.UserInfo == "" && url.Fragment == "" &&
            !url.Query.Contains("X-Plex-Token", StringComparison.OrdinalIgnoreCase) &&
            !url.Query.Contains("download", StringComparison.OrdinalIgnoreCase) &&
            Header("X-Plex-Product") == "RevAMPed" && headers.CacheControl?.NoStore == true &&
            Header("X-Plex-Client-Identifier") != null && Header("Accept-Encoding") == "identity");
        client ??= Header("X-Plex-Client-Identifier");
        Ensure(client == Header("X-Plex-Client-Identifier"));
        if (Suspend != null) await Suspend(request, token);

        HttpResponseMessage Reply(int status, byte[] bytes, string type = "application/json")
        {
            var content = new ByteArrayContent(bytes);
            content.Headers.ContentType = new MediaTypeHeaderValue(type);
            return new((HttpStatusCode)status) { Content = content, RequestMessage = request };
        }
        HttpResponseMessage Json(object body, int status = 200) => Reply(status, JsonSerializer.SerializeToUtf8Bytes(body));
        HttpResponseMessage Box(object payload) => Json(new { MediaContainer = payload });
        async Task<JsonElement> Body() => Wire.Parse(await request.Content!.ReadAsByteArrayAsync(token));
        if (url.Host == "clients.plex.tv")
        {
            if (path != "/api/v2/resources") Ensure(secret == null);
            switch (path)
            {
                case "/api/v2/pins":
                    Ensure(request.Method == HttpMethod.Post && url.Query == "");
                    var body = await Body();
                    var key = body.Field("jwk");
                    Ensure(body.Flag("strong") == true && key.Text("kty") == "OKP" && key.Text("crv") == "Ed25519" &&
                        key.Text("alg") == "EdDSA" && key.Optional("d") == null);
                    kid = key.Text("kid");
                    signer = PublicKey.Import(SignatureAlgorithm.Ed25519,
                        Base64Url.DecodeFromChars(key.Text("x")), KeyBlobFormat.RawPublicKey);
                    return Json(new { id = 10, code = "ABCDEF1234", expiresIn = Issue == "expired" ? 1 : 25, strong = Issue != "weak" }, 201);
                case "/api/v2/pins/10":
                    ++Polls;
                    Ensure(url.Query.StartsWith("?deviceJWT=", StringComparison.Ordinal) && request.Method == HttpMethod.Get);
                    VerifySignature(url.Query[11..], false);
                    return Json(new { id = 10, authToken = Polls <= 1 ? null : Issue == "opaque" ? "no-legacy" : FakeAccount() });
                case "/api/v2/auth/nonce":
                    ++Nonces;
                    if (Issue == "revoked") return Json(new { }, 401);
                    return Json(new { nonce = "single-use" });
                case "/api/v2/auth/token":
                    Ensure(request.Method == HttpMethod.Post);
                    VerifySignature((await Body()).Secret("jwt"), true);
                    ++Refreshes;
                    return Json(new { auth_token = FakeAccount() });
                case "/api/v2/resources":
                    ++Resources;
                    Ensure(secret?.Split('.').Length == 3 && url.Query == "?includeHttps=1&includeRelay=1&includeIPv6=1");
                    if (Issue == "revoked" || (Issue == "expired-once" && Resources == 1)) return Json(new { }, 498);
                    if (Issue == "grant-removed") return Json(Array.Empty<object>());
                    explicitGrant = Issue is "same-owned" or "same-unknown" ? secret :
                        Issue == "no-grant" ? null : "test-server-" + Resources;
                    return Json(new object[]
                    {
                        new { clientIdentifier = "unusable", provides = "server", connections = Array.Empty<object>() },
                        new { clientIdentifier = "malformed", provides = "server", accessToken = "opaque", connections = 2 },
                        new { clientIdentifier = "studio", name = "Private server", provides = "server,player",
                            accessToken = explicitGrant, owned = Issue == "same-owned",
                            connections = new[] { new { uri = Host, local = true } } }
                    });
            }
        }
        if (url == new Uri("https://plex.tv/api/v2/user"))
        {
            Ensure(secret?.Split('.').Length == 3);
            if (Issue == "missing-home") return Json(new { id = Person, title = "Studio", restricted = false });
            if (Issue == "duplicate") return Reply(200, "{\"id\":42,\"id\":44}"u8.ToArray());
            if (Issue == "timeout") throw new HttpRequestException("never put this in UI or logs");
            if (Issue == "wrong-final")
            {
                var bad = Json(new { });
                bad.RequestMessage = new HttpRequestMessage(HttpMethod.Get, "https://elsewhere.example.invalid/");
                return bad;
            }
            return Json(new { id = Person, title = "Studio", home = Issue == "home",
                restricted = Issue == "restricted", @protected = Issue == "protected" });
        }
        Ensure(url.Host == "studio.example.invalid");
        if (path == "/identity")
        {
            ++Identities;
            Ensure(secret == null);
            if (Issue == "oversized") return Reply(200, new byte[131073]);
            return Box(new { machineIdentifier = ExpectedMachine });
        }
        Ensure(secret != null && secret == explicitGrant && Identities > 0);
        if (DeniedServerReads > 0) { --DeniedServerReads; return Json(new { }, 401); }
        object TrackItem(string key, bool single) =>
            new { type = "track", ratingKey = key, title = "Synthetic " + key, parentTitle = "Prism",
                librarySectionID = (single && Issue == "wrong-section") || Issue == "bad-page" ? 12 : 9,
                grandparentTitle = "Fixture", grandparentRatingKey = 36, parentRatingKey = 19, duration = 7500,
                thumb = Issue == "bad-image" ? "/library/metadata/53/thumb/11" : "/library/metadata/19/thumb/11",
                Media = new[] { new { audioCodec = "pcm", Part = new[] { new { id = 17, key = PartKey,
                    size = Sound.Length + (single && Issue == "wrong-size" ? 1 : 0), container = "wav" } } } } };
        object PlaylistRow(bool smart = false, bool readOnly = false) =>
            new { type = "playlist", playlistType = "audio", smart, readOnly, title = "Test list", leafCount = 3,
                ratingKey = smart ? 91 : readOnly ? 92 : 90, updatedAt = Issue == "revision" && RevisionReads >= 2 ? 2 : 1 };
        switch (path)
        {
            case "/playlists":
                Ensure(request.Method == HttpMethod.Get && url.Query == "?playlistType=audio&type=15");
                return Box(new { size = 3, Metadata = new[] { PlaylistRow(), PlaylistRow(true), PlaylistRow(false, true) } });
            case "/playlists/90":
                Ensure(request.Method == HttpMethod.Get);
                ++RevisionReads;
                return Box(new { size = 1, Metadata = new[] { PlaylistRow() } });
            case "/playlists/90/items":
                Ensure(request.Method == HttpMethod.Get);
                ++PlaylistReads;
                var order = Issue == "reorder" && PlaylistReads > 1 ? new[] { 1, 0, 2 } : [0, 1, 2];
                return Box(new { size = 3, Metadata = order.Select(n => new
                    { type = "track", librarySectionID = Issue == "other-library" ? 4 : 9, ratingKey = n == 1 ? 15 : 14,
                      playlistItemID = Issue == "duplicate-occurrence" ? 77 : 77 + n }).ToArray() });
            case "/library/sections":
                ++Sections;
                if (Issue == "redirect") return Json(new { }, 302);
                if (Issue == "denied") return Json(new { }, 403);
                if (SectionPage != null) return Box(SectionPage(int.Parse(Header("X-Plex-Container-Start")!)));
                return Box(new { size = 2, Directory = new[]
                    { new { type = "artist", key = "9", title = "Music" }, new { type = "movie", key = "8", title = "Movies" } } });
            case "/library/sections/9/all":
                Ensure(url.Query == "?type=10");
                int offset = int.Parse(Header("X-Plex-Container-Start")!);
                Ensure(offset >= 0 && Header("X-Plex-Container-Size") == "250");
                if (TrackPage != null) return Box(TrackPage(offset, TrackItem(offset == 0 ? "14" : "15", false)));
                Ensure(offset is 0 or 1);
                if (Issue == "empty") return Box(new { size = 0, totalSize = 0 });
                return Box(new { size = 1, offset, totalSize = Issue == "changed" && offset > 0 ? 4 : 2,
                    Metadata = new[] { TrackItem(offset == 0 || Issue == "repeated" ? "14" : "15", false) } });
            case "/library/metadata/14":
                return Box(new { librarySectionID = Issue == "bad-parent" ? 2 : 9,
                    Metadata = new[] { TrackItem(Issue == "wrong-key" ? "16" : "14", true) } });
            case "/library/metadata/19/thumb/11":
                ++Images;
                if (Issue == "song-denied") return Json(new { }, 403);
                if (Issue == "outage") return Json(new { }, 503);
                return Reply(200, [0xff,0xd8,0xff,0xd9], "image/jpeg");
            case "/music/:/transcode/universal/decision":
                ++Decisions;
                Ensure(Header("X-Plex-Client-Profile-Name") == "Generic" &&
                    url.Query.Contains("directPlay=1&directStream=0&directStreamAudio=0") &&
                    url.Query.Contains("transcodeSessionId=" + Header("X-Plex-Session-Identifier")));
                return Box(new { generalDecisionCode = Issue == "transcode" ? 2000 : 1000,
                    Metadata = new[] { new { Media = new[] { new { Part = new[]
                        { new { id = Issue == "wrong-part" ? 18 : 17, decision = Decision } } } } } } });
            case "/library/parts/17/1234/file.wav":
                ++Ranges;
                Ensure(url.Query == "" && Header("X-Plex-Session-Identifier") != null);
                if (headers.IfMatch.Count > 0)
                {
                    Ensure(headers.IfMatch.Single().Tag == "\"v1\"" && headers.IfRange?.EntityTag?.Tag == "\"v1\"");
                    ++ConditionalRanges;
                }
                if (Issue == "precondition") return Json(new { }, 412);
                var range = headers.Range!.Ranges.Single();
                long start = range.From!.Value, end = range.To!.Value;
                var block = Sound[(int)start..((int)end + 1)];
                if (Issue == "truncated") block = block[..^1];
                var reply = Reply(Issue == "full" ? 200 : 206, block, "audio/wav");
                if (Issue != "missing-tag") reply.Headers.ETag = new EntityTagHeaderValue(Issue == "changed-tag" ? "\"v2\"" : "\"v1\"", Issue == "weak-tag");
                if (Issue == "multiple-tags") reply.Headers.TryAddWithoutValidation("ETag", "\"v2\"");
                reply.Content.Headers.ContentRange = new ContentRangeHeaderValue(start, end, Sound.Length + (Issue == "length" ? 1 : 0));
                if (Issue == "encoded") reply.Content.Headers.ContentEncoding.Add("gzip");
                return reply;
        }
        throw new InvalidOperationException();
    }
}
