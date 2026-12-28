package dev.revamped;

import android.content.Intent;
import android.os.Bundle;
import android.view.View;
import android.view.inputmethod.EditorInfo;
import android.widget.EditText;
import java.io.File;
import java.nio.file.Files;
import java.util.*;
import java.util.concurrent.*;
import org.json.JSONObject;
import org.junit.*;
import org.junit.runner.RunWith;
import org.robolectric.*;
import org.robolectric.android.controller.ActivityController;
import org.robolectric.annotation.*;
import org.robolectric.shadows.ShadowMediaPlayer;
import static dev.revamped.ActivityJourneyTest.*;
import static org.junit.Assert.*;

/** Exercise the actual launcher. The only catalog here is the bundled synthetic study. */
@RunWith(RobolectricTestRunner.class)
@Config(sdk = 35, application = RevAMPed.class, qualifiers = "w393dp-h852dp-port-mdpi")
@GraphicsMode(GraphicsMode.Mode.NATIVE)
public class ActivitySearchTest {
    final ActivityJourneyTest ui = new ActivityJourneyTest();
    ActivityController<MainActivity> activity;
    Library library;

    @Before public void open() throws Exception {
        ShadowMediaPlayer.setMediaInfoProvider(ds -> new ShadowMediaPlayer.MediaInfo(12000, 10));
        activity = Robolectric.buildActivity(MainActivity.class,
                new Intent(Intent.ACTION_MAIN).addCategory(Intent.CATEGORY_LAUNCHER)).setup();
        ui.activity = activity.get();
        ui.app = (RevAMPed)ui.activity.getApplication();
        ui.settle();
        ui.tap("Explore the study");
        ui.settle();
        library = ui.app.library;
    }
    @After public void close() throws Exception {
        RuntimeEnvironment.setFontScale(1f);
        if (activity != null) { ui.app.player.pause(); ui.settle(); activity.close(); }
    }
    private View see(String text) {
        View match = find(ui.root(), text);
        assertNotNull("Missing " + text, match);
        return match;
    }
    private void absent(String text) { assertNull(text, find(ui.root(), text)); }
    private void receipt(String name, JSONObject data) throws Exception {
        String folder = System.getProperty("study.output");
        if (folder != null) Files.writeString(new File(folder, name + ".json").toPath(), data.toString());
    }

    @Test public void searchChipsAndOneRecordingFilterPreserveTheTappedDuplicate() throws Exception {
        ui.tap("Search");
        ui.tap("Title");
        assertEquals("title:", search(ui.root()).getText().toString());
        ui.query("title:“First light”");
        see("1 match"); see("4 tracks · Matching songs"); absent("Quiet relay");
        ui.shot("34-search");
        ui.tap("Night train");
        ui.searched();
        see("2 matches"); absent("Save offline");
        see("Actions for First light, 1 of 4");
        see("Actions for First light, 3 of 4");
        ui.shot("35-filtered-playlist");
        ui.tap("Play First light, 3 of 4. Study Ensemble 1");
        ui.ready();
        assertEquals(List.of("t01"), Library.ids(library.queue.entries));
        assertNull(library.queue.current().savedDigest);
    }

    @Test public void filteredEditRetainsFocusAndUndoEvenWhenLastMatchIsRemoved() throws Exception {
        ui.tap("Playlists"); ui.tap("Night train");
        Library.Playlist playlist = library.playlists.values().iterator().next();
        String repeated = playlist.entries.get(2).uid;
        ui.query("title:first");
        assertTrue(see("Actions for First light, 3 of 4").requestFocusFromTouch());
        ui.tap("Actions for First light, 3 of 4"); ui.choose("Move up"); ui.searched();
        assertEquals(repeated, playlist.entries.get(1).uid);
        assertTrue(see("Actions for First light, 2 of 4").isFocused());
        ui.query("title:winter");
        assertTrue(see("Actions for Winter glass, 4 of 4").requestFocusFromTouch());
        ui.tap("Actions for Winter glass, 4 of 4"); ui.choose("Remove from playlist"); ui.searched();
        see("No matches");
        assertTrue(see("Undo").isFocused());
        ui.tap("Undo"); ui.searched();
        see("Actions for Winter glass, 4 of 4");
        assertEquals(repeated, library.playlists.get(playlist.key).entries.get(1).uid);
    }

