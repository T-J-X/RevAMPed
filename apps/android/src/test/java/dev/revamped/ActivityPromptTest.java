package dev.revamped;

import android.app.AlertDialog;
import android.content.Intent;
import android.os.Looper;
import android.view.View;
import android.view.ViewGroup;
import android.widget.EditText;
import android.widget.ListView;
import java.io.File;
import java.nio.file.Files;
import java.util.List;
import java.util.concurrent.TimeUnit;
import org.json.JSONObject;
import org.junit.*;
import org.junit.runner.RunWith;
import org.robolectric.*;
import org.robolectric.android.controller.ActivityController;
import org.robolectric.annotation.*;
import org.robolectric.shadows.ShadowAlertDialog;
import static dev.revamped.ActivityJourneyTest.search;
import static org.junit.Assert.*;
import static org.robolectric.Shadows.shadowOf;

/** Posted actions originate on attached controls. Verify the library again from disk after dispatch. */
@RunWith(RobolectricTestRunner.class)
@Config(sdk = 35, application = RevAMPed.class, qualifiers = "w393dp-h852dp-port-mdpi")
@GraphicsMode(GraphicsMode.Mode.NATIVE)
@LooperMode(LooperMode.Mode.PAUSED)
public class ActivityPromptTest {
    private final ActivityJourneyTest ui = new ActivityJourneyTest();
    private ActivityController<MainActivity> screen;
    private Library source;
    private int original, visible, retired;

    @Before public void open() throws Exception {
        screen = Robolectric.buildActivity(MainActivity.class,
                new Intent(Intent.ACTION_MAIN).addCategory(Intent.CATEGORY_LAUNCHER)).setup();
        screen.windowFocusChanged(true);
        ui.activity = screen.get();
        ui.app = (RevAMPed)ui.activity.getApplication();
        ui.settle(); ui.tap("Explore the study"); ui.settle();
        source = ui.app.library;
        original = source.playlists.size();
    }
    @After public void close() throws Exception {
        if (screen != null) { ui.app.player.pause(); ui.settle(); screen.close(); }
    }
    private static AlertDialog dialog() {
        AlertDialog alert = ShadowAlertDialog.getLatestAlertDialog();
        assertNotNull(alert);
        assertTrue(alert.isShowing());
        return alert;
    }
    private static EditText input(AlertDialog alert) {
        EditText name = search(alert.getWindow().getDecorView());
        assertNotNull(name);
        return name;
    }
    private AlertDialog newName() {
        ui.tap("Actions for First light");
        ui.choose("Add to playlist");
        ui.confirmDialog();
        AlertDialog name = dialog();
        input(name).setText("Study list");
        return name;
    }
    private void first() throws Exception {
        ui.tap("Search"); ui.query("title:first");
    }
    private void pending(AlertDialog prompt) {
        View save = prompt.getButton(AlertDialog.BUTTON_POSITIVE);
        assertTrue(prompt.isShowing() && save.isAttachedToWindow());
        assertTrue(save.post(() -> {
            if (prompt.isShowing() && save.isAttachedToWindow()) visible++;
            else retired++;
            save.performClick();
        }));
    }
    private void flush() throws Exception {
        shadowOf(Looper.getMainLooper()).idleFor(1500, TimeUnit.MILLISECONDS);
        ui.searched();
    }
    private void count(int expected) throws Exception {
        flush();
        assertEquals(expected, source.playlists.size() - original);
        assertEquals(expected, ui.app.vault.load(true).playlists.size() - original);
    }
    private void outcome(String label, int expected) throws Exception {
        count(expected);
        String folder = System.getProperty("study.output");
        if (folder != null) {
            JSONObject data = new JSONObject().put("visibleDispatch", visible).put("retiredDispatch", retired)
                    .put("liveDelta", source.playlists.size() - original)
                    .put("reloadedDelta", ui.app.vault.load(true).playlists.size() - original);
            Files.writeString(new File(folder, "prompt-" + label + ".json").toPath(), data.toString());
        }
    }

