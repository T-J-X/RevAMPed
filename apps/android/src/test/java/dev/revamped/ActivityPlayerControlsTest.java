package dev.revamped;

import android.content.Intent;
import android.graphics.Rect;
import android.os.Looper;
import android.view.KeyEvent;
import android.view.View;
import android.view.ViewGroup;
import android.widget.EditText;
import android.widget.ScrollView;
import android.widget.TextView;
import java.nio.file.Files;
import java.nio.file.Path;
import org.json.JSONObject;
import org.junit.*;
import org.junit.runner.RunWith;
import org.robolectric.*;
import org.robolectric.android.controller.ActivityController;
import org.robolectric.android.controller.ServiceController;
import org.robolectric.annotation.*;
import org.robolectric.shadows.ShadowMediaPlayer;

import static dev.revamped.ActivityJourneyTest.*;
import static org.junit.Assert.*;
import static org.robolectric.Shadows.shadowOf;

/** Launcher, synthetic study and a simulated playback service. No account or device required. */
@RunWith(RobolectricTestRunner.class)
@Config(sdk = 35, application = RevAMPed.class, qualifiers = "w393dp-h852dp-port-mdpi")
@GraphicsMode(GraphicsMode.Mode.NATIVE)
public class ActivityPlayerControlsTest {
    private final ActivityJourneyTest ui = new ActivityJourneyTest();
    private ActivityController<MainActivity> screen;
    private ServiceController<PlaybackService> service;

    @Before public void open() throws Exception {
        ShadowMediaPlayer.setMediaInfoProvider(ds -> new ShadowMediaPlayer.MediaInfo(12000, 10));
        screen = Robolectric.buildActivity(MainActivity.class,
                new Intent(Intent.ACTION_MAIN).addCategory(Intent.CATEGORY_LAUNCHER)).setup();
        screen.windowFocusChanged(true);
        ui.activity = screen.get();
        ui.app = (RevAMPed)ui.activity.getApplication();
        ui.settle();
        ui.tap("Explore the study");
        ui.settle();
    }
    @After public void close() throws Exception {
        if (service != null) service.destroy();
        if (screen != null) { ui.app.player.pause(); ui.settle(); screen.close(); }
        RuntimeEnvironment.setFontScale(1f);
    }
    private void start() throws Exception {
        Intent command = shadowOf(ui.app).getNextStartedService();
        assertEquals(PlaybackService.class.getName(), command.getComponent().getClassName());
        service = Robolectric.buildService(PlaybackService.class, command).create().startCommand(0, 1);
        ui.ready();
    }
    private View control(String label) {
        View view = find(ui.root(), label);
        assertNotNull("Missing " + label, view);
        return view;
    }
    private void receipt(String name, JSONObject values) throws Exception {
        String output = System.getProperty("study.output");
        if (output != null) Files.writeString(Path.of(output, name + ".json"), values.toString());
    }
    private void openPlayer() throws Exception {
        ui.tap("Library"); ui.tap("After the light"); ui.tap("Queue"); ui.choose("Add to end");
        ui.settle(); ui.tap("Now Playing, First light, Study Ensemble 1");
    }
    private void pressCentre() {
        assertTrue(ui.activity.dispatchKeyEvent(new KeyEvent(KeyEvent.ACTION_DOWN, KeyEvent.KEYCODE_DPAD_CENTER)));
        assertTrue(ui.activity.dispatchKeyEvent(new KeyEvent(KeyEvent.ACTION_UP, KeyEvent.KEYCODE_DPAD_CENTER)));
        shadowOf(Looper.getMainLooper()).idle();
    }
    private void narrow() {
        RuntimeEnvironment.setFontScale(1.6f);
        ui.tap("Settings");
        ui.tap("Reduce motion"); ui.tap("Increase contrast"); ui.tap("Back");
        assertTrue(ui.activity.largeText && ui.activity.theme.high && !ui.activity.theme.motion);
    }

