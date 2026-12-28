package dev.revamped;

import android.graphics.Rect;
import android.view.View;
import android.view.ViewGroup;
import android.widget.ScrollView;
import android.widget.TextView;
import java.nio.file.Files;
import java.nio.file.Path;
import java.util.List;
import java.util.Set;
import org.json.JSONObject;
import org.junit.*;
import org.junit.runner.RunWith;
import org.robolectric.RobolectricTestRunner;
import org.robolectric.RuntimeEnvironment;
import org.robolectric.annotation.*;

import static dev.revamped.ActivityJourneyTest.find;
import static org.junit.Assert.*;

/** Two editions with the same title and recommendation reason must remain distinguishable. */
@RunWith(RobolectricTestRunner.class)
@Config(sdk = 35, application = RevAMPed.class, qualifiers = "w393dp-h852dp-port-mdpi")
@GraphicsMode(GraphicsMode.Mode.NATIVE)
public class ActivityPreviewIdentityTest {
    private final ActivityMixTest study = new ActivityMixTest();
    private final ActivityJourneyTest ui = study.ui;
    private Library library;
    private Library.Playlist list;

    @Before public void open() throws Exception {
        study.open();
        library = study.library;
        // Restrict this activity's in-memory study. The shipped catalogue stays untouched.
        library.tracks.keySet().retainAll(Set.of("t01", "t04", "t07", "t10"));
        duplicate("t04", "Mira Lake");
        duplicate("t07", "Noah Reed");
        library.favourites.clear();
        library.playlists.clear();
        list = library.create("Distinct voices", List.of("t01"));
        ui.app.publish(); ui.settle();
    }
    @After public void close() throws Exception { study.close(); }

