package dev.revamped;

import android.animation.ValueAnimator;
import android.app.*;
import android.content.*;
import android.graphics.*;
import android.graphics.drawable.*;
import android.net.Uri;
import android.os.*;
import android.text.InputFilter;
import android.text.TextUtils;
import android.view.*;
import android.view.animation.DecelerateInterpolator;
import android.widget.*;
import android.window.OnBackInvokedDispatcher;

import java.util.*;
import java.util.function.Consumer;
import java.util.function.BiConsumer;

import static android.view.ViewGroup.LayoutParams.*;
import static dev.revamped.Glyph.Kind.*;

/** The launcher and single navigation host. Provider management has one route under Settings. */
public final class MainActivity extends Chrome {
    private static final int PICK_AUDIO = 101, EXPORT_PLAYS = 102;
    static final String OPEN_PLAYER = "dev.revamped.NOW_PLAYING";
    private boolean openPlayer, managing, showingSaveFailure;
    private enum Page {
        LISTEN("Listen"), LIBRARY("Library"), PLAYLISTS("Playlists"), DOWNLOADS("Downloads"), SEARCH("Search"),
        ALBUM("Album"), PLAYLIST("Playlist"), NOW("Now Playing"), QUEUE("Up Next"), SETTINGS("Settings"),
        SERVICES("Connected Services"), TRANSFERS("Transfers"), DAILY("Daily mix"), FAVOURITES("Favourites"),
        EQUALIZER("Equalizer"), SONG_MIX("Song Mix"), LABELS("Song labels");
        final String title;
        Page(String title) { this.title = title; }
    }
    private static final Glyph.Kind[] TABS = {LISTEN, LIBRARY, PLAYLISTS, DOWNLOADS, SEARCH};
    private enum PlayControl { PLAYER, DOCK, LISTEN }
    private static final class Route {
        final Page page;
        final String id;
        int scroll;
        boolean saved, snapshot;
        Track anchor;
        String savedAnchorDigest;
        String query = "";
        Route(Page page, String id) { this.page = page; this.id = id; }
    }
    private final Deque<Route> routes = new ArrayDeque<>();
    private final int[] scrolls = new int[5];
    private final Runnable refresh = () -> render(false);
    private final Runnable refreshSound = this::updateSound;
    private ToneEditor editor;
    private TextView soundSummary;
    private LinearLayout soundAction;
    private ImageView soundBypass;

    boolean current(ToneEditor view) { return editor == view && !isFinishing() && !isDestroyed(); }
    void reopenSound() { if (here() == Page.EQUALIZER) render(false); }
    private void updateSound() {
        SoundEngine sound = app.player.sound;
        if (editor != null) editor.update();
        if (soundSummary != null) {
            soundSummary.setText(sound.summary());
            soundAction.setContentDescription("Equalizer. " + sound.summary());
        }
        if (soundBypass != null) {
            boolean enabled = sound.book.enabled;
            String title = enabled ? "Bypass equalizer" : "Enable equalizer";
            soundBypass.setContentDescription(title);
            soundBypass.setStateDescription(sound.status());
            soundBypass.setTooltipText(title);
            soundBypass.setImageDrawable(new Glyph(EQ, sound.state == SoundEngine.State.ACTIVE ?
                    theme.accent : theme.text, dp(24)));
        }
    }
    private void soundOption(LinearLayout panel) {
        LinearLayout row = soundAction = row();
        inset(row, 6, 12);
        LinearLayout label = column();
        span(label, text("Equalizer", 16, 620, theme.text));
        gap(label, 3);
        soundSummary = detail("");
        span(label, soundSummary);
        grow(row, label);
        disclose(row);
        activate(row, "Equalizer", () -> push(Page.EQUALIZER));
        span(panel, row);
        updateSound();
    }
    private final Runnable clock = new Runnable() {
        @Override public void run() {
            if (seek == null || app.library == null || app.library.current() == null || isFinishing()) return;
            if (!scrubbing) {
                int position = app.player.position();
                seek.setProgress(position);
                elapsed.setText(time(position));
            }
            if (app.player.sleepUntil > 0 && timerText != null) {
                int left = (int)Math.max(0, app.player.sleepUntil - SystemClock.elapsedRealtime());
                timerText.setText("Sleep in " + time(left));
            }
            if (hasWindowFocus()) app.main.postDelayed(this, 500);
        }
    };
    private Library lib;
    private Player player;
    private SongLabels songLabels;
    private final Map<String, Track> mixRows = new HashMap<>();
    private ScrollView scroll;
    private LinearLayout page;
    private int tab, contentWidth;
    private String filter = "Albums", downloadFilter = "Albums";
    private final String[] tabQueries = {"", "", "", "", ""};
    final LibrarySearch finder = new LibrarySearch();
    private EditText searchField;
    private Runnable afterResults;
    private String queryText() { return routes.isEmpty() ? tabQueries[tab] : routes.peek().query; }
    private void queryText(String value) {
        if (routes.isEmpty()) tabQueries[tab] = value;
        else routes.peek().query = value;
    }
    private boolean savedContext() {
        return here() == Page.DOWNLOADS || here() == Page.TRANSFERS ||
                !routes.isEmpty() && routes.peek().saved;
    }
    private void openAlbum(String id, boolean saved) {
        Route route = new Route(Page.ALBUM, id);
        route.saved = saved;
        open(route);
    }
    private void openPlaylist(LibrarySearch.Edition edition, boolean matchedContents) {
        Route route = new Route(Page.PLAYLIST, edition.key);
        route.saved = edition.offline;
        route.snapshot = edition.snapshot;
        if (matchedContents) route.query = queryText();
        open(route);
    }
    private int pageLimit = 48;
    private SeekBar seek;
    private TextView elapsed, timerText;
    private boolean scrubbing;
    private Library.Playlist listUndo;
    private AlertDialog dialog;
    private Library dialogScope;
    private String pickerScope;
    private Library exportScope;
    private static final android.util.Pair<String, Boolean> UNDO_FOCUS = android.util.Pair.create("undo", false);
    private android.util.Pair<String, Boolean> menuFocus;
    private long day, mixRevision;
    final java.util.concurrent.ExecutorService mixes = java.util.concurrent.Executors.newSingleThreadExecutor();
    private java.util.concurrent.Future<?> pendingMix;
    private void retireMix() {
        mixRevision++;
        if (pendingMix != null) pendingMix.cancel(true);
        mixRows.clear();
        pendingMix = null;
    }

    @Override protected void onCreate(Bundle state) {
        super.onCreate(state);
        app = (RevAMPed)getApplication();
        player = app.player;
        if (state != null) {
            tab = state.getInt("tab");
            pickerScope = state.getString("picker");
            filter = state.getString("filter", filter);
            downloadFilter = state.getString("downloadFilter", downloadFilter);
            int[] offsets = state.getIntArray("offsets");
            if (offsets != null && offsets.length == scrolls.length) System.arraycopy(offsets, 0, scrolls, 0, offsets.length);
            for (int i = 0; i < state.getInt("depth", 0); i++) {
                Bundle saved = state.getBundle("route" + i);
                if (saved == null) continue;
                Route route = new Route(Page.valueOf(saved.getString("name")), saved.getString("id"));
                route.scroll = saved.getInt("offset");
                route.saved = saved.getBoolean("retained");
                route.snapshot = saved.getBoolean("snapshot");
                route.savedAnchorDigest = saved.getString("savedAnchor");
                routes.addLast(route);
            }
        } else openPlayer = OPEN_PLAYER.equals(getIntent().getAction());
        if (Build.VERSION.SDK_INT >= 33) {
            getOnBackInvokedDispatcher().registerOnBackInvokedCallback(
                    OnBackInvokedDispatcher.PRIORITY_DEFAULT, this::back);
        }
        if (Build.VERSION.SDK_INT < 35) legacyInsets();
        setVolumeControlStream(android.media.AudioManager.STREAM_MUSIC);
    }
    @Override protected void onNewIntent(Intent intent) {
        super.onNewIntent(intent);
        if (OPEN_PLAYER.equals(intent.getAction())) {
            retireDialog();
            openPlayer = true;
            render(true);
        }
    }
    @SuppressWarnings("deprecation") private void legacyInsets() { getWindow().setDecorFitsSystemWindows(false); }
    @Override protected void onStart() {
        super.onStart();
        app.listeners.add(refresh);
        app.player.sound.listeners.add(refreshSound);
        render(false);
    }
    @Override protected void onStop() {
        retireDialog();
        retireMix();
        finder.retire();
        searchField = null;
        afterResults = null;
        app.listeners.remove(refresh);
        app.player.sound.listeners.remove(refreshSound);
        app.main.removeCallbacks(clock);
        super.onStop();
    }
    @Override protected void onDestroy() {
        retireDialog();
        mixes.shutdownNow();
        finder.close();
        sleeves.close();
        super.onDestroy();
    }
    @Override protected void onSaveInstanceState(Bundle out) {
        super.onSaveInstanceState(out);
        if (lib != null && lib.connected) return;
        remember();
        out.putIntArray("offsets", scrolls);
        out.putString("filter", filter);
        out.putString("downloadFilter", downloadFilter);
        int index = 0;
        for (Route entry : routes) {
            Bundle saved = new Bundle();
            saved.putString("name", entry.page.name());
            saved.putString("id", entry.id);
            saved.putInt("offset", entry.scroll);
            saved.putBoolean("retained", entry.saved);
            saved.putBoolean("snapshot", entry.snapshot);
            if (entry.savedAnchorDigest != null) saved.putString("savedAnchor", entry.savedAnchorDigest);
            out.putBundle("route" + index++, saved);
        }
        out.putInt("depth", index);
        out.putInt("tab", tab);
        out.putString("picker", pickerScope);
    }
    @Override public void onWindowFocusChanged(boolean focused) {
        super.onWindowFocusChanged(focused);
        if (app == null) return;
        app.main.removeCallbacks(clock);
        if (focused && seek != null) app.main.post(clock);
    }
    @SuppressWarnings("deprecation") @Override public void onBackPressed() { back(); }
    private void back() {
        if (!routes.isEmpty()) { routes.pop(); render(true); }
        else if (tab != 0) destination(0);
        else moveTaskToBack(true);
    }
    private Page here() { return routes.isEmpty() ? Page.values()[tab] : routes.peek().page; }
    private String selected() { return routes.isEmpty() ? null : routes.peek().id; }
    private void remember() {
        if (scroll == null) return;
        if (routes.isEmpty()) scrolls[tab] = scroll.getScrollY();
        else routes.peek().scroll = scroll.getScrollY();
    }
    private void destination(int index) {
        remember();
        if (tab == index && routes.isEmpty()) scrolls[tab] = 0;
        tab = index;
        routes.clear();
        pageLimit = 48;
        render(true);
    }
    private void push(Page page) { push(page, null); }
    private void push(Page page, String id) { open(new Route(page, id)); }
    private void open(Route destination) {
        remember();
        routes.push(destination);
        render(true);
    }

