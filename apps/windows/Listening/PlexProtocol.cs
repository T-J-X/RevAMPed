using System.Globalization;
using System.Net;
using System.Net.Http.Headers;
using System.Security.Cryptography;
using System.Text;
using System.Text.Json;
using System.Text.RegularExpressions;

namespace RevAMPed;

internal enum PlexFault
{
    Storage, Recovery, Signer, Browser, Expired, Account, HomeLocked, PersonChanged, Denied, ServerRejected,
    GrantLost, GrantUnverified, EntityChanged, StrongTagRequired, Unsafe, Identity, Incompatible, CatalogueChanged, Unsupported, Unavailable, RateLimit,
    Directory, HomePin, HomeUnsupported, HomeRejected, HomeVerification, HomeMismatch, ProfileRequired
}

// The public error surface is finite and never wraps a transport exception.
internal sealed class PlexException(PlexFault fault) : Exception(fault switch
{
    PlexFault.Recovery => "The saved account change couldn’t be undone safely. Access is locked. Check protected storage or disconnect Plex.",
    PlexFault.Storage => "Windows couldn’t open or save protected Plex data. Check your Windows account and free space.",
    PlexFault.Signer => "The signing component couldn’t load. Check the app files and the x64 Visual C++ runtime. Local music is still available.",
    PlexFault.Browser => "The browser couldn’t open. Check your default browser and try again.",
    PlexFault.Expired => "The sign-in window expired. Start a new sign-in.",
    PlexFault.Account => "Plex needs fresh authorization. Reconnect in Connected Services.",
    PlexFault.HomeLocked => "Plex Home is locked. Choose a profile again in Connected Services.",
    PlexFault.ProfileRequired => "Choose a profile from the current Plex Home list.",
    PlexFault.Directory => "Plex Home profiles couldn’t be loaded. Your account is saved. Check your connection and reload.",
    PlexFault.HomePin => "Enter exactly four digits from 0 to 9 for this profile.",
    PlexFault.HomeUnsupported => "This connection doesn’t support Plex Home selection. Your account remains saved.",
    PlexFault.HomeRejected => "Plex didn’t accept this profile selection. Choose the profile again or reconnect.",
    PlexFault.HomeVerification => "Plex couldn’t verify this profile. It’s still locked. Check the connection and try again.",
    PlexFault.HomeMismatch => "Plex returned a different identity. Reload the profile list before trying again.",
    PlexFault.PersonChanged => "The verified person changed. Disconnect before selecting another account.",
    PlexFault.Denied => "Access to this music was denied. Check sharing permissions or choose another library.",
    PlexFault.ServerRejected => "The server rejected access. Your Plex account is still saved. Check sharing permissions.",
    PlexFault.GrantLost => "Access to this music server was removed. The connected library is now closed.",
    PlexFault.GrantUnverified => "Plex didn’t confirm ownership for this server’s shared credential. Choose a different server.",
    PlexFault.EntityChanged => "This recording changed during playback. Reopen the library before trying again.",
    PlexFault.StrongTagRequired => "This server doesn’t identify the recording version securely. Direct playback is unavailable.",
    PlexFault.Identity => "The server identity didn’t match. Check the server or select a different one.",
    PlexFault.Unsafe => "A secure connection couldn’t be verified. Check the server’s HTTPS settings.",
    PlexFault.Incompatible => "Plex returned unexpected data. No partial library was opened.",
    PlexFault.CatalogueChanged => "The collection changed while it was loading. Reload the library.",
    PlexFault.Unsupported => "This item isn’t available for direct playback in this format.",
    PlexFault.RateLimit => "Plex is busy. Wait a moment before trying again.",
    _ => "Plex couldn’t be reached. Check your connection and try again."
})
{
    internal PlexFault Fault { get; } = fault;
}

internal static class Wire
{
    internal static PlexException Invalid() => new(PlexFault.Incompatible);

    internal static JsonElement Parse(ReadOnlySpan<byte> bytes)
    {
        try
        {
            return JsonElement.Parse(bytes, new JsonDocumentOptions { MaxDepth = 30, AllowDuplicateProperties = false });
        }
        catch (JsonException) { throw Invalid(); }
    }

    internal static JsonElement Field(this JsonElement row, string key)
    {
        if (row.ValueKind != JsonValueKind.Object) throw Invalid();
        return row.TryGetProperty(key, out var value) ? value : default;
    }

