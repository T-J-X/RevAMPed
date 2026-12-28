package dev.revamped;

import java.net.URI;
import java.util.*;
import org.json.*;

import static dev.revamped.PlexWire.*;

/** A verified Home profile supplies resource grants. An identity probe never carries a token. */
final class PlexServer {
    static final class Candidate {
        final URI base;
        final boolean local, relay;
        Candidate(URI base, boolean local, boolean relay) { this.base = base; this.local = local; this.relay = relay; }
        int priority() { return relay ? 2 : local ? 0 : 1; }
    }
    static final class Server {
        final String id, label;
        private final List<Candidate> origins;
        private final String token;
        private Server(String id, String name, String token, List<Candidate> origins) {
            this.id = id; label = name; this.token = token;
            this.origins = Collections.unmodifiableList(origins);
        }
    }
    static final class Section {
        final String id, title;
        private Section(String id, String title) { this.id = id; this.title = title; }
    }
    static final class Directory {
        final List<Server> entries;
        private final PlexWire wire;
        private final PlexHome.Profile profile;
        private Directory(PlexWire wire, PlexHome.Profile profile, List<Server> entries) {
            this.wire = wire; this.profile = profile;
            this.entries = Collections.unmodifiableList(entries);
        }
        PlexServer choose(Gate gate, Server selection) throws Problem {
            if (!entries.contains(selection)) throw new Problem(Stage.IDENTITY, Kind.LOCKED);
            return new PlexServer(wire, profile, selection, identify(wire, profile, gate, selection));
        }
    }
    private static final class Grant {
        final Server server;
        final Candidate origin;
        volatile boolean usable = true;
        synchronized void invalidate() { usable = false; }
        Grant(Server server, Candidate origin) { this.server = server; this.origin = origin; }
    }
    static Directory discover(PlexWire wire, Gate gate, PlexHome.Profile profile) throws Problem {
        Response result = profile.resources(wire, gate);
        Object raw = json(result.data, Stage.RESOURCES);
        if (!(raw instanceof JSONArray) || ((JSONArray)raw).length() > 1000) throw new Problem(Stage.RESOURCES, Kind.INVALID);
        JSONArray rows = (JSONArray)raw;
        List<Server> servers = new ArrayList<>();
        Set<String> seen = new HashSet<>();
        for (int i = 0; i < rows.length(); i++) {
            JSONObject row = rows.optJSONObject(i);
            if (row == null) throw new Problem(Stage.RESOURCES, Kind.INVALID);
            if (!Arrays.asList(row.optString("provides", "").split(",")).contains("server")) continue;
            String id = scalar(row.opt("clientIdentifier"));
            if (!identifier(id) || !seen.add(id)) throw new Problem(Stage.RESOURCES, Kind.INVALID);
            String token = scalar(row.opt("accessToken"));
            if (token.isEmpty()) continue;
            checkedToken(token, Stage.RESOURCES);
            JSONArray routes = row.optJSONArray("connections");
            if (routes == null || routes.length() > 100) continue;
            List<Candidate> choices = new ArrayList<>();
            for (int j = 0; j < routes.length(); j++) {
                JSONObject route = routes.optJSONObject(j);
                if (route == null) continue;
                URI origin = server(scalar(route.opt("uri")));
                if (origin != null) choices.add(new Candidate(origin, route.optBoolean("local"), route.optBoolean("relay")));
            }
            choices.sort(Comparator.comparingInt(Candidate::priority));
            if (!choices.isEmpty()) servers.add(new Server(id, label(row, "name", "Music server"), token, choices));
        }
        if (servers.isEmpty()) throw new Problem(Stage.RESOURCES, Kind.EMPTY);
        gate.check(Stage.RESOURCES);
        return new Directory(wire, profile, servers);
    }
    static String label(JSONObject row, String key, String fallback) {
        String name = scalar(row.opt(key)).replaceAll("[\\p{Cntrl}]", " ").trim();
        return name.length() > 512 || name.isEmpty() ? fallback : name;
    }
    static JSONObject container(Response reply, Stage stage) throws Problem {
        JSONObject container = object(reply, stage).optJSONObject("MediaContainer");
        if (container == null) throw new Problem(stage, Kind.INVALID);
        return container;
    }
    private static Candidate identify(PlexWire wire, PlexHome.Profile profile, Gate gate, Server selection) throws Problem {
        Kind last = Kind.NETWORK;
        for (int i = 0; i < Math.min(12, selection.origins.size()); i++) {
            Candidate route = selection.origins.get(i);
            try {
                Response reply = wire.send(gate, Stage.IDENTITY, route.base.resolve("/identity"), profile.client, null, null);
                JSONObject info = container(reply, Stage.IDENTITY);
                if (selection.id.equals(scalar(info.opt("machineIdentifier")))) return route;
                reply.mismatch();
                last = Kind.MISMATCH;
            } catch (Problem failure) {
                // Identity probes are anonymous. A cancelled probe has no authority
                // over the profile or any subsequent verified endpoint.
                gate.check(Stage.IDENTITY);
                if (failure.kind == Kind.CANCELLED || failure.kind == Kind.LIMITED) throw failure;
                last = failure.kind;
            }
        }
        throw new Problem(Stage.IDENTITY, last);
    }

