package dev.revamped;

import android.content.*;
import android.content.pm.ResolveInfo;
import android.net.Uri;
import android.os.Build;
import java.net.URI;
import static dev.revamped.PlexWire.*;

final class ServiceFactory {
    static ConnectedServices create(RevAMPed app) {
        PlexWire wire = new PlexWire(new Https());
        PlexDevice device = new PlexDevice(wire, new AndroidDeviceStore(app), () -> System.currentTimeMillis() / 1000L);
        return new PlexConnection(app, wire, device, ServiceFactory::browser, Build.VERSION.SDK_INT >= 33);
    }
    private static void browser(MainActivity activity, URI destination) throws Problem {
        if (!"https".equals(destination.getScheme()) || !"app.plex.tv".equals(destination.getRawAuthority()) ||
                !"/auth".equals(destination.getRawPath()) || destination.getRawFragment() == null) {
            throw new Problem(Stage.REGISTER, Kind.UNSAFE);
        }
        // Resolve the generic default browser without ever launching the probe. No WebView or callback URI.
        Intent select = new Intent(Intent.ACTION_VIEW, Uri.parse("https://example.invalid/"))
                .addCategory(Intent.CATEGORY_BROWSABLE);
        try {
            ResolveInfo handler = activity.getPackageManager().resolveActivity(select,
                    android.content.pm.PackageManager.MATCH_DEFAULT_ONLY);
            if (handler == null || handler.activityInfo == null || !handler.activityInfo.exported ||
                    "android".equals(handler.activityInfo.packageName)) throw new ActivityNotFoundException();
            Intent hosted = new Intent(Intent.ACTION_VIEW, Uri.parse(destination.toASCIIString()))
                    .addCategory(Intent.CATEGORY_BROWSABLE)
                    .setPackage(handler.activityInfo.packageName)
                    .addFlags(Intent.FLAG_ACTIVITY_NO_HISTORY | Intent.FLAG_ACTIVITY_EXCLUDE_FROM_RECENTS);
            activity.startActivity(hosted);
        } catch (RuntimeException unavailable) { throw new Problem(Stage.REGISTER, Kind.NO_BROWSER); }
    }
}
