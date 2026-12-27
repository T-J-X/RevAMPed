package dev.revamped;

import java.net.URI;
import java.nio.charset.StandardCharsets;
import java.security.*;
import java.time.Instant;
import java.util.*;
import java.util.function.LongSupplier;
import org.json.*;

import static dev.revamped.PlexWire.*;

/** The bootstrap identity has one purpose after sign-in, opening the Home directory. */
final class PlexDevice {
    interface Store {
        boolean saved();
        Device open(boolean create) throws Problem;
        void clear() throws Problem;

        default void requireCurrent(Device predecessor) throws Problem {
            Device stored = saved() ? open(false) : null;
            if (!(stored == null ? predecessor == null : stored.sameAccess(predecessor))) {
                throw new Problem(Stage.OWNER, Kind.CANCELLED);
            }
        }
        // In-memory stores can undo a cancelled write by object identity. Durable stores
        // override install and publish an already-staged envelope at the commit point.
        default void commit(Device device) throws Problem { throw new Problem(Stage.OWNER, Kind.STORAGE); }
        default void install(Gate gate, Device previous, Device next) throws Problem {
            synchronized (this) {
                requireCurrent(previous);
                gate.check(Stage.OWNER);
                try {
                    commit(next);
                    requireCurrent(next);
                    gate.check(Stage.OWNER);
                } catch (Problem | RuntimeException failure) {
                    if (saved() && open(false) == next) {
                        if (previous == null) clear(); else commit(previous);
                    }
                    if (failure instanceof Problem) throw (Problem)failure;
                    throw new Problem(Stage.OWNER, Kind.STORAGE);
                }
            }
        }
    }
    static final class Device {
        final String client, kid, owner, token;
        final long expires;
        private final KeyPair key;
        Device(String client, String kid, KeyPair key, String owner, String token, long expires) {
            this.client = client; this.kid = kid; this.key = key;
            this.owner = owner; this.token = token; this.expires = expires;
        }
        private boolean sameAccess(Device other) {
            return other != null && client.equals(other.client) && kid.equals(other.kid) &&
                    Objects.equals(owner, other.owner) && Objects.equals(token, other.token) && expires == other.expires;
        }
        Device authorized(String owner, String token, long expiry) {
            return new Device(client, kid, key, owner, token, expiry);
        }
        JSONObject jwk() throws Problem {
            try {
                // RFC 8410 Ed25519 SubjectPublicKeyInfo, no algorithm parameters.
                byte[] encoded = key.getPublic().getEncoded();
                byte[] prefix = {0x30,0x2a,0x30,0x05,0x06,0x03,0x2b,0x65,0x70,0x03,0x21,0x00};
                if (encoded == null || encoded.length != prefix.length + 32 ||
                        !Arrays.equals(prefix, Arrays.copyOf(encoded, prefix.length))) throw new GeneralSecurityException();
                return new JSONObject().put("kty", "OKP").put("crv", "Ed25519")
                        .put("x", encode(Arrays.copyOfRange(encoded, prefix.length, encoded.length)))
                        .put("kid", kid).put("alg", "EdDSA");
            } catch (Exception unsupported) { throw new Problem(Stage.REGISTER, Kind.UNSUPPORTED); }
        }
        String jwt(long now, String nonce) throws Problem {
            try {
                JSONObject header = new JSONObject().put("kid", kid).put("alg", "EdDSA").put("typ", "JWT");
                JSONObject claims = new JSONObject().put("aud", "plex.tv").put("iss", client)
                        .put("iat", now).put("exp", now + 300);
                if (nonce != null) claims.put("nonce", nonce).put("scope", "username");
                String input = encode(utf8(header.toString())) + "." + encode(utf8(claims.toString()));
                Signature signer = Signature.getInstance("Ed25519");
                signer.initSign(key.getPrivate());
                signer.update(utf8(input));
                return input + "." + encode(signer.sign());
            } catch (Exception unsupported) { throw new Problem(Stage.REGISTER, Kind.UNSUPPORTED); }
        }
    }
    static final class Challenge {
        final Device device;
        final String pin;
        final long expires;
        private final String code;
        Challenge(Device device, String pin, String code, long expires) {
            this.device = device; this.pin = pin; this.code = code; this.expires = expires;
        }
        URI hostedPage() {
            return URI.create("https://app.plex.tv/auth#?clientID=" + device.client + "&code=" + code +
                    "&context%5Bdevice%5D%5Bproduct%5D=RevAMPed");
        }
    }

