package dev.revamped;

import javax.net.ssl.HttpsURLConnection;
import java.io.*;
import java.net.*;
import java.nio.ByteBuffer;
import java.nio.charset.StandardCharsets;
import java.util.*;
import org.json.*;

/** Bounded, cancellable HTTPS transport. Diagnostics contain only typed boundary outcomes. */
final class PlexWire {
    static final URI ACCOUNT = URI.create("https://clients.plex.tv");
    static final URI HOME = URI.create("https://plex.tv");
    enum Stage { REGISTER, POLL, OWNER, NONCE, REFRESH, DIRECTORY, SWITCH, VERIFY,
        RESOURCES, IDENTITY, SECTIONS, CATALOG, ITEM, DECISION, ARTWORK, PLAYBACK }
    enum Kind { ACCEPTED, CANCELLED, UNSAFE, EXPIRED, NETWORK, DENIED, FORBIDDEN, REJECTED,
        LIMITED, INVALID, MISMATCH, NO_BROWSER, UNSUPPORTED, STORAGE, EMPTY, LOCKED, GRANT_LOST, VERSION }
    static final class Problem extends IOException {
        final Kind kind;
        final Stage stage;
        Problem(Stage stage, Kind kind) { super(stage.name() + " " + kind.name()); this.stage = stage; this.kind = kind; }
    }
    static final class Receipt {
        final Stage stage;
        final Kind disposition;
        final int status;
        Receipt(Stage stage, Kind disposition, int status) {
            this.stage = stage; this.disposition = disposition;
            this.status = status >= 100 && status <= 599 ? status : 0;
        }
    }
    static final class Gate {
        private static final java.util.concurrent.ExecutorService canceller =
                java.util.concurrent.Executors.newSingleThreadExecutor();
        private volatile boolean closed;
        private final Set<HttpsURLConnection> running = new HashSet<>();
        boolean open() { return !closed; }
        void check(Stage stage) throws Problem {
            if (closed || Thread.currentThread().isInterrupted()) throw new Problem(stage, Kind.CANCELLED);
        }
        // Retirement and the final, bounded decoder copy have one linearization point.
        // Requests, encryption and disk flushes must never hold this lock.
        synchronized void deliver(byte[] source, byte[] output, int offset) throws Problem {
            check(Stage.PLAYBACK);
            System.arraycopy(source, 0, output, offset, source.length);
        }
        synchronized void enter(Stage stage, HttpsURLConnection request) throws Problem {
            check(stage);
            running.add(request);
        }
        synchronized void exit(HttpsURLConnection request) { running.remove(request); }
        void retire() {
            List<HttpsURLConnection> revoke;
            synchronized (this) {
                if (closed) return;
                closed = true;
                revoke = new ArrayList<>(running);
                running.clear();
            }
            // The caller may be the Android main loop. Invalidate reads immediately, then
            // let the transport unblock any sockets without stalling the interface.
            if (!revoke.isEmpty()) canceller.execute(() -> {
                for (HttpsURLConnection connection : revoke) {
                    try { connection.disconnect(); } catch (RuntimeException ignored) { }
                }
            });
        }
    }
    static final class Request {
        final Stage stage;
        final URI url;
        final Map<String, String> headers;
        final byte[] body;
        final int maxBytes;
        private Request(Stage stage, URI url, String client, String token, byte[] body,
                        Map<String, String> extras) throws Problem {
            this.url = url;
            this.stage = stage;
            this.body = body;
            if (!validUrl(url)) throw new Problem(stage, Kind.UNSAFE);
            boolean account = stage.ordinal() <= Stage.RESOURCES.ordinal();
            if (account) {
                URI target = (stage == Stage.DIRECTORY || stage == Stage.SWITCH || stage == Stage.VERIFY) ? HOME : ACCOUNT;
                if (!target.getRawAuthority().equals(url.getRawAuthority())) throw new Problem(stage, Kind.UNSAFE);
            }
            boolean anonymous = stage == Stage.IDENTITY || stage == Stage.REGISTER ||
                    stage == Stage.POLL || stage == Stage.REFRESH || stage == Stage.NONCE;
            if ((token == null) != anonymous || !identifier(client)) throw new Problem(stage, Kind.INVALID);
            Map<String, String> values = new LinkedHashMap<>();
            values.put("X-Plex-Product", "RevAMPed");
            values.put("X-Plex-Platform", "Android");
            values.put("X-Plex-Version", "0.1");
            values.put("X-Plex-Client-Identifier", client);
            values.put("Accept", stage == Stage.DIRECTORY || stage == Stage.SWITCH ? "application/xml" : "application/json");
            values.put("Accept-Encoding", "identity");
            values.put("Cache-Control", "no-store");
            if (token != null) values.put("X-Plex-Token", checkedToken(token, stage));
            if (body != null) values.put("Content-Type", stage == Stage.SWITCH ?
                    "application/x-www-form-urlencoded" : "application/json");
            for (Map.Entry<String, String> extra : extras.entrySet()) {
                if (!Arrays.asList("X-Plex-Container-Start", "X-Plex-Container-Size", "X-Plex-Session-Identifier",
                        "X-Plex-Client-Profile-Name", "Accept", "Range", "If-Match").contains(extra.getKey()) ||
                        "If-Match".equals(extra.getKey()) && (stage != Stage.PLAYBACK || !strongTag(extra.getValue())) ||
                        !extra.getValue().matches("[\\x20-\\x7e]{1,256}")) throw new Problem(stage, Kind.UNSAFE);
                values.put(extra.getKey(), extra.getValue());
            }
            headers = Collections.unmodifiableMap(values);
            maxBytes = stage == Stage.IDENTITY ? 128 << 10 : stage == Stage.PLAYBACK ? 256 << 10 :
                    stage == Stage.ARTWORK ? 3 << 20 : stage == Stage.CATALOG ? 8 << 20 : 1 << 20;
        }
        @Override public String toString() { return stage.name(); }
    }
    static final class Response {
        final int status;
        final byte[] data;
        final Map<String, String> headers;
        private final Runnable onMismatch;
        Response(int status, byte[] data, Map<String, String> headers) {
            this(status, data, headers, null);
        }
        private Response(int status, byte[] data, Map<String, String> headers, Runnable onMismatch) {
            this.status = status; this.data = data; this.headers = headers;
            this.onMismatch = onMismatch;
        }
        void mismatch() { if (onMismatch != null) onMismatch.run(); }
    }
    // Only an answer from the requested origin can revoke its grant. An observed
    // denial survives decoder cancellation, but a cancelled success never yields data.
    private static Kind denial(int status) {
        if (status == 401 || status == 498) return Kind.DENIED;
        if (status == 403) return Kind.FORBIDDEN;
        return null;
    }
    interface Transport { Response send(Request request, Gate gate) throws IOException; }
    static final class Https implements Transport {
        interface Factory { HttpsURLConnection open(URI url) throws IOException; }
        private final Factory connections;
        Https() { this(url -> (HttpsURLConnection)url.toURL().openConnection()); }
        Https(Factory connections) { this.connections = connections; }
        private static void expected(Request request, Gate gate, HttpsURLConnection connection) throws Problem {
            URL target = connection.getURL();
            if (target == null || !request.url.toASCIIString().equals(target.toExternalForm())) {
                gate.check(request.stage);
                throw new Problem(request.stage, Kind.UNSAFE);
            }
        }
        @Override public Response send(Request request, Gate gate) throws IOException {
            gate.check(request.stage);
            // No global cookie store, relaxed trust manager, redirect handling or URL-bearing logs.
            if (CookieHandler.getDefault() != null) throw new Problem(request.stage, Kind.UNSAFE);
            HttpsURLConnection c = connections.open(request.url);
            gate.enter(request.stage, c);
            try {
                expected(request, gate, c);
                c.setInstanceFollowRedirects(false);
                c.setUseCaches(false);
                c.setConnectTimeout(request.stage == Stage.IDENTITY ? 4500 : 12000);
                c.setReadTimeout(15000);
                for (Map.Entry<String,String> header : request.headers.entrySet()) {
                    c.setRequestProperty(header.getKey(), header.getValue());
                }
                gate.check(request.stage);
                if (request.body != null) {
                    c.setRequestMethod("POST");
                    c.setDoOutput(true);
                    c.setFixedLengthStreamingMode(request.body.length);
                    try (OutputStream out = c.getOutputStream()) { out.write(request.body); }
                }
                int status = c.getResponseCode();
                expected(request, gate, c);
                if (denial(status) == null) gate.check(request.stage);
                if (status < 200 || status >= 300) return new Response(status, new byte[0], Collections.emptyMap());
                Map<String, String> headers = new HashMap<>();
                for (String name : new String[]{"Content-Length", "Content-Encoding", "Content-Range", "Content-Type", "ETag",
                        "X-Plex-Container-Start", "X-Plex-Container-Total-Size"}) {
                    if (request.stage == Stage.PLAYBACK) {
                        int matches = 0;
                        for (Map.Entry<String, List<String>> field : c.getHeaderFields().entrySet()) {
                            if (name.equalsIgnoreCase(field.getKey())) matches += field.getValue().size();
                        }
                        if (matches > 1) throw new Problem(request.stage, Kind.INVALID);
                    }
                    String value = c.getHeaderField(name);
                    if (value != null) headers.put(name, value);
                }
                if (c.getContentLengthLong() > request.maxBytes ||
                        (request.stage == Stage.PLAYBACK && status != 206) ||
                        !"identity".equalsIgnoreCase(headers.getOrDefault("Content-Encoding", "identity"))) {
                    throw new Problem(request.stage, Kind.INVALID);
                }
                ByteArrayOutputStream output = new ByteArrayOutputStream();
                try (InputStream stream = c.getInputStream()) {
                    byte[] block = new byte[16384];
                    int count;
                    while ((count = stream.read(block)) != -1) {
                        gate.check(request.stage);
                        if (count <= 0 || count > request.maxBytes - output.size()) throw new Problem(request.stage, Kind.INVALID);
                        output.write(block, 0, count);
                    }
                }
                return new Response(status, output.toByteArray(), headers);
            } finally {
                gate.exit(c);
                try { c.disconnect(); } catch (RuntimeException ignored) { }
            }
        }
    }

