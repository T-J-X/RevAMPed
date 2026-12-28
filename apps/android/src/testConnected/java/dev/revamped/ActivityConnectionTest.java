package dev.revamped;

import android.app.AlertDialog;
import android.content.Intent;
import android.graphics.Bitmap;
import android.media.MediaDataSource;
import android.media.MediaPlayer;
import android.os.Looper;
import android.view.WindowManager;
import android.widget.EditText;

import org.junit.Test;
import org.junit.runner.RunWith;
import org.robolectric.*;
import org.robolectric.android.controller.ActivityController;
import org.robolectric.annotation.*;
import org.robolectric.shadows.ShadowAlertDialog;
import org.robolectric.shadows.ShadowMediaPlayer;

import java.io.ByteArrayOutputStream;
import java.util.concurrent.*;
import static org.junit.Assert.*;
import static org.robolectric.Shadows.shadowOf;
import static org.robolectric.util.ReflectionHelpers.getField;
import static dev.revamped.ActivityJourneyTest.*;
import static dev.revamped.PlexWire.*;

@RunWith(RobolectricTestRunner.class)
@Config(sdk = 35, application = RevAMPed.class, qualifiers = "w393dp-h852dp-port-mdpi")
@GraphicsMode(GraphicsMode.Mode.NATIVE)
public class ActivityConnectionTest {
    final ActivityJourneyTest ui = new ActivityJourneyTest();
    SyntheticPlex fixture;
    PlexConnection connection;
    int browserOpens;

    private void inject(ActivityController<MainActivity> controller, boolean supported) throws Exception {
        controller.windowFocusChanged(true);
        ui.activity = controller.get();
        ui.app = (RevAMPed)ui.activity.getApplication();
        ui.settle();
        fixture = new SyntheticPlex();
        connection = new PlexConnection(ui.app, fixture.wire, fixture.device, (owner, page) -> {
            assertEquals("app.plex.tv", page.getHost());
            assertEquals("https", page.getScheme());
            browserOpens++;
        }, supported);
        ui.app.services = connection;
        ui.app.publish();
        assertTrue(fixture.stages.isEmpty());
        assertNull(find(ui.root(), "Connect Plex"));
        ui.tap("Settings"); ui.tap("Connected Services");
    }
    private void settle() throws Exception {
        for (int i = 0; i < 4; i++) {
            connection.jobs.submit(() -> {}).get(5, TimeUnit.SECONDS);
            shadowOf(Looper.getMainLooper()).idle();
        }
        ui.settle();
    }
    private void connect() throws Exception {
        int priorDiscovery = java.util.Collections.frequency(fixture.stages, Stage.RESOURCES);
        ui.tap("Connect Plex");
        settle();
        assertNotNull("Flow after registration " + fixture.stages + " focus " + ui.activity.hasWindowFocus(), find(ui.root(), "Connecting"));
        shadowOf(Looper.getMainLooper()).idleFor(2600, TimeUnit.MILLISECONDS);
        settle();
        assertNotNull(find(ui.root(), "Choose profile"));
        assertTrue(fixture.saved());
        assertEquals(priorDiscovery, java.util.Collections.frequency(fixture.stages, Stage.RESOURCES));
    }
    private void unlock() throws Exception {
        ui.tap("Study listener");
        AlertDialog prompt = ShadowAlertDialog.getLatestAlertDialog();
        assertNotEquals(0, prompt.getWindow().getAttributes().flags & WindowManager.LayoutParams.FLAG_SECURE);
        EditText field = search(prompt.getWindow().getDecorView());
        assertNotNull(field);
        assertFalse(field.isSaveEnabled());
        field.setText("2468");
        ui.confirmDialog();
        assertEquals(0, field.length());
        settle();
    }
    @Test public void cancelledProfileAndDisconnectButtonsDoNotReachTheInjectedPeer() throws Exception {
        try (ActivityController<MainActivity> controller = Robolectric.buildActivity(MainActivity.class,
                new Intent(Intent.ACTION_MAIN).addCategory(Intent.CATEGORY_LAUNCHER)).setup()) {
            inject(controller, true);
            connect();
            int requested = fixture.stages.size();
            ui.tap("Study listener");
            AlertDialog prompt = ShadowAlertDialog.getLatestAlertDialog();
            EditText field = search(prompt.getWindow().getDecorView());
            field.setText("2468");
            var submit = prompt.getButton(AlertDialog.BUTTON_POSITIVE);
            assertTrue(submit.post(submit::performClick));
            prompt.cancel();
            settle();
            assertEquals(0, field.length());
            assertEquals(requested, fixture.stages.size());
            assertFalse(fixture.stages.contains(Stage.SWITCH));
            assertNotNull(find(ui.root(), "Choose profile"));
            ui.tap("Cancel"); settle();
            ui.tap("Disconnect Plex");
            AlertDialog disconnect = ShadowAlertDialog.getLatestAlertDialog();
            var clear = disconnect.getButton(AlertDialog.BUTTON_POSITIVE);
            assertTrue(clear.post(clear::performClick));
            disconnect.getButton(AlertDialog.BUTTON_NEGATIVE).performClick();
            settle();
            assertTrue(fixture.saved());
            assertEquals(requested, fixture.stages.size());
            assertNotNull(find(ui.root(), "Reconnect"));
            ui.tap("Disconnect Plex"); ui.confirmDialog(); settle();
            assertFalse(fixture.saved());
        }
    }

