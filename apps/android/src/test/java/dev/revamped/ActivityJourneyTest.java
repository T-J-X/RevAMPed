package dev.revamped;

import android.app.AlertDialog;
import android.content.Intent;
import android.graphics.Bitmap;
import android.graphics.Canvas;
import android.os.Looper;
import android.view.*;
import android.widget.*;
import org.junit.Test;
import org.junit.runner.RunWith;
import org.robolectric.*;
import org.robolectric.android.controller.ActivityController;
import org.robolectric.annotation.*;
import org.robolectric.shadows.ShadowAlertDialog;
import org.robolectric.shadows.ShadowMediaPlayer;
import org.robolectric.android.controller.ServiceController;
import android.media.AudioManager;
import android.media.MediaFormat;
import android.media.MediaMetadataRetriever;
import android.net.Uri;
import org.robolectric.shadows.ShadowMediaExtractor;
import org.robolectric.shadows.ShadowMediaMetadataRetriever;
import org.robolectric.shadows.util.DataSource;
import java.nio.file.Files;
import java.io.*;
import java.util.concurrent.TimeUnit;
import static org.junit.Assert.*;
import static org.robolectric.Shadows.shadowOf;

/** Activity-level Android framework simulation. This is not a device or an actual audio route. */
@RunWith(RobolectricTestRunner.class)
@Config(sdk = 35, application = RevAMPed.class, qualifiers = "w393dp-h852dp-port-mdpi")
@GraphicsMode(GraphicsMode.Mode.NATIVE)
public class ActivityJourneyTest {
    MainActivity activity;
    RevAMPed app;

    @Test public void launchBrowseAndRetain() throws Exception {
        try (ActivityController<MainActivity> controller = Robolectric.buildActivity(MainActivity.class,
                new Intent(Intent.ACTION_MAIN).addCategory(Intent.CATEGORY_LAUNCHER)).setup()) {
            activity = controller.get();
            app = (RevAMPed)activity.getApplication();
            settle();
            assertFalse(app.library.study);
            assertNull(find(root(), "Plex"));
            assertNotNull(find(root(), "Add music"));
            shot("01-empty");
            tap("Settings");
            tap("Connected Services");
            assertNotNull(find(root(), "Plex"));
            assertNotNull(find(root(), "Disconnected"));
            shot("02-services");
            tap("Back"); tap("Back");
            tap("Explore the study");
            settle();
            assertTrue(app.library.study);
            assertEquals(18, app.library.tracks.size());
            assertNotNull(find(root(), "Daily mix"));
            assertNull(find(root(), "Plex"));
            shot("03-listen");
            tap("Library");
            assertNotNull(find(root(), "Artists"));
            shot("04-library");
            tap("After the light");
            shot("05-album");
            tap("Save offline");
            settle();
            assertEquals(3, app.library.ready().size());
            tap("Back");
            tap("Downloads");
            shot("06-downloads");
            assertNotNull(find(root(), "3 of 3 ready"));
            assertNull(find(root(), "3 tones ready"));
            assertNull(find(root(), "Verified study copies · 3 ready"));
            tap("Playlists");
            tap("Night train");
            assertNotNull(find(root(), "2 of 4 ready · Current playlist"));
            tap("Back"); tap("Listen"); tap("Playlists"); tap("Night train");
            shot("07-playlist");
            assertEquals(4, app.library.playlists.values().iterator().next().entries.size());
            tap("Queue");
            choose("Add to end");
            settle();
            assertEquals(4, app.library.queue.entries.size());
            assertFalse(app.player.wanted);
            tap("Up Next");
            shot("08-queue");
            tap("Back");
            tap("Now Playing, First light, Study Ensemble 1");
            shot("09-now-playing");
            tap("Settings");
            tap("Theme");
            choose("Dark");
            tap("Back");
            shot("10-dark");
            tap("Settings");
            tap("Return to device library");
            settle();
            assertFalse(app.library.study);
            assertTrue(app.library.queue.entries.isEmpty());
            assertTrue(app.library.tracks.isEmpty());
            assertNull(find(root(), "First light"));
            tap("Explore the study");
            settle();
            assertTrue(app.library.study);
            assertFalse(app.player.wanted);
            assertEquals(4, app.library.queue.entries.size());
            assertEquals(3, app.library.ready().size());
            tap("Downloads"); tap("Transfers");
            assertNotNull(find(root(), "Saved snapshots"));
        }
    }

