package dev.revamped;

import android.media.*;
import java.util.*;
import java.util.concurrent.*;
import java.util.concurrent.locks.LockSupport;
import static dev.revamped.ToneBook.*;

/** Main thread owns preferences and route. One private worker serializes effect operations.
 * Only an active app player can supply a positive session. Never attach to the global mixer. */
final class SoundEngine {
    enum State { BYPASS, WAITING, APPLYING, ACTIVE, UNAVAILABLE }
    interface Backend { Port open(int session, Runnable lost); }
    interface Port {
        // Throws if unavailable. Only the last step needs a full round-trip verification.
        void apply(Frame target, boolean verify);
        void close();
    }
    static final class Frame {
        final float input;
        final float[] gain = new float[HZ.length];
        Frame(Shape shape, int rate) {
            input = shape.input(rate);
            for (int i = 0; i < gain.length; i++) gain[i] = available(i, rate) ? shape.value(i) : 0;
        }
        Frame(Frame start, Frame end, float fraction) {
            input = start.input + (end.input - start.input) * fraction;
            for (int i = 0; i < gain.length; i++) gain[i] = start.gain[i] + (end.gain[i] - start.gain[i]) * fraction;
        }
        boolean same(Frame other) {
            return other != null && input == other.input && Arrays.equals(gain, other.gain);
        }
    }
    private static final Frame ZERO = new Frame(NEUTRAL, 0);
    static final String KEY = "tone-v1";
    private final RevAMPed app;
    final ToneBook book;
    final Set<Runnable> listeners = new LinkedHashSet<>();
    private final ScheduledThreadPoolExecutor worker = new ScheduledThreadPoolExecutor(1);
    private final AudioRouting.OnRoutingChangedListener changes = this::routing;
    private MediaPlayer bound;
    Output output = Output.DEFAULT;
    private int session, device;
    int rate;
    private boolean privateRoute;
    State state;
    Backend backend = AndroidToneEffect::new;
    private volatile long revision;
    private long routeEpoch;
    private Future<?> job;
    private Frame target;
    // Only accessed by the worker, except for the opaque ownership ticket.
    private Port effect;
    private int attached;
    private volatile Object ticket;
    private Frame last = ZERO;