    @Test public void fullBrowserHomeAndPlaybackJourneyUsesOnlyInjectedPeer() throws Exception {
        ShadowMediaPlayer.setMediaInfoProvider(ds -> new ShadowMediaPlayer.MediaInfo(12000, 15));
        try (ActivityController<MainActivity> controller = Robolectric.buildActivity(MainActivity.class,
                new Intent(Intent.ACTION_MAIN).addCategory(Intent.CATEGORY_LAUNCHER)).setup()) {
            inject(controller, true);
            Library local = ui.app.library;
            connect();
            assertEquals(1, browserOpens);
            ui.shot("16-synthetic-profile");
            unlock();
            assertNotNull(find(ui.root(), "Choose server"));
            assertSame(local, ui.app.library);
            ui.tap("Listening room");
            settle();
            assertNull(find(ui.root(), "Not music"));
            ui.shot("17-synthetic-library-picker");
            Track sample = Library.read(true, DiscoveryTest.study(), null).tracks.get("t06");
            Bitmap sleeve = Sleeves.load(sample, ui.app.vault, 320, null);
            ByteArrayOutputStream png = new ByteArrayOutputStream();
            sleeve.compress(Bitmap.CompressFormat.PNG, 100, png);
            fixture.art = png.toByteArray();
            ui.tap("Test collection");
            settle();
            assertTrue(ui.app.library.connected);
            assertFalse(ui.app.library.study);
            assertEquals(2, ui.app.library.tracks.size());
            assertTrue(fixture.stages.contains(Stage.CATALOG));
            assertFalse(fixture.stages.contains(Stage.ITEM));
            assertNull(find(ui.root(), "Connect Plex"));
            Track current = ui.app.library.tracks.values().iterator().next();
            assertTrue(current.remote);
            assertNotNull(find(ui.root(), "Harbour study"));
            ui.tap("Library");
            ui.tap("Tracks");
            int pages = java.util.Collections.frequency(fixture.stages, Stage.CATALOG);
            ui.query("title:31 codec:pcm format:wav");
            assertNotNull(find(ui.root(), "1 match"));
            assertNotNull(find(ui.root(), "Verified tone 31"));
            assertNull(find(ui.root(), "Verified tone 32"));
            ui.query("genre:unknown");
            assertNotNull(find(ui.root(), "No matches"));
            assertEquals(pages, java.util.Collections.frequency(fixture.stages, Stage.CATALOG));
            assertFalse(fixture.stages.contains(Stage.ITEM));
            assertFalse(fixture.stages.contains(Stage.DECISION));
            ui.tap("Clear search");
            ui.tap("Actions for Verified tone 31"); ui.choose("Favourite");
            ui.tap("Listen");
            assertNotNull(find(ui.root(), "Daily mix"));
            ui.shot("18-synthetic-connected-listen");
            assertTrue(fixture.stages.contains(Stage.ARTWORK));
            assertTrue(sleeve.sameAs(Sleeves.load(current, ui.app.vault, 320, connection)));
            SoundEngine sound = ui.app.player.sound;
            java.util.List<ActivityToneTest.TestPort> effects = new java.util.concurrent.CopyOnWriteArrayList<>();
            sound.backend = (session, lost) -> {
                ActivityToneTest.TestPort port = new ActivityToneTest.TestPort(session, lost);
                effects.add(port);
                return port;
            };
            ui.tap("Settings"); ui.tap("Equalizer"); ui.tap("Vocal"); ui.tap("Enable");
            assertEquals(SoundEngine.State.WAITING, sound.state);
            ui.tap("Back"); ui.tap("Back");
            ui.tap("Play album");
            ui.ready();
            sound.pending().get(15, TimeUnit.SECONDS); ui.settle();
            assertEquals(SoundEngine.State.ACTIVE, sound.state);
            assertEquals(1, effects.size());
            assertEquals(2, effects.get(0).end().gain[6], 0);
            assertFalse(ui.app.player.linkedNext());
            assertEquals(1, java.util.Collections.frequency(fixture.stages, Stage.ITEM));
            assertEquals(1, java.util.Collections.frequency(fixture.stages, Stage.DECISION));
            Intent serviceCommand = shadowOf(ui.app).getNextStartedService();
            var service = Robolectric.buildService(PlaybackService.class, serviceCommand).create().startCommand(0, 1);
            var media = shadowOf(service.get());
            assertTrue(media.isLastForegroundNotificationAttached());
            assertFalse(media.isForegroundStopped());
            ui.tap("Pause");
            if (sound.pending() != null) sound.pending().get(15, TimeUnit.SECONDS);
            ui.settle();
            assertTrue(effects.get(0).closed);
            assertEquals(SoundEngine.State.WAITING, sound.state);
            MediaDataSource source = connection.authorize(current, () -> true);
            byte[] buffer = new byte[64];
            assertEquals(64, source.readAt(0, buffer, 0, 64));
            assertArrayEquals(java.util.Arrays.copyOf(fixture.tone, 64), buffer);
            ui.tap("Settings"); ui.tap("Connected Services");
            assertNotNull(find(ui.root(), "Connected"));
            ui.shot("19-synthetic-connected-services");
            ui.tap("Return to device library");
            settle();
            assertSame(local, ui.app.library);
            assertTrue(media.isForegroundStopped());
            assertTrue(media.isStoppedBySelf());
            assertFalse(media.isLastForegroundNotificationAttached());
            service.destroy();
            assertFalse(ui.app.player.wanted);
            assertTrue(local.queue.entries.isEmpty());
            assertTrue(local.tracks.isEmpty());
            assertTrue(local.favourites.isEmpty());
            assertNull(find(ui.root(), "Verified tone 31"));
            assertThrows(java.io.IOException.class, () -> source.readAt(0, buffer, 0, 8));
            assertNotNull(find(ui.root(), "Reconnect"));
            ui.tap("Disconnect Plex"); ui.confirmDialog();
            settle();
            assertFalse(fixture.saved());
            assertTrue(fixture.wire.receipts().isEmpty());
            assertNotNull(find(ui.root(), "Disconnected"));
            assertEquals(1, browserOpens);
        }
    }
    @Test public void heardLabelsAndSongMixComeFromSelectedCatalogWithoutPlayback() throws Exception {
        try (ActivityController<MainActivity> controller = Robolectric.buildActivity(MainActivity.class,
                new Intent(Intent.ACTION_MAIN).addCategory(Intent.CATEGORY_LAUNCHER)).setup()) {
            inject(controller, true);
            fixture.catalogueTags = "\"contentRating\":\"explicit\",\"userRating\":1,";
            fixture.cataloguePart = "\"Stream\":[{\"streamType\":2,\"samplingRate\":44100,\"bitDepth\":16}],";
            connect(); unlock(); ui.tap("Listening room"); settle();
            ui.tap("Test collection"); settle(); ui.tap("Library"); ui.tap("Tracks");
            assertNotNull(find(ui.root(),"Play Verified tone 31. Lab ensemble. Explicit"));
            assertNotNull(find(ui.root(),"Play Verified tone 32. Lab ensemble"));
            ui.tap("Settings"); ui.tap("Song labels");
            ui.tap("Source codec"); ui.tap("Source quality"); ui.tap("Back"); ui.tap("Back"); settle();
            String facts = "Explicit · PCM · 16-bit · 44.1 kHz";
            assertNotNull(find(ui.root(),facts));
            assertNotNull(find(ui.root(),"Play Verified tone 31. Lab ensemble. " + facts));
            assertNotNull(find(ui.root(),"Play Verified tone 32. Lab ensemble. PCM"));
            ui.shot("45-synthetic-catalog-labels");
            ui.tap("Settings"); ui.tap("Song labels"); ui.tap("Explicit content"); ui.tap("Back"); ui.tap("Back");
            assertNull(find(ui.root(),facts));
            assertNotNull(find(ui.root(),"Play Verified tone 31. Lab ensemble. PCM · 16-bit · 44.1 kHz"));
            ui.tap("Actions for Verified tone 31"); ui.choose("Make a Song Mix"); settle();
            assertNotNull(find(ui.root(),"Song Mix"));
            assertNotNull(find(ui.root(),"Also on Harbour study"));
            assertNotNull(find(ui.root(),"Actions for Verified tone 32"));
            assertNull(find(ui.root(),"Save offline"));
            assertNull(find(ui.root(),"Connect Plex"));
            assertTrue(ui.app.library.favourites.isEmpty()); assertTrue(ui.app.library.queue.entries.isEmpty());
            assertFalse(fixture.stages.contains(Stage.DECISION)); assertFalse(fixture.stages.contains(Stage.ITEM));
            assertFalse(fixture.stages.contains(Stage.PLAYBACK));
            ui.tap("Settings"); ui.tap("Connected Services"); ui.tap("Return to device library"); settle();
            assertFalse(ui.app.library.connected); assertNull(find(ui.root(),"Verified tone 31"));
            assertNull(find(ui.root(),"Verified tone 32"));
        }
    }

