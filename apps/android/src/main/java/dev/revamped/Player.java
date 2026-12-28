package dev.revamped;

import android.content.*;
import android.media.*;
import android.os.PowerManager;
import android.os.SystemClock;

import java.io.File;
import java.io.FileInputStream;
import java.io.IOException;
import java.util.List;

/** Main-thread transport. Native callbacks must match the current generation and occurrence. */
final class Player {
    private static final String MISSING_SAVED = "Saved copy unavailable. Choose another recording in Library.";
    private static final String ONLINE_UNAVAILABLE = "Online playback unavailable. Check Connected Services or try another recording.";
    private final RevAMPed app;
    final SoundEngine sound;
    private final AudioManager audio;
    private final AudioAttributes attributes = new AudioAttributes.Builder()
            .setUsage(AudioAttributes.USAGE_MEDIA).setContentType(AudioAttributes.CONTENT_TYPE_MUSIC).build();
    private final AudioFocusRequest focus;
    private MediaPlayer media;
    private ConnectedServices.OnlineSource remote;
    private boolean preparingRemote;
    private boolean ownsFocus, registered, buffering;
    private PendingSeek pendingSeek;
    private long traversal;
    private long localCopyRevision;
    private volatile long serial;
    private String bound;
    boolean wanted, playing;
    String failure, delivered;
    private String sleepTarget;
    long sleepUntil;
    String sleepMode;
    private final Runnable expiry = this::expire;
    private final Runnable sample = new Runnable() {
        @Override public void run() {
            if (!playing || !hasTrack() || !app.library.history.enabled()) return;
            observe();
            app.main.postDelayed(this, 500);
        }
    };
    private void observe() {
        if (!hasTrack() || !app.library.history.enabled()) return;
        ListeningHistory history = app.library.history;
        try {
            if (!playing || buffering || media == null || !media.isPlaying()) {
                history.interrupt();
                return;
            }
            int position = media.getCurrentPosition();
            if (history.observe(queue().current(), app.library.current().durationMs, position,
                    SystemClock.elapsedRealtime(), SystemClock.uptimeMillis(), ListeningHistory.today())) {
                queue().positionMs = position;
                app.save();
            }
        } catch (IllegalStateException interrupted) { history.interrupt(); }
    }
    void restartObservation() {
        app.main.removeCallbacks(sample);
        if (hasTrack()) app.library.history.interrupt();
        if (playing && hasTrack() && app.library.history.enabled()) sample.run();
    }
    private void expire() { cancelSleep(); pause(); app.publish(); }
    private final Runnable checkpoint = new Runnable() {
        @Override public void run() {
            if (!playing) return;
            capture();
            app.save();
            app.main.postDelayed(this, 5000);
        }
    };
    private final BroadcastReceiver unplugged = new BroadcastReceiver() {
        @Override public void onReceive(Context context, Intent intent) {
            if (AudioManager.ACTION_AUDIO_BECOMING_NOISY.equals(intent.getAction())) pause();
        }
    };

    Player(RevAMPed app) {
        this.app = app;
        sound = new SoundEngine(app);
        audio = app.getSystemService(AudioManager.class);
        focus = new AudioFocusRequest.Builder(AudioManager.AUDIOFOCUS_GAIN)
                .setAudioAttributes(attributes).setWillPauseWhenDucked(true)
                .setOnAudioFocusChangeListener(change -> { if (change < 0) pause(); }, app.main)
                .build();
    }
    private Library.Queue queue() { return app.library.queue; }
    boolean hasTrack() { return app.library != null && app.library.current() != null; }
    String occurrence() { return hasTrack() ? queue().current().uid : ""; }
    long generation() { return serial; }
    // A live scrub keeps the same listening screen. PlaybackService uses
    // playing separately so the system clock is held at zero speed.
    boolean hasStarted() { return playing || pendingSeek != null && pendingSeek.live; }
    int position() {
        if (!hasTrack()) return 0;
        if (playing && media != null) {
            try { return Math.max(0, Math.min(media.getCurrentPosition(), app.library.current().durationMs)); }
            catch (IllegalStateException ignored) { return queue().positionMs; }
        }
        return queue().positionMs;
    }
    void capture() { if (hasTrack() && occurrence().equals(bound)) queue().positionMs = position(); }