    SoundEngine(RevAMPed app) {
        this.app = app;
        worker.setRemoveOnCancelPolicy(true);
        worker.setKeepAliveTime(15, TimeUnit.SECONDS);
        worker.allowCoreThreadTimeOut(true);
        String saved;
        try { saved = app.settings.getString(KEY, null); } catch (ClassCastException invalid) { saved = null; }
        book = ToneBook.read(saved);
        state = book.enabled ? State.WAITING : State.BYPASS;
    }
    Slot slot() { return book.active(output); }
    String status() {
        switch (state) {
            case ACTIVE: return "On · Android confirmed settings";
            case WAITING: return "Enabled · ready on play";
            case APPLYING: return book.enabled ? "Applying to this session…" : "Bypassing…";
            case UNAVAILABLE: return "Unavailable · settings unconfirmed";
            default: return "Bypassed";
        }
    }
    String summary() {
        return status() + " · " + slot().selection + (book.edited(slot()) ? " (edited)" : "");
    }
    String processing() {
        String shape = "Equalizer · " + summary();
        if (bound == null) return shape;
        return shape + (book.enabled ? "\nRequested input gain · " + db(slot().shape.input(rate)) : "");
    }
    String outputDescription() {
        return bound == null ? "No active playback" :
                output == Output.DEFAULT ? "Output category unknown" : output.title;
    }
    void toggle() { book.enabled = !book.enabled; changed(); }
    void changed() {
        app.settings.edit().putString(KEY, book.encode()).apply();
        request(false);
    }
    private void publish(State value) {
        state = value;
        for (Runnable listener : new ArrayList<>(listeners)) listener.run();
    }
    static Output category(int type) {
        switch (type) {
            case AudioDeviceInfo.TYPE_BUILTIN_SPEAKER:
            case AudioDeviceInfo.TYPE_BUILTIN_SPEAKER_SAFE:
            case AudioDeviceInfo.TYPE_BUILTIN_EARPIECE: return Output.BUILTIN;
            case AudioDeviceInfo.TYPE_WIRED_HEADSET:
            case AudioDeviceInfo.TYPE_WIRED_HEADPHONES: return Output.WIRED;
            case AudioDeviceInfo.TYPE_USB_DEVICE:
            case AudioDeviceInfo.TYPE_USB_ACCESSORY:
            case AudioDeviceInfo.TYPE_USB_HEADSET: return Output.USB;
            case AudioDeviceInfo.TYPE_BLUETOOTH_A2DP:
            case AudioDeviceInfo.TYPE_BLUETOOTH_SCO:
            case AudioDeviceInfo.TYPE_BLE_HEADSET:
            case AudioDeviceInfo.TYPE_BLE_SPEAKER:
            case AudioDeviceInfo.TYPE_HEARING_AID: return Output.WIRELESS;
            default: return Output.DEFAULT;
        }
    }
    private static int sourceRate(MediaPlayer player, Track item) {
        if (item.sourceRate > 0) return item.sourceRate;
        try {
            int index = player.getSelectedTrack(MediaPlayer.TrackInfo.MEDIA_TRACK_TYPE_AUDIO);
            MediaPlayer.TrackInfo[] tracks = player.getTrackInfo();
            if (index >= 0 && index < tracks.length) {
                MediaPlayer.TrackInfo info = tracks[index];
                if (info.getTrackType() != MediaPlayer.TrackInfo.MEDIA_TRACK_TYPE_AUDIO) return 0;
                MediaFormat format = info.getFormat();
                if (format == null || !format.containsKey(MediaFormat.KEY_SAMPLE_RATE)) return 0;
                int result = format.getInteger(MediaFormat.KEY_SAMPLE_RATE);
                if (result >= 8000 && result <= 768000) return result;
            }
        } catch (RuntimeException | LinkageError unknown) { }
        return 0;
    }
    private void detach() {
        if (bound != null) {
            try { bound.removeOnRoutingChangedListener(changes); } catch (RuntimeException | LinkageError ignored) { }
            bound = null;
        }
    }
    private AudioDeviceInfo routed() {
        try { return bound.getRoutedDevice(); } catch (RuntimeException | LinkageError unknown) { return null; }
    }
    boolean bind(MediaPlayer player, Track item) {
        detach();
        bound = player;
        int previous = session;
        try { session = player.getAudioSessionId(); } catch (RuntimeException | LinkageError unknown) { session = 0; }
        rate = sourceRate(player, item);
        try { player.addOnRoutingChangedListener(changes, app.main); } catch (RuntimeException | LinkageError ignored) { }
        AudioDeviceInfo active = routed();
        int id = active == null ? 0 : active.getId();
        Output route = active == null ? Output.DEFAULT : category(active.getType());
        if (privateRoute && route == Output.BUILTIN) return false;
        boolean changed = previous != session || device != id || route != output;
        remember(route, id);
        request(changed);
        return true;
    }
    private void remember(Output route, int id) {
        device = id;
        output = route;
        if (route != Output.DEFAULT) privateRoute = route != Output.BUILTIN;
    }
    private void routing(AudioRouting source) {
        if (source != bound || bound == null) return;
        AudioDeviceInfo active = routed();
        changeRoute(active == null ? Output.DEFAULT : category(active.getType()), active == null ? 0 : active.getId());
    }
    void changeRoute(Output route, int id) {
        if (bound == null || (device == id && route == output)) return;
        if (privateRoute && route == Output.BUILTIN) {
            app.player.pause();
            return;
        }
        remember(route, id);
        request(true);
        app.player.routeChanged();
    }
    void unbind() {
        if (bound == null) return;
        detach();
        output = Output.DEFAULT;
        privateRoute = false;
        rate = device = session = 0;
        request(true);
    }
    private void request(boolean reset) {
        int id = session;
        boolean active = bound != null && book.enabled && id > 0;
        State fallback = !book.enabled ? State.BYPASS : bound == null ? State.WAITING : State.UNAVAILABLE;
        Frame desired = active ? new Frame(slot().shape, rate) : null;
        if (active && !reset && desired.same(target) && state != State.UNAVAILABLE) {
            publish(state);
            return;
        }
        target = desired;
        if (reset) routeEpoch++;
        long epoch = routeEpoch;
        if (!active && job == null) { publish(fallback); return; }
        long generation = ++revision;
        if (job != null) job.cancel(false);
        publish(active || fallback == State.BYPASS && bound != null ? State.APPLYING : fallback);
        Backend provider = backend;
        job = worker.submit(() -> {
            if (generation != revision) return;
            try {
                if (id != attached || id <= 0 || reset) release();
                if (!active) {
                    if (effect != null) ramp(generation, ZERO);
                    if (generation == revision) release();
                    finish(generation, fallback);
                    return;
                }
                if (effect == null) {
                    Object owner = new Object();
                    ticket = owner;
                    effect = provider.open(id, () -> app.main.post(() -> {
                        if (epoch == routeEpoch) lost(owner);
                    }));
                    attached = id;
                }
                ramp(generation, desired);
                finish(generation, State.ACTIVE);
            } catch (RuntimeException | LinkageError rejected) {
                release();
                finish(generation, active ? State.UNAVAILABLE : fallback);
            }
        });
    }
    private void finish(long generation, State result) {
        app.main.post(() -> {
            if (generation != revision) return;
            if (result != State.ACTIVE) job = null;
            publish(result);
        });
    }
    private void lost(Object owner) {
        if (ticket != owner || !book.enabled || bound == null) return;
        long generation = ++revision;
        target = null;
        if (job != null) job.cancel(false);
        job = worker.submit(() -> {
            if (owner == ticket) release();
            finish(generation, State.UNAVAILABLE);
        });
        publish(State.UNAVAILABLE);
    }
    private void release() {
        ticket = null;
        if (effect != null) {
            try { effect.close(); } catch (RuntimeException | LinkageError ignored) { }
        }
        effect = null;
        attached = 0;
        last = ZERO;
    }
    private void ramp(long generation, Frame desired) {
        Frame initial = last;
        int steps = initial.same(desired) ? 1 : 6;
        for (int i = 1; i <= steps; i++) {
            if (generation != revision) return;
            Frame value = i == steps ? desired : new Frame(initial, desired, (float)i / steps);
            effect.apply(value, i == steps);
            last = value;
            if (i < steps) LockSupport.parkNanos(TimeUnit.MILLISECONDS.toNanos(16));
        }
    }
    Future<?> pending() { return job; }
}