    @Test public void cancellationAndProfileMismatchRetainLocalLibrary() throws Exception {
        try (ActivityController<MainActivity> controller = Robolectric.buildActivity(MainActivity.class).setup()) {
            inject(controller, true);
            Library local = ui.app.library;
            ui.tap("Connect Plex"); settle();
            ui.tap("Cancel");
            shadowOf(Looper.getMainLooper()).idleFor(6, TimeUnit.SECONDS);
            settle();
            assertFalse(fixture.stages.contains(Stage.POLL));
            assertFalse(fixture.saved());
            connect();
            fixture.verifiedID = "7";
            unlock();
            assertTrue(fixture.saved());
            assertFalse(fixture.stages.contains(Stage.RESOURCES));
            assertNotNull(find(ui.root(), "Connection paused"));
            ui.shot("20-synthetic-locked");
            ui.tap("Back"); ui.tap("Back");
            assertSame(local, ui.app.library);
            assertTrue(local.tracks.isEmpty());
            assertNull(find(ui.root(), "Study listener"));
            assertEquals(2, browserOpens);
        }
    }
    @Test public void denialRetiresOnlyActiveProfileEvenWhenDecoderClosedFirst() throws Exception {
        try (ActivityController<MainActivity> controller = Robolectric.buildActivity(MainActivity.class).setup()) {
            inject(controller, true);
            Library local = ui.app.library;
            connect();
            unlock();
            ui.tap("Listening room"); settle();
            ui.tap("Test collection"); settle();
            Track current = ui.app.library.tracks.values().iterator().next();
            Bitmap neutral = Sleeves.load(current, ui.app.vault, 240, null);
            assertTrue(neutral.sameAs(Sleeves.load(current, ui.app.vault, 240, connection)));
            ui.shot("21-synthetic-no-cover");
            assertEquals(Kind.CANCELLED, assertThrows(Problem.class, () ->
                    connection.authorize(current, () -> false)).kind);
            assertFalse(fixture.stages.contains(Stage.ITEM));
            fixture.deny = Stage.ITEM;
            assertEquals(Kind.DENIED, assertThrows(Problem.class, () ->
                    connection.authorize(current, () -> true)).kind);
            connection.retirePlayback();
            settle();
            assertSame(local, ui.app.library);
            assertNull(find(ui.root(), "Harbour study"));
            assertFalse(ui.app.player.wanted);
            assertEquals(Kind.LOCKED, assertThrows(Problem.class, () ->
                    connection.authorize(current, () -> true)).kind);
            ui.tap("Settings"); ui.tap("Connected Services");
            assertNotNull(find(ui.root(), "Connection paused"));
            assertNotNull(find(ui.root(), "Reconnect"));
            assertFalse(fixture.stages.contains(Stage.PLAYBACK));
            assertFalse(fixture.stages.contains(Stage.REFRESH));
        }
    }
    @Test public void catalogRenewalPublishesOnlyFreshRowsAndLeavesTheDeviceLibraryIntact() throws Exception {
        try (ActivityController<MainActivity> controller = Robolectric.buildActivity(MainActivity.class,
                new Intent(Intent.ACTION_MAIN).addCategory(Intent.CATEGORY_LAUNCHER)).setup()) {
            inject(controller, true);
            Library local = ui.app.library;
            fixture.pageCap = 1;
            fixture.returning = (request, gate, reply) -> {
                if (request.stage != Stage.CATALOG ||
                        !"1".equals(request.headers.get("X-Plex-Container-Start"))) return reply;
                fixture.returning = null;
                fixture.catalogueTags = "\"userRating\":10,";
                return SyntheticPlex.refusal(401);
            };
            Track refreshed = openLibrary(false);
            assertEquals(10, refreshed.rating);
            assertEquals(2, ui.app.library.tracks.size());
            assertEquals(4, java.util.Collections.frequency(fixture.stages, Stage.CATALOG));
            ui.tap("Settings"); ui.tap("Connected Services"); ui.tap("Return to device library"); settle();
            assertSame(local, ui.app.library);
            assertNull(local.queue.current());
        }
    }

