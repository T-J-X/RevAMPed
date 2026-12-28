using System.Net.Http.Headers;
using System.Security.Cryptography;
using System.Text;
using System.Text.Json;
using System.Text.RegularExpressions;

namespace RevAMPed;

internal sealed record ServiceChoice(string ID, string Name);
internal sealed record ConnectedCatalog(string Scope, Track[] Tracks)
{
    internal bool ProfileScoped { get; init; }
}

internal sealed partial class PlexSession
{
    private sealed record Candidate(Uri Origin, bool Local, bool Relay);
    private sealed class Server(string name, string token, Candidate[] candidates, bool admitted)
    {
        internal string Name { get; } = name;
        internal bool Admitted { get; } = admitted;
        internal GrantFence Fence { get; } = new();
        internal string Token { get { Fence.RequireLive(); return token; } }
        internal Candidate[] Candidates { get; } = candidates;
    }
    private sealed class Grant(string machine, Candidate target, Server server)
    {
        internal Guid ID { get; } = Guid.NewGuid();
        internal GrantFence Fence => server.Fence;
        internal bool Rejected => Fence.Rejected;
        internal string Machine { get; } = machine;
        internal Candidate Target { get; } = target;
        internal string Token => server.Token;
    }
    private sealed record Section(string Name, string? Uuid);
    private sealed record Recording(string Key, Part? Original, string? Artwork);
    private Dictionary<string, Server> servers = [];
    // Displayed choices contain no authority. A credential rotation may erase
    // the private grant list while the same user-selected server remains valid.
    private HashSet<string> presentedServers = [];
    private Dictionary<string, Section> sections = [];
    private Dictionary<string, Recording> music = [];
    private volatile Grant? active;
    private string? machine, library;
    private const int PageSize = 250;

    internal Task<ServiceChoice[]> Servers(CancellationToken caller) =>
        Run(async ct =>
        {
            if (NeedsProfile) throw new PlexException(PlexFault.ProfileRequired);
            if (verifiedPerson == null || library != null) throw Wire.Invalid();
            await Resources(ct);
            machine = null;
            sections.Clear();
            presentedServers = servers.Keys.ToHashSet();
            return servers.Select(x => new ServiceChoice(x.Key, x.Value.Name)).ToArray();
        }, caller);

    private async Task Resources(CancellationToken ct)
    {
        await EnsurePerson(ct);
        Uri url = new(Clients, "/api/v2/resources?includeHttps=1&includeRelay=1&includeIPv6=1");
        var root = await DiscoverForPerson(url, ct);

        var found = new Dictionary<string, Server>();
        var ambiguous = new HashSet<string>();
        if (root.ValueKind != JsonValueKind.Array) throw Wire.Invalid();
        foreach (var row in root.EnumerateArray())
        {
            if (row.ValueKind != JsonValueKind.Object) continue;
            try
            {
                if (row.Optional("provides")?.Split(',', StringSplitOptions.TrimEntries).Contains("server") != true)
                    continue;
                string id = row.Text("clientIdentifier", 128);
                if (!Regex.IsMatch(id, @"\A[A-Za-z0-9_-]+\z") || ambiguous.Contains(id)) continue;
                if (found.Remove(id)) { ambiguous.Add(id); continue; }
                if (row.Optional("accessToken", 16384) == null) continue;
                // Discovery provenance is authoritative. An explicit owned grant
                // may have equal bytes, but an omitted grant is never filled in.
                string token = row.Secret("accessToken");
                bool admitted = profile is { } person
                    ? token != device.Token && (token != person.Token || row.Flag("owned") == true)
                    : token != device.Token || row.Flag("owned") == true;
                var candidates = new List<Candidate>();
                var connections = row.Field("connections");
                if (connections.ValueKind != JsonValueKind.Array) continue;
                foreach (var connection in connections.EnumerateArray().Take(24))
                {
                    if (connection.ValueKind != JsonValueKind.Object) continue;
                    try
                    {
                        var origin = Wire.Origin(connection.Text("uri", 2048));
                        if (origin == null || (connection.Optional("protocol") is string scheme && scheme != "https")) continue;
                        candidates.Add(new(origin, connection.Flag("local") == true, connection.Flag("relay") == true));
                    }
                    catch (PlexException) { /* A malformed alternate cannot poison other candidates. */ }
                }
                string name = row.Optional("name") ?? "Plex server";
                found.Add(id, new(admitted ? name : name + " · Ownership unverified", token,
                    candidates.OrderBy(x => x.Relay ? 2 : x.Local ? 0 : 1).DistinctBy(x => x.Origin).ToArray(), admitted));
            }
            catch (PlexException) { /* Isolate unsupported resources. */ }
        }
        if (library != null && machine != null &&
            (!found.TryGetValue(machine, out var selected) || !selected.Admitted))
            throw new PlexException(PlexFault.GrantLost);
        ct.ThrowIfCancellationRequested();
        servers = found;
        active = null;
    }