    @Test public void transportAndRouteSafety() throws Exception {
        ShadowMediaPlayer.setMediaInfoProvider(source -> new ShadowMediaPlayer.MediaInfo(12000, 15));
        try (ActivityController<MainActivity> controller = Robolectric.buildActivity(MainActivity.class).setup()) {
            activity = controller.get();
            app = (RevAMPed)activity.getApplication();
            settle();
            tap("Add music");
            Intent request = shadowOf(activity).getNextStartedActivityForResult().intent;
            assertEquals(Intent.ACTION_OPEN_DOCUMENT, request.getAction());
            assertEquals("audio/*", request.getType());
            assertTrue(request.getBooleanExtra(Intent.EXTRA_LOCAL_ONLY, false));
            assertFalse((request.getFlags() & Intent.FLAG_GRANT_WRITE_URI_PERMISSION) != 0);
            tap("Explore the study");
            settle();
            assertFalse(app.library.history.enabled());
            tap("Settings"); tap("Listening history"); confirmDialog();
            assertTrue(app.library.history.enabled());
            tap("Back");
            tap("Play album");
            assertTrue(app.player.wanted);
            assertEquals(3, app.library.queue.entries.size());
            Intent command = shadowOf(app).getNextStartedService();
            assertEquals(PlaybackService.class.getName(), command.getComponent().getClassName());
            ServiceController<PlaybackService> service = Robolectric.buildService(PlaybackService.class, command)
                    .create().startCommand(0, 1);
            try {
                ready();
                assertEquals("Generated tone · temporary", app.player.delivered);
                assertTrue(app.vault.cached(app.library.current()).isFile());
                assertTrue(app.library.ready().isEmpty());
                tap("Now Playing, First light, Study Ensemble 1");
                shot("11-playing");
                tap("Pause");
                assertFalse(app.player.wanted);
                tap("Next");
                assertEquals("t02", app.library.current().id);
                assertFalse(app.player.wanted);
                tap("Previous or restart");
                assertEquals("t01", app.library.current().id);
                tap("Play");
                ready();
                long stale = app.player.generation();
                tap("Next");
                ready();
                assertEquals("t02", app.library.current().id);
                service.get().onStartCommand(new Intent("pause").putExtra("generation", stale), 0, 2);
                assertTrue(app.player.playing);
                app.sendBroadcast(new Intent(AudioManager.ACTION_AUDIO_BECOMING_NOISY));
                settle();
                assertFalse(app.player.playing);
                tap("Play");
                ready();
                tap("Sleep timer");
                choose("End of track");
                shadowOf(Looper.getMainLooper()).idleFor(13, TimeUnit.SECONDS);
                settle();
                assertFalse(app.player.wanted);
                assertNull(app.player.sleepMode);
                assertEquals("t03", app.library.current().id);
                assertEquals(1, app.library.history.count());
                tap("Settings"); tap("Listening history");
                assertFalse(app.library.history.enabled());
                tap("Export play history"); confirmDialog();
                var save = shadowOf(activity).getNextStartedActivityForResult();
                assertEquals(Intent.ACTION_CREATE_DOCUMENT, save.intent.getAction());
                assertEquals("application/json", save.intent.getType());
                assertTrue(save.intent.getBooleanExtra(Intent.EXTRA_LOCAL_ONLY, false));
                Uri local = Uri.parse("content://synthetic.invalid/plays.json");
                ByteArrayOutputStream exported = new ByteArrayOutputStream();
                shadowOf(app.getContentResolver()).registerOutputStream(local, exported);
                activity.onActivityResult(save.requestCode, android.app.Activity.RESULT_OK, new Intent().setData(local));
                settle();
                String json = exported.toString("UTF-8");
                assertEquals(1, new org.json.JSONObject(json).getJSONArray("playsByRecording").length());
                assertFalse(json.contains("t02"));
                assertFalse(json.contains("Study"));
                assertFalse(json.contains("content:"));
                assertFalse(json.contains("synthetic"));
                assertEquals(1, app.library.history.count());
                tap("Clear listening history"); confirmDialog();
                assertEquals(0, app.library.history.count());
                tap("Back");
                tap("Back");
                assertNotNull(find(root(), "Listen"));
            } finally {
                app.player.pause();
                service.destroy();
                settle();
            }
        }
    }
    // Measure rendered controls at mdpi so an unexpected framework tint also fails the test.
    private static double channel(int component) {
        double value = component / 255.0;
        return value <= .04045 ? value / 12.92 : Math.pow((value + .055) / 1.055, 2.4);
    }
    private static double luminance(int color) {
        assertEquals(255, android.graphics.Color.alpha(color));
        return .2126 * channel(android.graphics.Color.red(color)) +
                .7152 * channel(android.graphics.Color.green(color)) +
                .0722 * channel(android.graphics.Color.blue(color));
    }
    private static double contrast(int a, int b) {
        double first = luminance(a), second = luminance(b);
        double ratio = (Math.max(first, second) + .05) / (Math.min(first, second) + .05);
        assertTrue("Rendered contrast " + ratio + " from " + Integer.toHexString(a) + " and " + Integer.toHexString(b),
                ratio >= 3);
        return Math.round(100d * ratio) / 100d;
    }
    private static Bitmap component(View target) {
        target.jumpDrawablesToCurrentState();
        Bitmap actual = Bitmap.createBitmap(target.getWidth(), target.getHeight(), Bitmap.Config.ARGB_8888);
        target.draw(new Canvas(actual));
        return actual;
    }
    @Test public void keyboardFocusAndPlaybackPositionUseDistinctRenderedBands() throws Exception {
        org.json.JSONObject measurements = new org.json.JSONObject();
        try (ActivityController<MainActivity> controller = Robolectric.buildActivity(MainActivity.class).setup()) {
            controller.windowFocusChanged(true);
            activity = controller.get();
            app = (RevAMPed)activity.getApplication();
            settle();
            tap("Explore the study"); settle();
            tap("Library"); tap("After the light"); tap("Queue"); choose("Add to end"); settle();
            app.player.seek(6000);
            tap("Now Playing, First light, Study Ensemble 1");
            for (boolean dark : new boolean[]{false, true}) {
                if (dark) { tap("Settings"); tap("Theme"); choose("Dark"); tap("Back"); }
                View play = find(root(), "Play");
                assertTrue(play.requestFocusFromTouch());
                shot(dark ? "23-focus-dark" : "22-focus-light");
                assertTrue(play.isFocused());
                Bitmap button = component(play);
                int x = button.getWidth() / 2;
                int outer = button.getPixel(x, 1), inner = button.getPixel(x, 3), fill = button.getPixel(x, 7);
                org.json.JSONObject ratios = new org.json.JSONObject()
                        .put("innerToPrimary", contrast(inner, fill))
                        .put("focusBands", contrast(outer, inner))
                        .put("outerToBase", contrast(outer, activity.theme.base));
                button.recycle();
                SeekBar seek = (SeekBar)find(root(), "Playback position");
                assertEquals(6000, seek.getProgress());
                assertTrue(seek.requestFocusFromTouch());
                Bitmap rail = component(seek);
                int cx = rail.getWidth() / 2, cy = rail.getHeight() / 2;
                int played = rail.getPixel(cx / 2, cy), remaining = rail.getPixel(cx + cx / 2, cy);
                int centre = rail.getPixel(cx, cy), rim = rail.getPixel(cx + 8, cy);
                ratios.put("playedToRemaining", contrast(played, remaining))
                        .put("remainingToBase", contrast(remaining, activity.theme.base))
                        .put("thumbToRim", contrast(centre, rim))
                        .put("rimToRemaining", contrast(rim, remaining));
                measurements.put(dark ? "dark" : "light", ratios);
                rail.recycle();
            }
        }
        String dir = System.getProperty("study.output");
        if (dir != null) Files.writeString(java.nio.file.Path.of(dir, "contrast.json"), measurements.toString(2));
    }
    @Test public void duplicateOccurrencesKeepTheirOwnActionFocusAndCurrentOpensTransport() throws Exception {
        try (ActivityController<MainActivity> controller = Robolectric.buildActivity(MainActivity.class).setup()) {
            controller.windowFocusChanged(true);
            activity = controller.get();
            app = (RevAMPed)activity.getApplication();
            settle();
            tap("Explore the study"); settle();
            tap("Playlists"); tap("Night train");
            String first = "Actions for First light, 1 of 4";
            String repeated = "Actions for First light, 3 of 4";
            assertNotNull(find(root(), first));
            assertNotNull(find(root(), repeated));
            tap("Queue"); choose("Add to end"); settle(); tap("Up Next");
            assertNotNull(find(root(), "Play First light, 3 of 4. Study Ensemble 1"));
            assertNull(find(root(), "Play First light, 1 of 4. Study Ensemble 1"));
            View menu = find(root(), repeated);
            String target = app.library.queue.entries.get(2).uid;
            assertTrue(menu.requestFocusFromTouch());
            tap(repeated); choose("Move up"); settle();
            assertEquals(target, app.library.queue.entries.get(1).uid);
            assertTrue(find(root(), "Actions for First light, 2 of 4").isFocused());
            tap("Open Now Playing, First light, 1 of 4. Study Ensemble 1");
            assertNotNull(find(root(), "Playback position"));
            assertFalse(app.player.wanted);
            tap("Next"); tap("Next"); tap("Next");
            assertFalse(find(root(), "Next").isEnabled());
            assertNull(find(root(), "Open queue"));
            assertNotNull(find(root(), "Up Next"));
            assertNotNull(find(root(), "Winter glass"));
        }
    }