    @Test public void filteredRemovalFollowsTheNextVisibleOccurrenceThenPreviousThenUndo() throws Exception {
        activity.windowFocusChanged(true);
        ui.tap("Library"); ui.tap("Artists"); ui.query("title:first");
        see("1 track"); absent("1 tracks");
        ui.tap("Playlists"); ui.tap("Night train"); ui.query("title:first");
        Library.Playlist list = library.playlists.values().iterator().next();
        String first = list.entries.get(0).uid;
        String other = list.entries.get(2).uid;
        assertTrue(see("Actions for First light, 1 of 4").requestFocusFromTouch());
        ui.tap("Actions for First light, 1 of 4"); ui.choose("Remove from playlist"); ui.searched();
        assertTrue(see("Actions for First light, 2 of 3").isFocused());
        assertEquals(other, list.entries.get(1).uid);
        ui.tap("Undo"); ui.searched();
        assertTrue(see("Actions for First light, 3 of 4").requestFocusFromTouch());
        ui.tap("Actions for First light, 3 of 4"); ui.choose("Remove from playlist"); ui.searched();
        assertEquals(first, library.playlists.get(list.key).entries.get(0).uid);
        assertTrue(see("Actions for First light, 1 of 3").isFocused());
        ui.tap("Actions for First light, 1 of 3"); ui.choose("Remove from playlist"); ui.searched();
        see("No matches");
        assertTrue(see("Undo").isFocused());
        ui.tap("Clear search");
        ui.tap("Actions for Winter glass, 2 of 2"); ui.choose("Remove from playlist"); ui.searched();
        see("On this device · 1 track"); absent("On this device · 1 tracks");
    }

    @Test public void searchIsEphemeralAndLibraryFiltersAreIndependent() throws Exception {
        ui.tap("Library"); ui.tap("Tracks");
        EditText field = search(ui.root());
        assertFalse(field.isSaveEnabled());
        assertEquals(View.IMPORTANT_FOR_AUTOFILL_NO, field.getImportantForAutofill());
        assertEquals(View.IMPORTANT_FOR_CONTENT_CAPTURE_NO, field.getImportantForContentCapture());
        assertNotEquals(0, field.getImeOptions() & EditorInfo.IME_FLAG_NO_PERSONALIZED_LEARNING);
        ui.query("genre:Electronic year:2025-2026 codec:pcm format:wav artist:\"study ensemble 1\" album:after");
        see("3 matches");
        ui.query("album:\"After the light\"");
        see("First light"); absent("Quiet relay");
        ui.shot("36-library-search");
        ui.tap("Favourites"); ui.searched();
        see("1 match"); see("First light");
        ui.tap("Playlists");
        assertEquals(0, search(ui.root()).length());
        ui.query("first relay"); see("No matches");
        ui.query("night"); see("4 tracks");
        ui.tap("Night train");
        assertEquals(0, search(ui.root()).length());
        ui.query("title:winter"); see("1 match");
        ui.tap("Back"); ui.searched();
        assertEquals("night", search(ui.root()).getText().toString());
        ui.tap("Library"); ui.searched();
        see("1 match");
        String privateTerm = "x-synthetic-query";
        ui.query(privateTerm); see("No matches");
        Bundle state = new Bundle();
        ui.activity.onSaveInstanceState(state);
        assertFalse(state.toString().contains(privateTerm));
        assertFalse(ui.app.settings.getAll().toString().contains(privateTerm));
        assertFalse(library.encode().contains(privateTerm));
        activity.recreate();
        ui.activity = activity.get();
        ui.settle();
        assertEquals(0, search(ui.root()).length());
        see("First light");
    }

    @Test public void deletedLiveListHasASeparatePlayableSavedEditionThatCannotUseCache() throws Exception {
        ui.tap("Playlists"); ui.tap("Night train");
        ui.tap("Save offline"); ui.settle();
        String reason = library.pins.keySet().iterator().next();
        ui.tap("Edit"); ui.choose("Delete playlist"); ui.confirmDialog(); ui.settle();
        assertTrue(library.playlists.isEmpty());
        assertEquals("Night train", ui.app.vault.load(true).savedNames.get(reason));
        ui.tap("Downloads"); ui.tap("Playlists");
        ui.query("title:first"); see("Night train");
        ui.tap("Night train"); ui.searched();
        see("4 of 4 ready · Saved playlist"); see("2 matches");
        absent("Edit"); absent("Add songs"); absent("Quiet relay");
        ui.shot("37-search-saved");
        ui.tap("Queue"); ui.choose("Add to end"); ui.settle();
        assertEquals(List.of("t01","t01"), Library.ids(library.queue.entries));
        assertNotEquals(library.queue.current().uid, library.queue.entries.get(1).uid);
        for (Library.Entry entry : ui.app.vault.load(true).queue.entries) {
            assertNotNull(entry.savedDigest);
            assertTrue(library.available(entry));
        }
        ui.tap("Up Next"); ui.tap("Play"); ui.ready();
        ui.tap("Pause"); ui.settle();
        ui.app.unpin(reason); ui.settle();
        assertTrue(ui.app.vault.playback(library.current(), null).isFile());
        assertFalse(see("Play").isEnabled());
        assertFalse(see("Play").performClick());
        ui.app.player.play(); ui.settle();  // Exercise dispatch even though the dock blocks the action.
        assertFalse(ui.app.player.wanted);
        assertFalse(ui.app.player.playing);
        assertTrue(ui.app.player.failure.startsWith("Saved copy unavailable"));
        receipt("saved-search", new JSONObject().put("retainedRows", 4)
                .put("matchedOccurrences", library.queue.entries.size()).put("readonly", true)
                .put("boundAfterReload", true).put("temporaryCopyRejected", true));
    }

