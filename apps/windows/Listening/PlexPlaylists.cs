using System.Text.Json;

namespace RevAMPed;

internal sealed record RemotePlaylist(string Key, string Title, int Count, long? Updated)
{
    public string Label => $"{Title}   ·   {Count:N0} songs";
}

internal sealed partial class PlexSession
{
    private RemotePlaylist[] listed = [];

    private static RemotePlaylist? Regular(JsonElement item)
    {
        if (item.Optional("type") != "playlist" || item.Optional("playlistType") != "audio" ||
            item.Flag("smart") != false || item.Flag("readOnly") == true || item.Optional("specialPlaylistType") != null)
            return null;
        if (item.Integer("leafCount") is not long count || count is < 0 or > 50_000) return null;
        return new(item.NumberID("ratingKey"), item.Text("title"), (int)count, item.Integer("updatedAt"));
    }

    internal Task<RemotePlaylist[]> ListPlaylists(CancellationToken caller) =>
        Run(async ct =>
        {
            if (library == null || machine == null) throw new PlexException(PlexFault.Denied);
            listed = [];
            await Revalidate(ct);
            var result = await Authorized(machine, async grant =>
            {
                var grouped = new Dictionary<string, RemotePlaylist>();
                await Pages(grant, "/playlists?playlistType=audio&type=15", "Metadata", (row, _) =>
                {
                    if (Regular(row) is { } value && !grouped.TryAdd(value.Key, value))
                        throw new PlexException(PlexFault.CatalogueChanged);
                }, ct);
                return grouped.Values.OrderBy(x => x.Title, StringComparer.CurrentCultureIgnoreCase).ToArray();
            }, ct);
            listed = result;
            return result.ToArray();
        }, caller);

    // Only read access. Keep server occurrence IDs until the order is confirmed.
    // A local copy receives fresh entry UUIDs and no authority to write to Plex.
    internal Task<string[]> PlaylistOrder(RemotePlaylist choice, CancellationToken caller) =>
        Run(async ct =>
        {
            if (machine == null || library == null || !listed.Any(value => ReferenceEquals(choice, value)))
                throw new PlexException(PlexFault.Denied);
            var lookup = music.ToDictionary(row => row.Value.Key, row => row.Key);
            string path = "/playlists/" + choice.Key;
            return await Authorized(machine, async grant =>
            {
                async Task VerifyRevision()
                {
                    using var request = On(grant, path);
                    var values = (await Container(request, ct)).Items("Metadata");
                    if (values.Length != 1 || Regular(values[0]) != choice)
                        throw new PlexException(PlexFault.CatalogueChanged);
                }
                async Task<(string Occurrence, string Track)[]> ReadOrder()
                {
                    var seen = new HashSet<string>();
                    var items = new List<(string, string)>();
                    await Pages(grant, path + "/items", "Metadata", (row, page) =>
                    {
                        if (items.Count >= choice.Count || row.Text("type") != "track")
                            throw new PlexException(PlexFault.CatalogueChanged);
                        CheckSection(row, page, library, fresh: true);
                        if (!lookup.TryGetValue(row.NumberID("ratingKey"), out var track))
                            throw new PlexException(PlexFault.Denied);
                        string occurrence = row.NumberID("playlistItemID");
                        if (!seen.Add(occurrence)) throw new PlexException(PlexFault.CatalogueChanged);
                        items.Add((occurrence, track));
                    }, ct);
                    if (items.Count != choice.Count) throw new PlexException(PlexFault.CatalogueChanged);
                    return items.ToArray();
                }

                await VerifyRevision();
                var before = await ReadOrder();
                var confirmed = await ReadOrder();
                if (!before.SequenceEqual(confirmed)) throw new PlexException(PlexFault.CatalogueChanged);
                await VerifyRevision();
                return confirmed.Select(x => x.Track).ToArray();
            }, ct);
        }, caller);
}
