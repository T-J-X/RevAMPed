package dev.revamped;

import android.graphics.*;
import android.os.Handler;
import android.os.Looper;
import android.util.LruCache;
import android.widget.ImageView;
import java.util.*;
import java.util.concurrent.ExecutorService;
import java.util.concurrent.Executors;

/** Artwork at bounded display resolution. The six abstract studies share iOS's sleeve vocabulary. */
final class Sleeves {
    final ExecutorService painter = Executors.newSingleThreadExecutor();
    private final Handler main = new Handler(Looper.getMainLooper());
    private final LruCache<String, Bitmap> cache = new LruCache<String, Bitmap>(12 * 1024 * 1024) {
        @Override protected int sizeOf(String key, Bitmap image) { return image.getAllocationByteCount(); }
    };
    private final Map<String, List<ImageView>> waiting = new HashMap<>();

    private volatile long generation;
    void bind(ImageView view, Track track, Vault vault, boolean large, ConnectedServices services) {
        int px = large ? 720 : 240;
        String key = track.scopeKey() + "/" + px;
        Bitmap cached = cache.get(key);
        if (cached != null) { view.setImageBitmap(cached); return; }
        List<ImageView> listeners = waiting.get(key);
        if (listeners != null) { listeners.add(view); return; }
        listeners = new ArrayList<>();
        listeners.add(view);
        waiting.put(key, listeners);
        long expected = generation;
        painter.execute(() -> {
            if (expected != generation) return;
            Bitmap image = load(track, vault, px, services);
            main.post(() -> {
                if (expected != generation) return;
                cache.put(key, image);
                List<ImageView> targets = waiting.remove(key);
                if (targets != null) for (ImageView target : targets) target.setImageBitmap(image);
            });
        });
    }
    void clear() { generation++; waiting.clear(); cache.evictAll(); }
    void close() { clear(); painter.shutdownNow(); }
    static Bitmap load(Track track, Vault vault, int size, ConnectedServices services) {
        if (track.remote && services != null) {
            Bitmap artwork = services.sleeve(track, size);
            if (artwork != null) return artwork;
        }
        if (track.cover) {
            BitmapFactory.Options options = new BitmapFactory.Options();
            options.inSampleSize = size < 500 ? 2 : 1;
            Bitmap source = BitmapFactory.decodeFile(vault.artwork(track).getAbsolutePath(), options);
            if (source != null) return source;
        }
        Bitmap bitmap = Bitmap.createBitmap(size, size, Bitmap.Config.ARGB_8888);
        Canvas c = new Canvas(bitmap);
        c.scale(size / 1000f, size / 1000f);
        Paint p = new Paint(Paint.ANTI_ALIAS_FLAG);
        int index = track.study() ? Integer.parseInt(track.albumID.substring(1)) : 0;
        int a = track.art[0], b = track.art[1], dark = track.art[2];
        c.drawColor(dark);
        switch (index) {
            case 1:
                p.setStyle(Paint.Style.STROKE);
                p.setShader(new LinearGradient(52, 820, 933, 97,
                        new int[]{a, 0xffa778ff, b, 0xffffb65c, 0xffeefdb2}, null, Shader.TileMode.CLAMP));
                for (int i = 0; i < 78; i++) {
                    Path strand = new Path();
                    strand.moveTo(-200, 405 + i * 10);
                    strand.cubicTo(600 - i * 3, 1220 - i * 3, 104 + i * 6, -630 + i * 11,
                            1100, 125 + i * 7);
                    p.setStrokeWidth(i % 5 == 0 ? 8 : 3);
                    c.drawPath(strand, p);
                }
                break;
            case 2:
                p.setStyle(Paint.Style.STROKE);
                p.setShader(new LinearGradient(140, 360, 950, 635,
                        new int[]{a, b, 0xfffbf6bd, b}, null, Shader.TileMode.CLAMP));
                c.save();
                c.rotate(-36, 552, 463);
                for (int i = 0; i < 38; i++) {
                    p.setStrokeWidth(i % 7 == 0 ? 6 : 2);
                    c.drawOval(34 + 9*i, 180 + 4*i, 1108 - 9*i, 736 - 4*i, p);
                }
                c.restore();
                p.setStyle(Paint.Style.FILL);
                p.setShader(new RadialGradient(416, 337, 347, b, dark, Shader.TileMode.CLAMP));
                c.drawCircle(494, 480, 180, p);
                break;
            case 3:
                c.drawColor(b);
                p.setColor(a);
                c.drawRect(55, 65, 938, 230, p);
                c.save();
                c.rotate(-9, 470, 496);
                p.setTypeface(Typeface.create("sans-serif-black", Typeface.NORMAL));
                p.setTextSize(748);
                p.setColor(a);
                c.drawText("03", 32, 819, p);
                p.setColor(dark);
                c.drawText("03", 25, 803, p);
                c.restore();
                break;
            case 4:
                c.drawColor(b);
                for (int i = 0; i < 10; i++) {
                    int ox = 96 * i, oy = -37 * i;
                    Path plane = new Path();
                    plane.moveTo(-488 + ox, 647 + oy);
                    plane.lineTo(96 + ox, 260 + oy);
                    plane.lineTo(683 + ox, 621 + oy);
                    plane.lineTo(100 + ox, 1014 + oy);
                    plane.close();
                    p.setShader(new LinearGradient(0, 0, 518, 925, i % 2 == 0 ? a : b, dark, Shader.TileMode.CLAMP));
                    c.drawPath(plane, p);
                }
                break;
            case 5:
                for (int i = 0; i < 4; i++) {
                    int x = 60 + i % 2 * 451, y = 57 + i / 2 * 420;
                    c.save();
                    c.clipRect(x, y, x + 429, y + 397);
                    for (int ring = 14; ring >= 1; ring--) {
                        p.setColor(ring % 2 == 0 ? a : b);
                        c.drawCircle(x + (i % 2 == 0 ? 0 : 429), y + (i < 2 ? 397 : 0), ring * 46, p);
                    }
                    c.restore();
                }
                break;
            case 6:
                c.save();
                c.translate(500, 468);
                for (int i = 0; i < 19; i++) {
                    c.rotate(137.5f);
                    c.scale(.94f, .94f);
                    p.setShader(new LinearGradient(-165, -446, 69, 52,
                            new int[]{0xffffe7d2, b, a, dark}, null, Shader.TileMode.CLAMP));
                    Path petal = new Path();
                    petal.moveTo(-19, 89);
                    petal.cubicTo(-502, -98, -209, -508, 78, -482);
                    petal.cubicTo(467, -270, 104, 76, -19, 89);
                    c.drawPath(petal, p);
                }
                c.restore();
                break;
            default:
                // No study typography, artist attributions or offline claims on missing artwork.
                c.drawColor(0xff192033);
                p.setShader(new LinearGradient(150, 60, 850, 940,
                        new int[]{0xff435169, 0xff242d43, 0xff53637e}, null, Shader.TileMode.CLAMP));
                c.drawCircle(500, 500, 395, p);
                p.setShader(null);
                p.setStyle(Paint.Style.STROKE);
                p.setColor(0x60677991);
                p.setStrokeWidth(7);
                for (int i = 0; i < 8; i++) c.drawCircle(500, 500, 200 + i*23, p);
                p.setStyle(Paint.Style.FILL);
                p.setColor(0xffa9b7cb);
                c.drawCircle(500, 500, 141, p);
                p.setColor(0xff192033);
                c.drawCircle(500, 500, 25, p);
                return bitmap;
        }
        p.setShader(null);
        p.setStyle(Paint.Style.FILL);
        p.setColor(index == 3 || index == 4 ? dark : 0xfffbf4e5);
        p.setTextSize(25);
        p.setTypeface(Typeface.MONOSPACE);
        c.drawText("STUDY  /  0" + index, 60, 953, p);
        c.drawRect(750, 942, 933, 944, p);
        return bitmap;
    }
}
