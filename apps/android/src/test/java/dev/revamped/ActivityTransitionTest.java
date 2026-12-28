package dev.revamped;

import android.content.Intent;
import android.media.*;
import android.os.Looper;
import org.junit.*;
import org.junit.runner.RunWith;
import org.robolectric.*;
import org.robolectric.android.controller.ActivityController;
import org.robolectric.annotation.*;
import org.robolectric.shadows.ShadowMediaPlayer;
import java.nio.file.Files;
import java.util.*;
import java.util.concurrent.*;
import static org.junit.Assert.*;
import static org.robolectric.Shadows.shadowOf;
import static org.robolectric.shadows.ShadowMediaPlayer.State.*;

/** A synthetic Android callback rehearsal, never a sample-accuracy or hardware claim. */
@RunWith(RobolectricTestRunner.class)
@Config(sdk = 35, application = RevAMPed.class, qualifiers = "w393dp-h852dp-port-mdpi")
@GraphicsMode(GraphicsMode.Mode.NATIVE)
public class ActivityTransitionTest {
    final ActivityJourneyTest ui = new ActivityJourneyTest();
    ActivityController<MainActivity> activity;
    final List<MediaPlayer> created = new ArrayList<>();
    Player player;
    Library library;
    MediaPlayer current, next;
    int attachments;

    @Before public void open() throws Exception {
        ShadowMediaPlayer.setMediaInfoProvider(ds -> new ShadowMediaPlayer.MediaInfo(12000, 10));
        ShadowMediaPlayer.setCreateListener((p, shadow) -> created.add(p));
        activity = Robolectric.buildActivity(MainActivity.class,
                new Intent(Intent.ACTION_MAIN).addCategory(Intent.CATEGORY_LAUNCHER)).setup();
        ui.activity = activity.get();
        ui.app = (RevAMPed)ui.activity.getApplication();
        ui.settle();
        ui.tap("Explore the study");
        ui.settle();
        player = ui.app.player;
        library = ui.app.library;
        Player.Chain platform = player.chain;
        player.chain = (from, to) -> {
            if (to != null) {
                assertNotSame(from, to);
                assertEquals(from.getAudioSessionId(), to.getAudioSessionId());
                assertEquals(PREPARED, shadowOf(to).getState());
                attachments++;
            }
            platform.attach(from, to);
            current = from;
            next = to;
        };
    }
    @After public void close() throws Exception {
        if (player != null) player.pause();
        if (activity != null) { ui.settle(); activity.close(); }
        ShadowMediaPlayer.setCreateListener(null);
    }
    private void prepared() throws Exception {
        for (int i = 0; i < 3; i++) {
            ui.app.preparing.submit(() -> {}).get(15, TimeUnit.SECONDS);
            shadowOf(Looper.getMainLooper()).idleFor(50, TimeUnit.MILLISECONDS);
            ui.settle();
        }
    }
    private void album() throws Exception {
        ui.tap("Play album");
        ui.ready();
        prepared();
        assertEquals(2, created.size());
        assertTrue(player.linkedNext());
        assertEquals(STARTED, shadowOf(current).getState());
        assertEquals(PREPARED, shadowOf(next).getState());
        assertEquals(1, attachments);
    }
    // The framework shadow does not render audio or launch the linked player.
    // Inject its STARTED state and official event without calling MediaPlayer.start().
    private void nativeStart(MediaPlayer linked) {
        ShadowMediaPlayer shadow = shadowOf(linked);
        shadow.setState(STARTED);
        shadow.doStart();
        shadow.invokeInfoListener(MediaPlayer.MEDIA_INFO_STARTED_AS_NEXT, 0);
    }

