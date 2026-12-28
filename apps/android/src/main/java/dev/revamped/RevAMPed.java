package dev.revamped;

import android.app.Application;
import android.content.SharedPreferences;
import android.net.Uri;
import android.os.Handler;
import android.os.Looper;

import java.io.*;
import java.nio.charset.StandardCharsets;
import java.nio.file.Files;
import java.util.*;
import java.util.concurrent.*;
import java.util.concurrent.atomic.AtomicBoolean;

/** One process authority. The UI observes committed scopes, never the prior user's in-flight work. */
public final class RevAMPed extends Application {
    final Handler main = new Handler(Looper.getMainLooper());
    final ExecutorService io = Executors.newSingleThreadExecutor();
    final ThreadPoolExecutor preparing = new ThreadPoolExecutor(1, 1, 0L, TimeUnit.MILLISECONDS,
            new LinkedBlockingQueue<>());
    final Set<Runnable> listeners = new LinkedHashSet<>();
    final Set<Runnable> playheadListeners = new LinkedHashSet<>();
    SharedPreferences settings;
    Player player;
    Vault vault;
    private final Vault.Consent consent = new Vault.Consent();
    Library library;
    private Library deviceLibrary;
    ConnectedServices services;
    boolean opening, studyRequested, writeFailed;
    int pending;
    private long revision;
    String openingError, report, transfer;
    AtomicBoolean cancelJob;
    Prism prism;

    @Override public void onCreate() {
        super.onCreate();
        settings = getSharedPreferences("interface-v1", MODE_PRIVATE);
        player = new Player(this);
        services = ServiceFactory.create(this);
        open(settings.getBoolean("study", false));
    }
    void publish() {
        if (player != null) player.reconcileNext();
        for (Runnable listener : new ArrayList<>(listeners)) listener.run();
    }
    private String asset(String name) throws IOException {
        try (InputStream in = getAssets().open(name); ByteArrayOutputStream bytes = new ByteArrayOutputStream()) {
            byte[] buffer = new byte[4096];
            int n;
            while ((n = in.read(buffer)) != -1) bytes.write(buffer, 0, n);
            return new String(bytes.toByteArray(), StandardCharsets.UTF_8);
        }
    }
    void open(boolean study) {
        if (library != null && library.connected) return;
        if (opening || cancelJob != null || writeFailed || pending > 0) return;
        if (library != null) {
            player.pause();
            player.cancelSleep();
            player.unload();
            if (pending != 0) {
                // The final playhead snapshot must settle before this scope can be retired.
                io.execute(() -> main.post(() -> { if (!writeFailed) open(study); }));
                return;
            }
        }
        studyRequested = study;
        library = null;
        opening = true;
        openingError = report = transfer = null;
        publish();
        io.execute(() -> {
            try {
                Vault storage = new Vault(new File(getNoBackupFilesDir(), "v1"),
                        new File(getCacheDir(), "tones"), asset("study-v1.json"), consent);
                Prism tokens = new Prism(asset("prism-v1.json"));
                Library loaded = storage.load(study);
                main.post(() -> {
                    vault = storage;
                    prism = tokens;
                    library = loaded;
                    settings.edit().putBoolean("study", study).apply();
                    opening = false;
                    if (library.history.prune(ListeningHistory.today())) save();
                    publish();
                });
            } catch (Exception error) {
                main.post(() -> {
                    opening = false;
                    openingError = "Your library couldn’t open. Its saved copy hasn’t been replaced.";
                    publish();
                });
            }
        });
    }

    // Only a completely verified remote catalog can replace the visible source. Keep the device
    // collection intact. Its final playback checkpoint must be durable before leaving it.
    void present(Library catalog, java.util.function.BooleanSupplier current, Runnable refused) {
        if (!current.getAsBoolean()) return;
        if (catalog == null || !catalog.connected || catalog.tracks.isEmpty() || services == null ||
                library == null || library.study || library.connected || cancelJob != null || writeFailed) {
            refused.run(); return;
        }
        player.pause();
        if (pending > 0) {
            io.execute(() -> main.post(() -> present(catalog, current, refused)));
            return;
        }
        player.cancelSleep();
        player.unload();
        library.queue.forgetUndo();
        deviceLibrary = library;
        library = catalog;
        report = null;
        publish();
    }
    void returnToDevice() {
        if (library == null || !library.connected) return;
        player.cancelSleep();
        player.unload();
        library = deviceLibrary;
        deviceLibrary = null;
        report = null;
        publish();
    }

    void collectHistory(boolean on) {
        if (library == null || on && writeFailed) return;
        if (!library.connected) consent.set(library.study, on);
        library.history.collect(on);
        player.restartObservation();
        changed();
    }

    void save() {
        if (library == null || library.connected) return;
        library.history.prune(ListeningHistory.today());
        Library snapshot = library.copy();
        long version = ++revision;
        pending++;
        io.execute(() -> {
            try {
                vault.save(snapshot);
                main.post(() -> finishWrite(version, false));
            } catch (Exception ignored) {
                main.post(() -> finishWrite(version, true));
            }
        });
    }
    private void finishWrite(long version, boolean failed) {
        pending--;
        if (version != revision) return;
        boolean previous = writeFailed;
        writeFailed = failed;
        if (failed && library != null && !library.connected) {
            consent.set(library.study, false);
            library.history.collect(false);
            player.restartObservation();
        }
        if (previous || failed) publish();
    }
    void changed() { save(); publish(); }