    internal static string? Optional(this JsonElement row, string key, int maximum = 512)
    {
        var field = row.Field(key);
        string? value = field.ValueKind switch
        {
            JsonValueKind.String => field.GetString(),
            JsonValueKind.Number when field.TryGetInt64(out var number) => number.ToString(CultureInfo.InvariantCulture),
            JsonValueKind.Undefined or JsonValueKind.Null => null,
            _ => throw Invalid()
        };
        if (value != null && (value.Length > maximum || value.Any(char.IsControl))) throw Invalid();
        return string.IsNullOrWhiteSpace(value) ? null : value;
    }

    internal static string Text(this JsonElement row, string key, int maximum = 512) =>
        row.Optional(key, maximum) ?? throw Invalid();

    internal static string NumberID(this JsonElement row, string key)
    {
        var value = row.Text(key, 19);
        return IsID(value) ? value : throw Invalid();
    }

    internal static bool IsID(string id) => Regex.IsMatch(id, @"\A[1-9][0-9]{0,18}\z");
    internal static string Secret(this JsonElement row, string key)
    {
        if (row.Field(key).ValueKind != JsonValueKind.String) throw Invalid();
        var value = row.Text(key, 16384);
        return IsSecret(value) ? value : throw Invalid();
    }

    internal static bool IsSecret(string value) =>
        value.Length is > 0 and <= 16384 && value.All(c => c is >= '!' and <= '~');

    internal static long? Integer(this JsonElement row, string key)
    {
        var value = row.Optional(key, 20);
        if (value == null) return null;
        return long.TryParse(value, NumberStyles.None, CultureInfo.InvariantCulture, out var n) ? n : throw Invalid();
    }

    internal static bool? Flag(this JsonElement row, string key)
    {
        var field = row.Field(key);
        return field.ValueKind switch
        {
            JsonValueKind.True => true,
            JsonValueKind.False => false,
            JsonValueKind.Undefined or JsonValueKind.Null => null,
            _ => row.Optional(key) switch
            {
                "1" or "true" => true, "0" or "false" => false, _ => throw Invalid()
            }
        };
    }

    internal static JsonElement[] Items(this JsonElement row, string key, bool optional = false)
    {
        var field = row.Field(key);
        if (optional && field.ValueKind is JsonValueKind.Undefined or JsonValueKind.Null) return [];
        return field.ArrayItems();
    }

    internal static JsonElement[] ArrayItems(this JsonElement field)
    {
        if (field.ValueKind != JsonValueKind.Array) throw Invalid();
        var items = field.EnumerateArray().ToArray();
        if (items.Any(x => x.ValueKind != JsonValueKind.Object)) throw Invalid();
        return items;
    }

    internal static Uri? Origin(string raw)
    {
        // Refuse paths (even if Uri normalization could make one disappear),
        // fragments, userinfo and Plex account origins presented as a server.
        if (!Regex.IsMatch(raw, @"\Ahttps://[a-zA-Z0-9.\-:\[\]]+/?\z") ||
            !Uri.TryCreate(raw, UriKind.Absolute, out var origin) || origin.Scheme != "https" ||
            origin.Port is < 1 or > 65535 || origin.HostNameType is not (UriHostNameType.Dns or UriHostNameType.IPv4 or UriHostNameType.IPv6)
            || origin.IsLoopback || origin.Host.EndsWith('.') || origin.Host == "plex.tv"
            || origin.Host.EndsWith(".plex.tv", StringComparison.Ordinal)) return null;
        return origin;
    }

    internal static Uri At(Uri origin, string path)
    {
        if (!path.StartsWith('/') || path.StartsWith("//", StringComparison.Ordinal) || path.Contains('#') ||
            path.Contains('\\') || path.Any(char.IsControl) || !Uri.TryCreate(origin, path, out var url) ||
            url.GetLeftPart(UriPartial.Authority) != origin.GetLeftPart(UriPartial.Authority) ||
            url.PathAndQuery != path) throw new PlexException(PlexFault.Unsafe);
        return url;
    }
}

// One validator per stream. A server must supply a single, unambiguous,
// strong ETag on every 206. Never let a range silently switch entities.
internal sealed class StreamEntity
{
    private EntityTagHeaderValue? tag;
    private volatile string? fingerprint;
    internal string? Fingerprint => fingerprint;
    internal long Resume(long previousMs, string? previousFingerprint) =>
        previousMs > 0 && previousFingerprint != null && previousFingerprint == fingerprint ? previousMs : 0;
    internal void Condition(HttpRequestHeaders headers)
    {
        if (tag == null) return;
        headers.IfMatch.Add(tag);
        headers.IfRange = new RangeConditionHeaderValue(tag);
    }

