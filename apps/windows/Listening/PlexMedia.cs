using System.Globalization;
using System.Text.Json;
using System.Text.RegularExpressions;

namespace RevAMPed;

internal sealed partial class PlexSession
{
    private sealed record Part(string ID, string Path, long Size, string Extension, string Mime, string Format,
        string? MediaID);
    private sealed class Admission
    {
        internal readonly Guid Session = Guid.NewGuid();
        internal Guid GrantID;
        internal DateTimeOffset Until;
        internal string? MediaID;
    }

    // PMS may omit redundant facts. Explicit null, a padded number, or an
    // uncorroborated value is not an omission. Compare the exact JSON spelling
    // of numbers so 0.0, -0 and 0e0 cannot stand in for the requested index.
    private static bool Matches(JsonElement row, string key, string? expected)
    {
        var field = row.Field(key);
        return field.ValueKind switch
        {
            JsonValueKind.Undefined => true,
            JsonValueKind.String => expected != null && field.ValueEquals(expected),
            JsonValueKind.Number => field.TryGetInt64(out _) && field.GetRawText() == expected,
            _ => false
        };
    }

    // Container size counts rows. A component's optional size describes
    // bytes. Omission on a direct-play decision is allowed, contradiction is not.
    private static bool Available(JsonElement row) =>
        (row.Field("accessible").ValueKind == JsonValueKind.Undefined || row.Flag("accessible") == true) &&
        (row.Field("exists").ValueKind == JsonValueKind.Undefined || row.Flag("exists") == true);

    private static bool SameSize(JsonElement row, long size) =>
        Matches(row, "size", size.ToString(CultureInfo.InvariantCulture));

    private static bool DirectIfSpecified(JsonElement node) => Matches(node, "decision", "directplay");

    // PMS uses 1000 for direct play and 1001 for conversion only. A matching
    // part cannot override an incompatible or malformed container decision.
    private static bool AllowsDirectPlay(JsonElement decision)
    {
        static bool Approved(JsonElement code) => code.ValueKind switch
        {
            JsonValueKind.Number => code.TryGetInt32(out int value) && value == 1000,
            JsonValueKind.String => code.ValueEquals("1000"),
            _ => false
        };
        var direct = decision.Field("directPlayDecisionCode");
        return Approved(decision.Field("generalDecisionCode")) &&
            (direct.ValueKind == JsonValueKind.Undefined || Approved(direct));
    }

    private void CheckSectionSource(JsonElement row, string section)
    {
        string? uuid = sections.GetValueOrDefault(section)?.Uuid;
        if (!Matches(row, "librarySectionID", section) ||
            (row.Field("librarySectionUUID").ValueKind != JsonValueKind.Undefined &&
                row.Text("librarySectionUUID") != uuid && uuid != null) ||
            !Matches(row, "machineIdentifier", machine))
            throw new PlexException(PlexFault.Denied);
    }

    private void CheckSource(JsonElement row, string section, string ratingKey)
    {
        CheckSectionSource(row, section);
        if (!Matches(row, "ratingKey", ratingKey)) throw new PlexException(PlexFault.Denied);
        if (!Matches(row, "mediaIndex", "0") || !Matches(row, "partIndex", "0"))
            throw new PlexException(PlexFault.Unsupported);
    }