    // The currently selected preset also appears as a non-clickable heading.
    private static View action(View node, String label) {
        if (node.isClickable() && (label.contentEquals(String.valueOf(node.getContentDescription()))
                || node instanceof TextView && label.contentEquals(((TextView)node).getText()))) return node;
        if (node instanceof ViewGroup group) {
            for (int i = 0; i < group.getChildCount(); i++) {
                View item = action(group.getChildAt(i), label);
                if (item != null) return item;
            }
        }
        return null;
    }

    // Scroll the page vertically only. A view can have a 48 dp target yet be outside a clipped strip.
    private void visible(String shot, String... labels) throws Exception {
        View first = control(labels[0]);
        View parent = first;
        while (!(parent instanceof ScrollView)) parent = (View) parent.getParent();
        ScrollView page = (ScrollView)parent;
        Rect bounds = new Rect();
        first.getDrawingRect(bounds);
        page.offsetDescendantRectToMyCoords(first, bounds);
        page.scrollTo(0, bounds.top - ui.activity.dp(12));
        ui.shot(shot);
        JSONObject measurements = new JSONObject();
        for (String label : labels) {
            View item = action(ui.root(), label);
            assertNotNull(label, item);
            Rect shown = new Rect();
            if (!item.getGlobalVisibleRect(shown)) shown.setEmpty();
            measurements.put(label, new JSONObject().put("width", item.getWidth()).put("height", item.getHeight())
                    .put("visibleWidth", shown.width()).put("visibleHeight", shown.height()));
        }
        receipt(shot, measurements);
        for (String label : labels) {
            JSONObject size = measurements.getJSONObject(label);
            assertTrue(label, size.getInt("width") >= ui.activity.dp(48) && size.getInt("height") >= ui.activity.dp(48));
            assertEquals(label, size.getInt("width"), size.getInt("visibleWidth"));
            assertEquals(label, size.getInt("height"), size.getInt("visibleHeight"));
        }
    }

    private Library.Entry retireLastCopy() throws Exception {
        Library lib = ui.app.library;
        ui.tap("Library"); ui.tap("Tracks"); ui.tap("Actions for First light");
        ui.choose("Save offline"); ui.settle();
        ui.tap("Downloads"); ui.tap("Tracks"); ui.tap("First light"); start();
        ui.tap("Now Playing, First light, Study Ensemble 1");
        Library.Entry entry = lib.queue.current();
        assertNotNull(entry.savedDigest);
        assertTrue(ui.app.vault.playback(lib.current(), null).isFile());
        ui.tap("Song actions"); ui.choose("Remove offline copy"); ui.confirmDialog(); ui.settle();
        assertFalse(ui.app.player.wanted);
        assertFalse(lib.dispatchable(entry));
        assertTrue(lib.retained().isEmpty());
        control("Saved copy unavailable");
        return entry;
    }

    @Test public void removedLastCopyRequiresAnExplicitLibraryChoice() throws Exception {
        Library lib = ui.app.library;
        Library.Entry entry = retireLastCopy();
        ui.shot("46-retired-copy");
        receipt("retired-copy", new JSONObject().put("playEnabled", control("Play").isEnabled())
                .put("seekEnabled", control("Playback position").isEnabled())
                .put("hasLibraryRoute", find(ui.root(), "Open Library") != null)
                .put("staleMenuEnabled", find(ui.root(), "Song actions") != null && control("Song actions").isEnabled()));
        for (String label : new String[]{"Play", "Playback position", "Previous or restart", "Next"}) {
            assertFalse(label, control(label).isEnabled());
            assertFalse(label, control(label).isFocusable());
        }
        assertTrue(find(ui.root(), "Song actions") == null || !control("Song actions").isEnabled());
        assertTrue(control("Open Library").isFocusable());
        ui.tap("Open Library"); ui.searched();
        control("Search library");
        assertSame(entry, lib.queue.current());
        assertFalse(lib.dispatchable(entry));
        assertFalse(ui.app.player.wanted);
        assertFalse(control("Play").isEnabled());
        assertNull(shadowOf(ui.app).getNextStartedService());
        ui.tap("The shape of a quiet morning"); ui.ready();
        assertEquals("t02", lib.current().id);
        assertNull(lib.queue.current().savedDigest);
    }