    @Test public void catalogFailureRetainsDeviceAccessAndAllowsExplicitReconnect() throws Exception {
        try (ActivityController<MainActivity> controller = Robolectric.buildActivity(MainActivity.class,
                new Intent(Intent.ACTION_MAIN).addCategory(Intent.CATEGORY_LAUNCHER)).setup()) {
            inject(controller, true);
            Library local = ui.app.library;
            fixture.pageCap = 1;
            fixture.returning = (request, gate, reply) -> request.stage == Stage.CATALOG &&
                    "1".equals(request.headers.get("X-Plex-Container-Start")) ? SyntheticPlex.refusal(401) : reply;
            connect(); unlock();
            ui.tap("Listening room"); settle();
            ui.tap("Test collection"); settle();
            assertSame(local, ui.app.library);
            assertFalse(ui.app.player.wanted);
            assertNotNull(find(ui.root(), "Reconnect"));
            assertEquals(2, java.util.Collections.frequency(fixture.stages, Stage.RESOURCES));
            assertFalse(fixture.stages.contains(Stage.ITEM));
            fixture.returning = null;
            openLibrary(true);
            assertEquals(2, ui.app.library.tracks.size());
        }
    }

    @Test public void catalogScopeKeepsTheDeviceLibraryUntilFreshAdmission() throws Exception {
        try (ActivityController<MainActivity> controller = Robolectric.buildActivity(MainActivity.class,
                new Intent(Intent.ACTION_MAIN).addCategory(Intent.CATEGORY_LAUNCHER)).setup()) {
            inject(controller, true);
            Library local = ui.app.library;
            fixture.catalogueTags = "\"machineIdentifier\":\"OTHER\",";
            connect(); unlock();
            ui.tap("Listening room"); settle();
            ui.tap("Test collection"); settle();
            assertSame(local, ui.app.library);
            assertFalse(ui.app.player.wanted);
            assertNull(find(ui.root(), "Harbour study"));
            assertNotNull(find(ui.root(), "Reconnect"));
            assertEquals(1, java.util.Collections.frequency(fixture.stages, Stage.RESOURCES));
            assertFalse(fixture.stages.contains(Stage.ARTWORK));
            assertFalse(fixture.stages.contains(Stage.ITEM));
            fixture.catalogueTags = "\"machineIdentifier\":\"SYNTHETIC\",";
            openLibrary(true);
            assertEquals(2, ui.app.library.tracks.size());
            assertEquals(2, java.util.Collections.frequency(fixture.stages, Stage.IDENTITY));
        }
    }