    @Test public void removalFocusFollowsNeighboursThenUndoInQueueAndPlaylist() throws Exception {
        try (ActivityController<MainActivity> controller = Robolectric.buildActivity(MainActivity.class).setup()) {
            controller.windowFocusChanged(true);
            activity = controller.get();
            app = (RevAMPed)activity.getApplication();
            settle();
            tap("Explore the study"); settle();
            tap("Playlists"); tap("Night train");
            tap("Queue"); choose("Add to end"); settle(); tap("Up Next");
            for (boolean queue : new boolean[]{true, false}) {
                String command = queue ? "Remove from queue" : "Remove from playlist";
                String undo = queue ? "Undo queue change" : "Undo";
                String[] actions = {"Actions for First light, 3 of 4", "Actions for Winter glass, 3 of 3",
                        "Actions for Quiet relay, 2 of 2", "Actions for First light, 1 of 1"};
                assertTrue(find(root(), actions[0]).requestFocusFromTouch());
                int count = queue ? 3 : 4;
                for (int i = 0; i < count; i++) {
                    tap(actions[i]); choose(command); settle();
                    String expected = i + 1 == count ? undo : actions[i + 1];
                    assertTrue("Focus after removing " + actions[i], find(root(), expected).isFocused());
                }
                tap(undo); settle();
                assertNotNull(find(root(), actions[count - 1]));
                if (queue) tap("Back");
            }
        }
    }