    private void render(boolean navigating) {
        if (isFinishing() || isDestroyed()) return;
        // Only preserve focus from the content being replaced, never another window.
        View focused = findViewById(android.R.id.content).findFocus();
        int caret = !navigating && app.library == lib && searchField != null && focused == searchField ?
                searchField.getSelectionStart() : -1;
        searchField = null;
        afterResults = null;
        finder.retire();
        Object key = menuFocus != null ? menuFocus : focused != null ? focused.getTag() : null;
        Object occurrenceFocus = !navigating && app.library == lib && key instanceof android.util.Pair ? key : null;
        boolean restorePlay = !navigating && app.library == lib && key instanceof PlayControl && hasWindowFocus();
        menuFocus = null;
        retireMix();
        app.main.removeCallbacks(clock);
        seek = null; timerText = null;
        soundSummary = null; soundBypass = null; soundAction = null; editor = null;
        scrubbing = false;
        if (!navigating) remember();
        if (lib != app.library) {
            retireDialog();
            scroll = null;
            if (lib != null) {
                boolean keepServices = lib.connected && here() == Page.SERVICES;
                routes.clear(); tab = 0; Arrays.fill(tabQueries, "");
                if (keepServices) {
                    routes.push(new Route(Page.SETTINGS, null));
                    routes.push(new Route(Page.SERVICES, null));
                }
                filter = downloadFilter = "Albums";
                pageLimit = 48;
                pickerScope = null;
                exportScope = null;
                Arrays.fill(scrolls, 0);
                sleeves.clear();
            }
            lib = app.library;
            listUndo = null;
        }
        boolean wasManaging = managing;
        managing = lib != null && here() == Page.SERVICES;
        if (wasManaging && !managing && app.services != null) app.services.leaveSettings();
        if (lib == null) {
            LinearLayout loading = column();
            loading.setGravity(Gravity.CENTER);
            loading.setPadding(42, 42, 42, 42);
            TextView label = new TextView(this);
            label.setText(app.openingError == null ? "Opening your library…" : app.openingError);
            loading.addView(label);
            if (app.openingError != null) {
                Button retry = new Button(this);
                retry.setText("Try again");
                retry.setOnClickListener(v -> app.open(app.studyRequested));
                loading.addView(retry);
                if (app.studyRequested) {
                    Button local = new Button(this);
                    local.setText("Return to device library");
                    local.setOnClickListener(v -> app.open(false));
                    loading.addView(local);
                }
            }
            setContentView(loading);
            return;
        }
        if (openPlayer) {
            openPlayer = false;
            if (lib.current() != null && here() != Page.NOW) {
                remember();
                routes.push(new Route(Page.NOW, null));
            }
        }
        day = Math.floorDiv(System.currentTimeMillis(), 86400000L);
        theme = new Prism.Theme(app);
        songLabels = new SongLabels(app.settings.getBoolean("explicit", true),
                app.settings.getBoolean("codec", false), app.settings.getBoolean("quality", false));
        width = getResources().getConfiguration().screenWidthDp;
        height = getResources().getConfiguration().screenHeightDp;
        largeText = getResources().getConfiguration().fontScale > 1.26f;
        wide = width > 720 && !largeText;
        contentWidth = Math.max(210, Math.min(860, width - (wide ? 162 : 0)) - 40);
        int system = WindowInsetsController.APPEARANCE_LIGHT_STATUS_BARS |
                WindowInsetsController.APPEARANCE_LIGHT_NAVIGATION_BARS;
        WindowInsetsController controller = getWindow().getInsetsController();
        if (controller != null) controller.setSystemBarsAppearance(theme.dark ? 0 : system, system);

        Track subject = here() == Page.SONG_MIX ? activeAnchor() :
                here() == Page.ALBUM ? lib.tracks.get(selected()) : lib.current();
        int[] colors = subject != null && app.settings.getBoolean("art", true) ? subject.art :
                new int[]{app.prism.azure, app.prism.orchid, app.prism.ink};
        FrameLayout root = new FrameLayout(this);
        scene = new Prism.Scene(this, theme, colors, here() == Page.NOW && subject != null, wide);
        root.addView(scene, MATCH_PARENT, MATCH_PARENT);
        LinearLayout shell = row();
        shell.setOnApplyWindowInsetsListener((view, insets) -> {
            Insets safe = insets.getInsets(WindowInsets.Type.systemBars() | WindowInsets.Type.displayCutout()
                    | WindowInsets.Type.ime());
            view.setPadding(safe.left, safe.top, safe.right, safe.bottom);
            return insets;
        });
        root.addView(shell, MATCH_PARENT, MATCH_PARENT);
        if (wide) shell.addView(navigation(), dp(162), MATCH_PARENT);
        LinearLayout body = column();
        shell.addView(body, new LinearLayout.LayoutParams(0, MATCH_PARENT, 1));
        header(body);
        scroll = new ScrollView(this);
        scroll.setClipToPadding(false);
        grow(body, scroll);
        page = column();
        int gutter = Math.max(20, (width - (wide ? 162 : 0) - contentWidth) / 2);
        page.setPadding(dp(gutter), dp(6), dp(gutter), dp(18));
        scroll.addView(page, MATCH_PARENT, WRAP_CONTENT);
        if (app.writeFailed) {
            LinearLayout retry = selection("Changes aren’t saved",
                    "History is paused and stays off after restart. Free up space and tap to retry.", app::save);
            retry.setAccessibilityLiveRegion(View.ACCESSIBILITY_LIVE_REGION_POLITE);
            if (largeText || height < 480) {
                span(page, retry);
                gap(page, 12);
            } else {
                LinearLayout.LayoutParams margins = new LinearLayout.LayoutParams(MATCH_PARENT, WRAP_CONTENT);
                margins.setMargins(dp(gutter - 10), dp(6), dp(gutter - 10), dp(8));
                body.addView(retry, body.indexOfChild(scroll), margins);
            }
        }
        if (player.failure != null && !retired(lib.queue.current())) {
            TextView error = text(player.failure, 15, 600, theme.danger);
            error.setAccessibilityLiveRegion(View.ACCESSIBILITY_LIVE_REGION_POLITE);
            span(page, error); gap(page, 12);
        }
        switch (here()) {
            case LISTEN: listen(); break;
            case LIBRARY: browse(false); break;
            case PLAYLISTS: playlists(); break;
            case DOWNLOADS: browse(true); break;
            case SEARCH: query(false, true); break;
            case ALBUM: album(); break;
            case PLAYLIST: playlist(); break;
            case NOW: nowPlaying(); break;
            case QUEUE: queue(); break;
            case SETTINGS: settings(); break;
            case EQUALIZER: editor = new ToneEditor(this); editor.show(page); break;
            case SERVICES: services(); break;
            case TRANSFERS: transfers(); break;
            case DAILY: recommendations(page, null, false, true); break;
            case SONG_MIX: songMix(); break;
            case LABELS: labelPreferences(); break;
            case FAVOURITES: tracks(page, new ArrayList<>(lib.favourites)); break;
        }
        if (here() != Page.NOW && lib.current() != null) dock(body);
        if (!wide && routes.isEmpty()) span(body, navigation());
        int restore = routes.isEmpty() ? scrolls[tab] : routes.peek().scroll;
        ScrollView target = scroll;
        setContentView(root);
        if (caret >= 0 && searchField != null) {
            searchField.requestFocus();
            searchField.setSelection(Math.min(caret, searchField.length()));
        } else if (restorePlay) {
            // Finish the handoff in this redraw. A later post could steal a new search or route's focus.
            View replacement = root.findViewWithTag(key);
            if (replacement != null && replacement.isEnabled()) replacement.requestFocus();
        }
        boolean showRetry = app.writeFailed && !showingSaveFailure && (largeText || height < 480);
        showingSaveFailure = app.writeFailed;
        Runnable relay = () -> target.post(() -> {
            if (scroll != target || isFinishing() || isDestroyed()) return;
            if (restore > 0 && !showRetry) target.scrollTo(0, restore);
            if (occurrenceFocus == null) return;
            View replacement = target.findViewWithTag(occurrenceFocus);
            if (replacement == null) replacement = target.findViewWithTag(UNDO_FOCUS);
            if (replacement == null) return;
            if (getSystemService(android.view.accessibility.AccessibilityManager.class).isTouchExplorationEnabled()) {
                replacement.performAccessibilityAction(
                        android.view.accessibility.AccessibilityNodeInfo.ACTION_ACCESSIBILITY_FOCUS, null);
            } else replacement.requestFocusFromTouch();
        });
        if (occurrenceFocus != null || restore > 0 && !showRetry) {
            if (finder.busy()) afterResults = relay;
            else relay.run();
        }
        if (navigating && theme.motion && ValueAnimator.areAnimatorsEnabled()) {
            target.setTranslationY(dp(7));
            target.animate().translationY(0).setInterpolator(new DecelerateInterpolator())
                    .setDuration(app.prism.response).start();
        }
        if (seek != null) app.main.post(clock);
    }

    private void header(LinearLayout parent) {
        LinearLayout bar = row();
        inset(bar, 14, 9);
        bar.setClipToPadding(false);
        bar.setClipChildren(false);
        if (!routes.isEmpty()) {
            ImageView back = icon(BACK, "Back", this::back); headerGlass(back); bar.addView(back); gap(bar, 10);
        } else gap(bar, 8);
        LinearLayout headings = column();
        if (lib.study) span(headings, text("STUDY  ·  TEST TONES", 11, 700, theme.detail));
        span(headings, title(here().title, routes.isEmpty() ? 30 : 21));
        grow(bar, headings);
        if (here() != Page.SETTINGS && here() != Page.SERVICES && here() != Page.LABELS) {
            ImageView settings = icon(SETTINGS, "Settings", () -> push(Page.SETTINGS));
            headerGlass(settings); bar.addView(settings);
        }
        span(parent, bar);
    }

    private void headerGlass(ImageView control) {
        // The lens sits inside the touch target, leaving space for the rim and its shadow.
        control.setBackground(new android.graphics.drawable.InsetDrawable(scene.glass(control, 23), dp(1)));
        if (!theme.solid) control.setElevation(dp(2));
    }

    private View navigation() {
        LinearLayout nav = box(!wide);
        inset(nav, 4, 5);
        glass(nav, wide ? 24 : 30);
        if (wide) {
            TextView brand = title("RevAMPed", 21);
            inset(brand, 10, 20);
            nav.addView(brand);
        }
        for (int i = 0; i < TABS.length; i++) {
            int index = i;
            boolean selected = i == tab;
            String label = Page.values()[i].title;
            if (!wide && (largeText || width < 350)) {
                ImageView item = icon(TABS[i], label, () -> destination(index));
                item.setImageDrawable(new Glyph(TABS[i], selected ? theme.onAccent : theme.text, dp(25)));
                item.setSelected(selected);
                if (selected) item.setBackground(rounded(theme.accent, 25));
                if (width < 270) nav.addView(item); else grow(nav, item);
                continue;
            }
            TextView item = text(label, wide ? 15 : 12, selected ? 720 : 550,
                    selected ? theme.onAccent : theme.text);
            inset(item, wide ? 8 : 1, 6);
            item.setGravity(wide ? Gravity.START | Gravity.CENTER_VERTICAL : Gravity.CENTER);
            Glyph glyph = new Glyph(TABS[i], item.getCurrentTextColor(), dp(23));
            if (wide) item.setCompoundDrawablesRelativeWithIntrinsicBounds(glyph, null, null, null);
            else item.setCompoundDrawablesRelativeWithIntrinsicBounds(null, glyph, null, null);
            item.setCompoundDrawablePadding(dp(wide ? 8 : 3));
            if (selected) item.setBackground(rounded(theme.accent, 25));
            item.setSelected(selected);
            activate(item, label, () -> destination(index));
            if (wide) span(nav, item);
            else grow(nav, item);
        }
        if (wide) return nav;
        LinearLayout surround = column();
        inset(surround, 8, 6);
        span(surround, width < 270 ? horizontal(nav) : nav);
        return surround;
    }

