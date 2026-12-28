package dev.revamped;

import android.content.Intent;
import android.view.View;
import java.io.File;
import java.nio.file.Files;
import java.util.*;
import org.json.JSONObject;
import org.junit.*;
import org.junit.runner.RunWith;
import org.robolectric.*;
import org.robolectric.android.controller.ActivityController;
import org.robolectric.annotation.*;
import org.robolectric.shadows.ShadowMediaPlayer;
import static dev.revamped.ActivityJourneyTest.find;
import static org.junit.Assert.*;

/** Real launcher navigation, generated study tones and framework playback callbacks. */
@RunWith(RobolectricTestRunner.class)
@Config(sdk = 35, application = RevAMPed.class, qualifiers = "w393dp-h852dp-port-mdpi")
@GraphicsMode(GraphicsMode.Mode.NATIVE)
public class ActivityMixTest {
    final ActivityJourneyTest ui = new ActivityJourneyTest();
    ActivityController<MainActivity> screen;
    Library library;

    @Before public void open() throws Exception {
        ShadowMediaPlayer.setMediaInfoProvider(ds -> new ShadowMediaPlayer.MediaInfo(12000, 10));
        screen = Robolectric.buildActivity(MainActivity.class,
                new Intent(Intent.ACTION_MAIN).addCategory(Intent.CATEGORY_LAUNCHER)).setup();
        screen.windowFocusChanged(true);
        ui.activity = screen.get();
        ui.app = (RevAMPed)ui.activity.getApplication();
        ui.settle();
        ui.tap("Explore the study"); ui.settle();
        library = ui.app.library;
    }
    @After public void close() throws Exception {
        RuntimeEnvironment.setFontScale(1f);
        if (screen != null) { ui.app.player.pause(); ui.settle(); screen.close(); }
    }
    private View see(String text) {
        View item = find(ui.root(), text);
        assertNotNull("Missing " + text, item);
        return item;
    }
    private void absent(String text) { assertNull(text, find(ui.root(), text)); }
    private void receipt(String name, JSONObject data) throws Exception {
        String folder = System.getProperty("study.output");
        if (folder != null) Files.writeString(new File(folder, name + ".json").toPath(), data.toString());
    }
    private void fromFirst() throws Exception {
        ui.tap("Actions for First light"); ui.choose("Make a Song Mix"); ui.settle();
        see("Song Mix"); see("First light"); absent("Connected Services"); absent("Plex");
    }

    @Test public void songMixExplainsItsOnlySeedThenQueuesWithoutDuplicates() throws Exception {
        ui.tap("Search"); ui.query("title:first");
        fromFirst();
        see("Also on After the light"); see("More from Study Ensemble 1");
        see("Electronic like “First light”"); absent("Home again"); absent("Sandbar");
        absent("Actions for First light");
        assertTrue(library.queue.entries.isEmpty());
        assertEquals(0,library.history.count());
        ui.shot("40-song-mix");
        ui.tap("Queue"); ui.choose("Add to end"); ui.settle();
        List<String> actual = Library.ids(library.queue.entries);
        assertEquals(11,actual.size());
        assertEquals(11,new HashSet<>(actual).size());
        assertFalse(actual.contains("t01"));
        assertFalse(ui.app.player.wanted);
        assertEquals(actual,Library.ids(ui.app.vault.load(true).queue.entries));
        see("No related songs available"); absent("Queue"); absent("Add to playlist");
        receipt("song-mix",new JSONObject().put("relationshipKinds",3).put("picks",actual.size())
                .put("unique",new HashSet<>(actual).size()).put("queuedSource",actual.contains("t01"))
                .put("playsWhileBrowsing",library.history.count()));
    }

    @Test public void staleSheetCannotRequeueAndStaleAnchorCannotRevealItsTitle() throws Exception {
        ui.tap("Library"); ui.tap("Tracks"); fromFirst();
        ui.tap("Queue");
        library.queue.add(List.of("t02"), false);
        ui.choose("Add to end"); ui.settle();
        assertEquals(List.of("t02"),Library.ids(library.queue.entries));
        ui.app.changed(); ui.settle();
        absent("Actions for The shape of a quiet morning");
        View old = see("Queue");
        Track replacement = Library.read(true,DiscoveryTest.study(),null).tracks.get("t01");
        library.tracks.put("t01",replacement); ui.app.publish(); ui.settle();
        see("Mix unavailable"); absent("First light"); absent("Queue"); old.performClick(); ui.settle();
        assertEquals(1,library.queue.entries.size());
    }