    private final PlexWire wire;
    private final LongSupplier clock;
    final Store store;
    PlexDevice(PlexWire wire, Store store, LongSupplier seconds) {
        this.wire = wire; this.store = store; this.clock = seconds;
    }
    private static byte[] utf8(String value) { return value.getBytes(StandardCharsets.UTF_8); }
    private static String encode(byte[] value) { return Base64.getUrlEncoder().withoutPadding().encodeToString(value); }
    private static byte[] objectBytes(String key, Object value) throws Problem {
        try { return utf8(new JSONObject().put(key, value).toString()); }
        catch (JSONException bad) { throw new Problem(Stage.REFRESH, Kind.INVALID); }
    }
    Challenge begin(Gate gate) throws Problem {
        gate.check(Stage.REGISTER);
        Device device = store.open(true);
        if (device.owner != null || device.token != null) throw new Problem(Stage.REGISTER, Kind.LOCKED);
        device.jwt(clock.getAsLong(), null); // Require a working device signer before registration.
        byte[] body;
        try { body = utf8(new JSONObject().put("jwk", device.jwk()).put("strong", true).toString()); }
        catch (JSONException invalid) { throw new Problem(Stage.REGISTER, Kind.INVALID); }
        Response reply = wire.send(gate, Stage.REGISTER, ACCOUNT.resolve("/api/v2/pins"), device.client, null, body);
        JSONObject result = object(reply, Stage.REGISTER);
        String id = digits(result.opt("id"), Stage.REGISTER);
        String code = scalar(result.opt("code"));
        if (!code.matches("[A-Za-z0-9_-]{5,256}") || id.matches("0+")) throw new Problem(Stage.REGISTER, Kind.INVALID);
        long now = clock.getAsLong();
        long end;
        try {
            end = result.has("expiresAt") ? Instant.parse(result.getString("expiresAt")).getEpochSecond() :
                    now + result.getInt("expiresIn");
        } catch (Exception invalid) { throw new Problem(Stage.REGISTER, Kind.INVALID); }
        if (end <= now) throw new Problem(Stage.REGISTER, Kind.EXPIRED);
        return new Challenge(device, id, code, Math.min(now + 900, end));
    }
    Device poll(Gate gate, Challenge challenge) throws Problem {
        gate.check(Stage.POLL);
        long now = clock.getAsLong();
        if (now >= challenge.expires) throw new Problem(Stage.POLL, Kind.EXPIRED);
        Device device = challenge.device;
        String signature = device.jwt(now, null);
        Response reply = wire.send(gate, Stage.POLL, ACCOUNT.resolve("/api/v2/pins/" + challenge.pin +
                "?deviceJWT=" + signature), device.client, null, null);
        JSONObject payload = object(reply, Stage.POLL);
        if (payload.has("id") && !challenge.pin.equals(digits(payload.opt("id"), Stage.POLL))) {
            throw new Problem(Stage.POLL, Kind.MISMATCH);
        }
        if (clock.getAsLong() >= challenge.expires) throw new Problem(Stage.POLL, Kind.EXPIRED);
        if (payload.isNull("authToken")) return null;
        String token = checkedToken(scalar(payload.opt("authToken")), Stage.POLL);
        return verify(gate, device, token);
    }
    Device restore(Gate gate) throws Problem {
        gate.check(Stage.OWNER);
        Device device = store.open(false);
        if (device.owner == null || device.token == null) throw new Problem(Stage.OWNER, Kind.LOCKED);
        if (device.expires > clock.getAsLong() + 300) {
            try { return verify(gate, device, device.token); }
            catch (Problem failure) {
                if (failure.kind != Kind.DENIED) throw failure;
                gate.check(Stage.OWNER);
            }
        }
        return refresh(gate, device);
    }
    Device refresh(Gate gate, Device device) throws Problem {
        if (device.owner == null) throw new Problem(Stage.REFRESH, Kind.LOCKED);
        long started = clock.getAsLong();
        Response challenge = wire.send(gate, Stage.NONCE, ACCOUNT.resolve("/api/v2/auth/nonce"), device.client, null, null);
        String nonce = checkedToken(scalar(object(challenge, Stage.NONCE).opt("nonce")), Stage.NONCE);
        if (nonce.length() > 512 || clock.getAsLong() - started >= 300) throw new Problem(Stage.NONCE, Kind.EXPIRED);
        byte[] body = objectBytes("jwt", device.jwt(clock.getAsLong(), nonce));
        Response exchanged = wire.send(gate, Stage.REFRESH, ACCOUNT.resolve("/api/v2/auth/token"),
                device.client, null, body);
        return verify(gate, device, checkedToken(scalar(object(exchanged, Stage.REFRESH).opt("auth_token")), Stage.REFRESH));
    }
    private Device verify(Gate gate, Device device, String token) throws Problem {
        Response user = wire.send(gate, Stage.OWNER, ACCOUNT.resolve("/api/v2/user"), device.client, token, null);
        String owner = digits(object(user, Stage.OWNER).opt("id"), Stage.OWNER);
        if (device.owner != null && !device.owner.equals(owner)) throw new Problem(Stage.OWNER, Kind.MISMATCH);
        if (token.equals(device.token)) {
            synchronized (store) {
                store.requireCurrent(device);
                gate.check(Stage.OWNER);
            }
            return device;
        }
        long now = clock.getAsLong();
        // A JWT expiry hint can only shorten the refresh interval. Online identity is authoritative.
        long expires = now + 7 * 86400L;
        try {
            String[] parts = token.split("\\.");
            if (parts.length == 3) {
                Object claims = json(Base64.getUrlDecoder().decode(parts[1]), Stage.OWNER);
                if (claims instanceof JSONObject) expires = Math.min(expires, ((JSONObject)claims).optLong("exp", expires));
            }
        } catch (Exception ignored) { /* No client-side identity decision is derived from claims. */ }
        if (expires <= now) throw new Problem(Stage.OWNER, Kind.EXPIRED);
        Device approved = device.authorized(owner, token, expires);
        store.install(gate, device.token == null ? null : device, approved);
        return approved;
    }
}
