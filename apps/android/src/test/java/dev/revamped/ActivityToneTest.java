package dev.revamped;

import android.app.AlertDialog;
import android.content.Intent;
import android.media.*;
import android.media.audiofx.DynamicsProcessing;
import android.os.Looper;
import android.view.*;
import android.widget.*;
import java.util.*;
import java.util.concurrent.*;
import org.junit.*;
import org.junit.runner.RunWith;
import org.robolectric.*;
import org.robolectric.android.controller.ActivityController;
import org.robolectric.annotation.*;
import org.robolectric.shadows.*;
import static dev.revamped.ActivityJourneyTest.*;
import static dev.revamped.SoundEngine.*;
import static dev.revamped.ToneBook.*;
import static dev.revamped.ToneBook.Output.*;
import static org.junit.Assert.*;
import static org.robolectric.Shadows.shadowOf;

/** Native views and platform effect configuration. Backend callbacks simulate hardware results. */
@RunWith(RobolectricTestRunner.class)
@Config(sdk = 35, application = RevAMPed.class, qualifiers = "w393dp-h852dp-port-mdpi")
@GraphicsMode(GraphicsMode.Mode.NATIVE)
public class ActivityToneTest {
    final ActivityJourneyTest ui = new ActivityJourneyTest();
    ActivityController<MainActivity> activity;
    SoundEngine sound;
    final List<TestPort> ports = new CopyOnWriteArrayList<>();
    final List<MediaPlayer> created = new ArrayList<>();
    boolean deny;
    static final class TestPort implements Port {
        final int session;
        final Runnable lost;
        final List<Frame> frames = new ArrayList<>();
        int verifies;
        boolean closed, reject;
        TestPort(int session, Runnable lost) { this.session = session; this.lost = lost; }
        @Override public void apply(Frame frame, boolean verify) {
            assertFalse(closed);
            assertTrue(session > 0);
            frames.add(frame);
            if (verify) {
                if (reject) throw new IllegalStateException();
                verifies++;
            }
        }
        @Override public void close() { assertFalse(closed); closed = true; }
        Frame end() { return frames.get(frames.size() - 1); }
    }
    private void open() throws Exception {
        ShadowMediaPlayer.setMediaInfoProvider(ds -> new ShadowMediaPlayer.MediaInfo(12000, 10));
        ShadowMediaPlayer.setCreateListener((player, shadow) -> created.add(player));
        activity = Robolectric.buildActivity(MainActivity.class,
                new Intent(Intent.ACTION_MAIN).addCategory(Intent.CATEGORY_LAUNCHER)).setup();
        ui.activity = activity.get();
        ui.app = (RevAMPed)ui.activity.getApplication();
        ui.settle();
        ui.tap("Explore the study"); ui.settle();
        sound = ui.app.player.sound;
        sound.backend = (session, lost) -> {
            if (deny) throw new UnsupportedOperationException();
            TestPort effect = new TestPort(session, lost);
            ports.add(effect);
            return effect;
        };
        assertEquals(State.BYPASS, sound.state);
    }
    private void effect() throws Exception {
        for (int i = 0; i < 3; i++) {
            ui.settle();
            Future<?> pending = sound.pending();
            if (pending != null) pending.get(15, TimeUnit.SECONDS);
        }
        ui.settle();
    }
    @After public void close() throws Exception {
        if (sound != null) { ui.app.player.pause(); effect(); }
        if (activity != null) activity.close();
        ShadowMediaPlayer.setCreateListener(null);
        RuntimeEnvironment.setFontScale(1);
    }
    private void play() throws Exception {
        ui.tap("Play album"); ui.ready();
        ui.tap("Now Playing, First light, Study Ensemble 1");
        ui.app.preparing.submit(() -> {}).get(15, TimeUnit.SECONDS);
        shadowOf(Looper.getMainLooper()).idleFor(100, TimeUnit.MILLISECONDS);
        effect();
        assertTrue(ui.app.player.playing);
        assertEquals(StudyTone.RATE, sound.rate);
    }
    private void type(String value) {
        AlertDialog alert = ShadowAlertDialog.getLatestAlertDialog();
        EditText field = search(alert.getWindow().getDecorView());
        assertNotNull(field);
        field.setText(value);
        ui.confirmDialog();
    }
    private void scrollToBottom(View target) {
        ViewParent parent = target.getParent();
        while (parent != null && !(parent instanceof ScrollView)) parent = parent.getParent();
        assertNotNull(parent);
        ((ScrollView)parent).scrollTo(0, 100000);
        shadowOf(Looper.getMainLooper()).idle();
    }
    private ToneGraph graph(View parent) {
        if (parent instanceof ToneGraph) return (ToneGraph)parent;
        if (parent instanceof ViewGroup) {
            ViewGroup group = (ViewGroup)parent;
            for (int i = 0; i < group.getChildCount(); i++) {
                ToneGraph child = graph(group.getChildAt(i));
                if (child != null) return child;
            }
        }
        return null;
    }
    private void gesture(View target, int action, float fraction, int offset) {
        MotionEvent event = MotionEvent.obtain(10, 12, action, target.getWidth() * fraction,
                target.getHeight() / 2f + offset, 0);
        try { assertTrue(target.dispatchTouchEvent(event)); }
        finally { event.recycle(); }
    }
    private void write(String file, org.json.JSONObject observation) throws Exception {
        String folder = System.getProperty("study.output");
        if (folder != null) java.nio.file.Files.writeString(java.nio.file.Path.of(folder, file), observation.toString(2));
    }
    @Test public void actualFrameworkConfigurationMatchesTenUpperEdgesOnlyWithBothChannelsVerified() {
        Shape shape = NEUTRAL.adjust(0, 12).adjust(8, -7);
        Frame target = new Frame(shape, 44100);
        DynamicsProcessing.Config config = AndroidToneEffect.configuration(target);
        AndroidToneEffect.verify(config, 2, target);
        assertThrows(IllegalStateException.class, () -> AndroidToneEffect.verify(config, 3, target));
        config.setInputGainByChannelIndex(1, 0);
        assertThrows(IllegalStateException.class, () -> AndroidToneEffect.verify(config, 2, target));
        config.setInputGainByChannelIndex(1, target.input);
        config.setPreEqBandByChannelIndex(1, 0, new DynamicsProcessing.EqBand(true, 44, 0));
        assertThrows(IllegalStateException.class, () -> AndroidToneEffect.verify(config, 2, target));
        config.setPreEqBandByChannelIndex(1, 0, new DynamicsProcessing.EqBand(false, 44, 12));
        assertThrows(IllegalStateException.class, () -> AndroidToneEffect.verify(config, 2, target));
        config.setPreEqBandByChannelIndex(1, 0, new DynamicsProcessing.EqBand(true, 48, 12));
        assertThrows(IllegalStateException.class, () -> AndroidToneEffect.verify(config, 2, target));
        assertThrows(IllegalArgumentException.class, () -> new AndroidToneEffect(0, () -> {}));
        assertEquals(WIRED, category(AudioDeviceInfo.TYPE_WIRED_HEADPHONES));
        assertEquals(WIRELESS, category(AudioDeviceInfo.TYPE_BLUETOOTH_A2DP));
        assertEquals(USB, category(AudioDeviceInfo.TYPE_USB_HEADSET));
        assertEquals(BUILTIN, category(AudioDeviceInfo.TYPE_BUILTIN_SPEAKER));
        assertEquals(DEFAULT, category(AudioDeviceInfo.TYPE_UNKNOWN));
    }
    @Test public void enabledOnlyOnRequestOneAppSessionRampsAndBypassPreservesTheSelectedSound() throws Exception {
        open(); play();
        assertTrue(ports.isEmpty());
        String uid = ui.app.player.occurrence();
        ui.tap("Equalizer"); ui.tap("Warm");
        assertTrue(ports.isEmpty());
        assertNotNull(find(ui.root(), "Bypassed"));
        ui.shot("27-equalizer");
        ToneGraph curve = graph(ui.root());
        assertNotNull(curve);
        gesture(curve, MotionEvent.ACTION_DOWN, .58f, -9);
        gesture(curve, MotionEvent.ACTION_MOVE, .58f, -27);
        gesture(curve, MotionEvent.ACTION_UP, .58f, -27);
        assertTrue(sound.slot().shape.value(5) > 0);
        assertTrue(sound.book.edited(sound.slot()));
        ui.tap("Presets"); ui.choose("Revert edits");
        assertEquals(0, sound.slot().shape.value(5));
        View bypass = find(ui.root(), "Enable");
        bypass.requestFocusFromTouch();
        ui.tap("Enable"); effect();
        assertSame(bypass, find(ui.root(), "Bypass"));
        assertTrue(bypass.isFocused());
        assertEquals(State.ACTIVE, sound.state);
        assertEquals(1, ports.size());
        TestPort port = ports.get(0);
        assertEquals(created.get(0).getAudioSessionId(), port.session);
        assertEquals(6, port.frames.size());
        assertEquals(1, port.verifies);
        assertEquals(-4, port.end().input, 0);
        assertEquals(3, port.end().gain[1], 0);
        for (Frame frame : port.frames) for (float gain : frame.gain) assertTrue(gain + frame.input <= .001f);
        ui.tap("Adjust 63 Hz"); type("13");
        assertTrue(ShadowAlertDialog.getLatestAlertDialog().isShowing());
        type("12"); effect();
        assertEquals(-13, port.end().input, 0);
        assertEquals(12, port.end().gain[1], 0);
        ui.tap("Auto headroom"); effect();
        assertEquals(0, port.end().input, 0);
        assertNotNull(find(ui.root(), "Clipping risk · +12 dB above unity"));
        ui.tap("Adjust Preamp"); type("-19"); effect();
        assertEquals(-19, port.end().input, 0);
        ui.tap("Back"); ui.tap("Bypass equalizer"); effect();
        assertTrue(port.closed);
        assertEquals(0, port.end().input, 0);
        for (float gain : port.end().gain) assertEquals(0, gain, 0);
        assertEquals(State.BYPASS, sound.state);
        assertTrue(ui.app.player.playing);
        assertEquals(uid, ui.app.player.occurrence());
        ToneBook restored = ToneBook.read(ui.app.settings.getString(SoundEngine.KEY, null));
        assertFalse(restored.enabled);
        assertEquals(12, restored.active(DEFAULT).shape.value(1));
        assertEquals(-19, restored.active(DEFAULT).shape.preamp);
        assertEquals(0, ui.app.library.history.count());
    }
    @Test @Config(qualifiers = "w393dp-h852dp-port-night-mdpi")
    public void presetLifecycleAndRouteFallbackPersistWithoutPlayerOrSessionControl() throws Exception {
        open();
        ui.tap("Settings"); ui.tap("Equalizer");
        ui.tap("Air"); ui.tap("Enable");
        assertEquals(State.WAITING, sound.state);
        ui.tap("Output profile"); ui.choose("USB");
        ui.tap("Adjust 250 Hz"); type("6");
        ui.tap("Presets"); ui.choose("Save as new preset"); type("Flat");
        assertTrue(ShadowAlertDialog.getLatestAlertDialog().isShowing());
        type("Evening");
        ui.shot("28-equalizer-dark");
        scrollToBottom(find(ui.root(), "Equalizer 16 kHz"));
        ui.shot("31-equalizer-bands");
        ui.tap("Presets"); ui.choose("Rename preset"); type("Lantern");
        ui.tap("Presets"); ui.choose("Duplicate preset"); type("Lantern 2");
        ui.tap("Adjust 250 Hz"); type("-6");
        ui.tap("Presets"); ui.choose("Revert edits");
        assertEquals(6, sound.slot().shape.value(3));
        ui.tap("Adjust 250 Hz"); type("4");
        ui.tap("Presets"); ui.choose("Update preset");
        assertFalse(sound.book.edited(sound.slot()));
        ui.tap("Presets"); ui.choose("Delete preset"); ui.confirmDialog();
        assertEquals(4, sound.slot().shape.value(3));
        ui.tap("Presets"); ui.choose("Choose saved preset"); ui.choose("Lantern");
        ui.tap("Output profile"); ui.choose("Automatic");
        assertEquals("Air", sound.slot().selection);
        assertEquals("Lantern", sound.book.active(USB).selection);
        ui.tap("Presets"); ui.choose("Reset to Flat");
        activity.recreate(); ui.activity = activity.get(); ui.settle();
        assertNotNull(find(ui.root(), "Auto headroom"));
        ToneBook restored = ToneBook.read(ui.app.settings.getString(SoundEngine.KEY, null));
        assertEquals("Flat", restored.active(DEFAULT).selection);
        assertEquals(6, restored.active(USB).shape.value(3));
        assertTrue(restored.enabled);
        assertTrue(ports.isEmpty());
        ui.tap("Back"); assertNotNull(find(ui.root(), "Connected Services"));
    }
    @Test @Config(qualifiers = "w320dp-h640dp-port-mdpi")
    public void largeTypeContrastKeyboardAndResetKeepEveryBandReachable() throws Exception {
        RuntimeEnvironment.setFontScale(1.6f);
        open();
        ui.tap("Settings"); ui.tap("Reduce motion"); ui.tap("Increase contrast"); ui.tap("Equalizer");
        ui.tap("Vocal");
        ui.shot("29-equalizer-large");
        assertTrue(ui.activity.largeText && ui.activity.theme.solid && !ui.activity.theme.motion);
        int minimumHitHeight = Integer.MAX_VALUE;
        for (int i = PREAMP; i < HZ.length; i++) {
            SeekBar slider = (SeekBar)find(ui.root(), "Equalizer " + label(i));
            assertTrue("Hit target for " + label(i) + " was " + slider.getWidth() + " by " + slider.getHeight(),
                    slider.getHeight() >= 48 && slider.getWidth() >= 100);
            assertEquals(i == PREAMP ? -24 : -12, slider.getMin());
            assertEquals(i == PREAMP ? 0 : 12, slider.getMax());
            assertTrue(slider.getStateDescription().toString().contains("Bypassed"));
            int valueHeight = find(ui.root(), "Adjust " + label(i)).getHeight();
            assertTrue(valueHeight >= 48);
            minimumHitHeight = Math.min(minimumHitHeight, Math.min(valueHeight, slider.getHeight()));
        }
        SeekBar target = (SeekBar)find(ui.root(), "Equalizer 1 kHz");
        target.requestFocusFromTouch();
        assertTrue(target.onKeyDown(KeyEvent.KEYCODE_DPAD_RIGHT, new KeyEvent(KeyEvent.ACTION_DOWN, KeyEvent.KEYCODE_DPAD_RIGHT)));
        assertEquals(3, sound.slot().shape.value(5));
        assertSame(target, find(ui.root(), "Equalizer 1 kHz"));
        assertTrue(target.isFocused());
        ui.tap("Adjust 1 kHz");
        ShadowAlertDialog.getLatestAlertDialog().getButton(AlertDialog.BUTTON_NEUTRAL).performClick();
        ui.settle();
        assertEquals(0, sound.slot().shape.value(5));
        write("equalizer-controls.json", new org.json.JSONObject()
                .put("configuredBands", HZ.length).put("preamp", true)
                .put("fontScale", (double)ui.activity.getResources().getConfiguration().fontScale)
                .put("minimumHitHeightPx", minimumHitHeight).put("densityDpi", ui.activity.getResources().getDisplayMetrics().densityDpi)
                .put("highContrast", ui.activity.theme.high).put("reducedMotion", !ui.activity.theme.motion)
                .put("keyboardGainStepDb", target.getKeyProgressIncrement()));
    }
    @Test public void localPickerCarriesSourceRateAndPreservesTheOriginalBytesAcrossProcessing() throws Exception {
        open();
        ui.tap("Settings"); ui.tap("Equalizer"); ui.tap("Adjust 16 kHz"); type("12");
        ui.tap("Enable"); ui.tap("Back"); ui.tap("Return to device library"); ui.settle();
        byte[] source = StudyTone.render(Library.read(true, DiscoveryTest.study(), null).tracks.get("t03"));
        // The same generated calibration samples at half rate. Playback duration doubles.
        java.nio.ByteBuffer.wrap(source).order(java.nio.ByteOrder.LITTLE_ENDIAN).putInt(24, 22050).putInt(28, 44100);
        ShadowMediaPlayer.setMediaInfoProvider(ds -> new ShadowMediaPlayer.MediaInfo(24000, 10));
        android.net.Uri uri = android.net.Uri.parse("content://dev.revamped.synthetic/low-rate");
        shadowOf(ui.app.getContentResolver()).registerInputStreamSupplier(uri, () -> {
            java.io.File[] parts = ui.app.vault.imports.listFiles(file -> file.getName().endsWith(".partial"));
            assertNotNull(parts); assertEquals(1, parts.length);
            String staged = parts[0].getAbsolutePath();
            ShadowMediaExtractor.addTrack(org.robolectric.shadows.util.DataSource.toDataSource(staged),
                    MediaFormat.createAudioFormat("audio/raw", 22050, 1), source);
            ShadowMediaMetadataRetriever.addMetadata(staged, MediaMetadataRetriever.METADATA_KEY_DURATION, "24000");
            ShadowMediaMetadataRetriever.addMetadata(staged, MediaMetadataRetriever.METADATA_KEY_TITLE, "Calibration tone");
            ShadowMediaMetadataRetriever.addMetadata(staged, MediaMetadataRetriever.METADATA_KEY_ARTIST, "Synthetic lab");
            return new java.io.ByteArrayInputStream(source);
        });
        ui.pick(uri);
        assertEquals(1, ui.app.library.tracks.size());
        ui.tap("Play album"); ui.ready(); effect();
        ui.tap("Now Playing, Calibration tone, Synthetic lab"); ui.tap("Equalizer");
        assertEquals(22050, sound.rate);
        assertEquals(1, ports.size());
        assertEquals(0, ports.get(0).end().gain[9], 0);
        assertEquals(0, ports.get(0).end().input, 0);
        assertTrue(find(ui.root(), "Equalizer 8 kHz").isEnabled());
        assertFalse(find(ui.root(), "Equalizer 16 kHz").isEnabled());
        assertFalse(find(ui.root(), "Adjust 16 kHz").isEnabled());
        assertEquals(12, sound.slot().shape.value(9));
        Track track = ui.app.library.current();
        assertEquals(22050, ui.app.vault.load(false).tracks.get(track.id).sourceRate);
        assertArrayEquals(source, java.nio.file.Files.readAllBytes(ui.app.vault.playback(track, null).toPath()));
        write("equalizer-rate.json", new org.json.JSONObject()
                .put("sourceHz", sound.rate).put("selectedTopGainDb", sound.slot().shape.value(9))
                .put("requestedTopGainDb", (double)ports.get(0).end().gain[9])
                .put("requestedInputGainDb", (double)ports.get(0).end().input)
                .put("storedBytesEqual", java.util.Arrays.equals(source,
                        java.nio.file.Files.readAllBytes(ui.app.vault.playback(track, null).toPath()))));
        ui.tap("Bypass"); effect();
        ui.shot("32-synthetic-rate-header");
        scrollToBottom(find(ui.root(), "Equalizer 16 kHz"));
        ui.shot("33-synthetic-rate-limit");
    }
    @Test public void unsupportedAndLostControlNeverClaimAnActiveEffectOrStopPlayback() throws Exception {
        open(); play();
        deny = true;
        ui.tap("Enable equalizer"); effect();
        assertEquals(State.UNAVAILABLE, sound.state);
        assertTrue(ui.app.player.playing && ports.isEmpty());
        ui.tap("Equalizer"); ui.shot("30-equalizer-unavailable");
        ui.tap("Bypass"); deny = false; ui.tap("Enable"); effect();
        assertEquals(State.ACTIVE, sound.state);
        TestPort first = ports.get(0);
        first.lost.run(); effect();
        assertEquals(State.UNAVAILABLE, sound.state);
        assertTrue(first.closed);
        ui.tap("Bypass"); ui.tap("Enable"); effect();
        first.lost.run(); effect();
        assertEquals(State.ACTIVE, sound.state);
        TestPort second = ports.get(1);
        second.reject = true;
        ui.tap("Warm"); effect();
        assertTrue(second.closed);
        assertEquals(State.UNAVAILABLE, sound.state);
        assertTrue(ui.app.player.playing && sound.book.enabled);
    }
    @Test public void routeChangesRetireThePreviousEffectAndPrivateRouteLossStopsBeforeSpeakerResume() throws Exception {
        open(); play();
        ui.tap("Equalizer"); ui.tap("Output profile"); ui.choose("Wired"); ui.tap("Vocal");
        ui.tap("Output profile"); ui.choose("Automatic"); ui.tap("Enable"); effect();
        assertEquals("Flat", sound.slot().selection);
        sound.changeRoute(WIRED, 7); effect();
        assertTrue(ports.get(0).closed);
        assertEquals("Vocal", sound.slot().selection);
        assertEquals(2, ports.get(1).end().gain[6], 0);
        sound.changeRoute(DEFAULT, 0); effect();
        assertEquals("Flat", sound.slot().selection);
        sound.changeRoute(BUILTIN, 2); effect();
        assertFalse(ui.app.player.wanted);
        assertFalse(ui.app.player.linkedNext());
        assertEquals(State.WAITING, sound.state);
        assertTrue(ports.stream().allMatch(port -> port.closed));
        assertTrue(sound.book.enabled);
        assertEquals(0, ui.app.library.queue.index);
    }
    @Test public void repeatedEditsAndLinkedBoundaryShareOneEffectStaleResultsCannotReattachAfterPause() throws Exception {
        open(); play();
        ui.tap("Equalizer"); ui.tap("Enable");
        for (String preset : List.of("Warm", "Vocal", "Air", "Flat", "Warm")) ui.tap(preset);
        effect();
        assertEquals(1, ports.size());
        TestPort port = ports.get(0);
        assertTrue(ui.app.player.linkedNext());
        ShadowMediaPlayer linked = shadowOf(created.get(1));
        linked.setState(ShadowMediaPlayer.State.STARTED);
        linked.doStart();
        linked.invokeInfoListener(MediaPlayer.MEDIA_INFO_STARTED_AS_NEXT, 0);
        effect();
        assertEquals(1, ui.app.library.queue.index);
        assertEquals(1, ports.size());
        assertFalse(port.closed);
        assertEquals(3, port.end().gain[1], 0);
        ui.tap("Vocal"); ui.tap("Pause"); effect();
        assertTrue(port.closed);
        assertFalse(ui.app.player.wanted);
        assertEquals(State.WAITING, sound.state);
    }
}
