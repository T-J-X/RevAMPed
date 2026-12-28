package dev.revamped;

import android.app.AlertDialog;
import android.content.DialogInterface;
import android.graphics.*;
import android.text.InputFilter;
import android.text.InputType;
import android.view.*;
import android.widget.*;

import java.io.IOException;
import java.lang.ref.WeakReference;
import java.net.URI;
import java.util.*;
import java.util.concurrent.ExecutorService;
import java.util.concurrent.Executors;
import java.util.function.BooleanSupplier;
import java.util.function.Consumer;
import static dev.revamped.PlexWire.*;

/** Main-thread state machine. The only entry is Settings → Connected Services. */
final class PlexConnection implements ConnectedServices {
    interface Browser { void open(MainActivity owner, URI page) throws Problem; }
    private interface Work<T> { T run() throws Problem; }
    private enum Screen { IDLE, WORKING, BROWSER, PROFILE, SERVER, SECTION, ACTIVE, ERROR, CLEARING }
    private final RevAMPed app;
    private final PlexWire wire;
    private final PlexDevice device;
    private final Browser browser;
    final ExecutorService jobs = Executors.newSingleThreadExecutor();
    private final boolean supported;
    private Screen screen = Screen.IDLE;
    private Problem issue;
    private String operation;
    private Gate flow;
    private Runnable poll;
    private char[] pendingPIN;
    private PlexHome home;
    private PlexServer.Directory resources;
    private PlexServer server;
    private List<PlexServer.Section> sections;
    private volatile PlexCatalog active;
    private volatile Gate art, playback;
    private boolean returnFocus;
    private long session;