    @Test @Config(qualifiers = "w1024dp-h700dp-land-night-mdpi")
    public void tabletRailAndRecreation() throws Exception {
        try (ActivityController<MainActivity> controller = Robolectric.buildActivity(MainActivity.class).setup()) {
            activity = controller.get();
            app = (RevAMPed)activity.getApplication();
            settle();
            tap("Explore the study"); settle();
            assertTrue(activity.wide);
            tap("Library");
            assertNotNull(find(root(), "RevAMPed"));
            shot("12-tablet-library");
            tap("After the light"); tap("Queue"); choose("Add to end"); settle();
            controller.newIntent(new Intent(MainActivity.OPEN_PLAYER));
            assertNotNull(find(root(), "Playback position"));
            controller.recreate();
            activity = controller.get();
            settle();
            assertNotNull(find(root(), "Playback position"));
            shot("13-tablet-player");
            View seek = find(root(), "Playback position");
            int[] top = new int[2], origin = new int[2];
            seek.getLocationInWindow(top); root().getLocationInWindow(origin);
            Bitmap actual = component(root());
            int y = top[1] - origin[1] + seek.getHeight() / 2;
            double backing = 100, wash = 100;
            int samples = 0;
            for (int step = 36; step < seek.getWidth() - 36; step += 8) {
                int x = top[0] - origin[0] + step;
                int remaining = actual.getPixel(x, y);
                backing = Math.min(backing, contrast(remaining, actual.getPixel(x, y - 3)));
                wash = Math.min(wash, contrast(remaining, actual.getPixel(x, y - 6)));
                samples++;
            }
            assertTrue(samples > 20);
            actual.recycle();
            String folder = System.getProperty("study.output");
            if (folder != null) Files.writeString(java.nio.file.Path.of(folder, "tablet.json"),
                    new org.json.JSONObject().put("minimumRailToBacking", backing)
                            .put("minimumRailToBackdrop", wash).put("samples", samples).toString(2));
            tap("Back");
            assertNotNull(find(root(), "After the light"));
            tap("Back");
            assertNotNull(find(root(), "Library"));
        }
    }

