package dev.revamped;

import android.app.*;
import android.content.*;
import android.content.pm.ServiceInfo;
import android.media.MediaMetadata;
import android.graphics.Bitmap;
import android.media.session.MediaSession;
import android.media.session.PlaybackState;
import android.os.IBinder;

/** Android's notification, headset and lock-screen controls command the same in-process player. */
public final class PlaybackService extends Service {
    private static final int NOTIFICATION = 23;
    private static final String CHANNEL = "now-playing";
    private RevAMPed app;
    private MediaSession session;
    private Library sessionScope;
    private Track subject;
    private final java.util.concurrent.ExecutorService artwork = java.util.concurrent.Executors.newSingleThreadExecutor();
    private Bitmap cover;
    private boolean active;
    private final Runnable playhead = this::publishState;
    private PendingIntent open;
    private final Runnable update = this::publish;
    private final Runnable retire = () -> {
        if (active && !app.player.wanted) retireService();
    };

    @Override public IBinder onBind(Intent intent) { return null; }
    @Override public void onCreate() {
        super.onCreate();
        app = (RevAMPed)getApplication();
        getSystemService(NotificationManager.class).createNotificationChannel(
                new NotificationChannel(CHANNEL, "Now Playing", NotificationManager.IMPORTANCE_LOW));
        open = PendingIntent.getActivity(this, 0, new Intent(this, MainActivity.class).setAction(MainActivity.OPEN_PLAYER), PendingIntent.FLAG_IMMUTABLE);
        app.listeners.add(update);
        app.playheadListeners.add(playhead);
        active = true;
    }
    private void openSession() {
        sessionScope = app.library;
        MediaSession target = session = new MediaSession(this, "RevAMPed");
        target.setSessionActivity(open);
    }