    internal void Verify(HttpResponseHeaders headers)
    {
        var fields = headers.TryGetValues("ETag", out var values) ? values.ToArray() : [];
        if (fields.Length != 1 || fields[0].Length is < 3 or > 256 ||
            !EntityTagHeaderValue.TryParse(fields[0], out var strong) || strong.IsWeak ||
            strong.Tag == "*" || !Wire.IsSecret(strong.Tag) || strong.Tag[1..^1].Contains('"'))
            throw new PlexException(PlexFault.StrongTagRequired);
        if (tag != null && strong.Tag != tag.Tag) throw new PlexException(PlexFault.EntityChanged);
        if (tag != null) return;
        tag = strong;
        // Never serialize or log a server header. Only a purpose-bound digest
        // can accompany the exact part identifier in the protected checkpoint.
        fingerprint = Convert.ToHexStringLower(System.Security.Cryptography.SHA256.HashData(
            Encoding.ASCII.GetBytes("RevAMPed.Resume.v1/" + strong.Tag)));
    }
}

// One instance per server entry returned by one discovery. Shared by its
// metadata and media readers, never by a later discovery, even for equal
// credential bytes. This request-local marker contains no token or identity.
internal sealed class GrantFence
{
    private static readonly HttpRequestOptionsKey<GrantFence> Key = new("RevAMPed.GrantFence");
    private int rejected;
    internal bool Rejected => Volatile.Read(ref rejected) != 0;
    internal void Reject() => Interlocked.Exchange(ref rejected, 1);
    internal void RequireLive()
    {
        if (Rejected) throw new PlexException(PlexFault.ServerRejected);
    }
    internal void Attach(HttpRequestMessage message) => message.Options.Set(Key, this);
    internal static GrantFence? For(HttpRequestMessage message) =>
        message.Options.TryGetValue(Key, out var value) ? value : null;
}

internal sealed class PlexPipe : IDisposable
{
    private readonly HttpMessageInvoker http;
    internal PlexPipe(HttpMessageHandler? injected = null)
    {
        http = new(injected ?? new SocketsHttpHandler
        {
            AllowAutoRedirect = false,
            UseCookies = false,
            Credentials = null,
            UseProxy = false,
            AutomaticDecompression = DecompressionMethods.None,
            ActivityHeadersPropagator = null,
            MaxConnectionsPerServer = 3,
            MaxResponseHeadersLength = 32,
            ConnectTimeout = TimeSpan.FromSeconds(7),
            PooledConnectionLifetime = TimeSpan.FromMinutes(2)
        });
    }

    // Use a single bounded block for an exact 206 transfer. A provider stream
    // can short-read, stall, or declare a false length. Do not expose partial
    // bytes to the native adapter or leave a second staging copy behind.
    private static async Task<byte[]> ReadRange(HttpContent content, int length, GrantFence fence, CancellationToken ct)
    {
        if (length is < 1 or > PlexReadStream.Block) throw Wire.Invalid();
        var block = new byte[length];
        var extra = new byte[1];
        try
        {
            await using var body = await content.ReadAsStreamAsync(ct).ConfigureAwait(false);
            int offset = 0;
            while (offset < length)
            {
                ct.ThrowIfCancellationRequested();
                fence.RequireLive();
                int count = Math.Min(length - offset, 32768);
                int n = await body.ReadAsync(block.AsMemory(offset, count), ct).ConfigureAwait(false);
                if (n <= 0 || n > count) throw Wire.Invalid();
                offset += n;
            }
            ct.ThrowIfCancellationRequested();
            fence.RequireLive();
            if (await body.ReadAsync(extra.AsMemory(), ct).ConfigureAwait(false) != 0) throw Wire.Invalid();
            ct.ThrowIfCancellationRequested();
            fence.RequireLive();
            return block;
        }
        catch
        {
            CryptographicOperations.ZeroMemory(block);
            throw;
        }
        finally { CryptographicOperations.ZeroMemory(extra); }
    }

