package dev.revamped;

import org.json.*;
import java.nio.charset.StandardCharsets;
import java.security.*;
import java.util.*;
import java.util.concurrent.CopyOnWriteArrayList;

import static dev.revamped.PlexWire.*;
import static org.junit.Assert.*;

/** Deterministic local protocol peer. No real endpoint, password, recording or account is opened. */
final class SyntheticPlex implements Transport, PlexDevice.Store {
    static final String BOOTSTRAP = "synthetic-bootstrap", PERSON = "synthetic-person", SERVER = "synthetic-server";
    static final String MEMBER = "{\"id\":\"21\",\"title\":\"Study listener\",\"protected\":true}";
    static final int BYTES = 12 * 44100 * 2 + 44;
    static final String KEY = "/library/parts/77/1000/file.wav";
    final List<Stage> stages = new CopyOnWriteArrayList<>();
    final PlexWire wire = new PlexWire(this::validated);
    volatile String entityTag = "\"tone-v1\"";
    volatile String conditional;
    volatile String contentType = "audio/wav";
    volatile boolean conditionFailed;
    volatile Stage forbidden, denyOnce;
    interface Intercept { void at(Stage stage) throws Problem; }
    volatile Intercept intercept;
    interface Reply { Response finish(Request request, Gate gate, Response prepared) throws Problem; }
    volatile Reply returning;
    static Response refusal(int code) { return respond(code, ""); }
    volatile Runnable committed;
    volatile String resourceList;
    volatile boolean omitPageMetadata, repeatPage;
    volatile int pageCap = 200;
    volatile String decisionCodes = "\"generalDecisionCode\":1000,";
    volatile String decisionContainerFields = "", decisionItemFields = "", decisionMediaFields = "", decisionPartFields = "";
    volatile String freshContainerFields = "", freshItemFields = "", freshMediaFields = "", freshPartFields = "";
    volatile String additionalFreshMedia = "";
    volatile String catalogueTags = "", catalogueMediaFields = "", cataloguePart = "";
    volatile int freshSize = BYTES;
    final PlexDevice device = new PlexDevice(wire, this, () -> this.now);
    final KeyPair key;
    final byte[] tone;
    final Gate gate = new Gate();
    volatile long now = 2_000_000_000L;
    volatile PlexDevice.Device stored;
    volatile boolean notYet, renewed;
    volatile int declinedReads, trackCount = 2;
    volatile Stage deny, cancel, fail, redirect;
    volatile String profiles = "{\"users\":[" + MEMBER + "]}";
    volatile String selected = "{\"user\":{\"id\":21,\"authenticationToken\":\"" + PERSON + "\"}}";
    volatile String verifiedID = "21";
    volatile String machine = "SYNTHETIC";
    volatile String serverAddress = "https://synthetic.invalid:32400";
    volatile String keyPath = KEY;
    volatile String returnedSection = "4";
    volatile String itemSection = "4";
    volatile String decision = "directplay";
    volatile boolean truncated, rangeIgnored, noTracks, malformedPage, replaced, refreshWrong, requirePin = true;
    volatile byte[] art;
    volatile String thumb = "/library/metadata/40/thumb/1234";
    SyntheticPlex() throws Exception {
        key = KeyPairGenerator.getInstance("Ed25519").generateKeyPair();
        tone = StudyTone.render(Library.read(true, DiscoveryTest.study(), null).tracks.get("t01"));
    }
    public boolean saved() { return stored != null; }
    public PlexDevice.Device open(boolean create) throws Problem {
        if (stored != null) return stored;
        if (!create) throw new Problem(Stage.REGISTER, Kind.LOCKED);
        return new PlexDevice.Device("synthetic-client", "synthetic-key", key, null, null, 0);
    }
    public void commit(PlexDevice.Device data) {
        stored = data;
        Runnable hook = committed;
        if (hook != null) hook.run();
    }
    public void clear() { stored = null; }
    private static String utf(byte[] data) { return new String(data, StandardCharsets.UTF_8); }
    private static Response respond(int status, String data) {
        return new Response(status, data.getBytes(StandardCharsets.UTF_8), Collections.emptyMap());
    }
    private void signature(String jwt, boolean refresh) throws Exception {
        String[] parts = jwt.split("\\.");
        assertEquals(3, parts.length);
        Signature check = Signature.getInstance("Ed25519");
        check.initVerify(key.getPublic());
        check.update((parts[0] + "." + parts[1]).getBytes(StandardCharsets.US_ASCII));
        assertTrue(check.verify(Base64.getUrlDecoder().decode(parts[2])));
        JSONObject header = new JSONObject(utf(Base64.getUrlDecoder().decode(parts[0])));
        JSONObject claims = new JSONObject(utf(Base64.getUrlDecoder().decode(parts[1])));
        assertEquals("EdDSA", header.getString("alg"));
        assertEquals("synthetic-key", header.getString("kid"));
        assertEquals("plex.tv", claims.getString("aud"));
        assertEquals("synthetic-client", claims.getString("iss"));
        assertEquals(300, claims.getLong("exp") - claims.getLong("iat"));
        assertEquals(refresh, claims.has("nonce"));
        if (refresh) {
            assertEquals("synthetic-nonce", claims.getString("nonce"));
            assertEquals("username", claims.getString("scope"));
        }
    }
    // The raw peer permits composing additional protocol cases, including absent validators.
    // The ordinary happy-path transport models a server that advertises a strong ETag.
    Response validated(Request r, Gate current) throws Problem {
        Response response = withValidator(r, send(r, current));
        Reply after = returning;
        return after == null ? response : after.finish(r, current, response);
    }
    private Response withValidator(Request r, Response response) {
        if (r.stage != Stage.PLAYBACK || response.status != 206) return response;
        conditional = r.headers.get("If-Match");
        if (conditionFailed) return respond(412, "");
        Map<String, String> headers = new HashMap<>(response.headers);
        if (entityTag != null) headers.put("ETag", entityTag);
        return new Response(response.status, response.data, headers);
    }
    public Response send(Request r, Gate current) throws Problem {
        stages.add(r.stage);
        assertEquals("https", r.url.getScheme());
        assertFalse(r.url.toASCIIString().contains("pin="));
        assertFalse(r.url.getRawQuery() != null && r.url.getRawQuery().toLowerCase(Locale.ROOT).contains("token="));
        assertFalse(r.url.toASCIIString().contains("download"));
        assertFalse(r.toString().contains("https"));
        assertFalse(r.toString().contains("synthetic"));
        assertEquals("no-store", r.headers.get("Cache-Control"));
        assertEquals("identity", r.headers.get("Accept-Encoding"));
        assertEquals("synthetic-client", r.headers.get("X-Plex-Client-Identifier"));
        String token = r.headers.get("X-Plex-Token");
        boolean person = r.stage == Stage.VERIFY || r.stage == Stage.RESOURCES;
        boolean bootstrap = r.stage == Stage.OWNER || r.stage == Stage.DIRECTORY || r.stage == Stage.SWITCH;
        boolean media = r.stage.ordinal() >= Stage.SECTIONS.ordinal();
        if (person) assertEquals(PERSON, token);
        else if (bootstrap) assertEquals(renewed ? "refreshed-bootstrap" : BOOTSTRAP, token);
        else if (media) assertEquals(SERVER, token);
        else assertNull(token);
        if (r.stage == Stage.VERIFY || r.stage == Stage.DIRECTORY || r.stage == Stage.SWITCH) {
            assertEquals("plex.tv", r.url.getHost());
        } else if (r.stage == Stage.IDENTITY || media) assertEquals("synthetic.invalid", r.url.getHost());
        else assertEquals("clients.plex.tv", r.url.getHost());
        Intercept hold = intercept;
        if (hold != null) hold.at(r.stage);
        if (r.stage == denyOnce) { denyOnce = null; return respond(401, "ignored"); }
        if (r.stage == cancel) current.retire();
        if (r.stage == deny) return respond(401, "ignored");
        if (r.stage == forbidden) return respond(403, "ignored");
        if (r.stage == fail) throw new Problem(r.stage, Kind.NETWORK);
        if (r.stage == redirect) return respond(302, "ignored");
        try {
            switch (r.stage) {
                case REGISTER:
                    JSONObject body = new JSONObject(utf(r.body));
                    assertTrue(body.getBoolean("strong"));
                    JSONObject jwk = body.getJSONObject("jwk");
                    assertEquals("Ed25519", jwk.getString("crv"));
                    assertEquals(32, Base64.getUrlDecoder().decode(jwk.getString("x")).length);
                    assertFalse(jwk.has("d"));
                    return respond(201, "{\"id\":42,\"code\":\"Synthetic123\",\"expiresIn\":120}");
                case POLL:
                    assertTrue(r.url.getRawQuery().startsWith("deviceJWT="));
                    signature(r.url.getRawQuery().substring("deviceJWT=".length()), false);
                    return respond(200, notYet ? "{\"authToken\":null}" : "{\"authToken\":\"" + BOOTSTRAP + "\"}");
                case OWNER:
                    return respond(200, refreshWrong ? "{\"id\":8}" : "{\"id\":7}");
                case NONCE: return respond(200, "{\"nonce\":\"synthetic-nonce\"}");
                case REFRESH:
                    signature(new JSONObject(utf(r.body)).getString("jwt"), true);
                    renewed = true;
                    return respond(200, "{\"auth_token\":\"refreshed-bootstrap\"}");
                case DIRECTORY: return respond(200, profiles);
                case SWITCH:
                    assertEquals("application/x-www-form-urlencoded", r.headers.get("Content-Type"));
                    assertEquals(requirePin ? "pin=2468" : "", utf(r.body));
                    return respond(200, selected);
                case VERIFY: return respond(200, "{\"id\":\"" + verifiedID + "\"}");
                case RESOURCES:
                    if (resourceList != null) return respond(200, resourceList);
                    return respond(200, "[{\"name\":\"Listening room\",\"provides\":\"server\",\"clientIdentifier\":" +
                            "\"SYNTHETIC\",\"accessToken\":\"" + SERVER + "\",\"connections\":[{\"uri\":\"" +
                            serverAddress + "\",\"local\":true}]}]");
                case IDENTITY:
                    assertEquals("/identity", r.url.getPath());
                    return respond(200, "{\"MediaContainer\":{\"machineIdentifier\":\"" + machine + "\"}}");
                case SECTIONS:
                    if (declinedReads-- > 0) return respond(401, "");
                    return respond(200, "{\"MediaContainer\":{\"size\":2,\"totalSize\":2,\"Directory\":[" +
                            "{\"key\":\"3\",\"type\":\"movie\",\"title\":\"Not music\"}," +
                            "{\"key\":\"4\",\"type\":\"artist\",\"title\":\"Test collection\"}]}}");
                case CATALOG:
                    assertEquals("/library/sections/4/all", r.url.getPath());
                    assertEquals("type=10", r.url.getQuery());
                    int offset = Integer.parseInt(r.headers.get("X-Plex-Container-Start"));
                    int limit = Integer.parseInt(r.headers.get("X-Plex-Container-Size"));
                    assertTrue(limit > 0 && limit <= 200);
                    if (noTracks) return respond(200, "{\"MediaContainer\":{\"size\":0,\"totalSize\":0}}");
                    int page = Math.min(trackCount - offset, Math.min(pageCap, limit));
                    String offsetInfo = omitPageMetadata ? "" : "\"offset\":" + (malformedPage ? 3 : offset) + ",";
                    String totalInfo = omitPageMetadata ? "" : "\"totalSize\":" + trackCount + ",";
                    StringBuilder result = new StringBuilder("{\"MediaContainer\":{" + offsetInfo +
                            "\"size\":" + page + "," + totalInfo + "\"Metadata\":[");
                    for (int i = 0; i < page; i++) {
                        if (i > 0) result.append(",");
                        result.append(item(31 + (repeatPage ? 0 : offset) + i, returnedSection, false));
                    }
                    return respond(200, result.append("]}}").toString());
                case ITEM:
                    return respond(200, "{\"MediaContainer\":{" + freshContainerFields + "\"Metadata\":[" +
                            item(replaced ? 99 : Integer.parseInt(r.url.getPath().substring("/library/metadata/".length())),
                                    itemSection, true) + "]}}");
                case DECISION:
                    assertTrue(r.url.getPath().endsWith("/decision"));
                    assertEquals("Generic", r.headers.get("X-Plex-Client-Profile-Name"));
                    assertNotNull(r.headers.get("X-Plex-Session-Identifier"));
                    return respond(200, "{\"MediaContainer\":{" + decisionCodes + decisionContainerFields + "\"Metadata\":[{" +
                            decisionItemFields + "\"Media\":[{" + decisionMediaFields + "\"Part\":[{\"decision\":\"" +
                            decision + "\",\"id\":77" + decisionPartFields + "}]}]}]}}");
                case ARTWORK:
                    return art == null ? respond(404, "") : new Response(200, art, Map.of("Content-Type","image/png"));
                case PLAYBACK:
                    assertEquals(KEY, r.url.getPath());
                    String range = r.headers.get("Range").substring(6);
                    int start = Integer.parseInt(range.split("-")[0]), end = Integer.parseInt(range.split("-")[1]);
                    assertTrue(end - start + 1 <= 256 << 10);
                    byte[] data = Arrays.copyOfRange(tone, start, end + (truncated ? 0 : 1));
                    return new Response(rangeIgnored ? 200 : 206, data, Map.of(
                            "Content-Type", contentType, "Content-Length", Integer.toString(end - start + 1),
                            "Content-Range", "bytes " + range + "/" + BYTES));
                default: throw new AssertionError("No response for " + r.stage);
            }
        } catch (Exception unexpected) { throw new AssertionError("Invalid synthetic exchange " + r.stage, unexpected); }
    }
    private String item(int id, String section, boolean fresh) {
        int album = 40 + (id - 31) / 9, artist = 50 + (id - 31) / 27;
        String tags = trackCount > 2 ? "\"Genre\":[{\"tag\":\"Group " + (id % 100) + "\"}]," : "";
        String artwork = trackCount > 2 ? "/library/metadata/" + album + "/thumb/1234" : thumb;
        return "{\"ratingKey\":" + id + ",\"librarySectionID\":\"" + section + "\",\"type\":\"track\"," + tags +
                (id == 31 ? catalogueTags : "") + (fresh ? freshItemFields : "") +
                "\"title\":\"Verified tone " + id + "\",\"parentTitle\":\"Harbour study\",\"parentRatingKey\":" + album + "," +
                "\"grandparentTitle\":\"Lab ensemble\",\"grandparentRatingKey\":" + artist + ",\"duration\":12000," +
                "\"parentThumb\":\"" + artwork + "\",\"Media\":[{\"audioCodec\":\"pcm\",\"container\":\"wav\"," +
                (fresh ? freshMediaFields : catalogueMediaFields) + "\"Part\":[{" + (id == 31 ? cataloguePart : "") +
                "\"id\":77,\"size\":" + (fresh ? freshSize : BYTES) + (fresh ? freshPartFields : "") +
                ",\"key\":\"" + keyPath + "\"}]}" + (fresh ? additionalFreshMedia : "") + "]}";
    }
    PlexHome home() throws Exception {
        PlexDevice.Device approved = saved() ? stored : device.poll(gate, device.begin(gate));
        return PlexHome.directory(wire, gate, approved);
    }
    PlexHome.Profile profile() throws Exception {
        PlexHome directory = home();
        return directory.select(wire, gate, directory.members.get(0), "2468".toCharArray());
    }
    PlexServer server() throws Exception {
        PlexServer.Directory discovered = PlexServer.discover(wire, gate, profile());
        return discovered.choose(gate, discovered.entries.get(0));
    }
    PlexCatalog catalog() throws Exception {
        PlexServer server = server();
        return PlexCatalog.open(server, server.music(gate).get(0), gate);
    }
}