    private async Task<Grant> VerifyServer(string id, CancellationToken ct)
    {
        if (!servers.TryGetValue(id, out var server)) throw new PlexException(PlexFault.Denied);
        if (!server.Admitted) throw new PlexException(PlexFault.GrantUnverified);
        server.Fence.RequireLive();
        PlexFault fault = PlexFault.Unsafe;
        foreach (var candidate in server.Candidates)
        {
            ct.ThrowIfCancellationRequested();
            try
            {
                using var identity = Request(Wire.At(candidate.Origin, "/identity"), null);
                var container = Wire.Parse(await pipe.Send(identity, 131072, false, ct)).Field("MediaContainer");
                if (container.Text("machineIdentifier") != id) { fault = PlexFault.Identity; continue; }
                server.Fence.RequireLive();
                return new Grant(id, candidate, server);
            }
            catch (PlexException ex) { fault = ex.Fault; }
        }
        throw new PlexException(fault);
    }

    private async Task<T> Authorized<T>(string id, Func<Grant, Task<T>> operation, CancellationToken ct, bool retry = true)
    {
        await EnsurePerson(ct);
        // A rejection belongs to the discovery, not just to the active
        // connection. This test survives a cancelled or failed Resources call.
        bool previouslyRejected = servers.TryGetValue(id, out var offered) && offered.Fence.Rejected;
        if (servers.Count == 0 || previouslyRejected) await Resources(ct);
        for (int attempt = 0; ; ++attempt)
        {
            if (active == null || active.Machine != id) active = await VerifyServer(id, ct);
            var grant = active;
            try
            {
                grant.Fence.RequireLive();
                var result = await operation(grant);
                grant.Fence.RequireLive();
                return result;
            }
            catch (PlexException ex) when (ex.Fault == PlexFault.ServerRejected)
            {
                grant.Fence.Reject();
                if (ReferenceEquals(grant, active)) active = null;
                // One automatic rediscovery at most. A new caller may retry
                // later, but must obtain an independently returned grant.
                if (!retry || previouslyRejected || attempt != 0) throw;
                await Resources(ct);
            }
            catch (PlexException ex) when (ex.Fault is PlexFault.Account
                or PlexFault.Identity or PlexFault.Unsafe or PlexFault.GrantLost)
            {
                // Keep item-level 403 and temporary artwork failures scoped.
                if (ReferenceEquals(grant, active)) active = null;
                throw;
            }
        }
    }

    private HttpRequestMessage On(Grant grant, string path, string accepts = "application/json")
    {
        if (grant.Rejected) throw new PlexException(PlexFault.ServerRejected);
        if (!ReferenceEquals(grant, active) || !HasAuthority)
            throw new PlexException(PlexFault.Denied);
        var request = Request(Wire.At(grant.Target.Origin, path), grant.Token, accepts);
        grant.Fence.Attach(request);
        return request;
    }

    private async Task<JsonElement> Container(HttpRequestMessage request, CancellationToken ct,
        Action<HttpResponseHeaders>? pageHeaders = null)
    {
        var root = Wire.Parse(await pipe.Send(request, 8 * 1024 * 1024, false, ct, pageHeaders: pageHeaders));
        return root.Field("MediaContainer");
    }