    private boolean retired(Library.Entry entry) {
        return entry != null && entry.savedDigest != null && !lib.available(entry);
    }
    private ImageView playButton(boolean primary) {
        ImageView button = playIcon(player.wanted, player::toggle, primary);
        button.setTag(primary ? PlayControl.PLAYER : PlayControl.DOCK);
        if (retired(lib.queue.current())) unavailable(button, "Saved copy unavailable");
        return button;
    }
    private TextView openLibrary() {
        return action("Open Library", LIBRARY, true, () -> destination(1));
    }
    private void dock(LinearLayout parent) {
        Track t = lib.current();
        LinearLayout outer = column();
        inset(outer, 14, 7);
        LinearLayout dock = row();
        inset(dock, 11, 9); glass(dock, 24);
        LinearLayout detail = row();
        detail.addView(cover(t, 44)); gap(detail, 12);
        boolean missing = retired(lib.queue.current());
        LinearLayout labels = pair(t.title(), missing ? "Saved copy unavailable" :
                player.wanted && !player.hasStarted() ? "Preparing…" : t.artist());
        for (int i = 0; i < labels.getChildCount(); i++) {
            if (labels.getChildAt(i) instanceof TextView) {
                TextView text = (TextView)labels.getChildAt(i);
                text.setMaxLines(1); text.setEllipsize(TextUtils.TruncateAt.END);
            }
        }
        grow(detail, labels);
        activate(detail, "Now Playing, " + t.title() + ", " + t.artist() +
                (missing ? ". Saved copy unavailable" : ""), () -> push(Page.NOW));
        grow(dock, detail);
        dock.addView(playButton(false));
        if (here() != Page.QUEUE) dock.addView(icon(QUEUE, "Up Next", () -> push(Page.QUEUE)));
        span(outer, dock); span(parent, outer);
    }

    private void listen() {
        if (lib.tracks.isEmpty()) {
            ImageView mark = roundedImage(25);
            mark.setImageResource(R.drawable.prism);
            mark.setBackground(rounded(theme.base, 25));
            mark.setClipToOutline(true);
            LinearLayout.LayoutParams icon = new LinearLayout.LayoutParams(dp(106), dp(106));
            icon.topMargin = dp(26);
            page.addView(mark, icon);
            section(page, "Your music, on this device");
            span(page, detail("Add music you own, or explore RevAMPed with a collection of test tones."));
            gap(page, 20);
            span(page, action("Add music", ADD, true, this::pickFiles));
            gap(page, 10);
            span(page, action("Explore the study", LISTEN, false, () -> changeSource(true)));
            span(page, option("Connected Services", "Manage connections in Settings.", () -> {
                routes.push(new Route(Page.SETTINGS, null)); push(Page.SERVICES);
            }));
            importStatus();
            return;
        }
        Track featured = lib.current();
        if (featured == null) featured = lib.tracks.values().iterator().next();
        final Track t = featured;
        int side = Math.max(108, Math.min(wide ? 274 : 185, (int)(contentWidth * .46f)));
        LinearLayout hero = box(!largeText);
        ImageView sleeve = cover(t, side);
        activate(sleeve, "Open album " + t.album(), () -> push(Page.ALBUM, t.id));
        sleeve.setImportantForAccessibility(View.IMPORTANT_FOR_ACCESSIBILITY_YES);
        hero.addView(sleeve);
        gap(hero, 18);
        LinearLayout labels = column();
        boolean missing = retired(lib.queue.current());
        span(labels, text(missing ? "SAVED COPY UNAVAILABLE" : lib.current() == null ? "FROM YOUR LIBRARY" :
                player.hasStarted() ? "NOW PLAYING" : "CONTINUE", 11, 700, theme.detail));
        gap(labels, 8);
        span(labels, title(lib.current() == null ? t.album() : t.title(), wide ? 32 : 23));
        gap(labels, 4); span(labels, detail(t.artist()));
        gap(labels, 16);
        TextView button = missing ? openLibrary() :
                action(lib.current() == null ? "Play album" : player.wanted ? "Pause" : "Play",
                player.wanted ? PAUSE : PLAY, true, () -> {
                    if (lib.current() == null) play(albumTracks(t)); else player.toggle();
                });
        if (!missing) button.setTag(PlayControl.LISTEN);
        labels.addView(button);
        if (largeText) span(hero, labels); else grow(hero, labels);
        span(page, hero);
        recommendations(page, null, false, false);
        section(page, "Albums");
        List<Track> albums = uniqueAlbums(lib.tracks.values(), 12);
        LinearLayout shelf = row();
        for (Track album : albums) {
            int width = Math.min(172, Math.max(136, contentWidth / 3));
            LinearLayout tile = albumTile(album, width, false);
            shelf.addView(tile, dp(width), WRAP_CONTENT); gap(shelf, 14);
        }
        span(page, horizontal(shelf));
        if (!lib.favourites.isEmpty()) {
            section(page, "Favourites");
            tracks(page, new ArrayList<>(lib.favourites).subList(0, Math.min(3, lib.favourites.size())));
            if (lib.favourites.size() > 3) page.addView(action("All favourites", HEART, false, () -> push(Page.FAVOURITES)));
        }
        importStatus();
    }

    private void openSongMix(Track anchor, boolean saved) {
        if (!lib.allowsMix(anchor, saved)) { notice("This recording is no longer available."); return; }
        Route route = new Route(Page.SONG_MIX, anchor.id);
        route.anchor = anchor;
        route.saved = saved;
        if (saved) route.savedAnchorDigest = lib.digests.get(anchor.id);
        open(route);
    }
    private Track activeAnchor() {
        if (here() != Page.SONG_MIX || lib != app.library) return null;
        Route route = routes.peek();
        Track track = lib.tracks.get(route.id);
        if (!lib.allowsMix(track, route.saved)) return null;
        if (route.saved && !Objects.equals(route.savedAnchorDigest, lib.digests.get(track.id))) return null;
        if (route.anchor == null) route.anchor = track; // Activity recreation within a device library.
        return route.anchor == track ? track : null;
    }
    private void songMix() {
        Track anchor = activeAnchor();
        if (anchor == null) {
            section(page, "Mix unavailable");
            span(page, detail("Choose a recording from the current library."));
            return;
        }
        boolean offline = savedContext();
        LinearLayout hero = box(!largeText);
        hero.addView(cover(anchor, wide ? 148 : 106));
        gap(hero, 16);
        LinearLayout meta = column();
        span(meta, text(offline ? "SAVED TRACKS ONLY" : "INSPIRED BY", 11, 700, theme.detail));
        gap(meta, 6);
        span(meta, title(anchor.title(), 23));
        gap(meta, 4);
        span(meta, detail(anchor.artist()));
        String facts = songLabels.format(anchor);
        if (!facts.isEmpty()) { gap(meta, 3); span(meta, detail(facts)); }
        if (largeText) span(hero, meta); else grow(hero, meta);
        span(page, hero);
        gap(page, 19);
        recommendations(page, null, offline, true, anchor);
    }

    // A sheet can remain visible while playback or the retained edition changes. Check the
    // recording objects and the entire queue a second time before acting on a full mix.
    private boolean currentMix(List<String> ids, boolean saved) {
        if (here() != Page.SONG_MIX && here() != Page.DAILY) return true;
        if (app.library != lib || saved != savedContext() ||
                here() == Page.SONG_MIX && activeAnchor() == null) return false;
        Set<String> seen = new HashSet<>(ids);
        if (seen.size() != ids.size()) return false;
        for (Library.Entry entry : lib.queue.entries) {
            if (seen.contains(entry.id)) { notice("Up Next changed. Open the mix again."); return false; }
        }
        for (String id : ids) {
            if (!lib.allowsMix(mixRows.get(id), saved)) {
                notice("The mix changed. Try another recording.");
                return false;
            }
        }
        return true;
    }

    private void recommendations(LinearLayout parent, Library.Playlist list, boolean offline, boolean full) {
        recommendations(parent, list, offline, full, null);
    }
    private void recommendations(LinearLayout parent, Library.Playlist list, boolean offline, boolean full,
                                 Track anchor) {
        Library scope = lib;
        java.util.function.Supplier<Discovery.Selection> request =
                scope.selectionRequest(list, anchor, offline, day, true);
        if (request == null || lib.tracks.size() <= 512) {
            showMix(parent, list, offline, full, anchor, request == null ? Discovery.Selection.EMPTY : request.get());
            return;
        }
        long expected = mixRevision;
        LinearLayout slot = column();
        span(parent, slot);
        gap(slot, 14);
        TextView status = detail("Choosing music…");
        status.setAccessibilityLiveRegion(View.ACCESSIBILITY_LIVE_REGION_POLITE);
        span(slot, status);
        pendingMix = mixes.submit(() -> {
            Discovery.Selection picks;
            try { picks = request.get(); }
            catch (IllegalArgumentException unsupported) {
                app.main.post(() -> {
                    if (expected == mixRevision && scope == app.library && slot.getParent() == parent) {
                        status.setText("This collection is too large for a mix.");
                    }
                });
                return;
            }
            if (Thread.currentThread().isInterrupted()) return;
            app.main.post(() -> {
                if (expected != mixRevision || scope != app.library || slot.getParent() != parent ||
                        isDestroyed() || isFinishing() || anchor != null && anchor != activeAnchor()) return;
                slot.removeAllViews();
                showMix(slot, list, offline, full, anchor, picks);
            });
        });
    }
    private void showMix(LinearLayout parent, Library.Playlist list, boolean offline, boolean full,
                         Track anchor, Discovery.Selection selection) {
        List<Discovery.Hit> hits = selection.hits;
        if (hits.isEmpty()) {
            if (anchor != null) {
                span(parent, title("No related songs available", 21));
                gap(parent, 7);
                span(parent, detail(offline ? "Try another saved song. Mixes skip hidden and queued recordings." :
                        "Try a song with an artist, album or genre in common. Mixes skip hidden and queued recordings."));
            } else if (full) span(parent, detail("No more matches outside your queue right now."));
            else if (list == null && !offline && lib.favourites.isEmpty()) {
                section(parent, "Suggestions");
                span(parent, detail("Mark a favourite to find related music in this library."));
            }
            return;
        }
        if (!full) section(parent, list != null ? "Pairs well with this playlist" :
                offline ? "From your downloads" : "Daily mix");
        if (full) {
            String basis;
            switch (selection.basis) {
                case CURRENT: basis = "Related to “" + hits.get(0).anchor.title() + "” in your queue."; break;
                case LISTS: basis = "Related to songs in your playlists."; break;
                case SONG: basis = "Each pick shares an artist, album or genre with this song."; break;
                default: basis = "Matched to your preferences or qualifying plays in this library.";
            }
            span(parent, detail(basis));
            gap(parent, 14);
            List<String> ids = new ArrayList<>();
            for (Discovery.Hit hit : hits) { ids.add(hit.track.id); mixRows.put(hit.track.id, hit.track); }
            batchActions(parent, ids, null);
        }
        for (int i = 0; i < (full ? hits.size() : Math.min(3, hits.size())); i++) {
            Discovery.Hit hit = hits.get(i);
            // "More from …" already names the artist. Other reasons need a separate credit.
            boolean namesArtist = hit.relation == Discovery.Hit.SAME_ARTIST;
            boolean qualifyActions = !full || hits.stream().anyMatch(other ->
                    other != hit && other.track.title().equals(hit.track.title()));
            song(parent, hit.track, namesArtist ? hit.reason : hit.track.artist(),
                    () -> play(Collections.singletonList(hit.track.id), offline),
                    () -> songMenu(hit.track, offline), list == null ? null :
                    () -> addTo(list, Collections.singletonList(hit.track.id)),
                    null, 0, 0, false, namesArtist ? null : hit.reason, qualifyActions);
        }
        if (!full && list == null && !offline) {
            gap(parent, 6);
            parent.addView(action("Open daily mix", QUEUE, false, () -> push(Page.DAILY)));
        }
    }
    private List<Track> uniqueAlbums(Collection<Track> tracks, int maximum) {
        Map<String, Track> albums = new LinkedHashMap<>();
        for (Track t : tracks) {
            albums.putIfAbsent(t.albumGroup(), t);
            if (albums.size() == maximum) break;
        }
        return new ArrayList<>(albums.values());
    }
    private List<String> albumTracks(Track t) {
        List<Track> found = new ArrayList<>();
        for (Track s : lib.tracks.values()) if (s.albumGroup().equals(t.albumGroup())) found.add(s);
        found.sort(Comparator.comparingInt((Track s) -> s.disc).thenComparingInt(s -> s.number));
        List<String> ids = new ArrayList<>();
        for (Track foundTrack : found) ids.add(foundTrack.id);
        return ids;
    }
    private LinearLayout albumTile(Track t, int side, boolean offline) {
        LinearLayout tile = column();
        tile.setGravity(Gravity.TOP | Gravity.START);
        tile.addView(cover(t, side));
        gap(tile, 8);
        span(tile, text(t.album(), 15, 680, theme.text)); gap(tile, 2);
        String line = t.artist();
        if (offline) {
            List<String> album = albumTracks(t);
            Set<String> ready = lib.ready();
            int count = 0;
            for (String id : album) if (ready.contains(id)) count++;
            line = count + " of " + album.size() + " ready";
        }
        span(tile, detail(line));
        activate(tile, t.album() + ", " + line, () -> openAlbum(t.id, offline));
        return tile;
    }
    private void browse(boolean offline) {
        if (offline) {
            boolean hasDownloads = !lib.retained().isEmpty();
            if (hasDownloads || app.transfer != null || app.report != null || !lib.damaged.isEmpty()) {
                span(page, option("Transfers", app.transfer != null ? app.transfer :
                        !lib.damaged.isEmpty() ? "Some copies need repair" :
                        app.report != null ? app.report : "Manage offline copies", () -> push(Page.TRANSFERS)));
            }
            if (!hasDownloads) {
                section(page, "Nothing downloaded yet");
                span(page, detail(lib.connected ? "Offline access isn’t enabled for this connection. Your imported originals are in the device library." : lib.study ?
                        "Use Save offline on a tone, album or playlist. Only verified copies appear here." :
                        "Imported originals already live in Library. Downloads is reserved for copies you choose to keep from a connected library."));
                gap(page, 18);
                page.addView(openLibrary());
                return;
            }
            gap(page, 10);
        } else {
            if (!lib.study && !lib.connected) page.addView(action("Add music", ADD, true, this::pickFiles));
            importStatus();
            if (lib.tracks.isEmpty()) {
                section(page, "Your collection starts here");
                span(page, detail("Choose unprotected audio on this device. The files you select stay unchanged."));
                return;
            }
            gap(page, 12);
        }
        String chosen = offline ? downloadFilter : filter;
        ViewGroup types = actionRows(6);
        for (String category : offline ? new String[]{"Albums", "Artists", "Playlists", "Tracks"} :
                new String[]{"Albums", "Artists", "Tracks", "Favourites"}) {
            TextView item = action(category, null, category.equals(chosen), () -> {
                if (offline) downloadFilter = category; else filter = category;
                pageLimit = 48;
                render(false);
            });
            item.setSelected(category.equals(chosen));
            types.addView(item);
        }
        span(page, types);
        gap(page, 14);
        query(offline, false);
    }