    @Test public void postedTwiceAfterCorrectingBlankCommitsOnceAndKeepsSearchUsable() throws Exception {
        first();
        AlertDialog name = newName();
        input(name).setText("   ");
        ui.confirmDialog(); count(0);
        assertTrue(name.isShowing()); assertNotNull(input(name).getError());
        input(name).setText("  Corrected  ");
        pending(name); pending(name);
        assertEquals(0, visible + retired);
        outcome("corrected", 1);
        assertEquals(1,visible); assertEquals(1,retired);
        assertFalse(name.isShowing());
        assertEquals("title:first",search(ui.root()).getText().toString());
        Library restored = ui.app.vault.load(true);
        Library.Playlist added = restored.playlists.values().stream()
                .filter(p -> p.name.equals("Corrected")).findFirst().orElseThrow();
        assertEquals(List.of("t01"),added.ids());
        ui.tap("Actions for First light"); ui.choose("Play next"); flush();
        assertEquals(List.of("t01"),Library.ids(source.queue.entries));
    }

    @Test public void replayingRetiredSongMixSaveCannotDuplicateItsElevenTracks() throws Exception {
        first(); ui.tap("Actions for First light"); ui.choose("Make a Song Mix");
        ui.tap("Add to playlist"); ui.confirmDialog();
        AlertDialog name = dialog();
        input(name).setText("Mix collection");
        View save = name.getButton(AlertDialog.BUTTON_POSITIVE);
        ui.confirmDialog(); count(1);
        assertFalse(name.isShowing()); assertFalse(save.isAttachedToWindow());
        save.performClick(); count(1);
        Library.Playlist saved = ui.app.vault.load(true).playlists.values().stream()
                .filter(p -> p.name.equals("Mix collection")).findFirst().orElseThrow();
        assertEquals(11,saved.entries.size());
        assertFalse(saved.ids().contains("t01"));
        ui.tap("Queue"); ui.choose("Play next"); flush();
        assertEquals(saved.ids(),Library.ids(source.queue.entries));
    }

    @Test public void negativeButtonCancelsBeforeQueuedSaveAndFreshPromptIsIndependent() throws Exception {
        first();
        AlertDialog name = newName();
        pending(name);
        name.getButton(AlertDialog.BUTTON_NEGATIVE).performClick();
        outcome("cancelled",0);
        assertEquals(0,visible); assertEquals(1,retired);
        AlertDialog next = newName();
        input(next).setText("Second");
        name.getButton(AlertDialog.BUTTON_POSITIVE).performClick();
        count(0);
        assertSame(next,dialog());
        ui.confirmDialog(); count(1);
    }

    @Test public void cancelledPickerCannotDismissOrAppendToSuccessor() throws Exception {
        ui.tap("Library"); ui.tap("Tracks"); ui.tap("Actions for Silk gears");
        ui.choose("Add to playlist");
        AlertDialog picker = dialog();
        ListView results = list(picker.getWindow().getDecorView());
        assertNotNull(results);
        assertEquals(1, results.getCount());
        View cell = results.getChildAt(0);
        ui.confirmDialog();
        AlertDialog name = dialog();
        assertNotSame(picker,name);
        assertFalse(results.isAttachedToWindow());
        results.performItemClick(cell, 0, 0);
        picker.getButton(AlertDialog.BUTTON_POSITIVE).performClick();
        flush();
        assertSame(name,dialog());
        assertEquals(4, source.playlists.values().iterator().next().entries.size());
        count(0);
        input(name).setText("Safe"); ui.confirmDialog(); count(1);
    }
    private static ListView list(View view) {
        if (view instanceof ListView) return (ListView)view;
        if (view instanceof ViewGroup) {
            ViewGroup group = (ViewGroup)view;
            for (int i=0; i<group.getChildCount(); i++) {
                ListView match = list(group.getChildAt(i));
                if (match != null) return match;
            }
        }
        return null;
    }