    final PlexHome.Profile profile;
    final String id, label;
    private final PlexWire wire;
    private volatile Grant grant;
    private volatile boolean lost;
    // A lease binds a page sequence or decoder to one verified origin and grant.
    // Rediscovery requires a fresh snapshot or a new playback decision.
    final class Lease {
        private final Grant binding;
        private Lease(Grant binding) { this.binding = binding; }
        URI origin() { return binding.origin.base; }
        void check(Gate gate, Stage stage) throws Problem {
            gate.check(stage);
            if (lost || binding != grant || !binding.usable) throw new Problem(stage, Kind.CANCELLED);
        }
        Response range(Gate gate, String path, Map<String, String> headers) throws Problem {
            check(gate, Stage.PLAYBACK);
            return read(gate, Stage.PLAYBACK, path, headers, binding).body;
        }
        void deliver(Gate gate, byte[] bytes, byte[] output, int offset) throws Problem {
            synchronized (binding) {
                check(gate, Stage.PLAYBACK);
                gate.deliver(bytes, output, offset);
            }
        }
    }
    // Bind a fresh item to the identity that actually answered it, including any
    // single successful rediscovery. A later grant cannot approve those same bytes.
    final class BoundResponse {
        final Response body;
        private final Grant source;
        private BoundResponse(Response body, Grant source) { this.body = body; this.source = source; }
        Lease lease() { return new Lease(source); }
    }
    BoundResponse item(Gate gate, String identity) throws Problem {
        return read(gate, Stage.ITEM, "/library/metadata/" + identity, Collections.emptyMap(), null);
    }
    private volatile List<Section> sections = Collections.emptyList();
    private PlexServer(PlexWire wire, PlexHome.Profile profile, Server server, Candidate endpoint) {
        this.wire = wire; this.profile = profile; this.id = server.id; this.label = server.label;
        grant = new Grant(server, endpoint);
    }
    boolean local() { return grant.origin.local; }
    private synchronized void renew(Gate gate, Grant previous) throws Problem {
        gate.check(Stage.RESOURCES);
        if (previous != grant) return;
        if (lost) throw new Problem(Stage.RESOURCES, Kind.GRANT_LOST);
        previous.invalidate();
        Directory restored;
        try { restored = discover(wire, gate, profile); }
        catch (Problem failure) {
            if (failure.kind == Kind.DENIED || failure.kind == Kind.FORBIDDEN) lost = true;
            if (failure.kind != Kind.EMPTY) throw failure;
            lost = true;
            throw new Problem(Stage.RESOURCES, Kind.GRANT_LOST);
        }
        for (Server candidate : restored.entries) {
            if (!candidate.id.equals(id)) continue;
            Candidate endpoint = identify(wire, profile, gate, candidate);
            synchronized (gate) {
                gate.check(Stage.RESOURCES);
                grant = new Grant(candidate, endpoint);
            }
            return;
        }
        lost = true;
        throw new Problem(Stage.RESOURCES, Kind.GRANT_LOST);
    }