    void replace(List<String> tracks) { replace(tracks, null); }
    boolean replace(List<String> tracks, java.util.Map<String, String> saved) {
        if (!app.library.acceptsQueue(tracks, saved)) return false;
        unload();
        cancelBoundary();
        app.library.history.resetPass();
        queue().replace(tracks, saved);
        app.save();
        play();
        return true;
    }
    void jump(String uid) {
        int index = Library.locate(queue().entries, uid);
        if (index < 0 || !app.library.dispatchable(queue().entries.get(index))) return;
        unload();
        cancelBoundary();
        app.library.history.resetPass();
        queue().select(uid);
        app.save();
        play();
    }
    Library.Entry adjacent(boolean forward) {
        if (!hasTrack()) return null;
        Library.Queue queue = queue();
        int index = queue.index + (forward ? 1 : -1);
        if (index < 0) return queue.current();
        if (index < queue.entries.size()) return queue.entries.get(index);
        return queue.repeat == 1 ? queue.entries.get(0) : null;
    }
    boolean canNext() { return hasTrack() && app.library.dispatchable(adjacent(true)); }
    void next() {
        if (!canNext()) return;
        boolean resume = wanted;
        unload();
        cancelBoundary();
        app.library.history.resetPass();
        queue().advance(false);
        app.save();
        if (resume) play(); else app.publish();
    }
    void previous() {
        if (!hasTrack()) return;
        if (position() > 3000 || queue().index == 0) { seek(0); return; }
        if (!app.library.dispatchable(adjacent(false))) return;
        boolean resume = wanted;
        unload();
        cancelBoundary();
        app.library.history.resetPass();
        queue().select(queue().entries.get(queue().index - 1).uid);
        app.save();
        if (resume) play(); else app.publish();
    }
    void seek(int ms) {
        if (!hasTrack() || !app.library.dispatchable(queue().current())) return;
        queue().positionMs = Math.max(0, Math.min(ms, app.library.current().durationMs - 1));
        if (media != null && playing) {
            clearBoundaryWait();
            discardNext();
            // Keep the play request and session, but stop the old playhead.
            // Further scrubs only replace the saved target while waiting.
            playing = false;
            app.main.removeCallbacks(checkpoint);
            restartObservation();
            try {
                media.pause();
                submitSeek(media, serial, true);
            } catch (RuntimeException e) { fail("Seeking failed. Play again to resume."); }
        }
        app.save();
        publishPosition();
    }
    private void publishPosition() {
        for (Runnable listener : new java.util.ArrayList<>(app.playheadListeners)) listener.run();
    }
    void toggle() { if (wanted) pause(); else play(); }
    private boolean checkPlayback() {
        if (!app.library.dispatchable(queue().current())) { fail(unavailableMessage()); return false; }
        if (remote == null) return true;
        // The worker can revoke this stream before its UI update reaches us.
        // Recheck the exact lease on prepare and every confirmed seek.
        try { remote.checkActive(); return true; }
        catch (IOException retired) { fail(sourceFailure(remote, ONLINE_UNAVAILABLE)); return false; }
    }
    private String unavailableMessage() {
        if (queue().current().savedDigest != null) return MISSING_SAVED;
        if (app.library.damaged.contains(queue().current().id))
            return "Offline copy damaged. Save this tone again in Downloads.";
        return app.library.study ? "This tone is unavailable. Check storage and try again." :
                "The local copy is unavailable. Add the original file again.";
    }
    void play() {
        if (!hasTrack() || wanted) return;
        Track track = app.library.current();
        int saved = queue().positionMs;
        unload();
        if (saved >= track.durationMs) queue().positionMs = 0;
        bound = occurrence();
        wanted = true;
        failure = null;
        long revision = serial;
        if (!checkPlayback()) return;
        try {
            app.startForegroundService(new Intent(app, PlaybackService.class));
        } catch (RuntimeException refused) {
            fail("Open RevAMPed to start playback.");
            return;
        }
        app.publish();
        prepareSource(track, revision);
    }

    // Only a successful publication for the pending recording can supersede its read.
    // The main thread owns this revision, independently of the playback generation.
    void verifiedLocalCopy(String id) {
        if (wanted && media == null && hasTrack() && id.equals(queue().current().id)) localCopyRevision++;
    }