    PlexConnection(RevAMPed app, PlexWire wire, PlexDevice device, Browser browser, boolean supported) {
        this.app = app; this.wire = wire; this.device = device; this.browser = browser; this.supported = supported;
    }
    private boolean in(Gate gate) { return gate != null && flow == gate && gate.open(); }
    private <T> void work(Gate gate, String label, Work<T> task, Consumer<T> done) {
        if (!in(gate)) return;
        if (label != null) { screen = Screen.WORKING; operation = label; app.publish(); }
        jobs.execute(() -> {
            try {
                gate.check(Stage.REGISTER);
                T response = task.run();
                app.main.post(() -> { if (in(gate)) done.accept(response); });
            } catch (Problem fail) {
                app.main.post(() -> {
                    if (in(gate)) fail(fail);
                    else if (screen == Screen.IDLE && flow == null) app.publish();
                });
            } catch (RuntimeException invalid) {
                app.main.post(() -> { if (in(gate)) fail(new Problem(Stage.REGISTER, Kind.INVALID)); });
            }
        });
    }
    private void begin(MainActivity owner, boolean saved) {
        if (!supported || (screen != Screen.IDLE && screen != Screen.ERROR) || saved != device.store.saved()) return;
        retire();
        Gate gate = flow = new Gate();
        if (saved) {
            work(gate, "Checking your account…", () -> device.restore(gate), verified -> profiles(gate, verified));
            return;
        }
        WeakReference<MainActivity> host = new WeakReference<>(owner);
        work(gate, "Preparing a secure sign-in…", () -> device.begin(gate), challenge -> {
            MainActivity activity = host.get();
            if (activity == null || activity.isDestroyed() || activity.isFinishing() || !activity.hasWindowFocus()) {
                fail(new Problem(Stage.REGISTER, Kind.CANCELLED)); return;
            }
            try { browser.open(activity, challenge.hostedPage()); }
            catch (Problem problem) { fail(problem); return; }
            screen = Screen.BROWSER;
            app.publish();
            nextPoll(gate, challenge);
        });
    }
    private void nextPoll(Gate gate, PlexDevice.Challenge challenge) {
        if (!in(gate)) return;
        poll = () -> work(gate, null, () -> device.poll(gate, challenge), verified -> {
            if (verified == null) nextPoll(gate, challenge);
            else { poll = null; profiles(gate, verified); }
        });
        app.main.postDelayed(poll, 2500);
    }
    private void profiles(Gate gate, PlexDevice.Device verified) {
        work(gate, "Opening Plex Home…", () -> PlexHome.directory(wire, gate, verified), result -> {
            home = result;
            screen = Screen.PROFILE;
            app.publish();
        });
    }
    private void switchProfile(PlexHome.Member member, char[] pin) {
        PlexHome directory = home;
        Gate gate = flow;
        if (screen != Screen.PROFILE || !in(gate) || directory == null || !directory.members.contains(member)) {
            if (pin != null) Arrays.fill(pin, '\0');
            return;
        }
        home = null;
        pendingPIN = pin;
        work(gate, "Verifying the selected profile…", () -> {
            PlexHome.Profile selected = directory.select(wire, gate, member, pin);
            return PlexServer.discover(wire, gate, selected);
        }, result -> {
            pendingPIN = null;
            resources = result;
            screen = Screen.SERVER;
            app.publish();
        });
    }
    private void chooseServer(PlexServer.Server selection) {
        Gate gate = flow;
        PlexServer.Directory available = resources;
        if (available == null || screen != Screen.SERVER || !available.entries.contains(selection)) return;
        work(gate, "Checking the server’s identity…", () -> available.choose(gate, selection), verified -> {
            server = verified;
            resources = null;
            work(gate, "Finding music libraries…", () -> verified.music(gate), result -> {
                sections = result; screen = Screen.SECTION; app.publish();
            });
        });
    }
    private void chooseSection(PlexServer.Section selection) {
        Gate gate = flow;
        PlexServer verified = server;
        if (verified == null || screen != Screen.SECTION || sections == null || !sections.contains(selection)) return;
        work(gate, "Reading this music library…", () -> PlexCatalog.open(verified, selection, gate), result -> {
            sections = null;
            synchronized (this) {
                art = new Gate();
                active = result;
            }
            screen = Screen.ACTIVE;
            app.present(result.library, () -> in(gate) && active == result && art != null && art.open(),
                    () -> fail(new Problem(Stage.CATALOG, Kind.STORAGE)));
        });
    }
    private void retire() {
        session++;
        if (poll != null) app.main.removeCallbacks(poll);
        poll = null;
        if (flow != null) flow.retire();
        if (pendingPIN != null) Arrays.fill(pendingPIN, '\0');
        pendingPIN = null;
        flow = null;
        home = null; resources = null; server = null; sections = null;
        synchronized (this) {
            retirePlayback();
            if (art != null) art.retire();
            art = null;
            active = null;
        }
        issue = null;
        screen = Screen.IDLE;
    }
    private void fail(Problem problem) {
        boolean listening = active != null && app.library != null && app.library.connected;
        retire();
        screen = Screen.ERROR;
        issue = problem;
        app.returnToDevice();
        if (listening) Toast.makeText(app, "Access paused. Check Connected Services.", Toast.LENGTH_SHORT).show();
        app.publish();
    }
    private void abandon() {
        retire();
        returnFocus = true;
        app.returnToDevice();
        app.publish();
    }
    @Override public void leaveSettings() {
        if (screen != Screen.ACTIVE && screen != Screen.CLEARING && screen != Screen.ERROR) retire();
    }
    private void disconnect() {
        retire();
        screen = Screen.CLEARING;
        app.returnToDevice();
        app.publish();
        jobs.execute(() -> {
            try {
                device.store.clear();
                wire.reset();
                app.main.post(() -> {
                    screen = Screen.IDLE;
                    returnFocus = true;
                    app.publish();
                });
            } catch (Problem unavailable) { app.main.post(() -> fail(unavailable)); }
        });
    }
    private void protectedPrompt(MainActivity owner, PlexHome.Member person) {
        if (screen != Screen.PROFILE || home == null || !home.members.contains(person)) return;
        EditText secret = new EditText(owner.builder().getContext());
        secret.setInputType(InputType.TYPE_CLASS_NUMBER | InputType.TYPE_NUMBER_VARIATION_PASSWORD);
        secret.setHint("Four-digit PIN");
        secret.setSingleLine(true);
        secret.setSaveEnabled(false);
        secret.setImportantForAutofill(View.IMPORTANT_FOR_AUTOFILL_NO_EXCLUDE_DESCENDANTS);
        secret.setImportantForContentCapture(View.IMPORTANT_FOR_CONTENT_CAPTURE_NO_EXCLUDE_DESCENDANTS);
        secret.setImeOptions(android.view.inputmethod.EditorInfo.IME_FLAG_NO_PERSONALIZED_LEARNING |
                android.view.inputmethod.EditorInfo.IME_ACTION_DONE);
        secret.setFilters(new InputFilter[]{new InputFilter.LengthFilter(4)});
        AlertDialog prompt = owner.show(owner.builder().setTitle("Unlock " + person.title)
                .setView(secret).setPositiveButton("Continue", null).setNegativeButton("Cancel", null));
        prompt.getWindow().addFlags(WindowManager.LayoutParams.FLAG_SECURE);
        prompt.setOnDismissListener(ignored -> secret.getText().clear());
        prompt.getButton(DialogInterface.BUTTON_POSITIVE).setOnClickListener(view -> {
            if (!owner.liveDialog(prompt, view)) return;
            if (secret.length() != 4) { secret.setError("Enter four digits"); return; }
            char[] code = new char[4];
            secret.getText().getChars(0, 4, code, 0);
            secret.getText().clear();
            if (owner.consumeDialog(prompt, view)) switchProfile(person, code);
            else Arrays.fill(code, '\0');
        });
        secret.requestFocus();
    }

