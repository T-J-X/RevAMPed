package dev.revamped;

import android.content.Intent;
import android.media.session.MediaSession;
import java.util.*;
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