    // A media session survives track changes. Each callback and notification belongs to
    // one queue occurrence and the exact adjacent occurrences advertised at the time.
    private Controls controls;
    private final class Controls extends MediaSession.Callback {
        final MediaSession owner = session;
        final Library scope = app.library;
        final long generation = app.player.generation();
        final Library.Entry selected = scope.queue.current(), next = app.player.adjacent(true), previous = app.player.adjacent(false);
        final Track currentTrack = scope.current(), nextTrack = track(next), previousTrack = track(previous);
        // Process-local token. No recording identity is copied into a command.
        final String ticket = java.util.UUID.randomUUID().toString();
        private Track track(Library.Entry item) { return item == null ? null : scope.tracks.get(item.id); }
        boolean current() {
            return active && controls == this && session == owner && scope == app.library &&
                    generation == app.player.generation() && selected == scope.queue.current() &&
                    currentTrack == scope.current() && next == app.player.adjacent(true) && previous == app.player.adjacent(false) &&
                    nextTrack == track(next) && previousTrack == track(previous);
        }
        boolean allowed() { return current() && scope.dispatchable(selected); }
        @Override public void onPlay() { if (allowed()) app.player.play(); }
        @Override public void onPause() { if (current()) app.player.pause(); }
        @Override public void onSkipToNext() {
            if (allowed() && scope.dispatchable(next)) app.player.next();
        }
        @Override public void onSkipToPrevious() {
            if (allowed() && (app.player.position() > 3000 || scope.dispatchable(previous))) app.player.previous();
        }
        @Override public void onSeekTo(long ms) {
            if (allowed()) app.player.seek((int)Math.max(0, Math.min(ms, Integer.MAX_VALUE)));
        }
        @Override public void onStop() {
            if (!current()) return;
            retireService();
            app.player.pause();
        }
    }
    private void closeSession() {
        controls = null;
        subject = null;
        cover = null;
        sessionScope = null;
        if (session == null) return;
        session.setCallback(null);
        session.setActive(false);
        session.setMetadata(null);
        session.setPlaybackState(null);
        session.release();
        session = null;
    }
    @Override public int onStartCommand(Intent intent, int flags, int startId) {
        Controls posted = controls;
        if (posted != null && intent != null && posted.ticket.equals(intent.getStringExtra("ticket")) &&
                intent.getLongExtra("generation", -1) == posted.generation) {
            String action = intent.getAction();
            if ("pause".equals(action)) posted.onPause();
            if ("resume".equals(action)) posted.onPlay();
            if ("next".equals(action)) posted.onSkipToNext();
            if ("previous".equals(action)) posted.onSkipToPrevious();
        }
        publish();
        return START_NOT_STICKY;
    }
    private Notification.Action action(String id, int icon, String label) {
        Intent command = new Intent(this, PlaybackService.class).setAction(id)
                .putExtra("generation", controls.generation).putExtra("ticket", controls.ticket);
        PendingIntent intent = PendingIntent.getService(this, 0, command,
                PendingIntent.FLAG_IMMUTABLE | PendingIntent.FLAG_CANCEL_CURRENT);
        return new Notification.Action.Builder(android.graphics.drawable.Icon.createWithResource(this, icon),
                label, intent).build();
    }
    private void publish() {
        if (!active) return;
        Player p = app.player;
        app.main.removeCallbacks(retire);
        // Never republish a now-visible device queue to the retired profile's controllers.
        if (sessionScope != app.library) closeSession();
        if (!p.hasTrack() || !app.library.dispatchable(app.library.queue.current()) || session == null && !p.wanted) {
            retireService();
            return;
        }
        if (session == null) openSession();
        if (controls == null || !controls.current()) {
            controls = new Controls();
            session.setCallback(controls);
        }
        Track t = app.library.current();
        if (subject != t) {
            subject = t;
            cover = null;
            setMetadata(t);
            Vault vault = app.vault;
            artwork.execute(() -> {
                Bitmap sleeve = Sleeves.load(t, vault, 256, app.services);
                app.main.post(() -> {
                    if (active && subject == t && app.library != null && app.library.current() == t) {
                        cover = sleeve;
                        setMetadata(t);
                        publish();
                    }
                });
            });
        }
        publishState();
        session.setActive(true);
        notifyPlayer(p, t);
    }
    private void setMetadata(Track t) {
        MediaMetadata.Builder data = new MediaMetadata.Builder()
                .putString(MediaMetadata.METADATA_KEY_TITLE, t.title())
                .putString(MediaMetadata.METADATA_KEY_ARTIST, t.artist())
                .putString(MediaMetadata.METADATA_KEY_ALBUM, t.album())
                .putLong(MediaMetadata.METADATA_KEY_DURATION, t.durationMs);
        if (cover != null) data.putBitmap(MediaMetadata.METADATA_KEY_ALBUM_ART, cover);
        session.setMetadata(data.build());
    }
    private void publishState() {
        Player p = app.player;
        if (!active || !p.hasTrack() || controls == null || !controls.allowed()) return;
        int state = p.playing ? PlaybackState.STATE_PLAYING : p.wanted ? PlaybackState.STATE_BUFFERING :
                p.failure == null ? PlaybackState.STATE_PAUSED : PlaybackState.STATE_ERROR;
        long commands = PlaybackState.ACTION_PLAY_PAUSE | PlaybackState.ACTION_SKIP_TO_PREVIOUS
                | PlaybackState.ACTION_SEEK_TO | PlaybackState.ACTION_STOP
                | (p.wanted ? PlaybackState.ACTION_PAUSE : PlaybackState.ACTION_PLAY)
                | (app.library.dispatchable(controls.next) ? PlaybackState.ACTION_SKIP_TO_NEXT : 0);
        session.setPlaybackState(new PlaybackState.Builder().setActions(commands)
                .setState(state, p.position(), p.playing ? 1f : 0f).build());
    }
    private void notifyPlayer(Player p, Track t) {
        Notification.Builder builder = new Notification.Builder(this, CHANNEL)
                .setSmallIcon(android.R.drawable.ic_media_play)
                .setVisibility(Notification.VISIBILITY_PRIVATE).setShowWhen(false)
                .setContentTitle(t.title()).setContentText(t.artist()).setContentIntent(open)
                .setOnlyAlertOnce(true).setOngoing(p.wanted)
                .addAction(action("previous", android.R.drawable.ic_media_previous, "Previous"))
                .addAction(p.wanted ? action("pause", android.R.drawable.ic_media_pause, "Pause")
                        : action("resume", android.R.drawable.ic_media_play, "Play"));
        if (cover != null) builder.setLargeIcon(cover);
        boolean nextAvailable = app.library.dispatchable(controls.next);
        if (nextAvailable) builder.addAction(action("next", android.R.drawable.ic_media_next, "Next"));
        int[] visible = nextAvailable ? new int[]{0,1,2} : new int[]{0,1};
        builder.setStyle(new Notification.MediaStyle().setMediaSession(session.getSessionToken())
                .setShowActionsInCompactView(visible));
        try {
            startForeground(NOTIFICATION, builder.build(), ServiceInfo.FOREGROUND_SERVICE_TYPE_MEDIA_PLAYBACK);
        } catch (RuntimeException refused) {
            retireService();
            app.player.pause();
            app.player.failure = "Playback service unavailable. Open the app and try again.";
            app.publish();
            return;
        }
        if (!p.wanted) app.main.postDelayed(retire, 60000);
    }
    private void retireService() {
        // stopSelf is asynchronous. Detach first so a new Play cannot reattach
        // this session while Android is still retiring the service.
        detach();
        stopSelf();
    }
    private void detach() {
        active = false;
        artwork.shutdownNow();
        app.playheadListeners.remove(playhead);
        app.listeners.remove(update);
        app.main.removeCallbacks(retire);
        closeSession();
        stopForeground(STOP_FOREGROUND_REMOVE);
    }
    @Override public void onDestroy() {
        if (active) {
            // The application and decoder can outlive their foreground service.
            // Pause also cancels preparation and saves a pending seek target.
            detach();
            app.player.pause();
        }
        super.onDestroy();
    }
}