    private Part? ReadPart(JsonElement container, JsonElement track, string section, string ratingKey,
        out (string? Codec, string? Container, SourceQuality? Quality) tags, bool fresh = false)
    {
        tags = default;
        CheckSource(container, section, ratingKey);
        CheckSource(track, section, ratingKey);
        var versions = track.Items("Media", true);
        if (versions.Length == 0) return null;
        var first = versions[0];
        var parts = first.Items("Part", true);
        if (parts.Length != 1) return null;
        var part = parts[0];
        CheckSource(first, section, ratingKey);
        CheckSource(part, section, ratingKey);
        // A fresh lookup can rule out direct play before the decision request.
        // Ignore these optional verdicts on catalogue pages and unselected versions.
        if (fresh && (!DirectIfSpecified(container) || !DirectIfSpecified(track) ||
            !DirectIfSpecified(first) || !DirectIfSpecified(part)))
            throw new PlexException(PlexFault.Unsupported);
        var audio = part.Items("Stream", true).FirstOrDefault(item => item.Integer("streamType") == 2);
        bool hasAudio = audio.ValueKind == JsonValueKind.Object;
        tags = ((hasAudio ? audio.Optional("codec") : null) ?? first.Optional("audioCodec"),
            part.Optional("container") ?? first.Optional("container"), PlexTags.Quality(audio, first));
        string? path = part.Optional("key", 2048), id = part.Optional("id");
        if (path == null || id == null || part.Integer("size") is not long size ||
            size is <= 0 or > 16L * 1024 * 1024 * 1024 || !Available(container) || !Available(track) ||
            !Available(first) || !Available(part) || !SameSize(part, size) ||
            !SameSize(first, size) || !SameSize(track, size)) return null;
        string? mediaID = first.Field("id").ValueKind == JsonValueKind.Undefined ? null : first.NumberID("id");
        var key = Regex.Match(path, @"\A/library/parts/([1-9][0-9]{0,18})/[0-9]{1,20}/[A-Za-z0-9_-]{1,200}(\.[A-Za-z0-9]{1,5})\z");
        if (!key.Success || key.Groups[1].Value != id) return null;
        var extension = key.Groups[2].Value.ToLowerInvariant();
        string? mime = extension switch
        {
            ".wav" => "audio/wav", ".flac" => "audio/flac", ".mp3" => "audio/mpeg", ".aac" => "audio/aac",
            ".m4a" => "audio/mp4", ".aif" or ".aiff" => "audio/aiff", ".ogg" or ".opus" => "audio/ogg",
            ".wma" => "audio/x-ms-wma", _ => null
        };
        if (mime == null) return null;
        var facts = new List<string>();
        if (tags.Codec != null) facts.Add(tags.Codec);
        if (tags.Container != null) facts.Add(tags.Container);
        if (tags.Quality?.Hertz is double hz) facts.Add($"{hz:N0} Hz");
        if (tags.Quality?.Bits is int bits) facts.Add($"{bits} bit");
        if (tags.Quality?.Kbps is int kbps) facts.Add($"{kbps} kbps");
        if (hasAudio && audio.Integer("channels") is long channels && channels > 0) facts.Add($"{channels} ch");
        return new(id, path, size, extension, mime, string.Join(" · ", facts), mediaID);
    }

    private async Task Admit(Grant grant, Recording track, Part original, Admission permit, CancellationToken ct)
    {
        if (library == null) throw new PlexException(PlexFault.Denied);
        string metadataPath = "/library/metadata/" + track.Key;
        using var metadataRequest = On(grant, metadataPath);
        var metadata = await Container(metadataRequest, ct);
        var items = metadata.Items("Metadata");
        if (items.Length != 1 || !SameSize(metadata, items.Length) || items[0].Text("type") != "track" ||
            items[0].NumberID("ratingKey") != track.Key ||
            !Matches(items[0], "key", metadataPath))
            throw new PlexException(PlexFault.CatalogueChanged);
        CheckSection(items[0], metadata, library, fresh: true);
        var current = ReadPart(metadata, items[0], library, track.Key, out _, fresh: true);
        // If the catalogue did not name the version, the first successful
        // metadata read can still bind this stream to one for later renewals.
        var expectedMedia = original.MediaID ?? permit.MediaID;
        if (current == null || current.ID != original.ID || current.Path != original.Path || current.Size != original.Size ||
            (expectedMedia != null && current.MediaID != expectedMedia))
            throw new PlexException(PlexFault.CatalogueChanged);

        string session = permit.Session.ToString();
        string path = "/music/:/transcode/universal/decision?path=" + Uri.EscapeDataString(metadataPath)
            + "&mediaIndex=0&partIndex=0&directPlay=1&directStream=0&directStreamAudio=0&protocol=http&location="
            + (grant.Target.Local ? "lan" : "wan") + "&transcodeSessionId=" + session;
        using var decisionRequest = On(grant, path);
        decisionRequest.Headers.Add("X-Plex-Client-Profile-Name", "Generic");
        decisionRequest.Headers.Add("X-Plex-Session-Identifier", session);
        var decision = await Container(decisionRequest, ct);
        var selected = decision.Items("Metadata", true);
        if (!AllowsDirectPlay(decision) || selected.Length != 1 ||
            !SameSize(decision, selected.Length) || !Available(decision) ||
            !DirectIfSpecified(decision) ||
            !Matches(selected[0], "type", "track") || !Matches(selected[0], "key", metadataPath))
            throw new PlexException(PlexFault.Unsupported);
        CheckSource(decision, library, track.Key);
        var version = selected[0].Items("Media", true);
        if (version.Length != 1 || !Matches(version[0], "id", current.MediaID))
            throw new PlexException(PlexFault.Unsupported);
        var parts = version[0].Items("Part", true);
        if (parts.Length != 1 || parts[0].Optional("decision") != "directplay" ||
            parts[0].Optional("id") != original.ID ||
            !Matches(parts[0], "key", original.Path))
            throw new PlexException(PlexFault.Unsupported);
        foreach (var node in new[] { selected[0], version[0], parts[0] })
        {
            CheckSource(node, library, track.Key);
            if (!Available(node) || !SameSize(node, original.Size) || !DirectIfSpecified(node))
                throw new PlexException(PlexFault.Unsupported);
        }
        ct.ThrowIfCancellationRequested();
        permit.MediaID = current.MediaID;
        permit.GrantID = grant.ID;
        permit.Until = clock.GetUtcNow().AddMinutes(1);
    }

