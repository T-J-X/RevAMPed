package dev.revamped;

import android.content.Intent;
import android.media.AudioManager;
import android.media.MediaPlayer;
import android.media.session.MediaSession;
import android.media.session.PlaybackState;
import android.os.Looper;
import android.os.Message;
import android.os.SystemClock;
import java.nio.file.Files;
import java.nio.file.Path;
import java.util.*;
import java.util.concurrent.CountDownLatch;
import java.util.concurrent.ExecutorService;
import java.util.concurrent.TimeUnit;
import org.junit.*;
import org.junit.runner.RunWith;
import org.robolectric.*;
import org.robolectric.android.controller.*;
import org.robolectric.annotation.*;
import org.robolectric.shadows.ShadowMediaPlayer;
import static dev.revamped.ActivityJourneyTest.find;
import static org.junit.Assert.*;
import static org.robolectric.Shadows.shadowOf;
import static org.robolectric.util.ReflectionHelpers.getField;

/** Activity, service and API 35 callback boundary. Never contacts a provider. */
@RunWith(RobolectricTestRunner.class)
@Config(sdk = 35, application = RevAMPed.class, qualifiers = "w393dp-h852dp-port-mdpi")
@GraphicsMode(GraphicsMode.Mode.NATIVE)
public class ActivityEditionTest {
    final ActivityJourneyTest ui = new ActivityJourneyTest();
    ActivityController<MainActivity> screen;
    ServiceController<PlaybackService> service;
    Library lib;
    Player player;

    @Before public void open() throws Exception {
        ShadowMediaPlayer.setMediaInfoProvider(ds -> new ShadowMediaPlayer.MediaInfo(12000, 10));
        screen = Robolectric.buildActivity(MainActivity.class,
                new Intent(Intent.ACTION_MAIN).addCategory(Intent.CATEGORY_LAUNCHER)).setup();
        screen.windowFocusChanged(true);
        ui.activity = screen.get();
        ui.app = (RevAMPed)ui.activity.getApplication();
        ui.settle(); ui.tap("Explore the study"); ui.settle();
        lib = ui.app.library; player = ui.app.player;
    }
    @After public void close() throws Exception {
        ShadowMediaPlayer.setCreateListener(null);
        if (service != null) service.destroy();
        if (screen != null) { player.pause(); ui.settle(); screen.close(); }
    }
    private void startService() throws Exception {
        Intent start = shadowOf(ui.app).getNextStartedService();
        assertEquals(PlaybackService.class.getName(), start.getComponent().getClassName());
        service = Robolectric.buildService(PlaybackService.class, start).create().startCommand(0, 1);
        ui.ready();
    }
    // Inspect only the API 35 test runtime's in-memory handler. No reflection in the shipped client.
    private MediaSession.Callback callback() {
        MediaSession session = getField(service.get(), "session");
        Object handler = getField(session, "mCallback");
        return getField(handler, "mCallback");
    }
    private Intent notification(int index) {
        var notice = shadowOf(service.get()).getLastForegroundNotification();
        return new Intent(shadowOf(notice.actions[index].actionIntent).getSavedIntent());
    }
    private void pin() throws Exception {
        ui.tap("Library"); ui.tap("Tracks"); ui.tap("Actions for First light");
        ui.choose("Save offline"); ui.settle();
        assertEquals(Set.of("t01"), lib.ready());
    }