    void importFiles(List<Uri> files) {
        if (library == null || library.study || library.connected || cancelJob != null || files.isEmpty()) return;
        Library scope = library;
        AtomicBoolean cancel = begin("Importing music");
        io.execute(() -> {
            int failed = 0;
            List<Track> imported = new ArrayList<>();
            for (Uri uri : files) {
                if (cancel.get()) break;
                try {
                    Track track = PersonalImport.copy(getContentResolver(), uri, vault, cancel);
                    imported.add(track);
                } catch (InterruptedIOException interrupted) {
                    if (cancel.get()) break;
                    failed++;
                } catch (Exception unavailable) { failed++; }
            }
            int errors = failed;
            main.post(() -> {
                if (library != scope || cancelJob != cancel) return;
                int count = 0;
                for (Track t : imported) {
                    if (!library.tracks.containsKey(t.id)) count++;
                    library.tracks.put(t.id, t);
                    library.unavailable.remove(t.id);
                    player.verifiedLocalCopy(t.id);
                }
                String result = (cancel.get() ? "Stopped. " : "") + count + " added · " +
                        (imported.size() - count) + " already here · " + errors + " unavailable";
                if (errors > 0) result += ". Check free space and choose readable, unprotected audio up to 512 MiB each.";
                end(result);
                changed();
            });
        });
    }

    private AtomicBoolean begin(String message) {
        cancelJob = new AtomicBoolean();
        transfer = message;
        report = null;
        publish();
        return cancelJob;
    }
    private void end(String result) { report = result; transfer = null; cancelJob = null; }

    void retain(String reason, List<String> selection) {
        if (cancelJob != null || library == null || !library.study || selection.isEmpty()) return;
        Library scope = library;
        List<String> snapshot = Collections.unmodifiableList(new ArrayList<>(selection));
        Library.Playlist list = reason.startsWith("playlist/") ? library.playlists.get(reason.substring(9)) : null;
        String snapshotName = list != null && list.ids().equals(snapshot) ? list.name : null;
        Set<String> unique = new LinkedHashSet<>(selection);
        if (!library.tracks.keySet().containsAll(unique)) return;
        Map<String, Track> tracks = new HashMap<>(scope.tracks);
        AtomicBoolean cancel = begin("Preparing " + unique.size() + " offline tones");
        io.execute(() -> {
            Map<String, String> verified = new HashMap<>();
            boolean failed = false;
            for (String id : unique) {
                if (cancel.get()) break;
                try {
                    verified.put(id, vault.retain(tracks.get(id)));
                    String progress = verified.size() + " of " + unique.size() + " verified";
                    main.post(() -> {
                        if (cancelJob == cancel) { transfer = progress; publish(); }
                    });
                } catch (IOException error) { failed = true; break; }
            }
            boolean incomplete = failed;
            main.post(() -> {
                if (library != scope || cancelJob != cancel) return;
                if (cancel.get() || incomplete) {
                    end(cancel.get() ? "Stopped. Earlier downloads are unchanged." :
                            "Couldn’t verify every copy. Check storage and try again.");
                    publish();
                } else {
                    library.pins.put(reason, snapshot);
                    if (snapshotName != null) library.savedNames.put(reason, snapshotName);
                    library.digests.putAll(verified);
                    library.digests.keySet().retainAll(library.retained());
                    library.damaged.removeAll(verified.keySet());
                    verified.keySet().forEach(player::verifiedLocalCopy);
                    end("Saved for offline playback.");
                    changed();
                }
                collectUnused();
            });
        });
    }
    void unpin(String key) {
        if (cancelJob != null || library == null || !library.study) return;
        library.pins.remove(key);
        library.savedNames.remove(key);
        library.digests.keySet().retainAll(library.retained());
        library.damaged.retainAll(library.retained());
        changed();
        collectUnused();
    }
    // Cleanup only after a successful manifest commit. Retire active files after playback releases them.
    void collectUnused() {
        if (library == null || !library.study || cancelJob != null || writeFailed) return;
        Library scope = library;
        long commit = revision;
        io.execute(() -> main.post(() -> {
            if (library != scope || pending > 0 || revision != commit || writeFailed || cancelJob != null) return;
            Set<String> retained = library.retained();
            List<File> obsolete = new ArrayList<>();
            for (Track t : library.tracks.values()) {
                if (!retained.contains(t.id) && t != library.current()) obsolete.add(vault.retained(t));
            }
            io.execute(() -> {
                for (File file : obsolete) {
                    try { Files.deleteIfExists(file.toPath()); }
                    catch (IOException ignored) { /* A subsequent clean run can reclaim this study file. */ }
                }
            });
        }));
    }
    void clearCache() {
        if (library == null || !library.study || cancelJob != null) return;
        Track current = library.current();
        List<Track> candidates = new ArrayList<>(library.tracks.values());
        begin("Clearing disposable tones");
        preparing.execute(() -> {
            int n = 0;
            for (Track track : candidates) {
                if (track == current) continue;
                try { if (Files.deleteIfExists(vault.cached(track).toPath())) n++; }
                catch (IOException ignored) { /* Preserve remaining files. */ }
            }
            String message = n + " disposable copies removed. Retained music is untouched.";
            main.post(() -> { end(message); publish(); });
        });
    }
}