    private void prepareSource(Track track, long revision) {
        Vault vault = app.vault;
        String retained = app.library.digests.get(track.id);
        long observed = localCopyRevision;
        preparingRemote = track.remote;
        app.preparing.execute(() -> {
            if (serial != revision) return;
            try {
                if (track.remote) {
                    ConnectedServices.OnlineSource stream = app.services.authorize(track, () -> serial == revision);
                    app.main.post(() -> {
                        if (!valid(revision)) { closeRemote(stream); return; }
                        remote = stream;
                        if (!checkPlayback()) return;
                        delivered = "Online · server approved direct play";
                        prepare(null, revision);
                    });
                    return;
                }
                File source = vault.playback(track, retained, () -> serial == revision);
                app.main.post(() -> {
                    if (!valid(revision) || !checkPlayback()) return;
                    delivered = delivery(track, retained);
                    prepare(source, revision);
                });
            } catch (Exception missing) {
                app.main.post(() -> {
                    if (!valid(revision)) return;
                    if (track.remote) { fail(ONLINE_UNAVAILABLE); return; }
                    if (!checkPlayback()) return;
                    if (observed != localCopyRevision) {
                        // The old descriptor could fail after a same-digest repair. Verify the
                        // published file on the worker without restarting the service or queue.
                        prepareSource(app.library.current(), revision);
                        return;
                    }
                    if (retained != null && retained.equals(app.library.digests.get(track.id))) app.library.damaged.add(track.id);
                    if (!track.study()) app.library.unavailable.add(track.id);
                    fail(track.study() ? "This tone is unavailable. Check storage and try again." :
                            "The local copy is unavailable. Add the original file again.");
                });
            }
        });
    }
    // Single-owner lookahead. File validation shares the serial preparation worker with
    // playback and cache cleanup. A cancelled read stops at the next digest block.
    interface Chain { void attach(MediaPlayer from, MediaPlayer to); }
    Chain chain = MediaPlayer::setNextMediaPlayer;
    private volatile Candidate candidate;
    private Runnable awaitingStart;
    private final class Candidate implements Runnable {
        final Library scope = app.library;
        final Vault vault = app.vault;
        final long revision = serial;
        final Library.Entry from = queue().current(), entry;
        final Track track;
        final String digest;
        MediaPlayer decoder;
        boolean linked, failed;
        Candidate(Library.Entry entry) {
            this.entry = entry;
            track = scope.tracks.get(entry.id);
            digest = scope.digests.get(entry.id);
        }
        boolean current() { return candidate == this && revision == serial; }
        boolean matches(Library.Entry target) {
            return current() && scope == app.library && vault == app.vault && from == queue().current() &&
                    entry == target && track == scope.tracks.get(entry.id) &&
                    java.util.Objects.equals(digest, scope.digests.get(entry.id));
        }
        @Override public void run() {
            if (!current()) return;
            try {
                File file = vault.playback(track, digest, this::current);
                if (current()) app.main.post(() -> open(file));
            } catch (Exception unavailable) {
                if (current()) app.main.post(this::reject);
            }
        }
        void open(File file) {
            if (!current() || !matches(successor())) return;
            try (FileInputStream source = new FileInputStream(file)) {
                int session = media.getAudioSessionId();
                if (session <= 0) { reject(); return; }
                MediaPlayer next = new MediaPlayer();
                decoder = next;
                next.setAudioSessionId(session);
                if (next.getAudioSessionId() != session) { reject(); return; }
                next.setAudioAttributes(attributes);
                next.setWakeMode(app, PowerManager.PARTIAL_WAKE_LOCK);
                next.setOnErrorListener((player, what, extra) -> { reject(); return true; });
                next.setOnCompletionListener(ended -> reject());
                next.setOnInfoListener((player, what, extra) -> {
                    if (what != MediaPlayer.MEDIA_INFO_STARTED_AS_NEXT) return false;
                    if (current() && decoder == player && !promote(this)) reject();
                    return true;
                });
                next.setOnPreparedListener(ready -> {
                    if (!current() || decoder != ready) return;
                    if (!matches(successor()) || awaitingStart != null) { reject(); return; }
                    try {
                        if (!media.isPlaying() || scope.current().durationMs - position() < 350) {
                            reject(); return;
                        }
                        linked = true;
                        chain.attach(media, ready);
                    } catch (RuntimeException | LinkageError unsupported) { reject(); }
                });
                next.setDataSource(source.getFD());
                next.prepareAsync();
            } catch (Exception | LinkageError unavailable) { reject(); }
        }
        void reject() {
            if (!current()) return;
            failed = true;
            release();
        }
        void release() {
            MediaPlayer old = decoder;
            decoder = null;
            if (linked && media != null) {
                linked = false;
                try { chain.attach(media, null); } catch (RuntimeException | LinkageError ignored) { }
            }
            if (old != null) old.release();
        }
    }