    // A negative Robolectric delay leaves seek completion under the test's control.
    // Exercise the real launcher and session. No sound is rendered by the shadow.
    private MediaPlayer holdResume() throws Exception {
        ui.tap("Play album"); startService(); ui.tap("Pause"); ui.settle();
        callback().onSeekTo(3800); ui.settle();
        ShadowMediaPlayer.setCreateListener((p, shadow) -> shadow.setSeekDelay(-1));
        return resume();
    }
    private MediaPlayer resume() throws Exception {
        ui.tap("Play");
        Intent command = shadowOf(ui.app).getNextStartedService();
        assertNotNull(command);
        service.get().onStartCommand(command, 0, 2);
        ui.app.preparing.submit(() -> {}).get(15, TimeUnit.SECONDS);
        shadowOf(Looper.getMainLooper()).idleFor(50, TimeUnit.MILLISECONDS);
        ui.settle();
        MediaPlayer decoder = getField(player, "media");
        assertNotNull(decoder);
        assertEquals(3800, shadowOf(decoder).getPendingSeek());
        return decoder;
    }
    private void sessionState(int state, int at) {
        MediaSession session = getField(service.get(), "session");
        PlaybackState snapshot = getField(session, "mPlaybackState");
        assertEquals(state, snapshot.getState());
        if (state == PlaybackState.STATE_PLAYING) {
            assertTrue(snapshot.getPosition() >= at && snapshot.getPosition() <= player.position());
        } else assertEquals(at, snapshot.getPosition());
        assertEquals(state == PlaybackState.STATE_PLAYING ? 1f : 0f, snapshot.getPlaybackSpeed(), 0f);
    }
    private void waiting(MediaPlayer decoder, int at) {
        assertTrue(player.wanted);
        assertFalse("Playback started before the resume seek was confirmed", player.playing);
        assertEquals(ShadowMediaPlayer.State.PREPARED, shadowOf(decoder).getState());
        assertFalse(player.linkedNext());
        assertEquals(at, player.position());
        sessionState(PlaybackState.STATE_BUFFERING, at);
    }
    private void confirmStart(MediaPlayer decoder, int at) {
        shadowOf(decoder).invokeSeekCompleteListener();
        assertEquals(ShadowMediaPlayer.State.STARTED, shadowOf(decoder).getState());
        assertTrue(player.playing);
        // Rendering the playing state advances Robolectric's clock. Check
        // the exact offset at start, before that elapsed time is added.
        int offset = getField(shadowOf(decoder), "startOffset");
        assertEquals(at, offset);
        sessionState(PlaybackState.STATE_PLAYING, at);
    }

    @Test public void savedPositionWaitsForSeekBeforePlaybackAndSessionProgress() throws Exception {
        MediaPlayer decoder = holdResume();
        waiting(decoder, 3800);
        confirmStart(decoder, 3800);
        // An ordinary seek during active playback still uses the same player.
        callback().onSeekTo(6100);
        assertEquals(6100, shadowOf(decoder).getPendingSeek());
        shadowOf(decoder).invokeSeekCompleteListener();
        assertTrue(player.playing);
        int offset = getField(shadowOf(decoder), "startOffset");
        assertEquals(6100, offset);
    }

    @Test public void newestPositionWinsIncludingScrubBackToZeroDuringResume() throws Exception {
        MediaPlayer decoder = holdResume();
        callback().onSeekTo(6300);
        callback().onSeekTo(0); ui.settle();
        assertEquals(3800, shadowOf(decoder).getPendingSeek());
        shadowOf(decoder).invokeSeekCompleteListener();
        assertEquals(0, shadowOf(decoder).getPendingSeek());
        waiting(decoder, 0);
        confirmStart(decoder, 0);
    }

    @Test public void pausedSeekCannotRestartItsReplacementAndKeepsTheQueuePosition() throws Exception {
        MediaPlayer old = holdResume();
        MediaPlayer.OnSeekCompleteListener late = getField(shadowOf(old), "seekCompleteListener");
        Library.Entry selected = lib.queue.current();
        ui.tap("Pause"); ui.settle();
        late.onSeekComplete(old);
        assertFalse(player.wanted);
        assertEquals(ShadowMediaPlayer.State.END, shadowOf(old).getState());
        sessionState(PlaybackState.STATE_PAUSED, 3800);
        Library saved = ui.app.vault.load(true);
        assertEquals(selected.uid, saved.queue.current().uid);
        assertEquals(3800, saved.queue.positionMs);
        MediaPlayer fresh = resume();
        assertNotSame(old, fresh);
        late.onSeekComplete(old);
        assertSame(selected, lib.queue.current());
        waiting(fresh, 3800);
        confirmStart(fresh, 3800);
    }

    @Test public void focusLossDuringResumeKeepsTheTargetAndLateSeekStaysSilent() throws Exception {
        MediaPlayer old = holdResume();
        MediaPlayer.OnSeekCompleteListener late = getField(shadowOf(old), "seekCompleteListener");
        shadowOf(ui.app.getSystemService(AudioManager.class)).getLastAudioFocusRequest().listener
                .onAudioFocusChange(AudioManager.AUDIOFOCUS_LOSS_TRANSIENT);
        late.onSeekComplete(old);
        ui.settle();
        assertFalse(player.wanted);
        assertFalse(player.playing);
        sessionState(PlaybackState.STATE_PAUSED, 3800);
        MediaPlayer fresh = resume();
        waiting(fresh, 3800);
        confirmStart(fresh, 3800);
    }