    @Override public void render(MainActivity owner, LinearLayout page) {
        boolean saved = device.store.saved();
        long renderedSession = session;
        Screen renderedScreen = screen;
        BooleanSupplier valid = () -> session == renderedSession && screen == renderedScreen;
        String state;
        switch (screen) {
            case WORKING: state = operation; break;
            case BROWSER: state = "Connecting"; break;
            case PROFILE: state = "Choose profile"; break;
            case SERVER: state = "Choose server"; break;
            case SECTION: state = "Choose music library"; break;
            case ACTIVE: state = "Connected"; break;
            case ERROR: state = "Connection paused"; break;
            case CLEARING: state = "Removing access…"; break;
            default: state = saved ? "Profile locked" : "Disconnected";
        }
        TextView status = owner.text(state, 17, 650, owner.theme.text);
        status.setAccessibilityLiveRegion(View.ACCESSIBILITY_LIVE_REGION_POLITE);
        owner.span(page, status);
        owner.gap(page, 10);
        switch (screen) {
            case IDLE:
            case ERROR:
                owner.span(page, owner.detail(!supported ? "Secure Plex sign-in requires Android 13 or later." :
                        issue != null ? message(issue) : saved ?
                        "Choose Reconnect to verify your account and select a profile. Your device library remains available." :
                        "Sign in through your browser, then choose your Home profile and music library here."));
                if (supported) {
                    owner.gap(page, 20);
                    TextView connect = owner.action(saved ? "Reconnect" : "Connect Plex", null, true,
                            () -> { if (valid.getAsBoolean()) begin(owner, saved); });
                    owner.span(page, connect);
                    if (returnFocus) {
                        returnFocus = false;
                        connect.post(connect::requestFocusFromTouch);
                    }
                }
                break;
            case BROWSER:
                owner.span(page, owner.detail("Finish authorizing RevAMPed in your browser, then return here."));
                break;
            case PROFILE:
                for (PlexHome.Member member : home.members) {
                    owner.gap(page, 8);
                    owner.span(page, owner.selection(member.title, member.protectedProfile ? "PIN required" : "Choose profile",
                            () -> { if (member.protectedProfile) protectedPrompt(owner, member); else switchProfile(member, null); }));
                }
                break;
            case SERVER:
                for (PlexServer.Server selection : resources.entries) {
                    owner.gap(page, 8);
                    owner.span(page, owner.selection(selection.label, "Verify secure connection", () -> chooseServer(selection)));
                }
                break;
            case SECTION:
                owner.span(page, owner.detail("Play online in this session. Playlists and favourites here stay separate from your device library and reset when you leave."));
                for (PlexServer.Section section : sections) {
                    owner.gap(page, 8);
                    owner.span(page, owner.selection(section.title, "Open music library", () -> chooseSection(section)));
                }
                break;
            case ACTIVE:
                owner.span(page, owner.detail(server.profile.name + " · " + server.label));
                owner.span(page, owner.detail(active.sectionName + " · " + active.library.tracks.size() +
                        (active.library.tracks.size() == 1 ? " track" : " tracks") +
                        (active.unsupported > 0 ? " · " + active.unsupported + " unavailable" : "")));
                owner.gap(page, 10);
                owner.span(page, owner.detail("Online playback only. This session’s changes clear when you return to your device library."));
                owner.span(page, owner.option("Return to device library", "Stop playback and lock this profile.",
                        () -> { if (valid.getAsBoolean()) abandon(); }));
                owner.span(page, owner.option("Choose another profile", "Stop playback and verify again.", () -> {
                    if (!valid.getAsBoolean()) return;
                    abandon();
                    begin(owner, true);
                }));
                break;
            case CLEARING:
                return;
        }
        if (screen == Screen.WORKING || screen == Screen.BROWSER || screen == Screen.PROFILE ||
                screen == Screen.SERVER || screen == Screen.SECTION) {
            owner.gap(page, 16);
            TextView cancel = owner.action("Cancel", null, false, () -> { if (valid.getAsBoolean()) abandon(); });
            cancel.setBackgroundColor(Color.TRANSPARENT);
            cancel.setElevation(0);
            owner.span(page, cancel);
        } else if (saved) {
            owner.span(page, owner.option("Disconnect Plex", "Remove this device’s saved access.", () ->
                    owner.confirm("Disconnect Plex?", "This clears saved access and stops any connected session. Device imports stay here.",
                            "Disconnect", () -> { if (valid.getAsBoolean()) disconnect(); })));
        }
    }
    static String message(Problem problem) {
        if (problem.kind == Kind.CANCELLED) return "Sign-in stopped. Open Connected Services to try again.";
        if (problem.kind == Kind.GRANT_LOST) return "The selected server is no longer available to this profile. Reconnect to choose another.";
        if (problem.kind == Kind.EXPIRED) return "Authorization expired. Start again when you’re ready.";
        if (problem.kind == Kind.LIMITED) return "Too many requests. Wait before trying again.";
        if (problem.kind == Kind.NETWORK) return "Couldn’t reach the service. Check your connection and the server.";
        if (problem.kind == Kind.UNSAFE) return "A secure connection couldn’t be verified. Check the server settings.";
        if (problem.kind == Kind.NO_BROWSER) return "Choose a default browser, then try again.";
        if (problem.kind == Kind.STORAGE) return "Couldn’t verify protected storage. Check device access and free space.";
        if (problem.stage == Stage.SWITCH) return "Plex didn’t accept the profile switch. The profile stays locked.";
        if (problem.stage == Stage.VERIFY) return "Plex couldn’t verify the selected person. The profile stays locked.";
        if (problem.stage == Stage.DIRECTORY) return "Plex Home is unavailable. No profile has been opened.";
        if (problem.stage == Stage.IDENTITY) return "The selected server’s identity couldn’t be verified.";
        if (problem.kind == Kind.EMPTY) return problem.stage == Stage.CATALOG ? "This library is empty." :
                problem.stage == Stage.SECTIONS ? "This server has no accessible music libraries." :
                "Plex returned no secure servers for this profile.";
        if (problem.kind == Kind.UNSUPPORTED) return problem.stage == Stage.REGISTER ?
                "This device can’t provide secure Plex signing." : "This library’s size or media format isn’t supported yet.";
        if (problem.stage == Stage.OWNER || problem.stage == Stage.REFRESH || problem.stage == Stage.NONCE) {
            return "Couldn’t verify your account. Disconnect and sign in again if access was revoked.";
        }
        if (problem.stage == Stage.RESOURCES) return "Verify your Plex Home profile again to view its servers.";
        if (problem.kind == Kind.DENIED || problem.kind == Kind.FORBIDDEN) return "The server denied access to this library.";
        return "The response couldn’t be verified. Try reconnecting.";
    }