    // The native decoder receives a bounded, read-only stream. No URI or header
    // escapes this adapter. Opening and renewal re-check identity and permission.
    internal Task<PlexReadStream> OpenStream(string id, CancellationToken caller) =>
        Run(async ct =>
        {
            if (machine == null || library == null || !music.TryGetValue(id, out var track))
                throw new PlexException(PlexFault.Denied);
            var part = track.Original ?? throw new PlexException(PlexFault.Unsupported);
            var permit = new Admission();
            await Revalidate(ct);
            await Authorized(machine, async grant => { await Admit(grant, track, part, permit, ct); return true; }, ct);
            var entity = new StreamEntity();
            bool Live(Grant? grant) => grant != null && !grant.Rejected && HasAuthority && !ProfileDue &&
                ReferenceEquals(grant, active) && grant.ID == permit.GrantID && clock.GetUtcNow() < permit.Until;

            async Task<byte[]> Fetch(Grant grant, long offset, int count, CancellationToken token)
            {
                token.ThrowIfCancellationRequested();
                using var request = On(grant, part.Path, "audio/*, application/octet-stream");
                request.Headers.Add("X-Plex-Session-Identifier", permit.Session.ToString());
                var data = await pipe.Send(request, count, false, token,
                    (offset, offset + count - 1, part.Size), entity: entity).ConfigureAwait(false);
                if (!Live(grant))
                {
                    System.Security.Cryptography.CryptographicOperations.ZeroMemory(data);
                    token.ThrowIfCancellationRequested();
                    throw new PlexException(PlexFault.Unavailable);
                }
                return data;
            }

            async Task<byte[]> Read(long offset, int count, CancellationToken cancel)
            {
                // Each active stream serializes its own reads. Give fresh grants
                // their own capacity so slow metadata never queues ahead of audio.
                var lease = active;
                bool rejected = false;
                if (Live(lease))
                {
                    await audioLane.WaitAsync(cancel).ConfigureAwait(false);
                    try
                    {
                        if (Live(lease)) return await Fetch(lease!, offset, count, cancel).ConfigureAwait(false);
                    }
                    catch (PlexException error) when (error.Fault == PlexFault.ServerRejected)
                    { rejected = true; }
                    finally { audioLane.Release(); }
                }

                return await Run(async token =>
                {
                    if (clock.GetUtcNow() >= permit.Until) await Revalidate(token);
                    return await Authorized(machine, async grant =>
                    {
                        if (!Live(grant)) await Admit(grant, track, part, permit, token);
                        return await Fetch(grant, offset, count, token);
                    }, token, retry: !rejected);
                }, cancel).ConfigureAwait(false);
            }

            return new PlexReadStream(part.Size, part.Mime, life.Token, caller, Read, () => Live(active), entity);
        }, caller);

    internal Task<byte[]?> Artwork(string id, CancellationToken caller) =>
        Run<byte[]?>(async ct =>
        {
            if (machine == null || !music.TryGetValue(id, out var track)) throw new PlexException(PlexFault.Denied);
            if (track.Artwork == null) return null;
            return await Authorized(machine, async grant =>
            {
                using var request = On(grant, track.Artwork, "image/jpeg, image/png");
                var data = await pipe.Send(request, 2 * 1024 * 1024, false, ct, image: true);
                if (!data.AsSpan().StartsWith(new byte[] { 0xff, 0xd8, 0xff }) &&
                    !data.AsSpan().StartsWith(new byte[] { 137, 80, 78, 71, 13, 10, 26, 10 })) throw Wire.Invalid();
                return data;
            }, ct);
        }, caller);
}