    @Test public void completionBeforeResumeCannotAdvanceOrOverrideDeliberateNext() throws Exception {
        MediaPlayer old = holdResume();
        MediaPlayer.OnSeekCompleteListener late = getField(shadowOf(old), "seekCompleteListener");
        Library.Entry selected = lib.queue.current(), next = lib.queue.entries.get(1);
        shadowOf(old).getOnCompletionListener().onCompletion(old);
        assertSame(selected, lib.queue.current());
        waiting(old, 3800);
        callback().onSkipToNext();
        ui.ready();
        late.onSeekComplete(old);
        assertSame(next, lib.queue.current());
        assertEquals(ShadowMediaPlayer.State.END, shadowOf(old).getState());
        assertTrue(player.playing);
        assertTrue(player.position() < 1000);
    }

    @Test public void missingResumeConfirmationFailsClosedAndAllowsExplicitRetry() throws Exception {
        MediaPlayer old = holdResume();
        MediaPlayer.OnSeekCompleteListener late = getField(shadowOf(old), "seekCompleteListener");
        Library.Entry selected = lib.queue.current();
        shadowOf(Looper.getMainLooper()).idleFor(16, TimeUnit.SECONDS);
        ui.settle();
        assertFalse(player.wanted);
        assertFalse(player.playing);
        assertNotNull(player.failure);
        assertSame(selected, lib.queue.current());
        assertEquals(ShadowMediaPlayer.State.END, shadowOf(old).getState());
        sessionState(PlaybackState.STATE_ERROR, 3800);
        MediaPlayer fresh = resume();
        late.onSeekComplete(old);
        waiting(fresh, 3800);
        confirmStart(fresh, 3800);
    }

    private MediaPlayer holdLive() throws Exception {
        ui.tap("Play album"); startService();
        MediaPlayer decoder = getField(player, "media");
        assertTrue(player.playing);
        shadowOf(decoder).setSeekDelay(-1);
        return decoder;
    }

    @Test public void serviceLossStopsLiveSeekAndKeepsLastPosition() throws Exception {
        MediaPlayer decoder = holdLive();
        MediaSession.Callback retired = callback();
        Library.Entry selected = lib.queue.current();
        retired.onSeekTo(2400);
        MediaPlayer.OnSeekCompleteListener late = getField(shadowOf(decoder), "seekCompleteListener");
        MediaPlayer.OnCompletionListener end = shadowOf(decoder).getOnCompletionListener();
        service.destroy();
        service = null;
        late.onSeekComplete(decoder);
        assertFalse("No playback after service destruction", player.playing);
        retired.onPlay();
        retired.onSeekTo(7700);
        end.onCompletion(decoder);
        ui.settle();
        assertFalse(player.wanted);
        assertNull(player.failure);
        assertSame(selected, lib.queue.current());
        assertEquals(2400, player.position());
        assertEquals(ShadowMediaPlayer.State.END, shadowOf(decoder).getState());
        Library saved = ui.app.vault.load(true);
        assertEquals(selected.uid, saved.queue.current().uid);
        assertEquals(2400, saved.queue.positionMs);
        ui.tap("Play"); startService();
        assertTrue(player.playing);
        assertSame(selected, lib.queue.current());
        late.onSeekComplete(decoder);
        retired.onPause();
        assertTrue(player.playing);
    }

    @Test public void serviceLossStopsHeldResumeAndRetainsNewerTarget() throws Exception {
        MediaPlayer decoder = holdResume();
        waiting(decoder, 3800);
        callback().onSeekTo(5300);
        MediaPlayer.OnSeekCompleteListener late = getField(shadowOf(decoder), "seekCompleteListener");
        service.destroy();
        service = null;
        late.onSeekComplete(decoder);
        assertFalse("Retired resume should have been cancelled", player.wanted);
        assertFalse(player.playing);
        assertEquals(ShadowMediaPlayer.State.END, shadowOf(decoder).getState());
        shadowOf(Looper.getMainLooper()).idleFor(16, TimeUnit.SECONDS);
        ui.settle();
        assertNull(player.failure);
        assertEquals(5300, player.position());
        assertEquals(5300, ui.app.vault.load(true).queue.positionMs);
    }

    @Test public void serviceStopRetiresControlsBeforeExplicitReplay() throws Exception {
        MediaPlayer decoder = holdLive();
        MediaSession.Callback retired = callback();
        retired.onSeekTo(2400);
        MediaPlayer.OnSeekCompleteListener late = getField(shadowOf(decoder), "seekCompleteListener");
        retired.onStop();
        assertTrue(shadowOf(service.get()).isStoppedBySelf());
        assertFalse(player.wanted);
        retired.onPlay();
        assertFalse(player.wanted);
        var stopping = service;
        service = null;
        try {
            ui.tap("Play"); startService();
            assertNull(getField(stopping.get(), "session"));
        } finally { stopping.destroy(); }
        late.onSeekComplete(decoder);
        retired.onPause();
        assertTrue(player.playing);
        assertNotSame(decoder, getField(player, "media"));
        sessionState(PlaybackState.STATE_PLAYING, 2400);
    }