    private static boolean allowed(Stage stage, String path, Map<String, String> headers) {
        switch (stage) {
            case SECTIONS: return "/library/sections".equals(path);
            case CATALOG: return path.matches("/library/sections/[0-9]{1,24}/all\\?type=10");
            case ITEM: return path.matches("/library/metadata/[0-9]{1,24}");
            case ARTWORK: return path.matches("/library/metadata/[0-9]{1,24}/thumb(?:/[0-9]{1,24})?");
            case DECISION:
                String session = headers.getOrDefault("X-Plex-Session-Identifier", "");
                return session.matches("[0-9a-f-]{36}") &&
                        path.matches("/music/:/transcode/universal/decision\\?path=/library/metadata/[0-9]{1,24}" +
                                "&mediaIndex=0&partIndex=0&directPlay=1&directStream=0&directStreamAudio=0" +
                                "&protocol=http&location=(?:lan|wan)&transcodeSessionId=" + session);
            case PLAYBACK:
                return path.matches("/library/parts/[0-9]{1,24}/(?:[0-9]{1,24}/)?[a-zA-Z0-9_-]{1,100}(?:\\.[a-zA-Z0-9]{1,12})?") &&
                        headers.getOrDefault("X-Plex-Session-Identifier", "").matches("[0-9a-f-]{36}") &&
                        headers.getOrDefault("Range", "").matches("bytes=[0-9]{1,16}-[0-9]{1,16}");
            default: return false;
        }
    }
    // Each request must match its own operation, even at the correct host.
    Response read(Gate gate, Stage stage, String path, Map<String, String> headers) throws Problem {
        return read(gate, stage, path, headers, null).body;
    }
    private BoundResponse read(Gate gate, Stage stage, String path, Map<String, String> headers, Grant lease) throws Problem {
        return read(gate, stage, path, headers, lease, 0);
    }
    private BoundResponse read(Gate gate, Stage stage, String path, Map<String, String> headers,
                               Grant lease, int firstAttempt) throws Problem {
        if (lease == null && (stage == Stage.PLAYBACK || stage == Stage.SECTIONS || stage == Stage.CATALOG)) {
            throw new Problem(stage, Kind.UNSAFE);
        }
        if (path == null || path.length() > 2048 || !allowed(stage, path, headers)) {
            throw new Problem(stage, Kind.UNSAFE);
        }
        for (int attempt = firstAttempt; attempt < 2; attempt++) {
            gate.check(stage);
            Grant current = grant;
            if (lost) throw new Problem(Stage.RESOURCES, Kind.GRANT_LOST);
            if (lease != null && (lease != current || !current.usable)) throw new Problem(stage, Kind.CANCELLED);
            if (!current.usable) {
                if (attempt != 0) throw new Problem(stage, Kind.CANCELLED);
                renew(gate, current);
                continue;
            }
            URI url = current.origin.base.resolve(path);
            if (!current.origin.base.getRawAuthority().equals(url.getRawAuthority())) throw new Problem(stage, Kind.UNSAFE);
            try {
                Response response = wire.send(gate, stage, url, profile.client, current.server.token, null, headers);
                if (!current.usable || grant != current) throw new Problem(stage, Kind.CANCELLED);
                return new BoundResponse(response, current);
            } catch (Problem failure) {
                synchronized (current) {
                    if (current != grant || !current.usable) throw new Problem(stage, Kind.CANCELLED);
                    if (failure.kind == Kind.DENIED || failure.kind == Kind.FORBIDDEN) {
                        if (stage == Stage.PLAYBACK || attempt != 0 || failure.kind == Kind.FORBIDDEN) lost = true;
                        current.invalidate();
                    }
                }
                // A bound read must never continue under another grant. A catalog
                // can retry from the first page. An open decoder cannot retry.
                if (attempt != 0 || failure.kind != Kind.DENIED || lease != null) throw failure;
                // A first denial invalidates the exact grant above, even on cancellation.
                // Only a live request may seek fresh resources and retry the operation.
                gate.check(stage);
                renew(gate, current);
            }
        }
        throw new Problem(stage, Kind.DENIED);
    }

    interface Visitor { void accept(JSONObject row) throws Problem; }
    interface Pages { void read(Visitor sink) throws Problem; }
    interface Snapshot<T> { T load(Pages pages) throws Problem; }