    @Test public void retiredQueueOffersLibraryAndVerifiedResaveDoesNotResume() throws Exception {
        Library lib = ui.app.library;
        Library.Entry entry = retireLastCopy();
        ui.tap("Up Next");
        assertFalse(control("Play").isEnabled());
        assertNull(find(ui.root(), "Actions for First light, 1 of 1"));
        ui.tap("Open Library"); ui.searched();
        assertFalse(lib.dispatchable(entry));
        ui.tap("Actions for First light"); ui.choose("Save offline"); ui.settle();
        assertEquals(entry.savedDigest, lib.digests.get(entry.id));
        assertTrue(lib.dispatchable(entry));
        assertSame(entry, lib.queue.current());
        assertNull(ui.app.player.failure);
        assertFalse(ui.app.player.wanted);
        assertNull(shadowOf(ui.app).getNextStartedService());
        assertTrue(control("Play").isEnabled());
    }

    @Test public void centreKeyTogglesPlaybackWithoutLosingOrStealingFocus() throws Exception {
        openPlayer();
        assertTrue(control("Play").requestFocusFromTouch());
        pressCentre(); start();
        ui.shot("47-keyboard-pause");
        boolean pauseFocused = control("Pause").isFocused();
        assertTrue("Pause should retain focus", pauseFocused);
        pressCentre(); ui.settle();
        assertFalse(ui.app.player.wanted);
        boolean playFocused = control("Play").isFocused();
        assertTrue("Play should retain focus", playFocused);
        ui.tap("Settings"); ui.app.publish(); ui.settle();
        control("Connected Services");
        assertFalse(control("Play").isFocused());
        ui.tap("Back"); ui.tap("Back"); ui.tap("Back"); ui.tap("Search");
        EditText field = search(ui.root());
        assertTrue(field.requestFocusFromTouch());
        ui.query("quiet"); field.setSelection(3);
        ui.app.publish(); ui.searched();
        boolean caretPreserved = search(ui.root()).isFocused() && search(ui.root()).getSelectionStart() == 3;
        assertTrue("Search should keep its caret", caretPreserved);
        assertFalse(control("Play").isFocused());
        receipt("play-focus", new JSONObject().put("pauseFocused", pauseFocused)
                .put("playFocused", playFocused).put("searchCaretPreserved", caretPreserved));
    }

    @Test @Config(qualifiers = "w320dp-h640dp-port-mdpi")
    public void largePlayerShowsEverySecondaryAction() throws Exception {
        narrow(); openPlayer();
        visible("48-large-player-actions", "Up Next", "Add", "Song actions", "Enable equalizer");
    }
    @Test @Config(qualifiers = "w320dp-h640dp-port-mdpi")
    public void largeSearchShowsEveryFilter() throws Exception {
        narrow(); ui.tap("Search"); ui.query("year:2040");
        visible("49-large-search-actions", "Artist", "Album", "Title", "Genre", "Year", "Codec", "Format");
        ui.tap("Format");
        assertEquals("year:2040 format:", search(ui.root()).getText().toString());
    }
    @Test @Config(qualifiers = "w320dp-h640dp-port-mdpi")
    public void largeEqualizerShowsEveryFactoryPreset() throws Exception {
        narrow(); ui.tap("Settings"); ui.tap("Equalizer"); ui.tap("Vocal");
        visible("50-large-presets", "Flat", "Warm", "Vocal", "Air");
        ui.tap("Air"); assertTrue(action(ui.root(), "Air").isSelected());
    }
}