    @Test public void nativeStartBeforeCompletionAdvancesExactlyOnceWithoutStartingANewService() throws Exception {
        ui.tap("Settings"); ui.tap("Listening history"); ui.confirmDialog(); ui.settle(); ui.tap("Back");
        album();
        long serial = player.generation();
        MediaPlayer previous = current, linked = next;
        MediaPlayer.OnCompletionListener stale = shadowOf(previous).getOnCompletionListener();
        String nextID = library.queue.entries.get(1).uid;
        Intent command = shadowOf(ui.app).getNextStartedService();
        assertNotNull(command);
        shadowOf(Looper.getMainLooper()).idleFor(7, TimeUnit.SECONDS);
        assertEquals(1, library.history.count());
        nativeStart(linked);
        stale.onCompletion(previous);
        prepared();
        assertTrue(player.playing);
        assertTrue(player.generation() > serial);
        assertEquals(1, library.queue.index);
        assertEquals(nextID, player.occurrence());
        assertEquals(END, shadowOf(previous).getState());
        assertSame(linked, current);
        assertEquals(3, created.size());
        assertEquals(1, library.history.count());
        assertEquals(List.of("t01"), library.history.finished(ListeningHistory.today()));
        assertNull(shadowOf(ui.app).getNextStartedService());
        assertEquals(nextID, ui.app.vault.load(true).queue.current().uid);
        String folder = System.getProperty("study.output");
        if (folder != null) Files.writeString(java.nio.file.Path.of(folder, "transition.json"),
                new org.json.JSONObject().put("sameSession", current.getAudioSessionId() == next.getAudioSessionId())
                        .put("linkedOccurrences", attachments).put("queueIndexAfterLateCompletion", library.queue.index)
                        .put("retiredPlayerReleased", shadowOf(previous).getState() == END)
                        .put("qualifiedEvents", library.history.count()).toString(2));
    }

    @Test public void reorderedDuplicateAndCompletionFirstAdoptOnlyTheSelectedOccurrence() throws Exception {
        ui.tap("Playlists"); ui.tap("Night train"); ui.tap("Play"); ui.ready(); prepared();
        MediaPlayer obsolete = next;
        String repeatID = library.queue.entries.get(2).uid;
        ui.tap("Up Next");
        ui.tap("Actions for First light, 3 of 4"); ui.choose("Move up"); prepared();
        assertEquals(END, shadowOf(obsolete).getState());
        assertTrue(player.linkedNext());
        assertNotSame(obsolete, next);
        assertEquals(repeatID, library.queue.entries.get(1).uid);
        MediaPlayer linked = next;
        shadowOf(current).invokeCompletionListener();
        assertEquals(0, library.queue.index);
        nativeStart(linked);
        shadowOf(Looper.getMainLooper()).idleFor(450, TimeUnit.MILLISECONDS);
        prepared();
        assertEquals(1, library.queue.index);
        assertEquals(repeatID, player.occurrence());
        assertEquals("t01", library.current().id);
        assertEquals(0, library.history.count());
        assertEquals(4, library.playlists.values().iterator().next().entries.size());
        assertSame(linked, current);
        ui.tap("Clear upcoming"); prepared();
        assertFalse(player.linkedNext());
        assertEquals(2, library.queue.entries.size());
    }

    @Test public void liveSeekRetiresThePendingBoundaryAndItsDecoder() throws Exception {
        album();
        MediaPlayer head = current, linked = next;
        Library.Entry selected = library.queue.current();
        shadowOf(head).invokeCompletionListener();
        assertSame(selected, library.queue.current());
        shadowOf(head).setSeekDelay(-1);
        player.seek(2100);
        shadowOf(Looper.getMainLooper()).idleFor(450, TimeUnit.MILLISECONDS);
        assertEquals(END, shadowOf(linked).getState());
        assertSame(selected, library.queue.current());
        assertFalse(player.playing);
        assertFalse(player.linkedNext());
        assertEquals(2100, player.position());
        shadowOf(head).invokeSeekCompleteListener();
        prepared();
        assertTrue(player.playing);
        assertTrue(player.linkedNext());
        assertSame(head, current);
        assertNotSame(linked, next);
        assertSame(selected, library.queue.current());
    }