    private final Transport transport;
    private final Deque<Receipt> journal = new ArrayDeque<>();
    private volatile long journalEpoch;
    PlexWire(Transport transport) { this.transport = transport; }
    synchronized List<Receipt> receipts() { return new ArrayList<>(journal); }
    synchronized void reset() { journalEpoch++; journal.clear(); }
    private synchronized void record(long epoch, Stage stage, Kind result, int status) {
        if (journalEpoch != epoch) return;
        if (journal.size() == 64) journal.removeFirst();
        journal.addLast(new Receipt(stage, result, status));
    }

    Response send(Gate gate, Stage stage, URI url, String client, String token, byte[] body) throws Problem {
        return send(gate, stage, url, client, token, body, Collections.emptyMap());
    }
    Response send(Gate gate, Stage stage, URI url, String client, String token, byte[] body,
                  Map<String, String> extra) throws Problem {
        long epoch = journalEpoch;
        int status = 0;
        try {
            gate.check(stage);
            Request request = new Request(stage, url, client, token, body, extra);
            Response response = transport.send(request, gate);
            status = response.status;
            Kind refusal = denial(status);
            if (refusal != null) throw new Problem(stage, refusal);
            gate.check(stage);
            if (status >= 300 && status < 400) throw new Problem(stage, Kind.UNSAFE);
            if (status == 412 && stage == Stage.PLAYBACK) throw new Problem(stage, Kind.VERSION);
            if (status == 429) throw new Problem(stage, Kind.LIMITED);
            if (status >= 500) throw new Problem(stage, Kind.NETWORK);
            if (status < 200 || status >= 300) throw new Problem(stage, Kind.REJECTED);
            if (response.data.length > request.maxBytes ||
                    !"identity".equalsIgnoreCase(response.headers.getOrDefault("Content-Encoding", "identity")) ||
                    (stage == Stage.PLAYBACK ? status != 206 : status != 200 && status != 201)) {
                throw new Problem(stage, Kind.INVALID);
            }
            record(epoch, stage, Kind.ACCEPTED, status);
            if (stage == Stage.IDENTITY || stage == Stage.VERIFY) {
                // Validation happens after transport, possibly after a disconnect. Only the
                // generation that issued this response may append a diagnostic about it.
                int code = status;
                return new Response(code, response.data, response.headers, () -> {
                    if (gate.open()) record(epoch, stage, Kind.MISMATCH, code);
                });
            }
            return response;
        } catch (Problem error) {
            record(epoch, stage, error.kind, status);
            throw error;
        } catch (Exception ignored) {
            Problem error = new Problem(stage, gate.open() ? Kind.NETWORK : Kind.CANCELLED);
            record(epoch, stage, error.kind, status);
            throw error;
        }
    }
    static boolean validUrl(URI uri) {
        return uri != null && "https".equals(uri.getScheme()) && uri.getHost() != null &&
                uri.getUserInfo() == null && uri.getFragment() == null && uri.getRawAuthority() != null &&
                !uri.getRawAuthority().contains("%") &&
                (uri.getPort() == -1 || uri.getPort() > 0 && uri.getPort() <= 65535);
    }
    static URI server(String value) {
        try {
            if (value.length() > 2048 || value.indexOf('\\') >= 0) return null;
            URI url = URI.create(value);
            if (!validUrl(url) || url.getRawQuery() != null ||
                    !("".equals(url.getRawPath()) || "/".equals(url.getRawPath()))) return null;
            if (ACCOUNT.getHost().equalsIgnoreCase(url.getHost()) || HOME.getHost().equalsIgnoreCase(url.getHost())) return null;
            return URI.create("https://" + url.getRawAuthority());
        } catch (IllegalArgumentException rejected) { return null; }
    }
    // Only a single strong, quoted, bounded ASCII entity-tag can be reflected in If-Match.
    static boolean strongTag(String value) {
        return value != null && value.matches("\"[\\x21\\x23-\\x7E]{1,254}\"");
    }
    static boolean identifier(String value) { return value != null && value.matches("[A-Za-z0-9._-]{1,160}"); }
    static String checkedToken(String value, Stage stage) throws Problem {
        if (value == null || !value.matches("[\\x21-\\x7E]{1,32768}")) throw new Problem(stage, Kind.INVALID);
        return value;
    }
    static String digits(Object value, Stage stage) throws Problem {
        String id = scalar(value);
        if (!id.matches("[0-9]{1,24}")) throw new Problem(stage, Kind.INVALID);
        return id;
    }
    static String scalar(Object value) {
        if (value instanceof Integer || value instanceof Long) return value.toString();
        return value instanceof String ? (String)value : "";
    }
    static String text(byte[] data, Stage stage) throws Problem {
        try { return StandardCharsets.UTF_8.newDecoder().decode(ByteBuffer.wrap(data)).toString().trim(); }
        catch (Exception invalid) { throw new Problem(stage, Kind.INVALID); }
    }
    static Object json(byte[] data, Stage stage) throws Problem {
        try {
            String input = text(data, stage);
            boolean quoted = false, escaped = false;
            int depth = 0;
            for (int i = 0; i < input.length(); i++) {
                char c = input.charAt(i);
                if (quoted && escaped) escaped = false;
                else if (c == '"') quoted = !quoted;
                else if (quoted && c == '\\') escaped = true;
                else if (!quoted && (c == '[' || c == '{')) { if (++depth > 48) throw new Problem(stage, Kind.INVALID); }
                else if (!quoted && (c == ']' || c == '}')) depth--;
                else if (!quoted && (c == '\'' || c == '/' || c == '#')) throw new Problem(stage, Kind.INVALID);
            }
            JSONTokener reader = new JSONTokener(input);
            Object value = reader.nextValue();
            if (depth != 0 || quoted || reader.nextClean() != 0) throw new Problem(stage, Kind.INVALID);
            return value;
        } catch (JSONException ignored) { throw new Problem(stage, Kind.INVALID); }
    }
    static JSONObject object(Response response, Stage stage) throws Problem {
        Object root = json(response.data, stage);
        if (!(root instanceof JSONObject)) throw new Problem(stage, Kind.INVALID);
        return (JSONObject)root;
    }
}