    private void query(boolean offline, boolean global) {
        String category = global ? "Tracks" : offline ? downloadFilter : filter;
        LibrarySearch.Source source = LibrarySearch.Source.browse(lib, offline, category.equals("Favourites"),
                global || category.equals("Playlists"));
        String hint = global ? "Search your music" : offline ? "Search downloads" : "Search library";
        searchBox(hint, source, global, (target, matches) ->
                listing(target, matches, offline, category, global));
    }

    private void searchBox(String hint, LibrarySearch.Source source, boolean showFilters,
                           BiConsumer<LinearLayout, LibrarySearch.Result> show) {
        LinearLayout searchRow = row(), target = column();
        Library scope = lib;
        ImageView clear = icon(CLOSE, "Clear search", () -> {
            if (searchField != null) { searchField.setText(""); searchField.requestFocus(); }
        });
        Consumer<String> changed = text -> {
            if (searchField == null || searchField.getParent() != searchRow || scope != app.library) return;
            pageLimit = 48;
            afterResults = null;
            queryText(text);
            showResults(target, source, clear, show);
        };
        searchField = field(hint, queryText(), changed);
        EditText field = searchField;
        field.setContentDescription(hint);
        grow(searchRow, field);
        searchRow.addView(clear);
        span(page, searchRow);
        if (showFilters) {
            gap(page, 9);
            ViewGroup chips = actionRows(7);
            for (String label : new String[]{"Artist","Album","Title","Genre","Year","Codec","Format"}) {
                String prefix = label.toLowerCase(Locale.ROOT) + ":";
                chips.addView(action(label, null, false, () -> {
                    if (field != searchField) return;
                    String already = field.getText().toString().trim();
                    field.setText((already.isEmpty() ? "" : already + " ") + prefix);
                    field.requestFocus();
                    field.setSelection(field.length());
                    getSystemService(android.view.inputmethod.InputMethodManager.class)
                            .showSoftInput(field, android.view.inputmethod.InputMethodManager.SHOW_IMPLICIT);
                }));
            }
            span(page, chips);
        }
        gap(page, 12);
        span(page, target);
        showResults(target, source, clear, show);
    }

    private void showResults(LinearLayout target, LibrarySearch.Source source, ImageView clear,
                             BiConsumer<LinearLayout, LibrarySearch.Result> show) {
        TagSearch query = TagSearch.parse(queryText());
        clear.setVisibility(queryText().isEmpty() ? View.GONE : View.VISIBLE);
        target.removeAllViews();
        if (query.error != null) {
            finder.retire();
            TextView message = text(query.error, 15, 600, theme.danger);
            message.setAccessibilityLiveRegion(View.ACCESSIBILITY_LIVE_REGION_POLITE);
            span(target, message);
            return;
        }
        EditText field = searchField;
        if (!query.empty()) span(target, detail("Searching locally…"));
        finder.run(app, source, query, matches -> {
            if (isFinishing() || isDestroyed() || field != searchField || target.getParent() != page) return;
            target.removeAllViews();
            show.accept(target, matches);
            if (afterResults != null) { afterResults.run(); afterResults = null; }
        });
    }
    private void noMatches(LinearLayout target) {
        TextView label = title("No matches", 21);
        label.setAccessibilityLiveRegion(View.ACCESSIBILITY_LIVE_REGION_POLITE);
        span(target, label);
        gap(target, 8);
        span(target, detail("Try a title, artist or album. Use quotes for phrases, year:1990-1999 for a range or format:flac for a file format."));
    }
    private static String trackCount(int count) {
        return count + (count == 1 ? " track" : " tracks");
    }
    private void resultCount(LinearLayout target, int count) {
        TextView status = text(count + (count == 1 ? " match" : " matches"), 15, 650, theme.detail);
        status.setAccessibilityLiveRegion(View.ACCESSIBILITY_LIVE_REGION_POLITE);
        span(target, status);
        gap(target, 8);
    }
    private void listing(LinearLayout target, LibrarySearch.Result matches, boolean offline,
                         String category, boolean global) {
        List<Track> found = matches.records;
        boolean filtered = matches.filtered();
        if (global && filtered || category.equals("Playlists")) {
            if (global && !matches.collections.isEmpty()) {
                span(target, title("Playlists", 21));
                gap(target, 6);
            }
            showPlaylists(target, matches);
            if (category.equals("Playlists")) {
                if (matches.collections.isEmpty()) {
                    if (filtered) noMatches(target);
                    else span(target, detail("No playlists with matching offline tracks."));
                }
                return;
            }
        }
        if (found.isEmpty()) {
            if (target.getChildCount() == 0) {
                if (filtered) noMatches(target);
                else {
                    span(target, title("Nothing here yet", 21));
                    gap(target, 8);
                    span(target, detail("Choose another collection or add music."));
                }
            }
            return;
        }
        if (global && filtered && !matches.collections.isEmpty()) section(target, "Tracks");
        if (filtered) resultCount(target, found.size());
        if (category.equals("Albums")) {
            List<Track> albums = uniqueAlbums(found, pageLimit + 1);
            int columns = largeText ? 1 : Math.min(5, Math.max(2, contentWidth / 156));
            int side = Math.min(240, (contentWidth - (columns - 1) * 14) / columns);
            LinearLayout line = null;
            for (int i = 0; i < Math.min(pageLimit, albums.size()); i++) {
                if (i % columns == 0) {
                    line = row(); line.setGravity(Gravity.TOP);
                    span(target, line); gap(target, 20);
                } else gap(line, 14);
                line.addView(albumTile(albums.get(i), side, offline), dp(side), WRAP_CONTENT);
            }
            more(target, albums.size());
            if (offline && !filtered) recommendations(target, null, true, false);
        } else if (category.equals("Artists")) {
            Map<String, List<String>> groups = new LinkedHashMap<>();
            for (Track t : found) groups.computeIfAbsent(t.artistID, k -> new ArrayList<>()).add(t.id);
            int shown = 0;
            for (List<String> group : groups.values()) {
                if (shown++ >= pageLimit) break;
                Track first = lib.tracks.get(group.get(0));
                span(target, option(first.artist(), trackCount(group.size()), () -> {
                    List<String> names = new ArrayList<>();
                    for (String id : group) names.add(lib.tracks.get(id).title());
                    choose(first.artist(), names, i -> songMenu(lib.tracks.get(group.get(i))));
                }));
            }
            more(target, groups.size());
        } else {
            List<String> ids = new ArrayList<>();
            for (Track t : found) ids.add(t.id);
            tracks(target, ids);
        }
    }
    private void more(LinearLayout parent, int count) {
        if (count <= pageLimit) return;
        parent.addView(action("Show more", null, false, () -> { pageLimit += 48; render(false); }));
    }
    private void tracks(LinearLayout parent, List<String> ids) {
        for (int i = 0; i < Math.min(pageLimit, ids.size()); i++) {
            Track t = lib.tracks.get(ids.get(i));
            String subtitle = t.artist();
            if (lib.unavailable.contains(t.id)) subtitle = "Original unavailable";
            else if (lib.damaged.contains(t.id)) subtitle = "Offline copy damaged";
            song(parent, t, subtitle, () -> play(Collections.singletonList(t.id)), () -> songMenu(t), null);
        }
        more(parent, ids.size());
    }
    private void song(LinearLayout parent, Track track, String subtitle, Runnable tap, Runnable menu, Runnable quickAdd) {
        song(parent, track, subtitle, tap, menu, quickAdd, null, 0, 0, false);
    }
    private void song(LinearLayout parent, Track track, String subtitle, Runnable tap, Runnable menu, Runnable quickAdd,
                      Library.Entry occurrence, int position, int total, boolean current) {
        song(parent, track, subtitle, tap, menu, quickAdd, occurrence, position, total, current, null, false);
    }
    private void song(LinearLayout parent, Track track, String subtitle, Runnable tap, Runnable menu, Runnable quickAdd,
                      Library.Entry occurrence, int position, int total, boolean current, String explanation,
                      boolean qualifyActions) {
        String place = position + " of " + total;
        String spoken = track.title() + (occurrence == null ? "" : ", " + place);
        LinearLayout line = row();
        inset(line, 0, 6);
        LinearLayout trackButton = row();
        trackButton.addView(cover(track, 52));
        gap(trackButton, 12);
        LinearLayout metadata = pair(track.title(), occurrence == null ? subtitle : place + " · " + subtitle);
        boolean missing = retired(occurrence);
        String facts = missing ? "Saved copy unavailable" : songLabels.format(track);
        if (explanation != null) {
            gap(metadata, 3); span(metadata, text(explanation, 14, 530, theme.accent));
        }
        if (!facts.isEmpty()) {
            gap(metadata, 3); span(metadata, text(facts, 13, 580, theme.detail));
        }
        grow(trackButton, metadata);
        activate(trackButton, (current ? "Open Now Playing, " : "Play ") + spoken + ". " + subtitle +
                (explanation == null ? "" : ". " + explanation) + (facts.isEmpty() ? "" : ". " + facts), tap);
        if (missing && !current) unavailable(trackButton, "Saved copy unavailable");
        grow(line, trackButton);
        String actionSubject = qualifyActions ? spoken + ", " + track.artist() : spoken;
        LinearLayout buttons = line;
        if (quickAdd != null && largeText) {
            buttons = column();
            line.addView(buttons, dp(48), WRAP_CONTENT);
        }
        if (quickAdd != null) {
            buttons.addView(icon(ADD, "Add " + actionSubject, quickAdd));
            if (largeText) gap(buttons, 4);
        }
        ImageView actions = missing && current ? icon(LIBRARY, "Open Library", () -> destination(1)) :
                icon(MORE, "Actions for " + actionSubject, menu);
        if (occurrence != null) {
            trackButton.setTag(android.util.Pair.create(occurrence.uid, false));
            actions.setTag(android.util.Pair.create(occurrence.uid, true));
        }
        buttons.addView(actions);
        span(parent, line);
    }
    private void album() {
        Track t = lib.tracks.get(selected());
        if (t == null) { span(page, detail("Album unavailable")); return; }
        List<String> ids = albumTracks(t);
        int side = Math.min(252, contentWidth - 24);
        page.addView(cover(t, side));
        section(page, t.album());
        span(page, detail(t.artist() + (t.year > 0 ? " · " + t.year : "") + " · " + trackCount(ids.size())));
        gap(page, 14);
        if (savedContext()) {
            Set<String> ready = lib.ready();
            ids.removeIf(id -> !ready.contains(id));
            span(page, detail(ids.size() + " of " + albumTracks(t).size() + " ready here"));
        }
        batchActions(page, ids, savedContext() ? null : "album/" + t.albumGroup());
        tracks(page, ids);
    }

