package dev.revamped;

import java.io.InputStream;
import java.net.*;
import java.nio.file.Files;
import java.nio.file.Path;
import org.json.JSONArray;
import org.json.JSONObject;
import java.security.cert.Certificate;
import java.util.*;
import javax.net.ssl.HttpsURLConnection;
import org.junit.Test;

import static dev.revamped.PlexWire.*;
import static org.junit.Assert.*;

/** Local, scripted return boundaries. No socket, account, credential or recording is used. */
public class PlexRaceTest {
    private static final URI PATH = URI.create("https://synthetic.invalid:32400/library/metadata/31");
    private static final class StubConnection extends HttpsURLConnection {
        final int status;
        final Gate cancel;
        final URL reply;
        StubConnection(URL target, URL reply, int status, Gate cancel) {
            super(target);
            this.reply = reply;
            this.status = status;
            this.cancel = cancel;
        }
        @Override public int getResponseCode() {
            assertFalse(getInstanceFollowRedirects());
            assertFalse(getUseCaches());
            url = reply;
            if (cancel != null) cancel.retire();
            return status;
        }
        @Override public Map<String, List<String>> getHeaderFields() { throw new AssertionError("Unexpected headers"); }
        @Override public InputStream getInputStream() { throw new AssertionError("Unexpected body"); }
        @Override public void connect() { throw new AssertionError("Unexpected connection"); }
        @Override public void disconnect() { throw new IllegalStateException("Synthetic late cleanup failure"); }
        @Override public boolean usingProxy() { return false; }
        @Override public String getCipherSuite() { return ""; }
        @Override public Certificate[] getLocalCertificates() { return null; }
        @Override public Certificate[] getServerCertificates() { return null; }
    }
    private static void transport(URL reply, int status, boolean cancel, Kind expected, int recorded) throws Exception {
        Gate gate = new Gate();
        PlexWire wire = new PlexWire(new Https(uri -> new StubConnection(uri.toURL(), reply, status, cancel ? gate : null)));
        Problem failure = assertThrows(Problem.class, () -> wire.send(gate, Stage.ITEM, PATH,
                "synthetic-client", SyntheticPlex.SERVER, null));
        assertEquals(expected, failure.kind);
        assertEquals(1, wire.receipts().size());
        Receipt event = wire.receipts().get(0);
        assertEquals(recorded, event.status);
        assertEquals(expected, event.disposition);
    }
    @Test public void httpsPreservesOnlyKnownDenialsFromTheRequestedEndpoint() throws Exception {
        for (int status : new int[]{401, 498, 403}) {
            transport(PATH.toURL(), status, true, status == 403 ? Kind.FORBIDDEN : Kind.DENIED, status);
            for (URL other : new URL[]{null, URI.create("https://another.invalid:32400/library/metadata/31").toURL(),
                    URI.create("https://synthetic.invalid:32400/library/metadata/32").toURL()}) {
                transport(other, status, true, Kind.CANCELLED, 0);
                transport(other, status, false, Kind.UNSAFE, 0);
            }
        }
        for (int status : new int[]{-1, 200, 206, 302, 404, 429, 503}) {
            transport(PATH.toURL(), status, true, Kind.CANCELLED, 0);
        }
    }
    private static Track first(PlexCatalog catalog) {
        return catalog.library.tracks.values().iterator().next();
    }
    private static Track other(PlexCatalog catalog) {
        return new ArrayList<>(catalog.library.tracks.values()).get(1);
    }
    private static Kind request(PlexCatalog catalog, Stage stage, Track track, byte[] output) {
        return assertThrows(Problem.class, () -> {
            Gate gate = new Gate();
            if (stage == Stage.ARTWORK) catalog.artwork(gate, track);
            else catalog.authorize(gate, track).read(0, output, 0, output.length);
        }).kind;
    }
    private static void cancelOn(SyntheticPlex f, Stage fail, int code) {
        f.returning = (request, gate, response) -> {
            if (request.stage != fail) return response;
            f.returning = null;
            gate.retire();
            return SyntheticPlex.refusal(code);
        };
    }
    private static void emit(String name, JSONArray events) throws Exception {
        String output = System.getProperty("study.output");
        if (output != null) Files.writeString(Path.of(output, name + ".json"), events.toString(2));
    }
    private static JSONObject event(Receipt observed, int renewals, String next) throws Exception {
        return new JSONObject().put("stage", observed.stage.name()).put("status", observed.status)
                .put("observed", observed.disposition.name()).put("renewalsBeforeDenial", renewals)
                .put("nextAction", next);
    }
    @Test public void firstCancelledDenialInvalidatesExistingLeaseWithoutStartingItsOwnRetry() throws Exception {
        JSONArray evidence = new JSONArray();
        for (int status : new int[]{401, 498}) for (Stage stage : new Stage[]{Stage.ITEM, Stage.DECISION, Stage.ARTWORK}) {
            SyntheticPlex f = new SyntheticPlex();
            PlexCatalog catalog = f.catalog();
            Track track = first(catalog);
            PlexCatalog.Stream old = catalog.authorize(new Gate(), track);
            f.stages.clear();
            cancelOn(f, stage, status);
            byte[] bytes = new byte[8];
            assertEquals(Kind.CANCELLED, request(catalog, stage, track, bytes));
            assertArrayEquals(new byte[8], bytes);
            assertFalse(f.stages.contains(Stage.RESOURCES));
            Receipt observed = f.wire.receipts().get(f.wire.receipts().size() - 1);
            assertEquals(stage, observed.stage);
            assertEquals(Kind.DENIED, observed.disposition);
            assertEquals(status, observed.status);
            f.stages.clear();
            assertEquals(Kind.CANCELLED, assertThrows(Problem.class, old::length).kind);
            assertTrue(f.stages.isEmpty());
            assertEquals(8, catalog.authorize(new Gate(), other(catalog)).read(0, bytes, 0, bytes.length));
            assertEquals(List.of(Stage.RESOURCES, Stage.IDENTITY, Stage.ITEM, Stage.DECISION, Stage.PLAYBACK), f.stages);
            evidence.put(event(observed, 0, f.stages.get(0).name()));
        }
        emit("cancel-first", evidence);
    }
    @Test public void definitiveDenialAtCancellationStopsThisGrantBeforeAnyoneCanReuseIt() throws Exception {
        JSONArray evidence = new JSONArray();
        for (int status : new int[]{401, 403, 498}) for (Stage stage : new Stage[]{Stage.ITEM, Stage.DECISION, Stage.PLAYBACK}) {
            SyntheticPlex f = new SyntheticPlex();
            PlexCatalog catalog = f.catalog();
            boolean retry = stage != Stage.PLAYBACK && status != 403;
            if (retry) f.denyOnce = stage;
            f.returning = (req, gate, response) -> {
                if (req.stage != stage || response.status == 401) return response;
                gate.retire();
                return SyntheticPlex.refusal(status);
            };
            f.stages.clear();
            byte[] output = new byte[4];
            assertEquals(status == 403 ? Kind.FORBIDDEN : Kind.DENIED, request(catalog, stage, first(catalog), output));
            assertArrayEquals(new byte[4], output);
            int renewals = Collections.frequency(f.stages, Stage.RESOURCES);
            assertEquals(retry ? 1 : 0, renewals);
            Receipt observed = f.wire.receipts().get(f.wire.receipts().size() - 1);
            assertEquals(stage, observed.stage);
            assertEquals(status, observed.status);
            assertEquals(status == 403 ? Kind.FORBIDDEN : Kind.DENIED, observed.disposition);
            f.stages.clear();
            Kind next = request(catalog, Stage.ITEM, other(catalog), output);
            assertEquals(Kind.GRANT_LOST, next);
            assertTrue(f.stages.isEmpty());
            evidence.put(event(observed, renewals, next.name()));
        }
        emit("cancel-final", evidence);
    }
    @Test public void lateOldDenialCannotRetireAnIndependentlyVerifiedReplacementGrant() throws Exception {
        SyntheticPlex f = new SyntheticPlex();
        PlexCatalog catalog = f.catalog();
        Track track = first(catalog);
        PlexCatalog.Stream old = catalog.authorize(new Gate(), track);
        PlexCatalog.Stream[] current = new PlexCatalog.Stream[1];
        f.returning = (req, gate, response) -> {
            if (req.stage != Stage.PLAYBACK) return response;
            f.returning = null;
            f.denyOnce = Stage.ARTWORK;
            f.art = new byte[]{1};
            assertArrayEquals(f.art, catalog.artwork(new Gate(), track));
            current[0] = catalog.authorize(new Gate(), other(catalog));
            gate.retire();
            return SyntheticPlex.refusal(403);
        };
        byte[] target = new byte[4];
        assertEquals(Kind.CANCELLED, assertThrows(Problem.class, () -> old.read(0, target, 0, 4)).kind);
        assertArrayEquals(new byte[4], target);
        f.stages.clear();
        assertEquals(4, current[0].read(0, target, 0, 4));
        assertEquals(List.of(Stage.PLAYBACK), f.stages);
        assertArrayEquals(Arrays.copyOf(f.tone, 4), target);
    }
    @Test public void cancellationWithoutAnObservedDenialDoesNotExpireAnOtherwiseHealthyGrant() throws Exception {
        SyntheticPlex f = new SyntheticPlex();
        PlexCatalog catalog = f.catalog();
        for (int status : new int[]{200, 302, 404, 503}) {
            cancelOn(f, Stage.ITEM, status);
            assertEquals(Kind.CANCELLED, request(catalog, Stage.ITEM, first(catalog), new byte[8]));
            f.stages.clear();
            catalog.authorize(new Gate(), other(catalog)).close();
            assertEquals(List.of(Stage.ITEM, Stage.DECISION), f.stages);
        }
    }
    @Test public void cancelledOwnerVerificationCannotStartAnAccountRefresh() throws Exception {
        SyntheticPlex f = new SyntheticPlex();
        PlexDevice.Device previous = f.device.poll(f.gate, f.device.begin(f.gate));
        f.stages.clear();
        cancelOn(f, Stage.OWNER, 401);
        assertEquals(Kind.CANCELLED, assertThrows(Problem.class, () -> f.device.restore(new Gate())).kind);
        assertEquals(List.of(Stage.OWNER), f.stages);
        Receipt last = f.wire.receipts().get(f.wire.receipts().size() - 1);
        assertEquals(Stage.OWNER, last.stage);
        assertEquals(Kind.DENIED, last.disposition);
        assertSame(previous, f.open(false));
    }
    @Test public void deniedResourceRefreshStaysLockedEvenWhenTheRequestWasCancelled() throws Exception {
        SyntheticPlex f = new SyntheticPlex();
        PlexCatalog catalog = f.catalog();
        f.denyOnce = Stage.ITEM;
        cancelOn(f, Stage.RESOURCES, 403);
        assertEquals(Kind.FORBIDDEN, request(catalog, Stage.ITEM, first(catalog), new byte[8]));
        f.stages.clear();
        assertEquals(Kind.GRANT_LOST, request(catalog, Stage.ITEM, other(catalog), new byte[8]));
        assertTrue(f.stages.isEmpty());
    }
}