    @Test public void pagedCatalogMixCannotReplaceDeviceContentAfterClosingProfile() throws Exception {
        try (ActivityController<MainActivity> controller = Robolectric.buildActivity(MainActivity.class).setup()) {
            inject(controller, true);
            Library local = ui.app.library;
            fixture.trackCount = 623;
            connect(); unlock();
            ui.tap("Listening room"); settle();
            ui.tap("Test collection"); settle();
            assertEquals(623, ui.app.library.tracks.size());
            assertEquals(4, java.util.Collections.frequency(fixture.stages, Stage.CATALOG));
            assertNull(find(ui.root(), "Choosing music…"));
            ui.tap("Library"); ui.tap("Tracks");
            ui.query("title:31 codec:pcm format:wav");
            assertNotNull(find(ui.root(), "17 matches"));
            assertNotNull(find(ui.root(), "Verified tone 31"));
            assertNotNull(find(ui.root(), "Verified tone 631"));
            assertNull(find(ui.root(), "Verified tone 32"));
            ui.query("title:631 genre:31");
            assertNotNull(find(ui.root(), "1 match"));
            assertNotNull(find(ui.root(), "Verified tone 631"));
            assertEquals(4, java.util.Collections.frequency(fixture.stages, Stage.CATALOG));
            assertFalse(fixture.stages.contains(Stage.ITEM));
            assertFalse(fixture.stages.contains(Stage.DECISION));
            ui.tap("Clear search");
            ui.tap("Actions for Verified tone 31"); ui.choose("Favourite");
            ui.tap("Listen");
            ui.activity.mixes.submit(() -> {}).get(5, TimeUnit.SECONDS);
            settle();
            assertNotNull(find(ui.root(), "Open daily mix"));
            CountDownLatch resume = new CountDownLatch(1);
            ui.activity.mixes.submit(() -> resume.await(10, TimeUnit.SECONDS));
            try {
                ui.tap("Open daily mix");
                assertNotNull(find(ui.root(), "Choosing music…"));
                ui.tap("Settings"); ui.tap("Connected Services");
                ui.tap("Return to device library");
            } finally { resume.countDown(); }
            ui.activity.mixes.submit(() -> {}).get(5, TimeUnit.SECONDS);
            settle();
            ui.tap("Back"); ui.tap("Back");
            assertSame(local, ui.app.library);
            assertTrue(ui.app.library.favourites.isEmpty());
            assertNull(find(ui.root(), "Daily mix"));
            assertNull(find(ui.root(), "Harbour study"));
            assertNotNull(find(ui.root(), "Add music"));
        }
    }
    private Track openLibrary(boolean returning) throws Exception {
        if (returning) {
            ui.tap("Reconnect");
            settle();
        } else connect();
        unlock();
        ui.tap("Listening room"); settle();
        ui.tap("Test collection"); settle();
        ui.activity.sleeves.painter.submit(() -> {}).get(10, TimeUnit.SECONDS);
        settle();
        assertTrue(ui.app.library.connected);
        return ui.app.library.tracks.values().iterator().next();
    }
    private static void await(CountDownLatch release) {
        try { assertTrue(release.await(15, TimeUnit.SECONDS)); }
        catch (InterruptedException stopped) {
            Thread.currentThread().interrupt();
            throw new AssertionError("Interrupted synthetic operation");
        }
    }
    private void assertFenced(Track track, MediaDataSource stream) throws Exception {
        int requests = fixture.stages.size();
        assertThrows(java.io.IOException.class, () -> stream.readAt(0, new byte[16], 0, 16));
        assertThrows(java.io.IOException.class, stream::getSize);
        assertThrows(java.io.IOException.class, () -> connection.authorize(track, () -> true));
        assertNull(connection.sleeve(track, 128));
        assertEquals(requests, fixture.stages.size());
    }
    @Test public void emptyOrMissingGrantRetiresNowButAnOutageKeepsPlayback() throws Exception {
        try (ActivityController<MainActivity> controller = Robolectric.buildActivity(MainActivity.class).setup()) {
            inject(controller, true);
            Library local = ui.app.library;
            boolean returning = false;
            for (String resources : new String[]{"[]", "[{\"provides\":\"server\",\"clientIdentifier\":\"OTHER\"," +
                    "\"accessToken\":\"synthetic-other\",\"connections\":[{\"uri\":\"https://other.invalid\"}]}]"}) {
                Track track = openLibrary(returning);
                MediaDataSource stream = connection.authorize(track, () -> true);
                fixture.fail = Stage.ARTWORK;
                assertNull(connection.sleeve(track, 128));
                settle();
                assertTrue(ui.app.library.connected);
                assertEquals(8, stream.readAt(0, new byte[8], 0, 8));
                fixture.fail = null;
                fixture.resourceList = resources;
                fixture.deny = Stage.ARTWORK;
                assertNull(connection.sleeve(track, 128));
                fixture.deny = null;
                fixture.resourceList = null;
                assertFenced(track, stream);
                settle();
                assertSame(local, ui.app.library);
                ui.tap("Settings"); ui.tap("Connected Services");
                assertNotNull(find(ui.root(), "Connection paused"));
                assertNotNull(find(ui.root(), "The selected server is no longer available to this profile. Reconnect to choose another."));
                if (!returning) ui.shot("25-synthetic-grant-loss");
                returning = true;
            }
        }
    }
    @Test public void revokedStreamRejectsSeekReplyAfterWorkerDenialBeforeUiDispatch() throws Exception {
        ShadowMediaPlayer.setMediaInfoProvider(ds -> new ShadowMediaPlayer.MediaInfo(12000, 15));
        try (ActivityController<MainActivity> controller = Robolectric.buildActivity(MainActivity.class,
                new Intent(Intent.ACTION_MAIN).addCategory(Intent.CATEGORY_LAUNCHER)).setup()) {
            inject(controller, true);
            Library device = ui.app.library;
            openLibrary(false);
            Library online = ui.app.library;
            fixture.stages.clear();
            ui.tap("Play album"); ui.ready();
            Player player = ui.app.player;
            MediaPlayer decoder = getField(player, "media");
            MediaDataSource stream = getField(player, "remote");
            shadowOf(decoder).setSeekDelay(-1);
            player.seek(900);
            shadowOf(decoder).invokeSeekCompleteListener();
            assertTrue(player.playing);
            player.seek(2100);
            MediaPlayer.OnSeekCompleteListener late = getField(shadowOf(decoder), "seekCompleteListener");
            fixture.returning = (req, gate, reply) ->
                    req.stage == Stage.PLAYBACK ? SyntheticPlex.refusal(403) : reply;
            byte[] out = new byte[16];
            ExecutorService reader = Executors.newSingleThreadExecutor();
            try {
                Future<Problem> denial = reader.submit(() ->
                        assertThrows(Problem.class, () -> stream.readAt(0, out, 0, out.length)));
                assertEquals(Kind.FORBIDDEN, denial.get(15, TimeUnit.SECONDS).kind);
            } finally { reader.shutdownNow(); }
            assertArrayEquals(new byte[16], out);
            assertSame(online, ui.app.library);
            assertThrows(java.io.IOException.class, stream::getSize);
            late.onSeekComplete(decoder);
            assertFalse("Decoder restarted after grant retirement", player.playing);
            assertFalse(player.wanted);
            assertEquals(ShadowMediaPlayer.State.END, shadowOf(decoder).getState());
            assertEquals(2100, online.queue.positionMs);
            settle();
            assertSame(device, ui.app.library);
            assertNull(device.queue.current());
            assertFalse(player.wanted);
            assertEquals(1, java.util.Collections.frequency(fixture.stages, Stage.DECISION));
        }
    }

    @Test public void revokedStreamCannotStartWhileTheProfileStaysOpen() throws Exception {
        ShadowMediaPlayer.setMediaInfoProvider(ds -> new ShadowMediaPlayer.MediaInfo(12000, 6000));
        try (ActivityController<MainActivity> controller = Robolectric.buildActivity(MainActivity.class,
                new Intent(Intent.ACTION_MAIN).addCategory(Intent.CATEGORY_LAUNCHER)).setup()) {
            inject(controller, true);
            openLibrary(false);
            Library online = ui.app.library;
            ui.tap("Play album");
            ui.app.preparing.submit(() -> {}).get(15, TimeUnit.SECONDS);
            ui.settle();
            Player player = ui.app.player;
            MediaPlayer decoder = getField(player, "media");
            assertEquals(ShadowMediaPlayer.State.PREPARING, shadowOf(decoder).getState());
            connection.retirePlayback();
            shadowOf(Looper.getMainLooper()).idleFor(7, TimeUnit.SECONDS);
            ui.settle();
            assertSame(online, ui.app.library);
            assertFalse("A closed stream was started", player.playing);
            assertFalse(player.wanted);
            assertNotNull(player.failure);
            assertEquals(ShadowMediaPlayer.State.END, shadowOf(decoder).getState());
            ShadowMediaPlayer.setMediaInfoProvider(ds -> new ShadowMediaPlayer.MediaInfo(12000, 15));
            ui.tap("Play"); ui.ready();
            assertNotSame(decoder, getField(player, "media"));
            ui.tap("Pause"); ui.settle();
        }
    }