    @Test public void serviceLossKeepsTheSavedEditionAndItsPlayingPosition() throws Exception {
        pin();
        ui.tap("Downloads"); ui.tap("Tracks"); ui.tap("First light"); startService();
        Library.Entry selected = lib.queue.current();
        assertNotNull(selected.savedDigest);
        ui.tap("Now Playing, First light, Study Ensemble 1");
        shadowOf(Looper.getMainLooper()).idleFor(1900, TimeUnit.MILLISECONDS);
        int before = player.position();
        assertTrue(before >= 1900);
        service.destroy();
        service = null;
        assertFalse(player.playing);
        assertFalse(player.wanted);
        int paused = player.position();
        assertTrue(paused >= before);
        ui.settle();
        Library saved = ui.app.vault.load(true);
        assertEquals(selected.savedDigest, saved.queue.current().savedDigest);
        assertEquals(selected.uid, saved.queue.current().uid);
        assertEquals(paused, saved.queue.positionMs);
        ui.tap("Play"); startService();
        assertSame(selected, lib.queue.current());
        assertTrue(player.position() >= paused);
    }

    @Test public void liveSeekRejectsAnEarlierEndAndRearmsNormalCompletion() throws Exception {
        ui.tap("Settings"); ui.tap("Prepare next track"); ui.tap("Back");
        MediaPlayer decoder = holdLive();
        Library.Entry selected = lib.queue.current(), next = lib.queue.entries.get(1);
        MediaPlayer.OnCompletionListener prior = shadowOf(decoder).getOnCompletionListener();
        callback().onSeekTo(2400);
        prior.onCompletion(decoder);
        assertSame(selected, lib.queue.current());
        assertFalse(player.playing);
        assertEquals(ShadowMediaPlayer.State.PAUSED, shadowOf(decoder).getState());
        sessionState(PlaybackState.STATE_BUFFERING, 2400);
        confirmStart(decoder, 2400);
        prior.onCompletion(decoder);
        assertSame(selected, lib.queue.current());
        shadowOf(decoder).invokeCompletionListener();
        ui.ready();
        assertSame(next, lib.queue.current());
        assertTrue(player.playing);
    }

    @Test public void liveSeekKeepsLatestTargetThroughEarlierReplyAndPause() throws Exception {
        MediaPlayer decoder = holdLive();
        Library.Entry selected = lib.queue.current();
        callback().onSeekTo(2500);
        MediaPlayer.OnSeekCompleteListener prior = getField(shadowOf(decoder), "seekCompleteListener");
        callback().onSeekTo(5300);
        assertEquals(2500, shadowOf(decoder).getPendingSeek());
        shadowOf(decoder).invokeSeekCompleteListener();
        assertEquals(5300, shadowOf(decoder).getPendingSeek());
        prior.onSeekComplete(decoder);
        sessionState(PlaybackState.STATE_BUFFERING, 5300);
        MediaPlayer.OnSeekCompleteListener late = getField(shadowOf(decoder), "seekCompleteListener");
        callback().onPause();
        late.onSeekComplete(decoder);
        ui.settle();
        assertSame(selected, lib.queue.current());
        assertFalse(player.wanted);
        sessionState(PlaybackState.STATE_PAUSED, 5300);
        Library saved = ui.app.vault.load(true);
        assertEquals(selected.uid, saved.queue.current().uid);
        assertEquals(5300, saved.queue.positionMs);
    }

    @Test public void liveSeekLatestZeroOutlivesFirstTimeoutAndKeepsTheSession() throws Exception {
        MediaPlayer decoder = holdLive();
        long generation = player.generation();
        Library.Entry selected = lib.queue.current();
        int session = decoder.getAudioSessionId();
        callback().onSeekTo(1800);
        shadowOf(Looper.getMainLooper()).idleFor(9, TimeUnit.SECONDS);
        callback().onSeekTo(6200);
        callback().onSeekTo(0);
        assertEquals(1800, shadowOf(decoder).getPendingSeek());
        shadowOf(decoder).invokeSeekCompleteListener();
        assertEquals(0, shadowOf(decoder).getPendingSeek());
        shadowOf(Looper.getMainLooper()).idleFor(7, TimeUnit.SECONDS);
        assertFalse(player.playing);
        assertTrue(player.wanted);
        assertNull(player.failure);
        assertFalse(player.linkedNext());
        sessionState(PlaybackState.STATE_BUFFERING, 0);
        confirmStart(decoder, 0);
        assertSame(selected, lib.queue.current());
        assertSame(decoder, getField(player, "media"));
        assertEquals(session, decoder.getAudioSessionId());
        assertEquals(generation, player.generation());
    }