    @Test public void savedMixSurvivesRecreationAndWillNotSubstituteATemporaryFile() throws Exception {
        ui.tap("Library"); ui.tap("After the light"); ui.tap("Save offline"); ui.settle();
        ui.tap("Back"); ui.tap("Downloads"); ui.tap("Tracks"); fromFirst();
        see("SAVED TRACKS ONLY");
        see("The shape of a quiet morning"); see("Colour after midnight");
        absent("Quiet relay"); absent("Winter glass"); absent("Save offline");
        screen.recreate(); ui.activity = screen.get(); ui.settle();
        see("SAVED TRACKS ONLY"); see("Also on After the light");
        ui.tap("Settings"); ui.tap("Theme"); ui.choose("Dark"); ui.tap("Back"); ui.settle();
        ui.shot("41-saved-mix");
        ui.tap("Play"); ui.ready();
        assertEquals(Set.of("t02","t03"), new HashSet<>(Library.ids(library.queue.entries)));
        for (Library.Entry e : ui.app.vault.load(true).queue.entries) {
            assertNotNull(e.savedDigest); assertEquals(e.savedDigest,library.digests.get(e.id));
        }
        ui.tap("Pause"); ui.settle();
        ui.app.unpin(library.pins.keySet().iterator().next()); ui.settle();
        see("Mix unavailable"); absent("First light");
        assertTrue(ui.app.vault.playback(library.current(),null).exists());
        assertFalse(see("Play").isEnabled());
        assertFalse(see("Play").performClick());
        ui.app.player.play(); ui.settle();  // A direct retry must still refuse the temporary copy.
        assertFalse(ui.app.player.wanted); assertTrue(ui.app.player.failure.startsWith("Saved copy unavailable"));
        receipt("song-mix-saved",new JSONObject().put("picks",library.queue.entries.size())
                .put("recreated",true).put("boundAfterReload",true).put("temporaryCopyRejected",true));
    }

    @Test public void queueSongAndPlaylistFallbackRequireAnActualRelationship() throws Exception {
        library.favourites.clear(); library.hidden.clear();
        ui.app.changed(); ui.settle();
        ui.tap("Open daily mix"); see("Related to songs in your playlists.");
        ui.tap("Back"); ui.tap("Library"); ui.tap("Tracks");
        ui.tap("Actions for First light"); ui.choose("Add to end"); ui.settle();
        ui.tap("Listen"); ui.tap("Open daily mix"); see("Related to “First light” in your queue.");
        ui.tap("Up Next"); ui.tap("Actions for First light, 1 of 1"); ui.choose("Make a Song Mix");
        see("Song Mix"); absent("Actions for First light");
        ui.tap("Queue"); ui.choose("Play next"); ui.settle();
        List<String> rows = Library.ids(library.queue.entries);
        assertEquals(12, rows.size()); assertEquals(12,new HashSet<>(rows).size());
        assertEquals("t01",library.queue.current().id);
        assertFalse(ui.app.player.wanted);
    }

    @Test public void optionalLabelsAreKnownSourceFactsWithSpokenTextAndPersistIndependently() throws Exception {
        ui.tap("Library"); ui.tap("Tracks"); see("Play First light. Study Ensemble 1");
        absent("Explicit"); absent("PCM"); absent("16-bit · 44.1 kHz");
        ui.tap("Settings"); ui.tap("Song labels");
        assertEquals("On", see("Explicit content").getStateDescription());
        assertEquals("Off", see("Source codec").getStateDescription());
        assertEquals("Off", see("Source quality").getStateDescription());
        ui.tap("Source codec"); ui.tap("Source quality");
        ui.shot("42-song-labels"); ui.tap("Back"); ui.tap("Back"); ui.settle();
        see("PCM · 16-bit · 44.1 kHz"); absent("Explicit");
        see("Play First light. Study Ensemble 1. PCM · 16-bit · 44.1 kHz");
        ui.shot("43-source-facts");
        ui.tap("First light"); ui.ready(); ui.tap("Now Playing, First light, Study Ensemble 1");
        see("PCM · 16-bit · 44.1 kHz");
        ui.tap("Settings"); ui.tap("Song labels"); ui.tap("Source codec"); ui.tap("Back"); ui.tap("Back");
        see("16-bit · 44.1 kHz"); absent("PCM · 16-bit · 44.1 kHz");
        screen.recreate(); ui.activity=screen.get(); ui.settle();
        see("16-bit · 44.1 kHz");
        ui.tap("Settings"); ui.tap("Song labels"); ui.tap("Source quality");
        ui.tap("Back"); ui.tap("Back"); absent("16-bit · 44.1 kHz");
    }

    @Test @Config(qualifiers="w320dp-h640dp-port-mdpi")
    public void narrowMixKeepsTypedExplanationsAndTargets() throws Exception {
        RuntimeEnvironment.setFontScale(1.6f);
        ui.tap("Settings"); ui.tap("Increase contrast"); ui.tap("Reduce motion"); ui.tap("Back");
        ui.tap("Search"); ui.query("title:first"); fromFirst();
        ui.shot("44-song-mix-large");
        assertTrue(see("Play").getHeight() >= 48);
        assertTrue(see("Queue").getHeight() >= 48);
        assertTrue(see("Queue").getTop() >= see("Add to playlist").getBottom());
        assertTrue(see("Add to playlist").getTop() >= see("Play").getBottom());
        see("Also on After the light"); see("Electronic like “First light”");
    }
}