    @Test @Config(qualifiers = "w320dp-h640dp-port-mdpi")
    public void narrowLargeTextAndContrast() throws Exception {
        RuntimeEnvironment.setFontScale(1.6f);
        try (ActivityController<MainActivity> controller = Robolectric.buildActivity(MainActivity.class).setup()) {
            activity = controller.get();
            app = (RevAMPed)activity.getApplication();
            settle();
            tap("Explore the study"); settle();
            assertTrue(activity.largeText);
            tap("Settings");
            tap("Reduce motion");
            tap("Reduce transparency");
            tap("Increase contrast");
            tap("Back");
            assertTrue(activity.theme.high && activity.theme.solid);
            assertFalse(activity.theme.motion);
            shot("14-large-text");
            assertTrue(find(root(), "Settings").getWidth() >= 48);
            assertTrue(find(root(), "Play album").getHeight() >= 48);
            tap("Library"); tap("After the light"); tap("Queue"); choose("Add to end"); settle();
            tap("Now Playing, First light, Study Ensemble 1");
            shot("15-large-player");
            assertTrue(find(root(), "Play").getWidth() >= 48);
            assertTrue(find(root(), "Playback position").getHeight() >= 48);
        } finally { RuntimeEnvironment.setFontScale(1f); }
    }

    @Test public void selectedLocalDocumentCopiesOnceAndNeverBecomesADownload() throws Exception {
        try (ActivityController<MainActivity> controller = Robolectric.buildActivity(MainActivity.class).setup()) {
            activity = controller.get();
            app = (RevAMPed)activity.getApplication();
            settle();
            byte[] source = StudyTone.render(Library.read(true, DiscoveryTest.study(), null).tracks.get("t03"));
            Uri selected = syntheticDocument(source);
            pick(selected);
            assertEquals(app.report, 1, app.library.tracks.size());
            Track track = app.library.tracks.values().iterator().next();
            assertFalse(track.study());
            assertEquals("Test chime", track.title());
            assertEquals(44100, track.sourceRate);
            assertEquals(44100, app.vault.load(false).tracks.get(track.id).sourceRate);
            assertEquals(16, app.vault.load(false).tracks.get(track.id).sourceBits);
            assertEquals("WAV", app.vault.load(false).tracks.get(track.id).container);
            assertEquals(Vault.hash(source), track.id);
            assertEquals(0, app.library.ready().size());
            assertArrayEquals(source, Files.readAllBytes(app.vault.playback(track, null).toPath()));
            assertFalse(app.library.encode().contains(selected.toString()));
            tap("Library");
            tap("Synthetic wave");
            assertNotNull(find(root(), "Local lab · 1 track"));
            tap("Back");
            pick(selected);
            assertEquals(1, app.library.tracks.size());
            assertTrue(app.report.contains("1 already here"));
            tap("Downloads");
            assertNotNull(find(root(), "Nothing downloaded yet"));
            tap("Library");
            pick(Uri.parse("file:///unsupported-scheme"));
            assertTrue(app.report.contains("1 unavailable"));
            assertEquals(1, app.library.tracks.size());
            assertFalse(app.report.contains("file:"));
            tap("Search");
            EditText input = search(root());
            assertNotNull(input);
            query("LOCAL LAB");
            assertNotNull(find(root(), "Test chime"));
            query("codec:pcm format:wav");
            assertNotNull(find(root(), "Test chime"));
            query("unknown");
            assertNotNull(find(root(), "No matches"));
        }
    }
    void searched() throws Exception {
        activity.finder.worker.submit(() -> {}).get(15, TimeUnit.SECONDS);
        settle();
    }
    void query(String value) throws Exception {
        EditText input = search(root());
        assertNotNull(input);
        input.setText(value);
        searched();
    }
    Uri syntheticDocument(byte[] source) {
        Uri selected = Uri.parse("content://dev.revamped.synthetic/test-audio");
        shadowOf(app.getContentResolver()).registerInputStreamSupplier(selected, () -> {
            // Only the platform extractor and tags are simulated. The URI boundary, copy, checksum,
            // catalog write, picker result, duplicate recovery and playback verification are real.
            File[] staging = app.vault.imports.listFiles(file -> file.getName().endsWith(".partial"));
            if (staging == null || staging.length != 1) throw new IllegalStateException();
            String path = staging[0].getAbsolutePath();
            MediaFormat pcm = MediaFormat.createAudioFormat("audio/raw", 44100, 1);
            ShadowMediaExtractor.addTrack(DataSource.toDataSource(path), pcm, source);
            ShadowMediaMetadataRetriever.addMetadata(path, MediaMetadataRetriever.METADATA_KEY_DURATION, "12000");
            ShadowMediaMetadataRetriever.addMetadata(path, MediaMetadataRetriever.METADATA_KEY_MIMETYPE, "audio/x-wav");
            ShadowMediaMetadataRetriever.addMetadata(path, MediaMetadataRetriever.METADATA_KEY_BITS_PER_SAMPLE, "16");
            ShadowMediaMetadataRetriever.addMetadata(path, MediaMetadataRetriever.METADATA_KEY_TITLE, "Test chime");
            ShadowMediaMetadataRetriever.addMetadata(path, MediaMetadataRetriever.METADATA_KEY_ARTIST, "Local lab");
            ShadowMediaMetadataRetriever.addMetadata(path, MediaMetadataRetriever.METADATA_KEY_ALBUM, "Synthetic wave");
            return new ByteArrayInputStream(source);
        });
        return selected;
    }
    void pick(Uri uri) throws Exception {
        tap("Add music");
        int code = shadowOf(activity).getNextStartedActivityForResult().requestCode;
        activity.onActivityResult(code, android.app.Activity.RESULT_OK, new Intent().setData(uri));
        settle();
    }
    static EditText search(View parent) {
        if (parent instanceof EditText) return (EditText)parent;
        if (parent instanceof ViewGroup) {
            ViewGroup group = (ViewGroup)parent;
            for (int i = 0; i < group.getChildCount(); i++) {
                EditText match = search(group.getChildAt(i));
                if (match != null) return match;
            }
        }
        return null;
    }