    @Test public void liveSeekTimeoutKeepsPositionForExplicitRetry() throws Exception {
        MediaPlayer decoder = holdLive();
        Library.Entry selected = lib.queue.current();
        callback().onSeekTo(3800);
        MediaPlayer.OnSeekCompleteListener late = getField(shadowOf(decoder), "seekCompleteListener");
        shadowOf(Looper.getMainLooper()).idleFor(16, TimeUnit.SECONDS);
        ui.settle();
        assertSame(selected, lib.queue.current());
        assertFalse(player.wanted);
        assertNotNull(player.failure);
        sessionState(PlaybackState.STATE_ERROR, 3800);
        assertEquals(3800, ui.app.vault.load(true).queue.positionMs);
        ShadowMediaPlayer.setCreateListener((p, shadow) -> shadow.setSeekDelay(-1));
        MediaPlayer fresh = resume();
        late.onSeekComplete(decoder);
        waiting(fresh, 3800);
        confirmStart(fresh, 3800);
    }

    @Test public void liveSeekFocusLossAndDeliberateSkipRetireCallbacks() throws Exception {
        MediaPlayer decoder = holdLive();
        callback().onSeekTo(3800);
        MediaPlayer.OnSeekCompleteListener late = getField(shadowOf(decoder), "seekCompleteListener");
        shadowOf(ui.app.getSystemService(AudioManager.class)).getLastAudioFocusRequest().listener
                .onAudioFocusChange(AudioManager.AUDIOFOCUS_LOSS_TRANSIENT);
        late.onSeekComplete(decoder);
        ui.settle();
        assertFalse(player.wanted);
        sessionState(PlaybackState.STATE_PAUSED, 3800);
        ShadowMediaPlayer.setCreateListener((p, shadow) -> shadow.setSeekDelay(-1));
        MediaPlayer fresh = resume();
        confirmStart(fresh, 3800);
        callback().onSeekTo(6100);
        MediaPlayer.OnSeekCompleteListener retired = getField(shadowOf(fresh), "seekCompleteListener");
        Library.Entry next = lib.queue.entries.get(1);
        callback().onSkipToNext();
        ui.ready();
        retired.onSeekComplete(fresh);
        assertSame(next, lib.queue.current());
        assertTrue(player.playing);
        assertTrue(player.position() < 1000);
    }

    @Test public void liveSeekKeepsTheFocusedPositionControl() throws Exception {
        MediaPlayer decoder = holdLive();
        ui.tap("Now Playing, First light, Study Ensemble 1"); ui.settle();
        android.view.View slider = find(ui.root(), "Playback position");
        assertNotNull(slider);
        assertTrue(slider.requestFocusFromTouch());
        assertTrue(slider.isFocused());
        callback().onSeekTo(3200);
        assertEquals(3200, shadowOf(decoder).getPendingSeek());
        shadowOf(decoder).invokeSeekCompleteListener();
        ui.settle();
        android.view.View restored = find(ui.root(), "Playback position");
        assertNotNull(restored);
        assertTrue("Seeking must keep the position control focused", restored.isFocused());
        assertSame("A seek reply should not detach a new gesture", slider, restored);
    }

    @Test public void earlierSessionCannotSeekASecondOccurrenceOfTheSameRecording() throws Exception {
        ui.tap("Play album"); startService(); ui.tap("Pause"); ui.settle();
        lib.queue.add(List.of("t01"),true); ui.app.changed(); ui.settle();
        MediaSession.Callback prior = callback();
        Library.Entry first = lib.queue.current();
        prior.onSkipToNext(); ui.settle();
        assertNotSame(first,lib.queue.current()); assertEquals(first.id,lib.queue.current().id);
        prior.onSeekTo(4700); ui.settle();
        assertEquals(0,player.position());
        callback().onSeekTo(3800); ui.settle(); assertEquals(3800,player.position());
        assertFalse(player.wanted);
    }