    @Test public void liveSeekCannotOutliveTheConnectedLibrary() throws Exception {
        ShadowMediaPlayer.setMediaInfoProvider(ds -> new ShadowMediaPlayer.MediaInfo(12000, 15));
        try (ActivityController<MainActivity> controller = Robolectric.buildActivity(MainActivity.class,
                new Intent(Intent.ACTION_MAIN).addCategory(Intent.CATEGORY_LAUNCHER)).setup()) {
            inject(controller, true);
            Library device = ui.app.library;
            openLibrary(false);
            Library online = ui.app.library;
            fixture.stages.clear();
            ui.tap("Play album"); ui.ready();
            Player player = ui.app.player;
            MediaPlayer decoder = getField(player, "media");
            Library.Entry selected = online.queue.current();
            shadowOf(decoder).setSeekDelay(-1);
            player.seek(2100);
            MediaPlayer.OnSeekCompleteListener late = getField(shadowOf(decoder), "seekCompleteListener");
            MediaPlayer.OnCompletionListener end = shadowOf(decoder).getOnCompletionListener();
            end.onCompletion(decoder);
            assertSame(selected, online.queue.current());
            assertFalse(player.playing);
            assertTrue(player.wanted);
            assertEquals(2100, player.position());
            assertFalse(player.linkedNext());
            ui.tap("Settings"); ui.tap("Connected Services"); ui.tap("Return to device library");
            settle();
            late.onSeekComplete(decoder);
            end.onCompletion(decoder);
            assertSame(device, ui.app.library);
            assertNull(device.queue.current());
            assertFalse(player.wanted);
            assertFalse(player.playing);
            assertEquals(ShadowMediaPlayer.State.END, shadowOf(decoder).getState());
            assertEquals(1, java.util.Collections.frequency(fixture.stages, Stage.DECISION));
        }
    }

