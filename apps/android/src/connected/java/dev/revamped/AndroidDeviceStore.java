package dev.revamped;

import android.content.Context;
import android.os.Build;
import android.security.keystore.KeyGenParameterSpec;
import android.security.keystore.KeyProperties;

import org.json.JSONObject;
import java.io.File;
import java.nio.charset.StandardCharsets;
import java.nio.file.Files;
import java.security.KeyPair;
import java.security.KeyPairGenerator;
import java.security.KeyStore;
import java.security.PrivateKey;
import java.security.spec.ECGenParameterSpec;
import java.util.Arrays;
import java.util.UUID;
import javax.crypto.Cipher;
import javax.crypto.KeyGenerator;
import javax.crypto.SecretKey;
import javax.crypto.spec.GCMParameterSpec;

import static dev.revamped.PlexWire.*;

/** Android-only non-exportable signer and AES-GCM protection for the bootstrap account. */
final class AndroidDeviceStore implements PlexDevice.Store {
    private static final String KEYSTORE = "AndroidKeyStore";
    private static final String SIGN = "dev.revamped.plex.device.v1";
    private static final String WRAP = "dev.revamped.plex.bootstrap.v1";
    private final File protectedAccount;
    private final File installation;
    AndroidDeviceStore(Context app) {
        protectedAccount = new File(app.getNoBackupFilesDir(), "connection-v1.bin");
        installation = new File(app.getNoBackupFilesDir(), "installation-v1");
    }
    @Override public boolean saved() { return protectedAccount.isFile(); }
    private KeyStore keys() throws Exception {
        KeyStore keys = KeyStore.getInstance(KEYSTORE);
        keys.load(null);
        return keys;
    }
    @Override public synchronized PlexDevice.Device open(boolean create) throws Problem {
        if (Build.VERSION.SDK_INT < 33) throw new Problem(Stage.REGISTER, Kind.UNSUPPORTED);
        try {
            KeyStore keys = keys();
            if (!keys.containsAlias(SIGN)) {
                if (!create || saved()) throw new Problem(Stage.REGISTER, Kind.STORAGE);
                try {
                    KeyPairGenerator generator = KeyPairGenerator.getInstance("EC", KEYSTORE);
                    generator.initialize(new KeyGenParameterSpec.Builder(SIGN,
                            KeyProperties.PURPOSE_SIGN | KeyProperties.PURPOSE_VERIFY)
                            .setAlgorithmParameterSpec(new ECGenParameterSpec("ed25519"))
                            .setDigests(KeyProperties.DIGEST_NONE).build());
                    generator.generateKeyPair();
                } catch (Exception unsupported) { throw new Problem(Stage.REGISTER, Kind.UNSUPPORTED); }
            }
            KeyPair key = new KeyPair(keys.getCertificate(SIGN).getPublicKey(), (PrivateKey)keys.getKey(SIGN, null));
            if (!installation.isFile()) {
                if (!create || saved()) throw new Problem(Stage.REGISTER, Kind.STORAGE);
                Vault.write(installation, UUID.randomUUID().toString().getBytes(StandardCharsets.US_ASCII));
            }
            if (installation.length() != 36) throw new Problem(Stage.REGISTER, Kind.STORAGE);
            String client = UUID.fromString(new String(Files.readAllBytes(installation.toPath()), StandardCharsets.US_ASCII)).toString();
            if (!saved() && create) {
                return new PlexDevice.Device(client, UUID.randomUUID().toString(), key, null, null, 0);
            }
            if (!saved() || protectedAccount.length() > 131072) throw new Problem(Stage.REGISTER, Kind.STORAGE);
            byte[] envelope = Files.readAllBytes(protectedAccount.toPath());
            if (envelope.length < 29) throw new Problem(Stage.REGISTER, Kind.STORAGE);
            Cipher cipher = Cipher.getInstance("AES/GCM/NoPadding");
            cipher.init(Cipher.DECRYPT_MODE, keys.getKey(WRAP, null), new GCMParameterSpec(128, envelope, 0, 12));
            cipher.updateAAD((WRAP + client).getBytes(StandardCharsets.US_ASCII));
            byte[] plain = cipher.doFinal(envelope, 12, envelope.length - 12);
            try {
                JSONObject data = new JSONObject(new String(plain, StandardCharsets.UTF_8));
                String kid = UUID.fromString(data.getString("kid")).toString();
                PlexDevice.Device device = new PlexDevice.Device(client, kid, key, digits(data.opt("owner"), Stage.OWNER),
                        checkedToken(data.getString("token"), Stage.OWNER), data.getLong("expires"));
                if (!device.jwk().getString("x").equals(data.getString("x"))) throw new Problem(Stage.OWNER, Kind.STORAGE);
                return device;
            } finally { Arrays.fill(plain, (byte)0); }
        } catch (Problem problem) { throw problem; }
        catch (Exception unavailable) { throw new Problem(Stage.REGISTER, Kind.STORAGE); }
    }
    @Override public synchronized void install(Gate gate, PlexDevice.Device previous,
                                                PlexDevice.Device device) throws Problem {
        gate.check(Stage.OWNER);
        requireCurrent(previous);
        try {
            KeyStore keys = keys();
            SecretKey wrapping;
            if (keys.containsAlias(WRAP)) wrapping = (SecretKey)keys.getKey(WRAP, null);
            else {
                KeyGenerator generator = KeyGenerator.getInstance(KeyProperties.KEY_ALGORITHM_AES, KEYSTORE);
                generator.init(new KeyGenParameterSpec.Builder(WRAP, KeyProperties.PURPOSE_ENCRYPT |
                        KeyProperties.PURPOSE_DECRYPT).setBlockModes(KeyProperties.BLOCK_MODE_GCM)
                        .setEncryptionPaddings(KeyProperties.ENCRYPTION_PADDING_NONE)
                        .setKeySize(256).setRandomizedEncryptionRequired(true).build());
                wrapping = generator.generateKey();
            }
            Cipher cipher = Cipher.getInstance("AES/GCM/NoPadding");
            cipher.init(Cipher.ENCRYPT_MODE, wrapping);
            cipher.updateAAD((WRAP + device.client).getBytes(StandardCharsets.US_ASCII));
            byte[] nonce = cipher.getIV();
            if (nonce.length != 12) throw new Problem(Stage.OWNER, Kind.STORAGE);
            byte[] plain = new JSONObject().put("kid", device.kid).put("x", device.jwk().getString("x"))
                    .put("owner", device.owner).put("token", device.token).put("expires", device.expires)
                    .toString().getBytes(StandardCharsets.UTF_8);
            try {
                byte[] encrypted = cipher.doFinal(plain);
                byte[] result = Arrays.copyOf(nonce, 12 + encrypted.length);
                System.arraycopy(encrypted, 0, result, 12, encrypted.length);
                publish(gate, protectedAccount, result);
            } finally { Arrays.fill(plain, (byte)0); }
        } catch (Problem cancelled) { throw cancelled; }
        catch (Exception unavailable) { throw new Problem(Stage.OWNER, Kind.STORAGE); }
    }
    static void publish(Gate gate, File destination, byte[] envelope) throws java.io.IOException {
        File staging = File.createTempFile("account-", ".pending", destination.getParentFile());
        try {
            Vault.write(staging, envelope);
            // Cancellation either wins before the atomic rename or sees a committed account.
            // KeyStore, encryption, verification and disk flush all happen outside this lock.
            synchronized (gate) {
                gate.check(Stage.OWNER);
                Vault.promote(staging, destination);
            }
        } finally {
            try { Files.deleteIfExists(staging.toPath()); } catch (java.io.IOException ignored) { }
        }
    }
    @Override public synchronized void clear() throws Problem {
        try {
            KeyStore keys = keys();
            keys.deleteEntry(WRAP);
            keys.deleteEntry(SIGN);
            Files.deleteIfExists(protectedAccount.toPath());
        } catch (Exception unavailable) { throw new Problem(Stage.OWNER, Kind.STORAGE); }
    }
}