    @Test public void postedNextCannotSkipToAReplacementNeighborInTheSameGeneration() throws Exception {
        ui.tap("Play album"); startService(); ui.tap("Pause"); ui.settle();
        MediaSession.Callback previous = callback();
        Intent stale = notification(2);
        long generation = player.generation();
        Library.Entry selected = lib.queue.current();
        lib.queue.add(List.of("t01"),true); ui.app.changed(); ui.settle();
        assertEquals(generation,player.generation());
        service.get().onStartCommand(stale, 0, 2); ui.settle();
        assertSame(selected,lib.queue.current());
        previous.onSkipToNext(); ui.settle(); assertSame(selected,lib.queue.current());
        service.get().onStartCommand(notification(2), 0, 3); ui.settle();
        assertNotSame(selected,lib.queue.current()); assertEquals("t01",lib.current().id);
        assertFalse(player.wanted);
    }

    @Test public void queueAdmissionDamagedLibraryTapKeepsPausedQueueAndUndo() throws Exception {
        ui.app.retain("track/t02", List.of("t02")); ui.settle();
        Files.write(ui.app.vault.retained(lib.tracks.get("t02")).toPath(), new byte[]{0});
        ui.app.open(true); ui.settle(); lib = ui.app.library;
        assertTrue(lib.damaged.contains("t02"));
        ui.tap("Library"); ui.tap("Tracks"); ui.tap("First light"); startService();
        pauseAtMarker();
        lib.queue.add(List.of("t01"), false);
        lib.queue.clearUpcoming();
        ui.app.changed(); ui.settle();
        Library.Queue.Undo undo = lib.queue.undo();
        assertNotNull(undo);
        Library.Entry current = lib.queue.current();
        long generation = player.generation();
        assertNotNull(find(ui.root(), "Offline copy damaged"));
        ui.tap(lib.tracks.get("t02").title()); ui.settle();
        assertSame(current, lib.queue.current());
        assertSame(undo, lib.queue.undo());
        assertEquals(generation, player.generation());
        assertEquals(2300, player.position());
        sessionState(PlaybackState.STATE_PAUSED, 2300);
        Library.Queue disk = ui.app.vault.load(true).queue;
        assertEquals(current.uid, disk.current().uid);
        assertEquals(2300, disk.positionMs);
    }

    @Test public void queueAdmissionRechecksReplacementAtConfirmationDuringPlayback() throws Exception {
        ui.tap("Play album"); startService();
        ui.tap("Library"); ui.tap("Tracks");
        List<Library.Entry> queue = new ArrayList<>(lib.queue.entries);
        MediaPlayer active = getField(player, "media");
        long generation = player.generation();
        ui.tap(lib.tracks.get("t04").title());
        lib.unavailable.add("t04"); // Became unavailable with the queue choice still open.
        ui.choose("Replace queue"); ui.settle();
        assertEquals(queue, lib.queue.entries);
        assertEquals(generation, player.generation());
        assertSame(active, getField(player, "media"));
        assertTrue(player.playing);
        assertNull(player.failure);
    }

    @Test public void queueAdmissionRejectsWholeAlbumAndInsertionsWithoutDroppingOccurrences() throws Exception {
        ui.tap("Library"); ui.tap("Tracks"); ui.tap("First light"); startService(); pauseAtMarker();
        lib.queue.add(List.of("t01"), true); ui.app.changed(); ui.settle();
        List<Library.Entry> before = new ArrayList<>(lib.queue.entries);
        Library.Queue.Undo undo = lib.queue.undo();
        long generation = player.generation();
        ui.tap("Actions for First light"); ui.choose("Open album");
        lib.unavailable.add("t02");
        for (String action : List.of("Play next", "Add to end")) {
            ui.tap("Queue"); ui.choose(action); ui.settle();
            assertEquals(before, lib.queue.entries);
            assertSame(undo, lib.queue.undo());
        }
        ui.tap("Play"); ui.choose("Replace queue"); ui.settle();
        assertEquals(before, lib.queue.entries);
        assertEquals(generation, player.generation());
        assertEquals(2300, player.position());
        assertSame(undo, lib.queue.undo());
    }

    private void pauseAtMarker() throws Exception {
        callback().onPause(); ui.settle();
        callback().onSeekTo(2300); ui.settle();
        sessionState(PlaybackState.STATE_PAUSED, 2300);
    }