    private Library.Entry successor() {
        if (!playing || !wanted || !ownsFocus || media == null || remote != null || buffering ||
                !hasTrack() || app.library.connected || app.cancelJob != null || app.writeFailed ||
                sleepTarget != null || sleepUntil > 0 || !app.settings.getBoolean("prepareNext", true)) return null;
        Library.Queue q = queue();
        if (q.repeat == 2 || q.entries.size() < 2 || !occurrence().equals(bound)) return null;
        int index = q.index + 1;
        if (index == q.entries.size() && q.repeat != 1) return null;
        Library.Entry entry = q.entries.get(index % q.entries.size());
        Track target = app.library.tracks.get(entry.id);
        if (entry.uid.equals(bound) || !app.library.available(entry) || target == null || target.remote || target.durationMs < 1500 ||
                app.library.current().durationMs < 1500 || app.library.unavailable.contains(entry.id) ||
                app.library.damaged.contains(entry.id)) return null;
        return entry;
    }
    private void discardNext() {
        Candidate previous = candidate;
        candidate = null;
        if (previous != null) {
            app.preparing.remove(previous);
            previous.release();
        }
    }
    void routeChanged() {
        discardNext();
        restartObservation();
        app.publish();
    }
    void reconcileNext() {
        // A deliberate, verified re-save can make the same digest available again.
        if (MISSING_SAVED.equals(failure) && hasTrack() && app.library.dispatchable(queue().current())) {
            failure = null;
        }
        if (wanted && hasTrack() && !app.library.dispatchable(queue().current())) {
            // A save can finish, a pin can disappear or a damaged copy can be discovered
            // while an item is preparing or playing. Retire both decoders synchronously.
            capture();
            unload();
            failure = unavailableMessage();
            return;
        }
        Library.Entry target = successor();
        if (candidate != null && candidate.matches(target)) return;
        discardNext();
        if (target == null || awaitingStart != null) return;
        candidate = new Candidate(target);
        app.preparing.execute(candidate);
    }
    boolean linkedNext() { return candidate != null && candidate.linked; }
    String transition() {
        if (app.library.connected) return "Online · each recording is authorized when it plays.";
        if (!app.settings.getBoolean("prepareNext", true)) return "Preparation off · tracks start separately.";
        if (sleepMode != null) return "Next-track preparation paused for the sleep timer.";
        if (queue().repeat == 2) return "Repeat one · the current track restarts separately.";
        if (linkedNext()) return "Next track linked by Android · gapless timing unverified.";
        if (candidate != null && !candidate.failed) return "Preparing the next local track.";
        if (candidate != null) return "Preparation unavailable · the next track will start separately.";
        return "Prepares one local track ahead when possible.";
    }
    private void clearBoundaryWait() {
        if (awaitingStart != null) app.main.removeCallbacks(awaitingStart);
        awaitingStart = null;
    }
    private boolean promote(Candidate next) {
        if (next == null || !next.linked || next.decoder == null || !next.matches(successor())) return false;
        clearBoundaryWait();
        candidate = null;
        MediaPlayer prior = media;
        media = next.decoder;
        next.decoder = null;
        app.library.completed();
        queue().advance(true);
        serial++;
        bound = occurrence();
        delivered = delivery(next.track, next.digest);
        playing = wanted = true;
        buffering = false;
        callbacks(media, serial);
        boolean safeRoute = sound.bind(media, next.track);
        prior.release();
        if (!safeRoute) { pause(); return true; }
        // Android owns the start. The existing audio focus, effects, route receiver
        // and foreground service stay attached to this one continuous session.
        capture();
        restartObservation();
        app.main.removeCallbacks(checkpoint);
        app.main.postDelayed(checkpoint, 5000);
        app.save();
        app.publish();
        return true;
    }
    private boolean started() {
        Candidate next = candidate;
        if (next == null || !next.linked || next.decoder == null) return false;
        try { if (!next.decoder.isPlaying()) return false; }
        catch (IllegalStateException unavailable) { return false; }
        return promote(next);
    }
    private void boundary(MediaPlayer ended, long generation) {
        if (!playing || !valid(generation) || media != ended || awaitingStart != null) return;
        if (started()) return;
        if (!linkedNext() || !candidate.matches(successor())) { complete(); return; }
        // Some drivers post completion before MEDIA_INFO_STARTED_AS_NEXT. This timer
        // only detects missing confirmation. It never starts a linked player.
        app.library.history.interrupt();
        awaitingStart = new Runnable() {
            @Override public void run() {
                if (this != awaitingStart) return;
                awaitingStart = null;
                if (playing && valid(generation) && media == ended && !started()) complete();
            }
        };
        app.main.postDelayed(awaitingStart, 350);
    }
    private static String delivery(Track track, String retained) {
        return !track.study() ? "Imported original" :
                retained == null ? "Generated tone · temporary" : "Verified offline tone";
    }