    // The retry budget belongs to the entire selection. Recreate the visitor and
    // its result on renewal so no accepted row or count from the old grant survives.
    private <T> T snapshot(Gate gate, Stage stage, String path, String field, Section section,
                           Snapshot<T> build) throws Problem {
        for (int pass = 0; pass < 2; pass++) {
            if (section != null && !sections.contains(section)) throw new Problem(stage, Kind.LOCKED);
            Lease lease = new Lease(grant);
            lease.check(gate, stage);
            int attempt = pass;
            try {
                T result = build.load(sink -> pages(gate, stage, path, field, section, lease.binding, attempt, sink));
                lease.check(gate, stage);
                if (section != null && !sections.contains(section)) throw new Problem(stage, Kind.LOCKED);
                return result;
            } catch (Problem failure) {
                if (pass != 0 || failure.stage != stage || failure.kind != Kind.DENIED) throw failure;
                gate.check(stage);
                renew(gate, lease.binding);
            }
        }
        throw new Problem(stage, Kind.DENIED);
    }
    // Discovery already verified the server. A page or row may omit its ID,
    // but an explicit marker must agree, even on an empty final page.
    void checkMachine(JSONObject source, Stage stage) throws Problem {
        if (source.has("machineIdentifier") && !id.equals(scalar(source.opt("machineIdentifier")))) {
            throw new Problem(stage, Kind.MISMATCH);
        }
    }
    private void pages(Gate gate, Stage stage, String path, String field, Section section,
                       Grant binding, int attempt, Visitor sink) throws Problem {
        int offset = 0, total = -1;
        final int page = 200, ceiling = stage == Stage.SECTIONS ? 1024 : 50_000;
        for (int request = 0; request <= 512; request++) {
            Map<String, String> headers = new HashMap<>();
            headers.put("X-Plex-Container-Start", Integer.toString(offset));
            headers.put("X-Plex-Container-Size", Integer.toString(page));
            Response response = read(gate, stage, path, headers, binding, attempt).body;
            JSONObject data = container(response, stage);
            checkMachine(data, stage);
            if (section != null && data.has("librarySectionID") &&
                    !section.id.equals(digits(data.opt("librarySectionID"), stage))) throw new Problem(stage, Kind.MISMATCH);
            int size = data.has("size") ? number(digits(data.opt("size"), stage), stage) : -1;
            JSONArray rows = data.optJSONArray(field);
            if (rows == null && !data.has(field) && size == 0) rows = new JSONArray();
            if (rows == null || rows.length() > page || size >= 0 && size != rows.length()) {
                throw new Problem(stage, Kind.INVALID);
            }
            int at = pageNumber(data, "offset", response, "X-Plex-Container-Start", stage);
            int count = pageNumber(data, "totalSize", response, "X-Plex-Container-Total-Size", stage);
            if (at != -1 && at != offset) throw new Problem(stage, Kind.INVALID);
            if (count > ceiling || offset + rows.length() > ceiling) throw new Problem(stage, Kind.UNSUPPORTED);
            if (total >= 0 && count != total || count >= 0 && count < offset + rows.length()) {
                throw new Problem(stage, Kind.INVALID);
            }
            total = count;
            for (int i = 0; i < rows.length(); i++) {
                JSONObject row = rows.optJSONObject(i);
                if (row == null) throw new Problem(stage, Kind.INVALID);
                checkMachine(row, stage);
                sink.accept(row);
            }
            offset += rows.length();
            // Servers can cap a page below the requested limit. Without a total, even
            // a short page needs an empty successor. Never publish a truncated snapshot.
            if (offset == total || total < 0 && rows.length() == 0) return;
            if (rows.length() == 0) throw new Problem(stage, Kind.INVALID);
        }
        throw new Problem(stage, Kind.INVALID);
    }
    private int pageNumber(JSONObject data, String key, Response reply, String header, Stage stage) throws Problem {
        String http = reply.headers.get(header);
        if (!data.has(key) && http == null) return -1;
        String value = digits(data.has(key) ? data.opt(key) : http, stage);
        if (http != null && !http.equals(value)) throw new Problem(stage, Kind.INVALID);
        return number(value, stage);
    }
    private static int number(String value, Stage stage) throws Problem {
        if (value.length() > 9) throw new Problem(stage, Kind.INVALID);
        return Integer.parseInt(value);
    }
    List<Section> music(Gate gate) throws Problem {
        sections = snapshot(gate, Stage.SECTIONS, "/library/sections", "Directory", null, pages -> {
            Set<String> seen = new HashSet<>();
            List<Section> loaded = new ArrayList<>();
            pages.read(row -> {
                if (!"artist".equals(scalar(row.opt("type")))) return;
                String key = digits(row.opt("key"), Stage.SECTIONS);
                if (!seen.add(key)) throw new Problem(Stage.SECTIONS, Kind.INVALID);
                loaded.add(new Section(key, label(row, "title", "Music")));
            });
            if (loaded.isEmpty()) throw new Problem(Stage.SECTIONS, Kind.EMPTY);
            return Collections.unmodifiableList(loaded);
        });
        return sections;
    }
    <T> T tracks(Gate gate, Section selection, Snapshot<T> build) throws Problem {
        if (selection == null) throw new Problem(Stage.CATALOG, Kind.LOCKED);
        return snapshot(gate, Stage.CATALOG, "/library/sections/" + selection.id + "/all?type=10",
                "Metadata", selection, build);
    }
}