    private void duplicate(String id, String artist) throws Exception {
        Track source = library.tracks.get(id);
        library.tracks.put(id, new Track(source.json().put("toneHz", source.toneHz)
                .put("title", "Signal").put("artist", artist).put("genre", "Electronic"), true));
    }
    private void narrow() {
        RuntimeEnvironment.setFontScale(1.6f);
        ui.tap("Settings"); ui.tap("Increase contrast"); ui.tap("Reduce motion"); ui.tap("Back");
        assertTrue(ui.activity.largeText && ui.activity.theme.high && !ui.activity.theme.motion);
    }
    private static View required(View parent, String label) {
        View view = find(parent, label);
        assertNotNull("Missing " + label, view);
        return view;
    }
    private static void reveal(View item) {
        View parent = item;
        while (!(parent instanceof ScrollView)) parent = (View)parent.getParent();
        ScrollView page = (ScrollView)parent;
        Rect bounds = new Rect();
        item.getDrawingRect(bounds);
        page.offsetDescendantRectToMyCoords(item, bounds);
        page.scrollTo(0, bounds.top);
    }
    private static Rect fullyVisible(View item) {
        Rect visible = new Rect();
        assertTrue(item.getGlobalVisibleRect(visible));
        assertEquals(item.getWidth(), visible.width());
        assertEquals(item.getHeight(), visible.height());
        return visible;
    }
    private static void label(View row, String value) {
        TextView text = (TextView)required(row, value);
        fullyVisible(text);
        for (int i = 0; i < text.getLineCount(); i++) assertEquals(0, text.getLayout().getEllipsisCount(i));
    }
    private int target(View view) {
        assertTrue(view.isEnabled() && view.isClickable() && view.isFocusable());
        Rect box = fullyVisible(view);
        int side = Math.min(box.width(), box.height());
        assertTrue(side >= ui.activity.dp(48));
        return side;
    }
    private void preview(String name, boolean playlist) throws Exception {
        if (playlist) { ui.tap("Playlists"); ui.tap(list.name); ui.searched(); }
        View heading = required(ui.root(), playlist ? "Pairs well with this playlist" : "Daily mix");
        reveal(heading);
        ui.shot(name);
        assertNull("Both recordings would have the same spoken Play action",
                find(ui.root(), "Play Signal. Electronic like “First light”"));
        List<Discovery.Hit> expected = library.selectionRequest(playlist ? list : null, null, false,
                Math.floorDiv(System.currentTimeMillis(), 86400000L), true).get().hits;
        assertEquals(3, expected.size());
        int min = Integer.MAX_VALUE, last = -1, byArtist = 0, duplicates = 0;
        for (Discovery.Hit hit : expected) {
            Track t = hit.track;
            boolean artist = hit.reason.equals("More from " + t.artist());
            if (artist) byArtist++;
            if ("Signal".equals(t.title())) {
                assertEquals("Electronic like “First light”", hit.reason);
                duplicates++;
            }
            String caption = artist ? hit.reason : t.artist() + ". " + hit.reason;
            View play = required(ui.root(), "Play " + t.title() + ". " + caption);
            ViewGroup row = (ViewGroup)play.getParent();
            assertTrue("Ranking order changed", row.getTop() > last);
            last = row.getTop();
            reveal(row);
            min = Math.min(min, target(play));
            label(play, t.title());
            label(play, hit.reason);
            if (artist) assertNull(find(play, t.artist()));
            else label(play, t.artist());
            String identity = t.title() + ", " + t.artist();
            View menu = required(row, "Actions for " + identity);
            min = Math.min(min, target(menu));
            if (playlist) {
                View add = required(row, "Add " + identity);
                min = Math.min(min, target(add));
                assertFalse(Rect.intersects(fullyVisible(add), fullyVisible(menu)));
            }
        }
        assertEquals(2, duplicates);
        assertEquals(1, byArtist);
        assertTrue(library.queue.entries.isEmpty());
        assertEquals(List.of("t01"), list.ids());
        assertFalse(ui.app.player.wanted);
        assertEquals(0, library.history.count());
        String output = System.getProperty("study.output");
        if (output != null) Files.writeString(Path.of(output, name + ".json"), new JSONObject()
                .put("identifiedRows", expected.size()).put("sameTitle", duplicates)
                .put("singleArtistReason", byArtist).put("minimumTargetDp", min)
                .put("addActions", playlist ? expected.size() : 0).toString());
    }

    @Test public void listenIdentifiesTheSelectedRecordingAndKeepsTheReasonOnce() throws Exception {
        preview("51-listen-credits", false);
        ui.tap("Open daily mix");
        required(ui.root(), "Play Winter glass. More from Study Ensemble 1");
        ui.tap("Back");
        ui.tap("Play Signal. Mira Lake. Electronic like “First light”"); ui.ready();
        assertEquals(List.of("t04"), Library.ids(library.queue.entries));
    }

    @Test @Config(qualifiers = "w320dp-h640dp-port-mdpi")
    public void largeListenMenuQueuesOnlyItsOwnRecording() throws Exception {
        narrow(); preview("52-listen-credits-large", false);
        ui.tap("Actions for Signal, Noah Reed"); ui.choose("Add to end"); ui.settle();
        assertEquals(List.of("t07"), Library.ids(library.queue.entries));
        assertFalse(ui.app.player.wanted);
    }

    @Test public void playlistAddUsesItsOwnCredit() throws Exception {
        preview("53-playlist-credits", true);
        ui.tap("Add Signal, Noah Reed"); ui.searched();
        assertEquals(List.of("t01", "t07"), list.ids());
        assertTrue(library.queue.entries.isEmpty());
    }

    @Test @Config(qualifiers = "w320dp-h640dp-port-mdpi")
    public void largePlaylistLeavesBothActionsReachable() throws Exception {
        narrow(); preview("54-playlist-credits-large", true);
        ui.tap("Add Signal, Mira Lake"); ui.searched();
        assertEquals(List.of("t01", "t04"), list.ids());
        assertTrue(library.queue.entries.isEmpty());
    }
}