    @Test public void seekAndRouteLossRetirePreparedPlayersAndPreventLateAdvance() throws Exception {
        album();
        MediaPlayer stale = next;
        player.seek(2400);
        assertEquals(END, shadowOf(stale).getState());
        prepared();
        assertNotSame(stale, next);
        assertTrue(player.linkedNext());
        MediaPlayer pending = next;
        MediaPlayer.OnCompletionListener late = shadowOf(current).getOnCompletionListener();
        ui.app.sendBroadcast(new Intent(AudioManager.ACTION_AUDIO_BECOMING_NOISY));
        ui.settle();
        late.onCompletion(current);
        assertEquals(END, shadowOf(pending).getState());
        assertFalse(player.linkedNext());
        assertFalse(player.wanted);
        assertEquals(0, library.queue.index);
        assertTrue(library.queue.positionMs >= 2400);
    }

    @Test public void missingStartConfirmationReleasesLinkedPlayerAndUsesOrdinaryVerifiedPlayback() throws Exception {
        album();
        MediaPlayer stalled = next;
        shadowOf(current).invokeCompletionListener();
        shadowOf(Looper.getMainLooper()).idleFor(450, TimeUnit.MILLISECONDS);
        ui.ready(); prepared();
        assertEquals(END, shadowOf(stalled).getState());
        assertNotSame(stalled, current);
        assertEquals(1, library.queue.index);
        assertEquals("t02", library.current().id);
        assertTrue(player.playing);
    }

    @Test public void timerRepeatOneAndPreparationPreferenceBlockAutomaticLinking() throws Exception {
        album();
        ui.tap("Settings"); ui.tap("Prepare next track"); ui.settle();
        assertFalse(player.linkedNext());
        assertFalse(ui.app.settings.getBoolean("prepareNext", true));
        ui.tap("Prepare next track"); prepared();
        assertTrue(player.linkedNext());
        ui.tap("Back"); ui.tap("Up Next");
        ui.tap("Repeat · Off"); ui.tap("Repeat · All"); prepared();
        assertFalse(player.linkedNext());
        assertEquals(2, library.queue.repeat);
        ui.tap("Repeat · One"); prepared();
        assertTrue(player.linkedNext());
        ui.tap("Back"); ui.tap("Now Playing, First light, Study Ensemble 1");
        ui.tap("Sleep timer"); ui.choose("End of track"); prepared();
        assertFalse(player.linkedNext());
        assertTrue(player.playing);
        shadowOf(Looper.getMainLooper()).idleFor(13, TimeUnit.SECONDS);
        assertEquals(1, library.queue.index);
        assertFalse(player.wanted);
    }