    private async Task Pages(Grant grant, string path, string key, Action<JsonElement, JsonElement> admit,
        CancellationToken ct, string? trackSection = null, Action<JsonElement>? validateContainer = null)
    {
        int offset = 0;
        long? total = null;
        static long? Header(HttpResponseHeaders headers, string value)
        {
            if (!headers.TryGetValues(value, out var raw)) return null;
            return long.TryParse(raw.Single(), out var n) && n >= 0 ? n : throw Wire.Invalid();
        }
        static PlexException Changed() => new(PlexFault.CatalogueChanged);
        for (int page = 0; page < 401; ++page)
        {
            using var request = On(grant, path);
            request.Headers.Add("X-Plex-Container-Start", offset.ToString(System.Globalization.CultureInfo.InvariantCulture));
            request.Headers.Add("X-Plex-Container-Size", "250");
            long? start = null, expected = null;
            var container = await Container(request, ct, headers =>
            {
                start = Header(headers, "X-Plex-Container-Start");
                expected = Header(headers, "X-Plex-Container-Total-Size");
            });
            validateContainer?.Invoke(container);
            var rows = container.Items(key, container.Integer("size") == 0);
            // Empty track pages skip the row callback, including the scope check.
            if (trackSection != null && rows.Length == 0) CheckSectionSource(container, trackSection);
            var bodyStart = container.Integer("offset");
            var bodyExpected = container.Integer("totalSize");
            if ((start != null && bodyStart != null && start != bodyStart) ||
                (expected != null && bodyExpected != null && expected != bodyExpected)) throw Changed();
            start ??= bodyStart;
            expected ??= bodyExpected;
            int next = offset + rows.Length;
            bool unmarked = start == null && expected == null;
            bool emptyProof = trackSection != null && unmarked && total == null && rows.Length == 0;
            // A server can cap tracks below the requested page size. Require an
            // offset on every later nonempty reply and keep any declared total stable.
            if ((!emptyProof && (start ?? 0) != offset) ||
                (page > 0 && (trackSection == null || total != null) && expected != total) ||
                (container.Integer("size") is long count && count != rows.Length) ||
                expected < next || expected > 100000 || next > 100000 ||
                (rows.Length == 0 && expected > next) ||
                (trackSection != null ? rows.Length > PageSize : unmarked && rows.Length >= PageSize)) throw Changed();
            total = expected;
            foreach (var item in rows) { ct.ThrowIfCancellationRequested(); admit(item, container); }
            if (rows.Length == 0 || next == total || (trackSection == null && unmarked)) return;
            offset = next;
        }
        throw Changed();
    }

    internal Task<ServiceChoice[]> Libraries(string serverID, CancellationToken caller) =>
        Run(async ct =>
        {
            if (library != null || !presentedServers.Contains(serverID)) throw new PlexException(PlexFault.Denied);
            var result = await Authorized(serverID, async grant =>
            {
                // The selected machine changes only after the whole directory succeeds.
                void CheckServer(JsonElement node)
                {
                    if (!Matches(node, "machineIdentifier", grant.Machine)) throw new PlexException(PlexFault.Denied);
                }
                var loaded = new Dictionary<string, Section>();
                await Pages(grant, "/library/sections", "Directory", (row, _) =>
                {
                    CheckServer(row);
                    if (row.Optional("type") != "artist") return;
                    if (!loaded.TryAdd(row.NumberID("key"), new(row.Text("title"), row.Optional("uuid"))))
                        throw Wire.Invalid();
                }, ct, validateContainer: CheckServer);
                return loaded;
            }, ct);
            ct.ThrowIfCancellationRequested();
            sections = result;
            machine = serverID;
            return sections.Select(x => new ServiceChoice(x.Key, x.Value.Name)).ToArray();
        }, caller);