    private void playbackFailure(PlexCatalog scope, Problem failure) {
        if (failure.kind != Kind.DENIED && failure.kind != Kind.FORBIDDEN &&
                failure.kind != Kind.MISMATCH && failure.kind != Kind.UNSAFE &&
                failure.kind != Kind.GRANT_LOST) return;
        // Fence before the exception reaches Android, including a decoder that closes itself.
        // Only the presentation change is asynchronous. Catalog identity protects later profiles.
        synchronized (this) {
            if (active != scope || art == null || !art.open()) return;
            retirePlayback();
            art.retire();
        }
        app.main.post(() -> { if (active == scope) fail(failure); });
    }
    @Override public OnlineSource authorize(Track track, BooleanSupplier current) throws IOException {
        PlexCatalog scope;
        Gate gate;
        synchronized (this) {
            if (!current.getAsBoolean()) throw new Problem(Stage.ITEM, Kind.CANCELLED);
            scope = active;
            if (scope == null || art == null || !art.open() || scope.library.tracks.get(track.id) != track) throw new Problem(Stage.ITEM, Kind.LOCKED);
            if (playback != null) playback.retire();
            gate = playback = new Gate();
        }
        try {
            PlexCatalog.Stream stream = scope.authorize(gate, track);
            if (!current.getAsBoolean() || scope != active || playback != gate || !gate.open()) {
                stream.close();
                throw new Problem(Stage.ITEM, Kind.CANCELLED);
            }
            return new OnlineSource() {
                @Override void checkActive() throws IOException { stream.checkActive(); }
                @Override public long getSize() throws IOException { return stream.length(); }
                @Override public int readAt(long position, byte[] buffer, int offset, int size) throws IOException {
                    try { return stream.read(position, buffer, offset, size); }
                    catch (Problem failure) {
                        if (failure.kind == Kind.VERSION) versionUnverified = true;
                        playbackFailure(scope, failure);
                        throw failure;
                    }
                }
                @Override public void close() { stream.close(); }
            };
        } catch (Problem failure) { playbackFailure(scope, failure); throw failure; }
    }
    @Override public synchronized void retirePlayback() {
        if (playback != null) playback.retire();
        playback = null;
    }
    @Override public Bitmap sleeve(Track track, int pixels) {
        PlexCatalog scope;
        Gate gate;
        synchronized (this) {
            scope = active;
            gate = art;
            if (scope == null || gate == null || !gate.open() || !track.remote ||
                    scope.library.tracks.get(track.id) != track) return null;
        }
        try {
            byte[] data = scope.artwork(gate, track);
            if (data == null) return null;
            BitmapFactory.Options options = new BitmapFactory.Options();
            options.inJustDecodeBounds = true;
            BitmapFactory.decodeByteArray(data, 0, data.length, options);
            int side = Math.max(options.outHeight, options.outWidth);
            if (side <= 0 || side > 16384) return null;
            options.inJustDecodeBounds = false;
            options.inSampleSize = 1;
            while (side / options.inSampleSize > pixels) options.inSampleSize *= 2;
            Bitmap image = BitmapFactory.decodeByteArray(data, 0, data.length, options);
            return active == scope && gate.open() ? image : null;
        } catch (Problem issue) { playbackFailure(scope, issue); return null; }
        catch (RuntimeException invalid) { return null; }
    }
}