    // The main looper is paused in this API 35 simulation. Drain the other producers,
    // then hold only the real preparation worker's reply. This models a read of the
    // old file descriptor finishing just after a verified replacement is published.
    private Runnable holdFailedRead(Path file) throws Exception {
        byte[] damaged = Files.readAllBytes(file);
        damaged[damaged.length - 1] ^= 1;
        Files.write(file, damaged);
        ExecutorService artwork = getField(service.get(), "artwork");
        artwork.submit(() -> {}).get(15, TimeUnit.SECONDS);
        CountDownLatch gate = new CountDownLatch(1);
        ui.app.preparing.submit(() -> gate.await(15, TimeUnit.SECONDS));
        try {
            callback().onPlay();
            Intent command = shadowOf(ui.app).getNextStartedService();
            assertNotNull(command);
            service.get().onStartCommand(command, 0, 2);
            ui.settle();
        } finally { gate.countDown(); }
        ui.app.preparing.submit(() -> {}).get(15, TimeUnit.SECONDS);
        Runnable reply = null;
        Message message = getField(Looper.getMainLooper().getQueue(), "mMessages");
        while (message != null && message.getWhen() <= SystemClock.uptimeMillis()) {
            if (message.getTarget() == ui.app.main) {
                assertNull("Expected one preparation reply", reply);
                reply = message.getCallback();
            }
            message = getField(message, "next");
        }
        assertNotNull(reply);
        ui.app.main.removeCallbacks(reply);
        assertTrue(player.wanted);
        assertFalse(player.playing);
        return reply;
    }

    private Runnable heldSavedFailure() throws Exception {
        pin(); ui.tap("Downloads"); ui.tap("Tracks"); ui.tap("First light"); startService();
        pauseAtMarker();
        assertNotNull(lib.queue.current().savedDigest);
        return holdFailedRead(ui.app.vault.retained(lib.current()).toPath());
    }

    private void verifyResumed(Runnable oldRead, Library.Entry selected) throws Exception {
        long generation = player.generation();
        oldRead.run(); ui.ready();
        assertSame(selected, lib.queue.current());
        assertEquals(generation, player.generation());
        assertNull(shadowOf(ui.app).getNextStartedService());
        assertTrue(lib.dispatchable(selected));
        sessionState(PlaybackState.STATE_PLAYING, 2300);
    }

    @Test public void localRepairSameDigestSaveSupersedesHeldFailure() throws Exception {
        Runnable oldRead = heldSavedFailure();
        Library.Entry selected = lib.queue.current();
        ui.app.retain("track/t01", List.of("t01")); ui.settle();
        assertEquals(selected.savedDigest, lib.digests.get(selected.id));
        verifyResumed(oldRead, selected);
        assertEquals(Set.of("t01"), lib.ready());
        assertEquals("Verified offline tone", player.delivered);
    }

    @Test public void localRepairDeviceReimportSupersedesHeldFailure() throws Exception {
        byte[] bytes = StudyTone.render(lib.tracks.get("t03"));
        ui.tap("Settings"); ui.tap("Return to device library"); ui.settle();
        lib = ui.app.library;
        android.net.Uri document = ui.syntheticDocument(bytes);
        ui.tap("Library"); ui.pick(document); ui.tap("Tracks"); ui.tap("Test chime");
        startService(); pauseAtMarker();
        Library.Entry selected = lib.queue.current();
        Track first = lib.current();
        Runnable oldRead = holdFailedRead(ui.app.vault.original(first).toPath());
        ui.pick(document);
        assertNotSame(first, lib.current());
        assertEquals(first.id, lib.current().id);
        assertArrayEquals(bytes, Files.readAllBytes(ui.app.vault.original(first).toPath()));
        verifyResumed(oldRead, selected);
        assertFalse(lib.unavailable.contains(first.id));
        assertEquals("Imported original", player.delivered);
    }

    @Test public void localRepairCannotRestartAPausedRequestOrItsRepeatedSuccessor() throws Exception {
        Runnable oldRead = heldSavedFailure();
        Library.Entry first = lib.queue.current();
        ui.app.retain("track/t01", List.of("t01")); ui.settle();
        callback().onPause(); ui.settle();
        lib.queue.add(List.of(first.id), true, lib.savedEdition(List.of(first.id)));
        ui.app.changed(); ui.settle();
        callback().onSkipToNext(); ui.settle();
        Library.Entry second = lib.queue.current();
        assertNotSame(first, second);
        long generation = player.generation();
        oldRead.run(); ui.settle();
        assertSame(second, lib.queue.current());
        assertEquals(generation, player.generation());
        assertEquals(0, player.position());
        assertFalse(player.wanted);
        assertTrue(lib.dispatchable(second));
        assertNull(shadowOf(ui.app).getNextStartedService());
    }