    internal Task<ConnectedCatalog> OpenLibrary(string sectionID, CancellationToken caller) =>
        Run(async ct =>
        {
            if (machine == null || library != null || !sections.TryGetValue(sectionID, out var section))
                throw new PlexException(PlexFault.Denied);
            // Home curation can only be restored through another verified
            // selection, even if the authorizing account is also a member.
            var identity = new[] { profile == null ? "plex-v1" : "plex-home-v1",
                device.Account, verifiedPerson, machine, sectionID, section.Uuid };
            var scope = Convert.ToHexStringLower(SHA256.HashData(JsonSerializer.SerializeToUtf8Bytes(identity)));
            string prefix = "plex-" + scope + "-";
            var result = await Authorized(machine, async grant =>
            {
                var admitted = new Dictionary<string, Recording>();
                var tracks = new List<Track>();
                await Pages(grant, "/library/sections/" + sectionID + "/all?type=10", "Metadata", (row, page) =>
                {
                    string key = row.NumberID("ratingKey");
                    CheckSection(row, page, sectionID, fresh: false);
                    if (row.Text("type") != "track") throw Wire.Invalid();
                    string? Related(string name) => row.Optional(name) is { } id && Wire.IsID(id) ? prefix + id : null;
                    string? album = Related("parentRatingKey"), artist = Related("grandparentRatingKey");
                    long? ms = row.Integer("duration");
                    int? Number(string name) => row.Integer(name) is long n && n is > 0 and <= 9999 ? (int)n : null;
                    var genres = row.Items("Genre", true).Select(g => g.Optional("tag"))
                        .OfType<string>().Take(64).Distinct().ToArray();
                    var title = row.Optional("title");
                    var part = ReadPart(page, row, sectionID, key, out var tags);
                    string? thumb = row.Optional("thumb", 2048) ?? row.Optional("parentThumb", 2048);
                    if (thumb != null)
                    {
                        var match = Regex.Match(thumb, @"\A/library/metadata/([1-9][0-9]{0,18})/thumb/[0-9]{1,20}\z");
                        if (!match.Success || (match.Groups[1].Value != key && prefix + match.Groups[1].Value != album))
                            thumb = null;
                    }
                    var id = prefix + key;
                    if (!admitted.TryAdd(id, new(key, part, thumb))) throw new PlexException(PlexFault.CatalogueChanged);
                    var tint = SHA256.HashData(Encoding.UTF8.GetBytes(album ?? id))[0] % 3;
                    var p = Prism.Tokens;
                    string[] art = tint switch { 0 => [p.Azure, p.Orchid, p.Ink], 1 => [p.Orchid, p.Amber, p.Ink],
                        _ => [p.Glacier, p.Azure, p.Ink] };
                    tracks.Add(new(id, title ?? "Untitled track",
                        row.Optional("originalTitle") ?? row.Optional("grandparentTitle"), row.Optional("parentTitle"),
                        artist, album, genres.FirstOrDefault(), Number("year"), null, ms is > 0 and <= 604800000 ? ms : null,
                        art, part?.Extension ?? "", Bytes: part?.Size ?? 0, Format: part?.Format,
                        Number: Number("index"), Disc: Number("parentIndex"))
                    {
                        TitleFromTag = title != null, Codec = tags.Codec, Container = tags.Container,
                        Quality = tags.Quality, Advisory = PlexTags.Advisory(row), ProviderHalfStars = PlexTags.Rating(row),
                        SourceInspected = true,
                        AdditionalGenres = genres.Length > 1 ? genres[1..] : null,
                        Rendition = part == null ? null : RenditionID(id, part)
                    });
                }, ct, trackSection: sectionID);
                return (admitted, tracks);
            }, ct);
            ct.ThrowIfCancellationRequested();
            music = result.admitted;
            library = sectionID;
            return new ConnectedCatalog(scope, result.tracks.ToArray()) { ProfileScoped = profile != null };
        }, caller);

    // Keep existing resume data valid when a server omits the version. A
    // different known version only invalidates the old playback position.
    private static string RenditionID(string recording, Part part)
    {
        var identity = part.MediaID == null
            ? JsonSerializer.SerializeToUtf8Bytes(new { recording, part.ID, part.Path, part.Size })
            : JsonSerializer.SerializeToUtf8Bytes(new { recording, part.ID, part.Path, part.Size, part.MediaID });
        return Convert.ToHexStringLower(SHA256.HashData(identity));
    }

    private static void CheckSection(JsonElement item, JsonElement container, string section, bool fresh)
    {
        var a = item.Optional("librarySectionID");
        var b = container.Optional("librarySectionID");
        // The catalogue request itself is section-scoped. The playback request is
        // not, so the response must prove a section on at least one level.
        if ((a != null && a != section) || (b != null && b != section) || (fresh && a == null && b == null))
            throw new PlexException(PlexFault.Denied);
    }
}
