package dev.revamped;

import android.graphics.Bitmap;
import android.media.MediaDataSource;
import android.widget.LinearLayout;
import java.io.IOException;

/** No credentials, identifiers or URLs pass through the UI, playback queue or file vault. */
interface ConnectedServices {
    abstract class OnlineSource extends MediaDataSource {
        volatile boolean versionUnverified;
    }
    void render(MainActivity activity, LinearLayout page);
    void leaveSettings();
    MediaDataSource authorize(Track track, java.util.function.BooleanSupplier current) throws IOException;
    void retirePlayback();
    Bitmap sleeve(Track track, int pixels);
}