    private void batchActions(LinearLayout parent, List<String> ids, String pin) {
        if (ids.isEmpty()) return;
        LinearLayout buttons = row();
        buttons.addView(action("Play", PLAY, true, () -> play(ids))); gap(buttons, 8);
        buttons.addView(action("Add to playlist", ADD, false, () -> destinationPicker(ids))); gap(buttons, 8);
        buttons.addView(action("Queue", QUEUE, false, () -> {
            boolean saved = savedContext();
            java.util.function.BooleanSupplier valid = retainedGuard(saved);
            choose("Add to queue", Arrays.asList("Play next", "Add to end"), i -> {
                if (valid.getAsBoolean()) enqueue(ids, i == 0, saved);
            });
        }));
        // Measure the actual labels. A hidden horizontal action is hard to discover at large text sizes.
        buttons.measure(View.MeasureSpec.UNSPECIFIED, View.MeasureSpec.UNSPECIFIED);
        if (buttons.getMeasuredWidth() > dp(contentWidth)) {
            buttons.setOrientation(LinearLayout.VERTICAL);
            for (int i = 0; i < buttons.getChildCount(); i += 2) {
                buttons.getChildAt(i).getLayoutParams().width = android.view.ViewGroup.LayoutParams.MATCH_PARENT;
            }
        }
        span(parent, buttons);
        if (lib.study && pin != null) {
            List<String> kept = lib.pins.get(pin);
            if (kept == null) {
                span(parent, option("Save offline", "Keep verified copies in Downloads.", () -> app.retain(pin, ids)));
            } else {
                if (!kept.equals(ids) && !savedContext()) {
                    span(parent, option("Update offline snapshot", "Replace the saved track list after verification.",
                            () -> app.retain(pin, ids)));
                }
                span(parent, option("Remove offline snapshot", "Other saved copies stay available.", () -> removePin(pin)));
            }
        }
        gap(parent, 12);
    }
    private void songMenu(Track t) { songMenu(t, savedContext()); }
    private void songMenu(Track t, boolean saved) { songMenu(t, saved, null); }
    private void songMenu(Track t, boolean saved, Library.Entry origin) {
        boolean active = origin != null && lib.queue.current() == origin;
        java.util.function.BooleanSupplier valid = retainedGuard(lib.study);
        String key = "track/" + t.id;
        List<String> ids = Collections.singletonList(t.id);
        List<String> labels = new ArrayList<>(Arrays.asList("Add to playlist", "Play now", "Play next",
                "Add to end", lib.favourites.contains(t.id) ? "Remove favourite" : "Favourite",
                "Open album", "Audio details"));
        labels.add(lib.hidden.contains(t.id) ? "Include in mixes" : "Hide from mixes");
        if (lib.study) labels.add(lib.damaged.contains(t.id) ? "Repair offline copy" :
                lib.pins.containsKey(key) ? "Remove offline copy" : "Save offline");
        if (lib.allowsMix(t, saved)) labels.add("Make a Song Mix");
        choose(t.title(), labels, index -> {
            if (lib.tracks.get(t.id) != t || !valid.getAsBoolean()) return;
            if (origin != null && (!lib.queue.entries.contains(origin) ||
                    active != (lib.queue.current() == origin) || origin.savedDigest != null && !lib.available(origin))) {
                notice("The queue or saved copy changed. Open the song again.");
                return;
            }
            if (labels.get(index).equals("Make a Song Mix")) { openSongMix(t, saved); return; }
            switch (index) {
                case 0: destinationPicker(ids); break;
                case 1: play(ids, saved); break;
                case 2: enqueue(ids, true, saved); break;
                case 3: enqueue(ids, false, saved); break;
                case 4: favourite(t); break;
                case 5: openAlbum(t.id, saved); break;
                case 6: details(t); break;
                case 7:
                    if (!lib.hidden.remove(t.id)) lib.hidden.add(t.id);
                    app.changed();
                    break;
                case 8:
                    if (!lib.damaged.contains(t.id) && lib.pins.containsKey(key)) removePin(key);
                    else app.retain(key, ids);
            }
        });
    }
    private void favourite(Track track) {
        if (!lib.favourites.remove(track.id)) lib.favourites.add(track.id);
        app.changed();
    }
    private void details(Track t) {
        String delivery = t == lib.current() && player.delivered != null ? player.delivered :
                lib.damaged.contains(t.id) ? "Damaged offline copy" :
                lib.ready().contains(t.id) ? "Verified offline tone available" :
                t.study() ? "Generated on request" : lib.unavailable.contains(t.id) ?
                "Original unavailable" : t.remote ? "Online · checked when you play" : "Imported original";
        boolean current = t == lib.current();
        int sourceRate = current && player.sound.rate > 0 ? player.sound.rate : t.labelRate;
        String rate = t.study() ? "" : sourceRate == 0 ? " · rate unknown" : " · " + sourceRate + " Hz";
        message("Audio details", "Source\n" + (t.study() ? "Test WAV · " : "") +
                (t.codec.isEmpty() ? "Unknown" : t.codec) +
                (t.container.isEmpty() || t.study() ? "" : " · " + t.container) + rate + "\n\nDelivery\n" + delivery +
                (current ? "\n\nTransition\n" + player.transition() : "") +
                "\n\nProcessing\n" + (current ? player.sound.processing() : "Check during playback") +
                "\nAndroid playback without app normalization or fades." +
                "\n\nOutput\n" + (current ? player.sound.outputDescription() : "No active route for this recording") +
                ". Output format and resampling are unverified.");
    }
    private void unavailableSelection() {
        notice(lib.study ? "A tone is unavailable. Check Downloads for repairs." :
                lib.connected ? "The selection changed. Open the library again." :
                "An original is unavailable. Add it again from Library.");
    }
    private void play(List<String> ids) { play(ids, savedContext()); }
    private void play(List<String> ids, boolean saved) {
        if (ids.isEmpty()) return;
        List<String> batch = new ArrayList<>(ids);
        java.util.function.BooleanSupplier valid = retainedGuard(saved);
        Runnable replace = () -> {
            if (!currentMix(batch, saved)) return;
            Map<String, String> binding = saved ? lib.savedEdition(batch) : null;
            if (saved && binding == null) { notice("These saved copies are no longer available."); return; }
            if (!player.replace(batch, binding)) { unavailableSelection(); return; }
            app.collectUnused();
        };
        if (lib.queue.upcoming(false).isEmpty()) replace.run();
        else {
            Library.Entry selected = lib.queue.current();
            choose("Keep your Up Next?", Arrays.asList("Play next", "Add to end", "Replace queue"), index -> {
                if (!valid.getAsBoolean()) return;
                if (selected != lib.queue.current()) { notice("Up Next changed. Try again."); return; }
                if (index == 2) replace.run(); else enqueue(batch, index == 0, saved);
            });
        }
    }
    private void enqueue(List<String> ids, boolean next) { enqueue(ids, next, savedContext()); }
    private void enqueue(List<String> ids, boolean next, boolean saved) {
        if (!currentMix(ids, saved)) return;
        Map<String, String> binding = saved ? lib.savedEdition(ids) : null;
        if (saved && binding == null) { notice("These saved copies are no longer available."); return; }
        if (!lib.acceptsQueue(ids, binding)) { unavailableSelection(); return; }
        player.capture();
        lib.queue.add(ids, next, binding);
        player.cancelBoundary();
        app.changed();
        notice("Added to Up Next");
    }
    private void playlists() {
        page.addView(action("New playlist", ADD, true, () -> newPlaylist(Collections.emptyList())));
        if (listUndo != null && !lib.playlists.containsKey(listUndo.key)) {
            gap(page, 10);
            page.addView(action("Undo deletion", null, false, this::undoPlaylist));
        }
        if (lib.playlists.isEmpty()) {
            section(page, "Collect songs you love");
            span(page, detail("Make a playlist here or start one from a song’s actions."));
        } else {
            section(page, lib.connected ? "This session" : "On this device");
            LibrarySearch.Source source = LibrarySearch.Source.browse(lib, false, false, true);
            searchBox("Search playlists or songs", source, false, (target, result) -> {
                if (result.collections.isEmpty()) noMatches(target);
                else {
                    if (result.filtered()) resultCount(target, result.collections.size());
                    showPlaylists(target, result);
                }
            });
        }
    }
    private void showPlaylists(LinearLayout parent, LibrarySearch.Result result) {
        int shown = 0;
        for (LibrarySearch.Edition edition : result.collections) {
            if (shown++ >= pageLimit) break;
            LinearLayout line = row();
            inset(line, 0, 9);
            if (!edition.entries.isEmpty()) {
                line.addView(cover(lib.tracks.get(edition.entries.get(0).id), 63)); gap(line, 14);
            }
            String status = edition.offline ? edition.availability() :
                    trackCount(edition.total);
            boolean bySongs = result.byContents.contains(edition.key);
            if (bySongs) status += " · Matching songs";
            grow(line, pair(edition.heading(), status));
            disclose(line);
            activate(line, edition.heading() + ". " + status, () -> openPlaylist(edition, bySongs));
            span(parent, line);
        }
        if (result.collections.size() > pageLimit) parent.addView(action("More playlists", null, false, () -> {
            pageLimit += 48; render(false);
        }));
    }
    private void playlist() {
        LibrarySearch.Edition edition = LibrarySearch.Edition.get(lib, selected(), savedContext());
        if (edition == null || edition.snapshot != routes.peek().snapshot) {
            span(page, detail(savedContext() ? "This edition changed. Open Downloads again." : "Playlist unavailable."));
            return;
        }
        Library.Playlist list = lib.playlists.get(edition.key);
        span(page, title(edition.heading(), 27));
        gap(page, 6);
        span(page, detail(edition.offline ? edition.availability() :
                (lib.connected ? "This session" : "On this device") + " · " + trackCount(edition.total)));
        gap(page, 12);
        LibrarySearch.Source source = LibrarySearch.Source.within(lib, edition);
        searchBox(edition.offline ? "Search saved tracks" : "Search this playlist", source, false, (target, result) -> {
            List<String> ids = result.ids();
            if (result.filtered()) {
                if (ids.isEmpty()) {
                    noMatches(target);
                    if (!edition.offline) { gap(target, 14); playlistControls(target, list); }
                    return;
                }
                resultCount(target, ids.size());
            }
            batchActions(target, ids, edition.offline || result.filtered() ? null : "playlist/" + edition.key);
            if (!edition.offline) playlistControls(target, list);
            if (ids.isEmpty()) {
                span(target, detail(edition.offline ? "No saved tracks are ready." :
                        "Add songs from your library to start this playlist."));
            }
            int sourceIndex = -1;
            for (int i = 0; i < Math.min(pageLimit, ids.size()); i++) {
                sourceIndex = result.filtered() ? result.positions.nextSetBit(sourceIndex + 1) : i;
                Library.Entry entry = edition.entries.get(sourceIndex);
                Track track = result.records.get(i);
                final int position = i;
                Runnable actions = edition.offline ? () -> songMenu(track, true) : () -> editOccurrence(list, entry, result.positions);
                song(target, track, track.artist(), () -> play(ids.subList(position, ids.size()), edition.offline),
                        actions, null, entry, edition.ordinal(sourceIndex), edition.total, false);
            }
            more(target, ids.size());
            if (!edition.offline && !result.filtered()) recommendations(target, list, false, false);
        });
    }
    private void playlistControls(LinearLayout target, Library.Playlist list) {
        ViewGroup actions = actionRows(8);
        actions.addView(action("Add songs", ADD, false, () -> selectTracks(list)));
        actions.addView(action("Edit", MORE, false, () -> {
            Library.Playlist shown = list.copy();
            java.util.function.BooleanSupplier current = () -> {
                if (lib.playlists.get(list.key) == list && shown.name.equals(list.name) &&
                        shown.entries.equals(list.entries)) return true;
                notice("The playlist changed. Open Edit again.");
                return false;
            };
            choose(shown.name, Arrays.asList("Rename", "Delete playlist"), i -> {
                if (!current.getAsBoolean()) return;
                if (i == 0) prompt("Rename playlist", shown.name, name -> {
                    if (!current.getAsBoolean()) return;
                    listUndo = shown;
                    list.rename(name);
                    app.changed();
                });
                else confirm("Delete “" + shown.name + "”?",
                        "Only the playlist will be removed. Songs and offline snapshots stay here.", "Delete playlist", () -> {
                    if (!current.getAsBoolean()) return;
                    listUndo = shown;
                    lib.playlists.remove(list.key);
                    back();
                    app.changed();
                });
            });
        }));
        if (listUndo != null && listUndo.key.equals(list.key)) {
            TextView undo = action("Undo", null, false, this::undoPlaylist);
            undo.setTag(UNDO_FOCUS);
            actions.addView(undo);
        }
        span(target, actions); gap(target, 12);
    }
    private void editOccurrence(Library.Playlist list, Library.Entry entry, BitSet matches) {
        android.util.Pair<String, Boolean> key = android.util.Pair.create(entry.uid, true);
        View opener = scroll.findViewWithTag(key);
        boolean restore = opener != null && (opener.isFocused() ||
                getSystemService(android.view.accessibility.AccessibilityManager.class).isTouchExplorationEnabled());
        Track track = lib.tracks.get(entry.id);
        List<Library.Entry> entries = list == null ? lib.queue.entries : list.entries;
        int index = Library.locate(entries, entry.uid);
        int start = list == null ? lib.queue.index + 1 : 0;
        List<String> choices = new ArrayList<>();
        if (index > start) choices.add("Move up");
        if (index + 1 < entries.size()) choices.add("Move down");
        choices.add(list == null ? "Remove from queue" : "Remove from playlist");
        choices.add("Song actions");
        choose(track.title(), choices, i -> {
            String choice = choices.get(i);
            if (choice.equals("Song actions")) { songMenu(track, entry.savedDigest != null, entry); return; }
            int step = choice.equals("Move up") ? -1 : choice.equals("Move down") ? 1 : 0;
            // Capture the adjacent match before removing its sibling. A search can hide
            // intervening rows, and duplicate titles cannot identify an occurrence.
            String neighbour = null;
            if (restore && matches != null && step == 0) {
                int next = matches.nextSetBit(index + 1);
                if (next < 0) next = matches.previousSetBit(index - 1);
                if (next >= 0 && next < entries.size()) neighbour = entries.get(next).uid;
            }
            if (list == null) {
                player.capture();
                if (!lib.queue.editUpcoming(entry.uid, step)) { notice("Queue changed. Try again."); return; }
                player.cancelBoundary();
            } else {
                if (lib.playlists.get(list.key) != list) return;
                listUndo = list.copy();
                Library.edit(entries, entry.uid, step);
            }
            if (restore) {
                int firstEditable = list == null ? lib.queue.index + 1 : 0;
                int nearest = Math.min(index, entries.size() - 1);
                if (step != 0) menuFocus = key;
                else if (matches != null) menuFocus = neighbour == null ?
                        UNDO_FOCUS : android.util.Pair.create(neighbour, true);
                else menuFocus = nearest >= firstEditable ?
                        android.util.Pair.create(entries.get(nearest).uid, true) : UNDO_FOCUS;
            }
            app.changed();
        });
    }
    private void undoPlaylist() {
        if (listUndo == null) return;
        lib.playlists.put(listUndo.key, listUndo);
        listUndo = null;
        app.changed();
    }
    private void selectTracks(Library.Playlist list) {
        if (lib.tracks.isEmpty()) { destination(1); return; }
        List<Track> tracks = new ArrayList<>(lib.tracks.values());
        List<String> ids = new ArrayList<>();
        String[] labels = new String[tracks.size()];
        for (int i = 0; i < tracks.size(); i++) labels[i] = tracks.get(i).title() + " · " + tracks.get(i).artist();
        AlertDialog picker = show(builder().setTitle("Add songs").setMultiChoiceItems(labels, null, (d, i, selected) -> {
            String id = tracks.get(i).id;
            if (selected) ids.add(id); else ids.remove(id);
        }).setPositiveButton("Add", null).setNegativeButton("Cancel", null));
        dialogAction(picker, AlertDialog.BUTTON_POSITIVE, () -> {
            if (!ids.isEmpty() && lib.playlists.get(list.key) == list) addTo(list, new ArrayList<>(ids));
        });
    }
    private void destinationPicker(List<String> ids) {
        List<String> batch = new ArrayList<>(ids);
        LinearLayout options = column();
        inset(options, 18, 6);
        List<Library.Playlist> lists = new ArrayList<>(lib.playlists.values());
        Collections.reverse(lists);
        ListView results = new ListView(this);
        ArrayAdapter<String> names = new ArrayAdapter<>(builder().getContext(), android.R.layout.simple_list_item_1);
        results.setAdapter(names);
        List<Library.Playlist> matching = new ArrayList<>();
        Consumer<String> filterNames = query -> {
            names.clear(); matching.clear();
            String key = TagSearch.fold(query);
            for (Library.Playlist p : lists) {
                if (TagSearch.fold(p.name).contains(key)) {
                    names.add(p.name); matching.add(p);
                }
            }
        };
        if (!lists.isEmpty()) span(options, field("Find a playlist", "", filterNames));
        filterNames.accept("");
        options.addView(results, MATCH_PARENT, Math.min(dp(255), dp(62 * lists.size())));
        AlertDialog picker = show(builder().setTitle("Add " + trackCount(batch.size()))
                .setView(options).setPositiveButton("New playlist", null).setNegativeButton("Cancel", null));
        dialogAction(picker, AlertDialog.BUTTON_POSITIVE, () -> newPlaylist(batch));
        results.setOnItemClickListener((parent, view, position, id) -> {
            if (position < 0 || position >= matching.size() || !consumeDialog(picker, results)) return;
            Library.Playlist target = matching.get(position);
            if (lib.playlists.get(target.key) == target) addTo(target, batch);
        });
    }
    private void addTo(Library.Playlist list, List<String> batch) {
        Set<String> encountered = new HashSet<>(list.ids());
        int repeats = 0;
        for (String id : batch) if (!encountered.add(id)) repeats++;
        Consumer<Boolean> place = skip -> {
            if (lib.playlists.get(list.key) != list) return;
            listUndo = list.copy();
            int n = list.append(batch, skip);
            if (n > 0) app.changed();
            notice(n + " added to " + list.name);
        };
        if (repeats == 0) place.accept(false);
        else choose(repeats + (repeats == 1 ? " repeated track" : " repeated tracks"),
                Arrays.asList("Add again", "Skip existing"), index -> place.accept(index == 1));
    }
    private void newPlaylist(List<String> ids) {
        prompt("New playlist", "", name -> {
            Library.Playlist list = lib.create(name, ids);
            app.save();
            if (here() == Page.PLAYLISTS) push(Page.PLAYLIST, list.key);
            else { app.publish(); notice("Created " + list.name); }
        });
    }
    private void queue() {
        Library.Queue q = lib.queue;
        Library.Queue.Undo operation = q.undo();
        if (operation != null) {
            TextView undo = action("Undo queue change", null, false, () -> {
                if (lib.queue != q || operation != q.undo()) return;
                player.capture();
                if (q.restore(operation)) app.changed();
            });
            undo.setTag(UNDO_FOCUS);
            page.addView(undo);
        }
        if (lib.current() == null) {
            section(page, "Your queue is empty");
            page.addView(openLibrary()); return;
        }
        section(page, "Current");
        Track current = lib.current();
        song(page, current, current.artist(), () -> push(Page.NOW), () -> songMenu(current, q.current().savedDigest != null, q.current()),
                null, q.current(), q.index + 1, q.entries.size(), true);
        ViewGroup actions = actionRows(8);
        actions.addView(action("Save queue", ADD, false, this::saveQueue));
        if (q.entries.size() > q.index + 2 || !q.original.isEmpty()) {
            actions.addView(action(q.original.isEmpty() ? "Shuffle" : "Restore order", null,
                    !q.original.isEmpty(), () -> {
                        player.capture();
                        q.shuffle(new Random()); player.cancelBoundary(); app.changed();
                    }));
        }
        actions.addView(action("Repeat · " + new String[]{"Off", "All", "One"}[q.repeat], null, q.repeat != 0,
                () -> { q.repeat = (q.repeat + 1) % 3; player.cancelBoundary(); app.changed(); }));
        span(page, actions);
        section(page, "Next");
        if (q.entries.size() == q.index + 1) span(page, detail("No upcoming tracks."));
        for (int i = q.index + 1; i < Math.min(q.index + 1 + pageLimit, q.entries.size()); i++) {
            if (i == q.index + 2) section(page, "Later");
            Library.Entry entry = q.entries.get(i);
            Track t = lib.tracks.get(entry.id);
            song(page, t, t.artist(), () -> {
                if (lib.dispatchable(entry)) player.jump(entry.uid);
                else notice("Recording unavailable. Check the original or saved copy.");
            }, () -> editOccurrence(null, entry, null),
                    null, entry, i + 1, q.entries.size(), false);
        }
        more(page, q.entries.size() - q.index - 1);
        if (q.entries.size() > q.index + 1) {
            page.addView(action("Clear upcoming", null, false, () -> {
                player.capture(); q.clearUpcoming(); player.cancelBoundary(); app.changed();
            }));
        }
        List<String> history = lib.history.finished((int)day);
        if (!history.isEmpty()) {
            section(page, "Finished tracks");
            Collections.reverse(history);
            tracks(page, history);
        }
    }
    private void saveQueue() {
        List<String> options = new ArrayList<>();
        options.add("Current and upcoming");
        if (!lib.queue.upcoming(false).isEmpty()) options.add("Upcoming only");
        List<String> finished = lib.history.finished((int)day);
        if (!finished.isEmpty()) options.add("Finished, current and upcoming");
        choose("Include in playlist", options, i -> {
            String label = options.get(i);
            List<String> ids = new ArrayList<>();
            if (label.startsWith("Finished")) ids.addAll(finished);
            ids.addAll(lib.queue.upcoming(!label.startsWith("Upcoming")));
            StringBuilder preview = new StringBuilder();
            for (String id : ids) preview.append(lib.tracks.get(id).title()).append('\n');
            confirm("Save " + trackCount(ids.size()) + "?", preview.toString(), "Choose playlist", () -> destinationPicker(ids));
        });
    }