    @Test public void localRepairRechecksBytesBeforeAnyDecoderCanStart() throws Exception {
        Runnable oldRead = heldSavedFailure();
        ui.app.retain("track/t01", List.of("t01")); ui.settle();
        assertEquals(Set.of("t01"), lib.ready());
        Files.write(ui.app.vault.retained(lib.current()).toPath(), new byte[]{0});
        long generation = player.generation();
        oldRead.run();
        assertTrue("A newer publication needs its own verification", player.wanted);
        assertEquals(generation, player.generation());
        ui.app.preparing.submit(() -> {}).get(15, TimeUnit.SECONDS);
        ui.settle();
        assertEquals(Set.of("t01"), lib.damaged);
        assertNull(getField(player, "media"));
        assertFalse(player.wanted);
        assertEquals(2300, player.position());
    }

    @Test public void localRepairOfDifferentTrackStillReportsCurrentDamage() throws Exception {
        Runnable oldRead = heldSavedFailure();
        ui.app.retain("track/t02", List.of("t02")); ui.settle();
        oldRead.run(); ui.settle();
        assertTrue(lib.damaged.contains("t01"));
        assertEquals(Set.of("t02"), lib.ready());
        assertFalse(player.wanted);
        assertEquals(2300, player.position());
    }

    @Test public void unavailableTargetAtDispatchPreservesOccurrenceAndPosition() throws Exception {
        ui.tap("Play album"); startService(); ui.tap("Pause"); ui.settle();
        MediaSession.Callback controls = callback();
        controls.onSeekTo(2300); ui.settle();
        Library.Entry selected = lib.queue.current();
        lib.unavailable.add("t02"); // Availability changed before the UI or service redrew.
        controls.onSkipToNext(); ui.settle();
        assertSame(selected,lib.queue.current()); assertEquals(2300,player.position());
        lib.unavailable.add("t01"); controls.onSeekTo(1000); controls.onPlay(); ui.settle();
        assertEquals(2300,player.position()); assertFalse(player.wanted);
    }

    @Test public void retiredSavedEditionStopsAndCannotSubstituteTemporaryPlaybackOrLabels() throws Exception {
        pin();
        ui.tap("Settings"); ui.tap("Song labels"); ui.tap("Source quality");
        ui.tap("Back"); ui.tap("Back");
        ui.tap("Downloads"); ui.tap("Tracks"); ui.tap("First light"); startService();
        MediaSession.Callback old = callback();
        ui.tap("Now Playing, First light, Study Ensemble 1");
        assertNotNull(find(ui.root(),"16-bit · 44.1 kHz"));
        assertTrue(ui.app.vault.playback(lib.current(),null).isFile());
        Library.Entry playing = lib.queue.current();
        ui.tap("Song actions"); ui.choose("Remove offline copy"); ui.confirmDialog(); ui.settle();
        assertFalse(player.wanted); assertFalse(player.playing); assertSame(playing,lib.queue.current());
        assertNull(find(ui.root(),"16-bit · 44.1 kHz"));
        assertNotNull(find(ui.root(),"Saved copy unavailable"));
        assertTrue(shadowOf(service.get()).isForegroundStopped());
        old.onPlay(); old.onSeekTo(1200); ui.settle();
        assertFalse(player.wanted); assertSame(playing,lib.queue.current());
    }

    @Test public void staleConfirmationCannotDeleteANewerSnapshotOfIdenticalBytes() throws Exception {
        pin();
        String pin = "track/t01";
        List<String> prior = lib.pins.get(pin);
        ui.tap("Actions for First light"); ui.choose("Remove offline copy");
        ui.app.retain(pin, List.of("t01")); ui.settle();
        assertNotSame(prior,lib.pins.get(pin));
        ui.confirmDialog(); ui.settle();
        assertEquals(Set.of("t01"),lib.ready()); assertTrue(ui.app.vault.retained(lib.tracks.get("t01")).isFile());
        ui.tap("Actions for First light"); ui.choose("Remove offline copy"); ui.confirmDialog(); ui.settle();
        assertTrue(lib.ready().isEmpty());
    }

    @Test public void staleNowPlayingMenuCannotApplyToALaterOccurrence() throws Exception {
        ui.tap("Play album"); ui.ready(); ui.tap("Pause"); ui.settle();
        lib.queue.add(List.of("t01"),true); ui.app.changed(); ui.settle();
        ui.tap("Now Playing, First light, Study Ensemble 1");
        ui.tap("Song actions");
        Library.Entry first = lib.queue.current();
        player.next(); ui.settle();
        assertNotSame(first,lib.queue.current()); assertEquals(first.id,lib.queue.current().id);
        ui.choose("Add to end"); ui.settle();
        assertEquals(4,lib.queue.entries.size());
        ui.tap("Song actions"); ui.choose("Add to end"); ui.settle();
        assertEquals(5,lib.queue.entries.size());
    }
}