    private void playNightTrain() throws Exception {
        ui.tap("Playlists"); ui.tap("Night train"); ui.tap("Play"); ui.ready(); prepared(); ui.tap("Up Next");
        assertTrue(player.linkedNext());
    }
    @Test public void undoAfterLinkedDuplicateRetainsItsPositionListeningCreditAndEffect() throws Exception {
        List<ActivityToneTest.TestPort> effects = new CopyOnWriteArrayList<>();
        player.sound.backend = (session, lost) -> {
            ActivityToneTest.TestPort effect = new ActivityToneTest.TestPort(session, lost);
            effects.add(effect);
            return effect;
        };
        ui.tap("Settings"); ui.tap("Listening history"); ui.confirmDialog();
        ui.tap("Equalizer"); ui.tap("Warm"); ui.tap("Enable"); ui.tap("Back"); ui.tap("Back");
        playNightTrain();
        List<Library.Entry> order = List.copyOf(library.queue.entries);
        ui.tap("Actions for First light, 3 of 4"); ui.choose("Move up"); prepared();
        MediaPlayer incoming = next;
        nativeStart(incoming); prepared();
        player.sound.pending().get(15, TimeUnit.SECONDS);
        ui.tap("Repeat · Off");
        shadowOf(Looper.getMainLooper()).idleFor(3300, TimeUnit.MILLISECONDS);
        int position = player.position();
        long generation = player.generation();
        ui.tap("Undo queue change"); prepared();
        assertEquals(generation, player.generation());
        assertTrue(player.playing && player.wanted);
        assertTrue(player.position() >= position);
        assertEquals(order, library.queue.entries);
        assertEquals(2, library.queue.index);
        assertSame(order.get(2), library.queue.current());
        assertEquals(1, library.queue.repeat);
        assertEquals(0, library.history.count());
        assertEquals(1, effects.size());
        assertFalse(effects.get(0).closed);
        assertEquals(3, effects.get(0).end().gain[1], 0);
        assertEquals(STARTED, shadowOf(incoming).getState());
        Library.Queue saved = ui.app.vault.load(true).queue;
        assertEquals(order.get(2).uid, saved.current().uid);
        assertTrue(saved.positionMs >= position);
        shadowOf(Looper.getMainLooper()).idleFor(3400, TimeUnit.MILLISECONDS);
        assertEquals(1, library.history.count());
        String dir = System.getProperty("study.output");
        if (dir != null) Files.writeString(java.nio.file.Path.of(dir, "undo-boundary.json"), new org.json.JSONObject()
                .put("activeOriginalIndex", library.queue.index).put("samePlaybackGeneration", generation == player.generation())
                .put("sameOccurrence", order.get(2) == library.queue.current()).put("positionPreserved", saved.positionMs >= position)
                .put("effects", effects.size()).put("qualifiedPlays", library.history.count()).toString(2));
    }

    @Test public void undoAfterManualNextWhilePausedRestoresTailAndKeepsSavedCursor() throws Exception {
        playNightTrain();
        List<Library.Entry> order = List.copyOf(library.queue.entries);
        ui.tap("Actions for Winter glass, 4 of 4"); ui.choose("Remove from queue");
        ui.tap("Open Now Playing, First light, 1 of 3. Study Ensemble 1");
        ui.tap("Next"); ui.ready(); prepared();
        shadowOf(Looper.getMainLooper()).idleFor(2300, TimeUnit.MILLISECONDS);
        ui.tap("Pause"); ui.tap("Up Next");
        int position = player.position();
        assertTrue(position >= 2300);
        ui.tap("Undo queue change"); prepared();
        assertFalse(player.playing || player.wanted || player.linkedNext());
        assertEquals(order, library.queue.entries);
        assertSame(order.get(1), library.queue.current());
        assertEquals(position, player.position());
        Library.Queue saved = ui.app.vault.load(true).queue;
        assertEquals(order.get(1).uid, saved.current().uid);
        assertEquals(position, saved.positionMs);
        assertNull(saved.undo());
    }

    @Test public void beginningNewlyInsertedDuplicateExpiresEvenDetachedUndo() throws Exception {
        playNightTrain();
        String first = player.occurrence();
        ui.tap("Actions for First light, 1 of 4"); ui.choose("Play next"); prepared();
        String inserted = library.queue.entries.get(1).uid;
        assertNotEquals(first, inserted);
        android.view.View undo = ActivityJourneyTest.find(ui.root(), "Undo queue change");
        assertNotNull(undo);
        nativeStart(next); prepared();
        assertEquals(inserted, player.occurrence());
        assertNull(ActivityJourneyTest.find(ui.root(), "Undo queue change"));
        undo.performClick(); prepared();
        assertEquals(inserted, player.occurrence());
        assertTrue(player.playing);
        assertEquals(5, library.queue.entries.size());
        player.previous(); ui.ready(); prepared();
        assertEquals(first, player.occurrence());
        assertNull(ActivityJourneyTest.find(ui.root(), "Undo queue change"));
        assertEquals(5, ui.app.vault.load(true).queue.entries.size());
    }