    private void nowPlaying() {
        Track t = lib.current();
        if (t == null) { span(page, detail("Nothing queued")); return; }
        LinearLayout split = box(wide);
        split.setGravity(Gravity.CENTER);
        if (wide) split.setMinimumHeight(dp(height - 148));
        int side = wide ? Math.max(190, Math.min(374, (int)Math.min(contentWidth * .44f, height * .56f))) :
                Math.min(contentWidth - 28, Math.max(198, Math.min(330, (int)(height * .36f))));
        ImageView art = cover(t, side);
        art.setElevation(theme.solid ? 0 : dp(7));
        split.addView(art);
        gap(split, wide ? 28 : 20);
        LinearLayout panel = column();
        LinearLayout track = row();
        LinearLayout meta = column();
        span(meta, title(t.title(), 27)); gap(meta, 4);
        span(meta, text(t.artist() + " · " + t.album(), 16, 500, theme.detail));
        Library.Entry playingEntry = lib.queue.current();
        boolean missing = retired(playingEntry);
        String facts = missing ? "Saved copy unavailable" : songLabels.format(t);
        if (!facts.isEmpty()) {
            gap(meta, 5);
            TextView label = text(facts, 14, 570, missing ? theme.danger : theme.detail);
            if (missing) label.setAccessibilityLiveRegion(View.ACCESSIBILITY_LIVE_REGION_POLITE);
            span(meta, label);
        }
        grow(track, meta);
        boolean saved = lib.favourites.contains(t.id);
        ImageView heart = icon(saved ? SAVED : HEART, saved ? "Remove favourite" : "Favourite", () -> favourite(t));
        heart.setSelected(saved);
        track.addView(heart);
        span(panel, track);
        gap(panel, 10);
        if (missing) {
            span(panel, openLibrary());
            gap(panel, 10);
        }
        seek = new SeekBar(this);
        seek.setContentDescription("Playback position");
        seek.setMax(t.durationMs);
        seek.setProgress(player.position());
        styleSlider(seek);
        String currentID = player.occurrence();
        if (missing) unavailable(seek, "Saved copy unavailable");
        else seek.setOnSeekBarChangeListener(new SeekBar.OnSeekBarChangeListener() {
            public void onProgressChanged(SeekBar bar, int progress, boolean user) {
                if (!user || !currentID.equals(player.occurrence())) return;
                elapsed.setText(time(progress));
                if (!scrubbing) player.seek(progress);
            }
            public void onStartTrackingTouch(SeekBar bar) { scrubbing = true; }
            public void onStopTrackingTouch(SeekBar bar) {
                scrubbing = false;
                if (currentID.equals(player.occurrence())) player.seek(bar.getProgress());
            }
        });
        panel.addView(seek, MATCH_PARENT, dp(48));
        LinearLayout times = row();
        elapsed = detail(time(player.position()));
        elapsed.setTypeface(Typeface.MONOSPACE);
        grow(times, elapsed);
        TextView duration = detail(time(t.durationMs)); duration.setTypeface(Typeface.MONOSPACE);
        times.addView(duration);
        span(panel, times);
        gap(panel, 12);
        LinearLayout controls = row();
        glass(controls, 42);
        inset(controls, 8, 8);
        ImageView previous = icon(PREVIOUS, "Previous or restart", player::previous);
        if (missing && (player.position() > 3000 || !lib.dispatchable(player.adjacent(false)))) {
            unavailable(previous, "Saved copy unavailable");
        }
        grow(controls, previous);
        controls.addView(playButton(true));
        ImageView next = icon(NEXT, "Next", player::next);
        if (!player.canNext()) {
            next.setEnabled(false);
            next.setClickable(false);
            next.setFocusable(false);
            next.setStateDescription(player.adjacent(true) == null ? "End of queue" : "Next recording unavailable");
            next.setImageDrawable(new Glyph(NEXT, theme.seekRemaining, dp(24)));
        }
        grow(controls, next);
        span(panel, controls);
        if (player.wanted && !player.hasStarted()) span(panel, detail("Preparing audio…"));
        gap(panel, 12);
        ViewGroup tools = actionRows(8);
        tools.addView(action("Up Next", QUEUE, false, () -> push(Page.QUEUE)));
        if (!missing) {
            tools.addView(action("Add", ADD, false, () -> destinationPicker(Collections.singletonList(t.id))));
            tools.addView(icon(MORE, "Song actions", () -> songMenu(t, playingEntry.savedDigest != null, playingEntry)));
        }
        soundBypass = icon(EQ, "Enable equalizer", player.sound::toggle);
        tools.addView(soundBypass);
        span(panel, tools);
        if (!missing) span(panel, option("Audio details", t.study() ? "Generated test tone" :
                t.remote ? "Online recording" : "Imported recording", () -> details(t)));
        timerText = detail(player.sleepMode == null ? "Off" : player.sleepMode);
        LinearLayout timer = row();
        inset(timer, 6, 10);
        LinearLayout timerLabels = column();
        span(timerLabels, text("Sleep timer", 16, 620, theme.text));
        gap(timerLabels, 3);
        span(timerLabels, timerText);
        grow(timer, timerLabels);
        disclose(timer);
        activate(timer, "Sleep timer. " + timerText.getText(), this::sleep);
        span(panel, timer);
        soundOption(panel);
        if (wide) grow(split, panel); else span(split, panel);
        span(page, split);
    }
    private static String time(int ms) {
        int seconds = Math.max(0, ms / 1000);
        return String.format(Locale.getDefault(), "%d:%02d", seconds / 60, seconds % 60);
    }
    private void sleep() {
        List<String> choices = new ArrayList<>(Arrays.asList("15 minutes", "30 minutes", "End of track", "End of album"));
        if (player.sleepMode != null) choices.add("Cancel timer");
        String occurrence = player.occurrence();
        choose("Sleep timer", choices, index -> {
            if (!occurrence.equals(player.occurrence())) { notice("Track changed. Choose again."); return; }
            if (index == 4) { player.cancelSleep(); app.publish(); }
            else player.armSleep(index == 0 ? 15 : index == 1 ? 30 : 0, index == 3);
        });
    }
    private String labelSummary() {
        List<String> enabled = new ArrayList<>();
        if (songLabels.explicit) enabled.add("Explicit");
        if (songLabels.codec) enabled.add("Codec");
        if (songLabels.quality) enabled.add("Quality");
        return enabled.isEmpty() ? "Off" : String.join(" · ", enabled);
    }
    private void labelPreferences() {
        span(page, detail("Choose what appears under song titles and in Now Playing. Only known source information is shown."));
        gap(page, 17);
        LinearLayout panel = column();
        glass(panel, 24); inset(panel, 13, 8);
        preference(panel, "Explicit content", "explicit", true);
        preference(panel, "Source codec", "codec", false);
        preference(panel, "Source quality", "quality", false);
        span(page, panel);
        gap(page, 18);
        span(page, detail("Explicit appears only for a declared advisory. Quality shows bit depth and sample rate when known, or bitrate when neither is available."));
        gap(page, 12);
        span(page, detail("These labels describe the recording. Check Audio details for the current playback path."));
    }
    private void settings() {
        span(page, option("Connected Services", "Manage library connections", () -> push(Page.SERVICES)));
        section(page, "Appearance");
        List<String> choices = Arrays.asList("System", "Light", "Dark");
        span(page, option("Theme", app.settings.getString("theme", "System"), () ->
                choose("Theme", choices, i -> {
                    app.settings.edit().putString("theme", choices.get(i)).apply(); render(false);
                })));
        preference("Artwork colours", "art", true);
        span(page, option("Song labels", labelSummary(), () -> push(Page.LABELS)));
        preference("Reduce motion", "reduceMotion", false);
        preference("Reduce transparency", "solid", false);
        preference("Increase contrast", "contrast", false);
        section(page, "Privacy");
        if (lib.history.prune((int)day)) app.save();
        span(page, option("Listening history", lib.history.enabled() ?
                "On · Tap to pause collection" : "Off · Tap to review", () -> {
            if (lib.history.enabled()) app.collectHistory(false);
            else if (app.writeFailed) notice("Retry saving before enabling history.");
            else confirm("Remember plays during this session?",
                    "Use qualifying plays from this library for suggestions. A play counts once after half the track or four minutes, whichever comes first. " +
                    "Keep up to 10,000 plays for 365 days on this device. Collection starts off after an app restart. Pause or clear anytime.",
                    "Turn on", () -> app.collectHistory(true));
        }));
        if (lib.history.count() > 0) {
            if (!lib.connected) span(page, option("Export play history", "Save a private JSON file on this device.",
                    () -> confirm("Export dates and play counts?",
                            "The file groups plays by recording without names, paths or identifiers. Dates and patterns may still be personal. Choose a private local folder.",
                            "Choose folder", this::exportPlays)));
            span(page, option("Clear listening history", lib.history.count() +
                    " qualifying plays in this library · Up to 365 days", () ->
                    confirm("Clear listening history?", "Favourites, playlists and hidden tracks stay here.",
                            "Clear history", () -> {
                                lib.history.clear(); player.restartObservation(); app.changed();
                            })));
        }
        if (!lib.hidden.isEmpty()) {
            span(page, option("Hidden from mixes", trackCount(lib.hidden.size()) + " · Review and restore", () -> {
                List<String> hidden = new ArrayList<>(lib.hidden);
                List<String> hiddenNames = new ArrayList<>();
                for (String id : hidden) {
                    Track track = lib.tracks.get(id);
                    hiddenNames.add(track.title() + " · " + track.artist());
                }
                choose("Include in mixes again", hiddenNames, i -> { lib.hidden.remove(hidden.get(i)); app.changed(); });
            }));
        }
        span(page, detail(lib.connected ?
                "Changes and local listening history last for this connection. The server receives requests for library, artwork and playback." :
                "Your library and listening history stay on this device. No listening data is uploaded."));
        section(page, "Playback");
        soundOption(page);
        if (lib.connected) return;
        span(page, option("Prepare next track", app.settings.getBoolean("prepareNext", true) ?
                "On · Link one verified local track when supported." : "Off · Start each track separately.", () -> {
            app.settings.edit().putBoolean("prepareNext", !app.settings.getBoolean("prepareNext", true)).apply();
            app.publish();
        }));
        section(page, "Library");
        if (lib.study) {
            span(page, option("Clear study cache", "Keeps downloads and the current track.", app::clearCache));
            span(page, option("Return to device library", "Keep this study separate from your music.", () -> changeSource(false)));
        } else {
            span(page, option("Explore the study", "18 synthetic tracks with generated test tones.", () -> changeSource(true)));
        }
        importStatus();
    }
    private void preference(String title, String key, boolean fallback) {
        preference(page, title, key, fallback);
    }
    private void preference(LinearLayout parent, String title, String key, boolean fallback) {
        boolean on = app.settings.getBoolean(key, fallback);
        LinearLayout line = row(); inset(line, 4, 8);
        grow(line, text(title, 16, 550, theme.text));
        TextView status = text(on ? "On" : "Off", 15, 650, on ? theme.accent : theme.detail);
        line.addView(status);
        line.setStateDescription(on ? "On" : "Off");
        activate(line, title, () -> {
            app.settings.edit().putBoolean(key, !on).apply(); render(false);
        });
        span(parent, line);
    }
    private void services() {
        section(page, "Plex");
        if (!lib.study && app.services != null) {
            app.services.render(this, page);
            return;
        }
        span(page, text("Disconnected", 17, 650, theme.text));
        gap(page, 6);
        span(page, detail(lib.study ? "Return to your device library to manage connections." :
                "Plex sign-in isn’t available in this Android build. You can still listen to files you add on this device."));
        gap(page, 22);
        if (lib.study) page.addView(action("Return to device library", LIBRARY, true, () -> changeSource(false)));
        else page.addView(action("Add music", ADD, true, this::pickFiles));
    }
    private void changeSource(boolean study) {
        if (app.cancelJob != null || app.writeFailed) {
            notice("Finish the current transfer or retry unsaved changes first.");
            return;
        }
        if (app.pending > 0) {
            Library source = lib;
            app.io.execute(() -> app.main.post(() -> {
                if (app.library == source && !isFinishing() && !isDestroyed()) app.open(study);
            }));
        } else app.open(study);
    }
    private void importStatus() {
        if (app.transfer == null && app.report == null) return;
        span(page, option(app.transfer != null ? "Transfer in progress" : "Transfer results",
                app.transfer != null ? app.transfer : app.report, () -> push(Page.TRANSFERS)));
    }
    private void transfers() {
        if (app.transfer != null) {
            span(page, detail(app.transfer));
            if (!app.transfer.startsWith("Clearing")) {
                page.addView(action("Stop transfer", CLOSE, false, () -> {
                    if (app.cancelJob != null) app.cancelJob.set(true);
                }));
            }
        } else if (app.report != null) span(page, detail(app.report));
        if (lib.study) {
            section(page, "Saved snapshots");
            for (String reason : lib.pins.keySet()) {
                List<String> ids = lib.pins.get(reason);
                if (ids.isEmpty()) continue;
                Track first = lib.tracks.get(ids.get(0));
                String name = reason.startsWith("album/") ? first.album() : first.title();
                if (reason.startsWith("playlist/")) {
                    Library.Playlist saved = lib.playlists.get(reason.substring("playlist/".length()));
                    name = lib.savedNames.getOrDefault(reason, saved == null ? "Saved playlist" : saved.name);
                }
                List<String> verified = new ArrayList<>(ids);
                verified.retainAll(lib.ready());
                span(page, option(name, verified.size() + " of " + ids.size() + " ready", () -> {
                    List<String> choices = new ArrayList<>();
                    if (!verified.isEmpty()) choices.add("Play ready tracks");
                    if (verified.size() != ids.size()) choices.add("Repair copies");
                    choices.add("Remove snapshot");
                    java.util.function.BooleanSupplier valid = retainedGuard(true);
                    choose("Offline snapshot", choices, i -> {
                        if (!valid.getAsBoolean() || lib.pins.get(reason) != ids) return;
                        String selected = choices.get(i);
                        if (selected.startsWith("Play")) play(verified);
                        else if (selected.startsWith("Repair")) app.retain(reason, ids);
                        else removePin(reason);
                    });
                }));
            }
        }
    }
    // The saved library is a bounded set of generated tones. A sheet may outlive
    // a refresh in another window. Equal bytes do not imply the same removal intent.
    private java.util.function.BooleanSupplier retainedGuard(boolean requested) {
        Library owner = lib;
        if (!requested || !owner.study) return () -> owner == app.library;
        Map<String, List<String>> pins = new HashMap<>(owner.pins);
        Map<String, String> digests = new HashMap<>(owner.digests);
        Set<String> damaged = new HashSet<>(owner.damaged);
        Map<String, Track> recordings = new HashMap<>(owner.tracks);
        return () -> {
            if (owner != app.library) return false;
            if (pins.size() == owner.pins.size() && pins.entrySet().stream()
                    .allMatch(entry -> owner.pins.get(entry.getKey()) == entry.getValue()) &&
                    digests.equals(owner.digests) && damaged.equals(owner.damaged) &&
                    recordings.equals(owner.tracks)) return true;
            notice("Downloads changed. Check the saved copy and try again.");
            return false;
        };
    }
    private void removePin(String key) {
        if (!lib.pins.containsKey(key)) return;
        Set<String> released = new HashSet<>(lib.pins.get(key));
        for (String pin : lib.pins.keySet()) if (!pin.equals(key)) released.removeAll(lib.pins.get(pin));
        java.util.function.BooleanSupplier valid = retainedGuard(true);
        String quantity = released.size() == 1 ? "1 unique copy" : released.size() + " unique copies";
        confirm("Remove offline copies?", quantity + " will no longer be retained. " +
                "Shared copies and your playlists stay here.", "Remove", () -> {
            if (valid.getAsBoolean()) app.unpin(key);
        });
    }
    @SuppressWarnings("deprecation") private void exportPlays() {
        if (lib.connected || lib.history.count() == 0) return;
        exportScope = lib;
        Intent save = new Intent(Intent.ACTION_CREATE_DOCUMENT).addCategory(Intent.CATEGORY_OPENABLE)
                .setType("application/json").putExtra(Intent.EXTRA_LOCAL_ONLY, true)
                .putExtra(Intent.EXTRA_TITLE, "RevAMPed-plays.json");
        try { startActivityForResult(save, EXPORT_PLAYS); }
        catch (ActivityNotFoundException unavailable) { exportScope = null; notice("A local file picker is required."); }
    }
    private void savePlays(int result, Intent data) {
        Library source = exportScope;
        exportScope = null;
        if (result != RESULT_OK || data == null || source == null || source != app.library || source.connected) return;
        Uri uri = data.getData();
        if (uri == null || !ContentResolver.SCHEME_CONTENT.equals(uri.getScheme()) || uri.getAuthority() == null) {
            notice("Choose a local document."); return;
        }
        ListeningHistory snapshot = source.history.copy();
        app.io.execute(() -> {
            boolean written = false;
            try {
                byte[] grouped = snapshot.export(ListeningHistory.today());
                try (java.io.OutputStream file = app.getContentResolver().openOutputStream(uri, "wt")) {
                    if (file == null) throw new java.io.IOException();
                    file.write(grouped);
                    file.flush();
                }
                written = true;
            } catch (Exception unavailable) { /* Never include the URI or the provider's raw error in a receipt. */ }
            String report = written ? "Play history saved." : "Couldn’t save history. Check the folder and available space.";
            app.main.post(() -> { if (!isDestroyed() && app.library == source) notice(report); });
        });
    }
    @SuppressWarnings("deprecation") private void pickFiles() {
        if (app.cancelJob != null) { notice("Finish the current transfer first."); return; }
        pickerScope = lib.scope();
        Intent picker = new Intent(Intent.ACTION_OPEN_DOCUMENT).addCategory(Intent.CATEGORY_OPENABLE)
                .setType("audio/*").putExtra(Intent.EXTRA_ALLOW_MULTIPLE, true)
                .putExtra(Intent.EXTRA_LOCAL_ONLY, true).addFlags(Intent.FLAG_GRANT_READ_URI_PERMISSION);
        try { startActivityForResult(picker, PICK_AUDIO); }
        catch (ActivityNotFoundException missing) { message("No file picker", "Enable a document provider and try again."); }
    }
    @SuppressWarnings("deprecation") @Override protected void onActivityResult(int request, int result, Intent data) {
        super.onActivityResult(request, result, data);
        if (request == EXPORT_PLAYS) { savePlays(result, data); return; }
        if (request != PICK_AUDIO || result != RESULT_OK || data == null) return;
        if (app.library == null || app.library.study || app.library.connected || !Library.DEVICE.equals(pickerScope)) return;
        pickerScope = null;
        List<Uri> selected = new ArrayList<>();
        ClipData clips = data.getClipData();
        if (clips == null && data.getData() != null) selected.add(data.getData());
        else if (clips != null) {
            if (clips.getItemCount() > 100) { notice("Choose up to 100 files at once."); return; }
            for (int i = 0; i < clips.getItemCount(); i++) {
                Uri uri = clips.getItemAt(i).getUri();
                if (uri != null) selected.add(uri);
            }
        }
        app.importFiles(selected);
    }