    private boolean valid(long generation) {
        return generation == serial && wanted && hasTrack() && occurrence().equals(bound);
    }
    static String sourceFailure(MediaDataSource source, String fallback) {
        if (source instanceof ConnectedServices.OnlineSource && ((ConnectedServices.OnlineSource)source).versionUnverified) {
            return "The server didn’t confirm a consistent file version. Try another recording or reopen this library.";
        }
        return fallback;
    }

    // MediaPlayer does not identify a completed seek. Submit just one at a
    // time, for both a saved start and a live scrub. The queue keeps the
    // newest target until this decoder has acknowledged that exact request.
    private final class PendingSeek implements Runnable, MediaPlayer.OnSeekCompleteListener {
        final MediaPlayer decoder;
        final long generation;
        final int target;
        final boolean live;
        PendingSeek(MediaPlayer decoder, long generation, boolean live) {
            this.decoder = decoder;
            this.generation = generation;
            this.target = queue().positionMs;
            this.live = live;
        }
        private boolean current() {
            return pendingSeek == this && media == decoder && valid(generation);
        }
        @Override public void run() {
            if (current()) fail("Couldn’t reach the selected position. Tap Play to retry.");
        }
        @Override public void onSeekComplete(MediaPlayer player) {
            if (player != decoder || !current()) return;
            clearSeek();
            startAtPosition(decoder, generation, target, live);
        }
    }
    private void clearSeek() {
        if (pendingSeek != null) app.main.removeCallbacks(pendingSeek);
        pendingSeek = null;
    }
    private void submitSeek(MediaPlayer decoder, long generation, boolean live) {
        PendingSeek seek = new PendingSeek(decoder, generation, live);
        pendingSeek = seek;
        decoder.setOnSeekCompleteListener(seek);
        app.main.postDelayed(seek, 15_000);
        decoder.seekTo(seek.target, MediaPlayer.SEEK_CLOSEST);
    }
    private void startAtPosition(MediaPlayer ready, long generation, int confirmed, boolean live) {
        if (!valid(generation) || ready != media || playing || !ownsFocus || !checkPlayback()) return;
        try {
            if (queue().positionMs != confirmed) {
                submitSeek(ready, generation, live);
                return;
            }
            // A seek restarts the same decoder and queue occurrence. An end
            // captured before this restart cannot finish the new traversal.
            listenForEnd(ready, generation);
            ready.start();
            playing = true;
            if (!sound.bind(ready, app.library.current())) { pause(); return; }
            restartObservation();
            app.main.postDelayed(checkpoint, 5000);
            if (live) {
                // A full Activity refresh would detach a focused slider or
                // cancel a new gesture while the last reply is arriving.
                reconcileNext();
                publishPosition();
            } else app.publish();
        } catch (RuntimeException error) { fail("Audio couldn’t start. Check your output and try again."); }
    }
    private void prepare(File file, long generation) {
        try (FileInputStream in = file == null ? null : new FileInputStream(file)) {
            MediaPlayer next = new MediaPlayer();
            media = next;
            next.setAudioAttributes(attributes);
            next.setWakeMode(app, PowerManager.PARTIAL_WAKE_LOCK);
            next.setOnPreparedListener(ready -> {
                if (!valid(generation) || media != ready || playing || pendingSeek != null || !checkPlayback()) return;
                try {
                    ownsFocus = audio.requestAudioFocus(focus) == AudioManager.AUDIOFOCUS_REQUEST_GRANTED;
                    if (!ownsFocus) { fail("Another app has audio focus. Try Play again."); return; }
                    IntentFilter filter = new IntentFilter(AudioManager.ACTION_AUDIO_BECOMING_NOISY);
                    if (android.os.Build.VERSION.SDK_INT >= 33) {
                        app.registerReceiver(unplugged, filter, Context.RECEIVER_NOT_EXPORTED);
                    } else app.registerReceiver(unplugged, filter);
                    registered = true;
                    startAtPosition(ready, generation, 0, false);
                } catch (RuntimeException error) { fail("Audio couldn’t start. Check your output and try again."); }
            });
            callbacks(next, generation);
            if (remote != null) next.setDataSource(remote);
            else next.setDataSource(in.getFD());
            next.prepareAsync();
        } catch (Exception e) { fail(sourceFailure(remote, "Couldn’t prepare this recording. Check its format and try again.")); }
    }
    private void callbacks(MediaPlayer next, long generation) {
        next.setOnInfoListener((player, what, extra) -> {
            if (!valid(generation) || player != media) return false;
            if (what == MediaPlayer.MEDIA_INFO_BUFFERING_START || what == MediaPlayer.MEDIA_INFO_BUFFERING_END) {
                buffering = what == MediaPlayer.MEDIA_INFO_BUFFERING_START;
                restartObservation();
                reconcileNext();
            }
            return false;
        });
        next.setOnErrorListener((failed, what, extra) -> {
            if (valid(generation) && media == failed) fail(sourceFailure(remote, "Android couldn’t play this file. Try another recording."));
            return true;
        });
        listenForEnd(next, generation);
    }
    private void listenForEnd(MediaPlayer decoder, long generation) {
        long pass = ++traversal;
        decoder.setOnCompletionListener(ended -> {
            if (pass == traversal) boundary(ended, generation);
        });
    }
    private static void closeRemote(MediaDataSource stream) {
        try { stream.close(); } catch (java.io.IOException ignored) { }
    }
    private void complete() {
        app.library.completed();
        boolean sleep = occurrence().equals(sleepTarget) || (sleepUntil > 0 && SystemClock.elapsedRealtime() >= sleepUntil);
        unload();
        if (sleep) cancelSleep();
        boolean next = queue().advance(true);
        app.save();
        if (next && !sleep) play(); else app.publish();
    }
    void pause() {
        if (!wanted && !playing) return;
        capture();
        unload();
        app.save();
        app.publish();
    }
    void unload() {
        serial++;
        clearSeek();
        clearBoundaryWait();
        discardNext();
        app.main.removeCallbacks(checkpoint);
        app.main.removeCallbacks(sample);
        if (app.library != null) app.library.history.interrupt();
        buffering = false;
        bound = null;
        wanted = playing = false;
        failure = delivered = null;
        if (preparingRemote && app.services != null) app.services.retirePlayback();
        preparingRemote = false;
        if (remote != null) { closeRemote(remote); remote = null; }
        sound.unbind();
        if (media != null) { media.release(); media = null; }
        if (registered) { app.unregisterReceiver(unplugged); registered = false; }
        if (ownsFocus) { audio.abandonAudioFocusRequest(focus); ownsFocus = false; }
    }
    private void fail(String message) {
        unload();
        failure = message;
        app.publish();
    }

    void armSleep(int minutes, boolean album) {
        if (!hasTrack()) return;
        cancelSleep();
        if (minutes > 0) {
            long delay = minutes * 60000L;
            sleepMode = minutes + " minutes";
            sleepUntil = SystemClock.elapsedRealtime() + delay;
            app.main.postDelayed(expiry, delay);
        } else {
            int end = queue().index;
            if (album && queue().repeat != 2) {
                String key = app.library.current().albumGroup();
                while (end + 1 < queue().entries.size() &&
                        key.equals(app.library.tracks.get(queue().entries.get(end + 1).id).albumGroup())) end++;
            }
            sleepTarget = queue().entries.get(end).uid;
            sleepMode = "After “" + app.library.tracks.get(queue().entries.get(end).id).title() + "”";
        }
        app.publish();
    }
    void cancelBoundary() { if (sleepTarget != null) cancelSleep(); }
    void cancelSleep() {
        app.main.removeCallbacks(expiry);
        sleepTarget = sleepMode = null;
        sleepUntil = 0;
    }
}