    @Test public void conversionRefusalKeepsTheSelectionUntilAnExplicitApprovedRetry() throws Exception {
        try (ActivityController<MainActivity> controller = Robolectric.buildActivity(MainActivity.class,
                new Intent(Intent.ACTION_MAIN).addCategory(Intent.CATEGORY_LAUNCHER)).setup()) {
            inject(controller, true);
            openLibrary(false);
            Library library = ui.app.library;
            fixture.stages.clear();
            fixture.decisionCodes = "\"generalDecisionCode\":1001,\"directPlayDecisionCode\":1000,";
            ShadowMediaPlayer.setMediaInfoProvider(source -> new ShadowMediaPlayer.MediaInfo(12000, 15));
            ui.tap("Play album");
            ui.app.preparing.submit(() -> {}).get(15, TimeUnit.SECONDS);
            settle();
            Player player = ui.app.player;
            String selected = player.occurrence();
            assertFalse(selected.isEmpty());
            assertFalse(player.wanted);
            assertFalse(player.playing);
            assertNull(player.delivered);
            assertNotNull(player.failure);
            assertNotNull(find(ui.root(), player.failure));
            assertSame(library, ui.app.library);
            assertEquals(java.util.List.of(Stage.ITEM, Stage.DECISION), fixture.stages);

            fixture.decisionCodes = "\"generalDecisionCode\":1000,\"directPlayDecisionCode\":\"1000\",";
            fixture.stages.clear();
            ui.tap("Play");
            ui.ready();
            assertSame(library, ui.app.library);
            assertEquals(selected, player.occurrence());
            assertEquals("Online · server approved direct play", player.delivered);
            assertEquals(java.util.List.of(Stage.ITEM, Stage.DECISION), fixture.stages);
            ui.tap("Pause");
        }
    }
    @Test public void conflictingMediaSizeStopsPlayAndRequiresReconnectInSettings() throws Exception {
        try (ActivityController<MainActivity> controller = Robolectric.buildActivity(MainActivity.class,
                new Intent(Intent.ACTION_MAIN).addCategory(Intent.CATEGORY_LAUNCHER)).setup()) {
            inject(controller, true);
            Library local = ui.app.library;
            Track previous = openLibrary(false);
            fixture.stages.clear();
            fixture.decisionMediaFields = "\"size\":" + (SyntheticPlex.BYTES + 1) + ",";
            ShadowMediaPlayer.setMediaInfoProvider(source -> new ShadowMediaPlayer.MediaInfo(12000, 15));
            ui.tap("Play album");
            ui.app.preparing.submit(() -> {}).get(15, TimeUnit.SECONDS);
            settle();
            assertSame(local, ui.app.library);
            assertFalse(ui.app.player.playing);
            assertThrows(java.io.IOException.class, () -> connection.authorize(previous, () -> true));
            assertEquals(java.util.List.of(Stage.ITEM, Stage.DECISION), fixture.stages);
            assertNull(find(ui.root(), "Reconnect"));
            ui.tap("Settings"); ui.tap("Connected Services");
            assertNotNull(find(ui.root(), "Connection paused"));
            assertNotNull(find(ui.root(), "The response couldn’t be verified. Try reconnecting."));
            fixture.decisionMediaFields = "\"size\":" + SyntheticPlex.BYTES + ",";
            openLibrary(true);
            assertFalse(ui.app.player.playing);
            assertFalse(fixture.stages.contains(Stage.PLAYBACK));
            fixture.stages.clear();
            ui.tap("Play album");
            ui.ready();
            assertEquals("Online · server approved direct play", ui.app.player.delivered);
            assertEquals(java.util.List.of(Stage.ITEM, Stage.DECISION), fixture.stages);
            ui.tap("Pause");
        }
    }
    @Test public void freshAccessRefusalAndSourceConflictBothStopBeforeTheDecision() throws Exception {
        try (ActivityController<MainActivity> controller = Robolectric.buildActivity(MainActivity.class,
                new Intent(Intent.ACTION_MAIN).addCategory(Intent.CATEGORY_LAUNCHER)).setup()) {
            inject(controller, true);
            Library local = ui.app.library;
            Track previous = openLibrary(false);
            Library online = ui.app.library;
            fixture.freshPartFields = ",\"accessible\":false";
            fixture.stages.clear();
            ShadowMediaPlayer.setMediaInfoProvider(source -> new ShadowMediaPlayer.MediaInfo(12000, 15));
            ui.tap("Play album");
            ui.app.preparing.submit(() -> {}).get(15, TimeUnit.SECONDS);
            settle();
            assertSame(online, ui.app.library);
            assertFalse(ui.app.player.playing);
            assertFalse(ui.app.player.wanted);
            assertNotNull(ui.app.player.failure);
            assertNotNull(find(ui.root(), ui.app.player.failure));
            assertEquals(java.util.List.of(Stage.ITEM), fixture.stages);

            fixture.freshPartFields = ",\"accessible\":true,\"ratingKey\":32";
            fixture.stages.clear();
            ui.tap("Play");
            ui.app.preparing.submit(() -> {}).get(15, TimeUnit.SECONDS);
            settle();
            assertSame(local, ui.app.library);
            assertFalse(ui.app.player.playing);
            assertThrows(java.io.IOException.class, () -> connection.authorize(previous, () -> true));
            assertEquals(java.util.List.of(Stage.ITEM), fixture.stages);
        }
    }
    @Test public void missingVersionKeepsLibraryButStopsTheRecordingWithAReason() throws Exception {
        try (ActivityController<MainActivity> controller = Robolectric.buildActivity(MainActivity.class).setup()) {
            inject(controller, true);
            Track track = openLibrary(false);
            MediaDataSource stream = connection.authorize(track, () -> true);
            fixture.entityTag = null;
            byte[] untouched = new byte[16];
            assertEquals(Kind.VERSION, assertThrows(Problem.class, () -> stream.readAt(0, untouched, 0, 16)).kind);
            assertArrayEquals(new byte[16], untouched);
            assertTrue(Player.sourceFailure(stream, "Other").contains("file version"));
            settle();
            assertTrue(ui.app.library.connected);
            fixture.entityTag = "\"tone-v1\"";
            MediaDataSource retry = connection.authorize(track, () -> true);
            assertEquals(16, retry.readAt(0, untouched, 0, 16));
            assertEquals("Other", Player.sourceFailure(retry, "Other"));
        }
    }
    @Test public void playbackDenialFencesCurrentAndNewReadsBeforeMainDispatch() throws Exception {
        try (ActivityController<MainActivity> controller = Robolectric.buildActivity(MainActivity.class).setup()) {
            inject(controller, true);
            Library local = ui.app.library;
            boolean returning = false;
            for (Kind kind : new Kind[]{Kind.DENIED, Kind.FORBIDDEN}) {
                Track track = openLibrary(returning);
                MediaDataSource stream = connection.authorize(track, () -> true);
                assertEquals(4, stream.readAt(0, new byte[4], 0, 4));
                if (kind == Kind.DENIED) fixture.deny = Stage.PLAYBACK;
                else fixture.forbidden = Stage.PLAYBACK;
                assertEquals(kind, assertThrows(Problem.class, () -> stream.readAt(8, new byte[4], 0, 4)).kind);
                fixture.deny = fixture.forbidden = null;
                assertFenced(track, stream);
                stream.close();
                settle();
                assertSame(local, ui.app.library);
                ui.tap("Settings"); ui.tap("Connected Services");
                assertNotNull(find(ui.root(), "Connection paused"));
                returning = true;
            }
        }
    }
    @Test public void heldBytesCannotCrossRevocationOrLaterProfileSelection() throws Exception {
        try (ActivityController<MainActivity> controller = Robolectric.buildActivity(MainActivity.class).setup()) {
            inject(controller, true);
            Track old = openLibrary(false);
            MediaDataSource stream = connection.authorize(old, () -> true);
            CountDownLatch entered = new CountDownLatch(1), release = new CountDownLatch(1);
            fixture.intercept = stage -> {
                if (stage != Stage.PLAYBACK) return;
                fixture.intercept = null;
                entered.countDown();
                await(release);
            };
            ExecutorService decoder = Executors.newSingleThreadExecutor();
            byte[] bytes = new byte[16];
            try {
                Future<?> stale = decoder.submit(() -> assertThrows(java.io.IOException.class,
                        () -> stream.readAt(0, bytes, 0, bytes.length)));
                await(entered);
                fixture.forbidden = Stage.ARTWORK;
                assertNull(connection.sleeve(old, 128));
                fixture.forbidden = null;
                assertThrows(java.io.IOException.class, () -> connection.authorize(old, () -> true));
                settle();
                assertFalse(ui.app.library.connected);
                ui.tap("Settings"); ui.tap("Connected Services");
                Track fresh = openLibrary(true);
                assertNotSame(old, fresh);
                assertEquals(old.id, fresh.id);
                MediaDataSource current = connection.authorize(fresh, () -> true);
                release.countDown();
                stale.get(15, TimeUnit.SECONDS);
                settle();
                assertArrayEquals(new byte[16], bytes);
                assertFenced(old, stream);
                assertTrue(ui.app.library.connected);
                assertEquals(16, current.readAt(0, bytes, 0, bytes.length));
                assertArrayEquals(java.util.Arrays.copyOf(fixture.tone, bytes.length), bytes);
            } finally { release.countDown(); decoder.shutdownNow(); }
        }
    }
    @Test public void cancelDuringFirstCommitKeepsDeviceLibraryAndNoSavedAccess() throws Exception {
        try (ActivityController<MainActivity> controller = Robolectric.buildActivity(MainActivity.class).setup()) {
            inject(controller, true);
            Library local = ui.app.library;
            CountDownLatch entered = new CountDownLatch(1), release = new CountDownLatch(1);
            fixture.committed = () -> {
                fixture.committed = null;
                entered.countDown();
                await(release);
            };
            ui.tap("Connect Plex");
            settle();
            android.view.View staleCancel = find(ui.root(), "Cancel");
            try {
                shadowOf(Looper.getMainLooper()).idleFor(2600, TimeUnit.MILLISECONDS);
                await(entered);
                ui.tap("Cancel");
            } finally { release.countDown(); }
            settle();
            assertFalse(fixture.saved());
            assertFalse(fixture.stages.contains(Stage.DIRECTORY));
            assertNotNull(find(ui.root(), "Disconnected"));
            assertNotNull(find(ui.root(), "Connect Plex"));
            assertNull(find(ui.root(), "Reconnect"));
            assertSame(local, ui.app.library);
            connect();
            staleCancel.performClick();
            settle();
            assertNotNull(find(ui.root(), "Choose profile"));
            assertTrue(fixture.saved());
        }
    }
    private void pauseAtItemDenial(boolean retry) throws Exception {
        try (ActivityController<MainActivity> controller = Robolectric.buildActivity(MainActivity.class,
                new Intent(Intent.ACTION_MAIN).addCategory(Intent.CATEGORY_LAUNCHER)).setup()) {
            inject(controller, true);
            Library local = ui.app.library;
            Track old = openLibrary(false);
            fixture.stages.clear();
            CountDownLatch entered = new CountDownLatch(1), release = new CountDownLatch(1);
            if (retry) fixture.denyOnce = Stage.ITEM;
            fixture.returning = (request, gate, reply) -> {
                if (request.stage != Stage.ITEM || reply.status == 401) return reply;
                fixture.returning = null;
                entered.countDown();
                await(release);
                assertFalse(gate.open());
                return SyntheticPlex.refusal(401);
            };
            try {
                ui.tap("Play album");
                await(entered);
                assertTrue(ui.app.player.wanted);
                ui.tap("Pause");
                assertFalse(ui.app.player.wanted);
            } finally { release.countDown(); }
            ui.app.preparing.submit(() -> {}).get(15, TimeUnit.SECONDS);
            settle();
            assertFalse(ui.app.player.playing);
            assertFalse(ui.app.player.wanted);
            assertEquals(retry ? 2 : 1, java.util.Collections.frequency(fixture.stages, Stage.ITEM));
            assertEquals(retry ? 1 : 0, java.util.Collections.frequency(fixture.stages, Stage.RESOURCES));
            assertFalse(fixture.stages.contains(Stage.DECISION));
            assertFalse(fixture.stages.contains(Stage.PLAYBACK));
            if (retry) {
                assertSame(local, ui.app.library);
                fixture.stages.clear();
                assertThrows(java.io.IOException.class, () -> connection.authorize(old, () -> true));
                assertTrue(fixture.stages.isEmpty());
                ui.tap("Settings"); ui.tap("Connected Services");
                assertNotNull(find(ui.root(), "Connection paused"));
                return;
            }
            assertTrue(ui.app.library.connected);
            fixture.stages.clear();
            ShadowMediaPlayer.setMediaInfoProvider(source -> new ShadowMediaPlayer.MediaInfo(12000, 15));
            ui.tap("Play");
            ui.ready();
            assertEquals(java.util.List.of(Stage.RESOURCES, Stage.IDENTITY, Stage.ITEM, Stage.DECISION), fixture.stages);
            ui.tap("Pause");
        }
    }
    @Test public void playPauseAtFirst401RechecksServerOnlyOnANewPlay() throws Exception {
        pauseAtItemDenial(false);
    }
    @Test public void playPauseAtRetried401LocksTheProfile() throws Exception {
        pauseAtItemDenial(true);
    }
    @Test public void retireDecoderAs403ReturnsFencesEverySongBeforeMainDispatch() throws Exception {
        try (ActivityController<MainActivity> controller = Robolectric.buildActivity(MainActivity.class).setup()) {
            inject(controller, true);
            Library local = ui.app.library;
            Track first = openLibrary(false);
            Track other = new java.util.ArrayList<>(ui.app.library.tracks.values()).get(1);
            MediaDataSource source = connection.authorize(first, () -> true);
            fixture.stages.clear();
            fixture.returning = (req, gate, reply) -> {
                if (req.stage != Stage.PLAYBACK) return reply;
                fixture.returning = null;
                connection.retirePlayback();
                return SyntheticPlex.refusal(403);
            };
            byte[] out = new byte[32];
            assertEquals(Kind.FORBIDDEN, assertThrows(Problem.class, () -> source.readAt(0, out, 0, 32)).kind);
            assertArrayEquals(new byte[32], out);
            assertFenced(other, source);
            assertEquals(java.util.List.of(Stage.PLAYBACK), fixture.stages);
            settle();
            assertSame(local, ui.app.library);
            assertFenced(other, source);
        }
    }
    @Test public void late403FromDisconnectedProfileCannotInvalidateReconnectedLibraryOrRefillOldJournal() throws Exception {
        try (ActivityController<MainActivity> controller = Robolectric.buildActivity(MainActivity.class).setup()) {
            inject(controller, true);
            Track prior = openLibrary(false);
            MediaDataSource old = connection.authorize(prior, () -> true);
            CountDownLatch entered = new CountDownLatch(1), release = new CountDownLatch(1);
            fixture.returning = (req, gate, reply) -> {
                if (req.stage != Stage.PLAYBACK) return reply;
                fixture.returning = null;
                entered.countDown();
                await(release);
                return SyntheticPlex.refusal(403);
            };
            ExecutorService reader = Executors.newSingleThreadExecutor();
            byte[] buffer = new byte[16];
            try {
                Future<?> pending = reader.submit(() -> assertThrows(java.io.IOException.class,
                        () -> old.readAt(0, buffer, 0, buffer.length)));
                await(entered);
                ui.tap("Settings"); ui.tap("Connected Services");
                ui.tap("Disconnect Plex"); ui.confirmDialog(); settle();
                assertFalse(fixture.saved());
                assertTrue(fixture.wire.receipts().isEmpty());
                Track current = openLibrary(false);
                assertNotSame(prior, current);
                assertEquals(prior.id, current.id);
                MediaDataSource fresh = connection.authorize(current, () -> true);
                int receipts = fixture.wire.receipts().size();
                release.countDown();
                pending.get(15, TimeUnit.SECONDS);
                settle();
                assertEquals(receipts, fixture.wire.receipts().size());
                assertTrue(ui.app.library.connected);
                assertTrue(fixture.saved());
                assertArrayEquals(new byte[16], buffer);
                assertEquals(16, fresh.readAt(0, buffer, 0, buffer.length));
                assertArrayEquals(java.util.Arrays.copyOf(fixture.tone, 16), buffer);
            } finally { release.countDown(); reader.shutdownNow(); }
        }
    }
    @Test public void olderDeviceShowsCapabilityGateWithoutNetworkOrBrowser() throws Exception {
        try (ActivityController<MainActivity> controller = Robolectric.buildActivity(MainActivity.class).setup()) {
            inject(controller, false);
            assertNull(find(ui.root(), "Connect Plex"));
            assertNotNull(find(ui.root(), "Secure Plex sign-in requires Android 13 or later."));
            ui.tap("Back"); ui.tap("Back");
            ui.tap("Explore the study"); ui.settle();
            assertTrue(fixture.stages.isEmpty());
            assertTrue(ui.app.library.study);
            assertEquals(0, browserOpens);
        }
    }
}