    @Test public void savedAlbumViaMenuKeepsPartialSubsetAndCurrentPlaylistRemainsReadOnly() throws Exception {
        ui.tap("Search"); ui.query("title:first");
        ui.tap("Actions for First light"); ui.choose("Save offline"); ui.settle();
        ui.tap("Downloads"); ui.tap("Tracks");
        ui.query("title:quiet"); see("No matches");
        ui.query("title:first"); see("1 match");
        ui.tap("Actions for First light"); ui.choose("Open album");
        see("1 of 3 ready here"); absent("Colour after midnight"); absent("Save offline");
        ui.tap("Queue"); ui.choose("Add to end"); ui.settle();
        assertEquals(List.of("t01"), Library.ids(library.queue.entries));
        assertNotNull(library.queue.current().savedDigest);
        ui.tap("Back"); ui.searched(); ui.tap("Playlists"); ui.searched();
        ui.tap("Night train"); ui.searched();
        see("2 of 4 ready · Current playlist"); absent("Edit");
        ui.tap("Clear search");
        absent("Winter glass"); absent("Quiet relay");
        ui.tap("Settings"); ui.tap("Theme"); ui.choose("Dark"); ui.tap("Back"); ui.searched();
        see("Actions for First light, 1 of 4"); see("Actions for First light, 3 of 4");
        ui.shot("39-partial-playlist");
        ui.tap("Actions for First light, 3 of 4"); ui.choose("Play next");
        assertEquals(2, library.queue.entries.size());
        assertNotNull(library.queue.entries.get(1).savedDigest);
    }

    @Test public void newerQueryAndSourceChangesRetirePendingResultsAndDetachedRowActions() throws Exception {
        ui.tap("Library"); ui.tap("Tracks");
        View detached = see("Play First light. Study Ensemble 1");
        EditText field = search(ui.root());
        LibrarySearch finder = ui.activity.finder;
        CountDownLatch entered = new CountDownLatch(1), allow = new CountDownLatch(1);
        finder.worker.submit(() -> {
            entered.countDown();
            if (!allow.await(10, TimeUnit.SECONDS)) throw new AssertionError("no release");
            return null;
        });
        assertTrue(entered.await(10, TimeUnit.SECONDS));
        try {
            field.setText("title:quiet");
            field.setText("title:first");
            see("Searching locally…");
            assertEquals(1, finder.worker.getQueue().size());
            detached.performClick();
            assertNull(library.current());
        } finally { allow.countDown(); }
        ui.searched();
        see("1 match"); see("First light"); absent("Quiet relay");
        ui.tap("Actions for First light");
        field.setText("title:winter");
        ui.choose("Play now"); ui.searched();
        assertNull(library.current());
        see("Winter glass"); absent("First light");
        field.setText("title:first");
        finder.worker.submit(() -> {}).get(10, TimeUnit.SECONDS);
        ui.app.open(false); ui.settle();
        assertFalse(ui.app.library.study);
        see("Add music"); absent("First light");
        ui.tap("Explore the study"); ui.settle();
        ui.tap("Library"); ui.tap("Tracks"); ui.searched();
        assertEquals(0, search(ui.root()).length());
        see("First light"); see("Quiet relay");
        receipt("search-retirement", new JSONObject().put("maxQueuedWhileBlocked", 1)
                .put("detachedTapIgnored", true).put("oldMenuIgnored", true)
                .put("differentLibraryIgnored", true).put("termRestoredAfterSwitch", false));
    }

    @Test @Config(qualifiers = "w320dp-h640dp-port-mdpi")
    public void narrowTypeKeepsBoundedErrorsAndClearAccessible() throws Exception {
        RuntimeEnvironment.setFontScale(1.6f);
        ui.tap("Settings"); ui.tap("Increase contrast"); ui.tap("Back"); ui.tap("Search");
        ui.query("x ".repeat(33)); see("Use up to 32 search terms.");
        ui.query("É".repeat(257)); see("Shorten your search to 512 UTF-8 bytes.");
        ui.query("year:2040"); see("No matches");
        ui.shot("38-search-large-type");
        View clear = see("Clear search");
        assertTrue(clear.getWidth() >= 48 && clear.getHeight() >= 48);
        ui.tap("Clear search");
        assertEquals(0, search(ui.root()).length());
        assertTrue(search(ui.root()).isFocused());
        see("First light");
    }
}