    private void notice(String text) { Toast.makeText(this, text, Toast.LENGTH_SHORT).show(); }
    AlertDialog.Builder builder() {
        return new AlertDialog.Builder(this, theme.dark ? android.R.style.Theme_Material_Dialog_Alert :
                android.R.style.Theme_Material_Light_Dialog_Alert);
    }
    // Already-posted work can run after the control is detached. Retire ownership before
    // dismissal so a callback cannot submit twice or dismiss a successor.
    private void retireDialog() {
        AlertDialog previous = dialog;
        dialog = null;
        dialogScope = null;
        if (previous != null && previous.isShowing()) previous.dismiss();
    }
    AlertDialog show(AlertDialog.Builder builder) {
        retireDialog();
        AlertDialog opened = builder.create();
        dialog = opened;
        dialogScope = lib;
        opened.show();
        opened.getWindow().getDecorView().addOnAttachStateChangeListener(new View.OnAttachStateChangeListener() {
            @Override public void onViewAttachedToWindow(View view) { }
            @Override public void onViewDetachedFromWindow(View view) {
                view.removeOnAttachStateChangeListener(this);
                if (dialog == opened) { dialog = null; dialogScope = null; }
            }
        });
        // A stock alert button posts a dismiss message. Retire Cancel synchronously,
        // before another callback already in the main queue can run.
        Button cancel = opened.getButton(AlertDialog.BUTTON_NEGATIVE);
        if (cancel != null) cancel.setOnClickListener(v -> {
            if (dialog == opened) retireDialog();
        });
        return opened;
    }
    boolean liveDialog(AlertDialog source, View control) {
        if (source != dialog || source == null || dialogScope == null ||
                dialogScope != lib || lib != app.library || isFinishing() || isDestroyed() ||
                !source.isShowing() || source.getWindow() == null || control == null) return false;
        View decor = source.getWindow().getDecorView();
        return decor.isAttachedToWindow() && decor.getWindowVisibility() == View.VISIBLE &&
                control.isAttachedToWindow() && control.isShown() && control.isEnabled() &&
                control.getRootView() == decor.getRootView();
    }
    boolean consumeDialog(AlertDialog source, View control) {
        if (!liveDialog(source, control)) return false;
        retireDialog();
        return true;
    }
    void dialogAction(AlertDialog source, int button, Runnable action) {
        source.getButton(button).setOnClickListener(view -> {
            if (consumeDialog(source, view)) action.run();
        });
    }
    void choose(String title, List<String> labels, Consumer<Integer> picked) {
        boolean inSearch = searchField != null || here() == Page.SONG_MIX;
        long offered = finder.version();
        show(builder().setTitle(title).setItems(labels.toArray(new String[0]), (d, i) -> {
            AlertDialog menu = (AlertDialog)d;
            if (i >= 0 && i < labels.size() && consumeDialog(menu, menu.getListView()) &&
                    (!inSearch || offered == finder.version())) picked.accept(i);
        }).setNegativeButton("Cancel", null));
    }
    private void message(String title, String content) {
        show(builder().setTitle(title).setMessage(content).setPositiveButton("Done", null));
    }
    void confirm(String title, String body, String action, Runnable yes) {
        AlertDialog prompt = show(builder().setTitle(title).setMessage(body).setPositiveButton(action, null)
                .setNegativeButton("Cancel", null));
        dialogAction(prompt, AlertDialog.BUTTON_POSITIVE, yes);
    }
    private void prompt(String title, String initial, Consumer<String> confirmed) {
        AlertDialog.Builder builder = builder().setTitle(title);
        EditText input = new EditText(builder.getContext());
        input.setSingleLine(true);
        input.setHint("Playlist name");
        input.setText(initial);
        input.setFilters(new InputFilter[]{new InputFilter.LengthFilter(128)});
        input.selectAll();
        AlertDialog prompt = show(builder.setView(input).setPositiveButton("Save", null).setNegativeButton("Cancel", null));
        prompt.getButton(AlertDialog.BUTTON_POSITIVE).setOnClickListener(v -> {
            if (!liveDialog(prompt, v)) return;
            String value = input.getText().toString().trim();
            if (value.isEmpty()) { input.setError("Enter a playlist name"); return; }
            if (consumeDialog(prompt, v)) confirmed.accept(value);
        });
        input.requestFocus();
    }
}