    @Test public void partialLinkFailureExplicitlyDetachesAndOrdinaryPlaybackStillWorks() throws Exception {
        Player.Chain delegate = player.chain;
        int[] removals = {0};
        player.chain = (from, to) -> {
            delegate.attach(from, to);
            if (to != null) throw new IllegalStateException("Synthetic platform rejection");
            removals[0]++;
        };
        ui.tap("Play album"); ui.ready(); prepared();
        assertFalse(player.linkedNext());
        assertEquals(1, removals[0]);
        assertEquals(END, shadowOf(created.get(1)).getState());
        assertTrue(player.transition().contains("unavailable"));
        assertTrue(player.playing);
        player.chain = delegate;
        shadowOf(created.get(0)).invokeCompletionListener();
        ui.ready(); prepared();
        assertEquals(1, library.queue.index);
        assertEquals("t02", library.current().id);
        assertTrue(player.linkedNext());
    }

    @Test public void cancellingPendingPreparationDropsTheQueuedDecoderEvenAcrossScopeChanges() throws Exception {
        ui.tap("Settings"); ui.tap("Prepare next track"); ui.tap("Back");
        ui.tap("Play album"); ui.ready();
        assertEquals(1, created.size());
        CountDownLatch release = new CountDownLatch(1);
        Future<?> pending = ui.app.preparing.submit(() -> release.await(15, TimeUnit.SECONDS));
        try {
            ui.tap("Settings"); ui.tap("Prepare next track");
            assertEquals(1, ui.app.preparing.getQueue().size());
            ui.tap("Pause");
            assertTrue(ui.app.preparing.getQueue().isEmpty());
            ui.settle();
            ui.tap("Return to device library"); ui.settle();
            assertFalse(ui.app.library.study);
        } finally { release.countDown(); }
        pending.get(15, TimeUnit.SECONDS);
        prepared();
        assertEquals(1, created.size());
        assertFalse(player.wanted);
        assertFalse(player.linkedNext());
        assertNull(ui.app.library.current());
    }

    @Test public void nativePlaybackConfirmedAtCompletionWrapsRepeatAllAndLateInfoDoesNotSkip() throws Exception {
        album();
        ui.tap("Up Next"); ui.tap("Repeat · Off");
        player.jump(library.queue.entries.get(2).uid);
        ui.ready(); prepared();
        String first = library.queue.entries.get(0).uid;
        assertTrue(player.linkedNext());
        assertEquals(2, library.queue.index);
        MediaPlayer linked = next;
        ShadowMediaPlayer incoming = shadowOf(linked);
        incoming.setState(STARTED);
        incoming.doStart();
        shadowOf(current).invokeCompletionListener();
        assertEquals(first, player.occurrence());
        incoming.invokeInfoListener(MediaPlayer.MEDIA_INFO_STARTED_AS_NEXT, 0);
        prepared();
        assertEquals(0, library.queue.index);
        assertEquals(first, player.occurrence());
        assertEquals(STARTED, incoming.getState());
        assertSame(linked, current);
    }

    @Test public void corruptRetainedSuccessorCannotBeSubstitutedFromDisposableCache() throws Exception {
        ui.tap("Library"); ui.tap("After the light"); ui.tap("Save offline"); ui.settle();
        Track damaged = library.tracks.get("t02");
        ui.app.vault.playback(damaged, null);
        Files.write(ui.app.vault.retained(damaged).toPath(), new byte[]{0});
        ui.tap("Play"); ui.ready(); prepared();
        assertFalse(player.linkedNext());
        assertTrue(player.playing);
        assertEquals(1, created.size());
        assertFalse(library.damaged.contains("t02"));
        shadowOf(created.get(0)).invokeCompletionListener();
        prepared();
        assertFalse(player.playing);
        assertTrue(library.damaged.contains("t02"));
        assertTrue(ui.app.vault.cached(damaged).isFile());
    }
}