    @Test public void cancelledAndObsoleteDeletionsPreserveTheCurrentPlaylist() throws Exception {
        ui.tap("Playlists"); ui.tap("Night train");
        Library.Playlist list = source.playlists.values().iterator().next();
        ui.tap("Edit"); ui.choose("Delete playlist");
        AlertDialog delete = dialog();
        pending(delete);
        delete.cancel();
        count(0);
        assertSame(list,source.playlists.get(list.key));
        ui.tap("Edit"); ui.choose("Delete playlist");
        Library.Playlist replacement = list.copy();
        source.playlists.put(list.key,replacement); ui.app.changed(); ui.settle();
        ui.confirmDialog(); count(0);
        assertSame(replacement,source.playlists.get(list.key));
        ui.tap("Edit"); ui.choose("Delete playlist");
        replacement.append(List.of("t09"),false); ui.app.changed(); ui.settle();
        ui.confirmDialog(); count(0);
        assertEquals(5,ui.app.vault.load(true).playlists.get(list.key).entries.size());
        ui.tap("Edit"); ui.choose("Delete playlist"); ui.confirmDialog(); count(-1);
        ui.tap("Undo deletion"); count(0);
        assertEquals(5,ui.app.vault.load(true).playlists.get(list.key).entries.size());
    }

    @Test public void doubleRenameKeepsUndoAndCancelledAddDoesNotMutateThePlaylist() throws Exception {
        ui.tap("Playlists"); ui.tap("Night train");
        Library.Playlist list = source.playlists.values().iterator().next();
        ui.tap("Edit"); ui.choose("Rename");
        AlertDialog rename = dialog();
        input(rename).setText("Renamed");
        pending(rename); pending(rename); flush();
        assertEquals("Renamed",ui.app.vault.load(true).playlists.get(list.key).name);
        ui.tap("Undo"); flush();
        assertEquals("Night train",ui.app.vault.load(true).playlists.get(list.key).name);
        ui.tap("Add songs");
        AlertDialog songs = dialog();
        ListView values = songs.getListView();
        values.performItemClick(values.getChildAt(2), 2, 2);
        pending(songs); songs.cancel(); flush();
        assertEquals(4,ui.app.vault.load(true).playlists.get(list.key).entries.size());
        ui.tap("Add songs");
        values = dialog().getListView();
        values.performItemClick(values.getChildAt(2), 2, 2);
        ui.confirmDialog(); flush();
        assertEquals(5,ui.app.vault.load(true).playlists.get(list.key).entries.size());
    }

    @Test public void scopedPromptStopsOnRecreationAndSourceChange() throws Exception {
        first();
        AlertDialog prior = newName();
        View save = prior.getButton(AlertDialog.BUTTON_POSITIVE);
        screen.recreate(); ui.activity=screen.get(); ui.settle();
        assertFalse(save.isAttachedToWindow());
        save.performClick(); count(0);
        assertEquals(0, search(ui.root()).length());
        ui.query("title:first");
        prior = newName(); save = prior.getButton(AlertDialog.BUTTON_POSITIVE);
        ui.app.open(false); ui.settle();
        assertFalse(ui.app.library.study); assertFalse(prior.isShowing());
        save.performClick(); count(0);
        assertTrue(ui.app.vault.load(false).playlists.isEmpty());
    }

    @Test public void cancelledConsentAndOldGainAndPresetActionsStayRetired() throws Exception {
        ui.tap("Settings"); ui.tap("Listening history");
        AlertDialog consent = dialog();
        pending(consent); consent.cancel(); flush();
        assertFalse(source.history.enabled());
        ui.tap("Equalizer");
        SoundEngine sound = ui.app.player.sound;
        ui.tap("Adjust 63 Hz");
        AlertDialog gain = dialog();
        input(gain).setText("6");
        pending(gain); gain.cancel(); flush();
        assertEquals(0,sound.slot().shape.value(1));
        ui.tap("Adjust 63 Hz"); input(dialog()).setText("3"); ui.confirmDialog();
        gain.getButton(AlertDialog.BUTTON_NEUTRAL).performClick(); flush();
        assertEquals(3,sound.slot().shape.value(1));
        ui.tap("Presets"); ui.choose("Save as new preset");
        AlertDialog save = dialog(); input(save).setText("Curve");
        pending(save); save.cancel(); flush();
        assertTrue(sound.book.custom.isEmpty());
        ui.tap("Presets"); ui.choose("Save as new preset");
        input(dialog()).setText("Curve"); ui.confirmDialog(); flush();
        ui.tap("Presets"); ui.choose("Delete preset");
        AlertDialog delete = dialog();
        pending(delete); delete.cancel(); flush();
        assertTrue(sound.book.custom.containsKey("Curve"));
        assertTrue(ToneBook.read(ui.app.settings.getString(SoundEngine.KEY,null)).custom.containsKey("Curve"));
    }
}