    void ready() throws Exception {
        app.preparing.submit(() -> {}).get(10, TimeUnit.SECONDS);
        shadowOf(Looper.getMainLooper()).idleFor(150, TimeUnit.MILLISECONDS);
        settle();
        assertNull(app.player.failure);
        assertTrue(app.player.playing);
    }

    void settle() throws Exception {
        for (int i = 0; i < 4; i++) {
            app.io.submit(() -> {}).get(15, TimeUnit.SECONDS);
            shadowOf(Looper.getMainLooper()).idle();
        }
        assertNull(app.openingError);
        assertFalse(app.writeFailed);
    }
    View root() { return activity.findViewById(android.R.id.content); }
    static View find(View view, String label) {
        if (label.contentEquals(String.valueOf(view.getContentDescription()))) return view;
        if (view instanceof TextView && label.contentEquals(((TextView)view).getText())) return view;
        if (view instanceof ViewGroup) {
            ViewGroup group = (ViewGroup)view;
            for (int i = 0; i < group.getChildCount(); i++) {
                View match = find(group.getChildAt(i), label);
                if (match != null) return match;
            }
        }
        return null;
    }
    void tap(String label) {
        View target = find(root(), label);
        assertNotNull("Missing " + label, target);
        while (!target.isClickable() && target.getParent() instanceof View) target = (View)target.getParent();
        assertTrue("Not clickable " + label, target.performClick());
        shadowOf(Looper.getMainLooper()).idle();
    }
    void confirmDialog() {
        AlertDialog alert = ShadowAlertDialog.getLatestAlertDialog();
        assertNotNull(alert);
        assertTrue(alert.getButton(AlertDialog.BUTTON_POSITIVE).performClick());
        shadowOf(Looper.getMainLooper()).idle();
    }
    void choose(String label) {
        AlertDialog alert = ShadowAlertDialog.getLatestAlertDialog();
        assertNotNull(alert);
        ListView list = alert.getListView();
        for (int i = 0; i < list.getCount(); i++) {
            if (label.equals(list.getAdapter().getItem(i))) {
                list.performItemClick(list.getChildAt(i), i, i);
                shadowOf(Looper.getMainLooper()).idle();
                return;
            }
        }
        fail("No option " + label);
    }
    void shot(String name) throws Exception {
        String folder = System.getProperty("study.output");
        View view = root();
        int w = activity.getResources().getDisplayMetrics().widthPixels;
        int h = activity.getResources().getDisplayMetrics().heightPixels;
        for (int pass = 0; pass < 2; pass++) {
            activity.sleeves.painter.submit(() -> {}).get(10, TimeUnit.SECONDS);
            shadowOf(Looper.getMainLooper()).idleFor(260, TimeUnit.MILLISECONDS);
            view.measure(View.MeasureSpec.makeMeasureSpec(w, View.MeasureSpec.EXACTLY),
                    View.MeasureSpec.makeMeasureSpec(h, View.MeasureSpec.EXACTLY));
            view.layout(0, 0, w, h);
        }
        if (folder == null) return;
        Bitmap output = Bitmap.createBitmap(w, h, Bitmap.Config.ARGB_8888);
        view.draw(new Canvas(output));
        try (FileOutputStream out = new FileOutputStream(new File(folder, name + ".png"))) {
            assertTrue(output.compress(Bitmap.CompressFormat.PNG, 100, out));
        }
        output.recycle();
    }
}