    internal async Task<byte[]> Send(HttpRequestMessage request, int maximum, bool account,
        CancellationToken caller, (long First, long Last, long Size)? range = null, bool image = false,
        Action<HttpResponseHeaders>? pageHeaders = null, StreamEntity? entity = null,
        Action<bool>? homeResponse = null, Action? personRejected = null)
    {
        using var timeout = CancellationTokenSource.CreateLinkedTokenSource(caller);
        timeout.CancelAfter(TimeSpan.FromSeconds(maximum == 131072 ? 9 : 24));
        var token = timeout.Token;
        try
        {
            token.ThrowIfCancellationRequested();
            var original = request.RequestUri;
            if (original == null || original.Scheme != "https" || original.UserInfo != "" || original.Fragment != "")
                throw new PlexException(PlexFault.Unsafe);
            request.Headers.AcceptEncoding.Add(new("identity"));
            request.Headers.CacheControl = new() { NoStore = true, NoCache = true };
            if (range is { } wanted)
            {
                request.Headers.Range = new(wanted.First, wanted.Last);
                (entity ?? throw Wire.Invalid()).Condition(request.Headers);
            }
            var grant = GrantFence.For(request);
            if (!account && request.Headers.Contains("X-Plex-Token") && grant == null)
                throw new PlexException(PlexFault.Unsafe);
            grant?.RequireLive();
            using var response = await http.SendAsync(request, token).ConfigureAwait(false);
            int status = (int)response.StatusCode;
            // The server has already rejected this discovery. Preserve that fact
            // even if the caller also cancelled while headers were in flight.
            if (!account && status is 401 or 498) grant?.Reject();
            if (account && status is 401 or 403 or 498) personRejected?.Invoke();
            token.ThrowIfCancellationRequested();
            if (response.RequestMessage?.RequestUri?.AbsoluteUri != original.AbsoluteUri || status is >= 300 and <= 399)
                throw new PlexException(PlexFault.Unsafe);
            if (homeResponse != null)
            {
                if (status is 404 or 405 or 415 or 501) throw new PlexException(PlexFault.HomeUnsupported);
                if (request.Method == HttpMethod.Post && status is 400 or 401 or 403 or 422 or 498)
                    throw new PlexException(PlexFault.HomeRejected);
            }
            if (status is 401 or 498 || (account && status == 403))
                throw new PlexException(account ? PlexFault.Account : PlexFault.ServerRejected);
            if (status == 403) throw new PlexException(PlexFault.Denied);
            grant?.RequireLive();
            if (range != null && status is 412 or 416) throw new PlexException(PlexFault.EntityChanged);
            if (status == 429) throw new PlexException(PlexFault.RateLimit);
            if (status >= 500) throw new PlexException(PlexFault.Unavailable);
            pageHeaders?.Invoke(response.Headers);
            var headers = response.Content.Headers;
            if (headers.ContentEncoding.Any(x => !x.Equals("identity", StringComparison.OrdinalIgnoreCase)) ||
                headers.ContentLength > maximum) throw Wire.Invalid();
            var mediaType = headers.ContentType?.MediaType?.ToLowerInvariant();
            if (range is { } part)
            {
                var stamp = headers.ContentRange;
                if (status != 206 || stamp == null || stamp.Unit != "bytes" || stamp.From != part.First ||
                    stamp.To != part.Last || stamp.Length != part.Size || headers.ContentLength != maximum ||
                    (mediaType != "application/octet-stream" && mediaType?.StartsWith("audio/", StringComparison.Ordinal) != true))
                    throw new PlexException(PlexFault.Unsupported);
                entity!.Verify(response.Headers);
                return await ReadRange(response.Content, maximum, grant ?? throw Wire.Invalid(), token).ConfigureAwait(false);
            }
            if (!(status == 200 || (account && request.Method == HttpMethod.Post && status == 201))) throw Wire.Invalid();
            if (homeResponse != null)
            {
                if (!account || original.Host != "plex.tv" || mediaType is not ("application/xml" or "text/xml" or "application/json"))
                    throw Wire.Invalid();
                homeResponse(mediaType != "application/json");
            }
            else if (image ? mediaType is not ("image/jpeg" or "image/png") : mediaType != "application/json")
                throw Wire.Invalid();
            await using var stream = await response.Content.ReadAsStreamAsync(token).ConfigureAwait(false);
            using MemoryStream buffer = new();
            var bytes = new byte[Math.Min(maximum + 1, 32768)];
            try
            {
                while (true)
                {
                    int available = Math.Min(maximum - (int)buffer.Length + 1, bytes.Length);
                    int n = await stream.ReadAsync(bytes.AsMemory(0, available), token).ConfigureAwait(false);
                    if (n == 0) break;
                    if (buffer.Length + n > maximum) throw Wire.Invalid();
                    buffer.Write(bytes, 0, n);
                }
                token.ThrowIfCancellationRequested();
                grant?.RequireLive();
                if (buffer.Length == 0 || (headers.ContentLength is { } length && length != buffer.Length)) throw Wire.Invalid();
                return buffer.ToArray();
            }
            finally
            {
                CryptographicOperations.ZeroMemory(bytes);
                CryptographicOperations.ZeroMemory(buffer.GetBuffer().AsSpan(0, (int)buffer.Length));
            }
        }
        catch (OperationCanceledException) when (caller.IsCancellationRequested) { throw new OperationCanceledException(caller); }
        catch (PlexException) { throw; }
        catch (Exception) { throw new PlexException(PlexFault.Unavailable); }
    }

    public void Dispose() => http.Dispose();
}
