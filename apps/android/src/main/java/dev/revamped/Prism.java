package dev.revamped;

import android.animation.ValueAnimator;
import android.app.UiModeManager;
import android.content.Context;
import android.content.res.Configuration;
import android.graphics.*;
import android.graphics.drawable.Drawable;
import android.os.Build;
import android.os.PowerManager;
import android.view.View;
import org.json.*;

/** Native Android presentation of the versioned Prism Pulse contract. */
final class Prism {
    final int ink, porcelain, azure, orchid, amber, glacier, response;
    Prism(String json) throws JSONException {
        JSONObject data = new JSONObject(json);
        if (data.getInt("schemaVersion") != 1) throw new JSONException("Unknown Prism theme");
        ink = Color.parseColor(data.getString("ink"));
        porcelain = Color.parseColor(data.getString("porcelain"));
        azure = Color.parseColor(data.getString("azure"));
        orchid = Color.parseColor(data.getString("orchid"));
        amber = Color.parseColor(data.getString("amber"));
        glacier = Color.parseColor(data.getString("glacier"));
        response = data.getJSONObject("motion").getInt("responseMs");
    }

    static int blend(int base, int tint, float amount) {
        return Color.rgb(Math.round(Color.red(base) * (1 - amount) + Color.red(tint) * amount),
                Math.round(Color.green(base) * (1 - amount) + Color.green(tint) * amount),
                Math.round(Color.blue(base) * (1 - amount) + Color.blue(tint) * amount));
    }

    static final class Theme {
        final boolean dark, solid, motion, high;
        final int base, text, detail, accent, onAccent, stroke, danger, frosted;
        final int focus, focusInner, seekPlayed, seekRemaining;
        final float density;
        final Prism tokens;
        Theme(RevAMPed app) {
            tokens = app.prism;
            density = app.getResources().getDisplayMetrics().density;
            int night = app.getResources().getConfiguration().uiMode & Configuration.UI_MODE_NIGHT_MASK;
            String selected = app.settings.getString("theme", "System");
            dark = "Dark".equals(selected) || ("System".equals(selected) && night == Configuration.UI_MODE_NIGHT_YES);
            UiModeManager ui = app.getSystemService(UiModeManager.class);
            high = app.settings.getBoolean("contrast", false) ||
                    (Build.VERSION.SDK_INT >= 34 && ui != null && ui.getContrast() > 0);
            PowerManager power = app.getSystemService(PowerManager.class);
            boolean constrained = power.isPowerSaveMode()
                    || power.getCurrentThermalStatus() >= PowerManager.THERMAL_STATUS_MODERATE;
            motion = !constrained && !app.settings.getBoolean("reduceMotion", false) && ValueAnimator.areAnimatorsEnabled();
            solid = constrained || high || app.settings.getBoolean("solid", false);
            base = dark ? tokens.ink : tokens.porcelain;
            text = dark ? 0xfffafbff : 0xff11142c;
            detail = high ? text : dark ? 0xffced6ef : 0xff37405c;
            accent = dark ? tokens.glacier : 0xff153fb4;
            onAccent = dark ? tokens.ink : Color.WHITE;
            stroke = high ? detail : dark ? 0x42ffffff : 0x291b294c;
            danger = dark ? 0xffffc6c6 : 0xff8a1720;
            // Two opaque, adjacent bands remain visible over a primary fill and over glass.
            focus = dark ? Color.WHITE : tokens.ink;
            focusInner = dark ? tokens.ink : Color.WHITE;
            seekPlayed = dark ? 0xffa8f8f0 : 0xff0b1f65;
            seekRemaining = dark ? 0xff647190 : 0xff74809b;
            frosted = dark ? 0xff192039 : 0xfff9fbff;
        }
        int dp(float points) { return Math.round(density * points); }
    }

    /** A bounded, palette-derived scene. No view-tree capture and no live copy of album pixels. */
    static final class Scene extends View {
        final Theme theme;
        final int[] palette;
        final boolean stage, sideBySide;
        final Paint image = new Paint(Paint.ANTI_ALIAS_FLAG | Paint.FILTER_BITMAP_FLAG);
        final Rect destination = new Rect();
        Bitmap field;
        Scene(Context context, Theme theme, int[] palette, boolean stage, boolean sideBySide) {
            super(context);
            this.theme = theme;
            this.palette = palette;
            this.stage = stage;
            this.sideBySide = sideBySide;
            setImportantForAccessibility(IMPORTANT_FOR_ACCESSIBILITY_NO);
        }
        @Override protected void onSizeChanged(int width, int height, int oldWidth, int oldHeight) {
            if (width == 0 || height == 0) return;
            destination.set(0, 0, width, height);
            int w = Math.max(1, Math.min(464, width / 2)), h = Math.max(1, Math.min(768, height / 2));
            field = Bitmap.createBitmap(w, h, Bitmap.Config.ARGB_8888);
            Canvas canvas = new Canvas(field);
            canvas.scale(w / 400f, h / 800f);
            canvas.drawColor(theme.base);
            Paint paint = new Paint(Paint.ANTI_ALIAS_FLAG);
            float strength = theme.high ? .055f : stage ? .45f : .21f;
            halo(canvas, paint, 46, 191, 330, palette[0], strength);
            halo(canvas, paint, 387, stage ? 242 : 352, 298, palette[1], strength);
            halo(canvas, paint, 198, 740, 273, palette[0], stage ? .24f : .13f);
            if (stage && !theme.high) {
                if (!theme.solid) ribbon(canvas, paint, palette);
                paint.setShader(new LinearGradient(0, 228, 0, 420,
                        new int[]{theme.base & 0xffffff, (theme.base & 0xffffff) | 0xe3000000}, null, Shader.TileMode.CLAMP));
                canvas.drawRect(0, 228, 400, 800, paint);
                if (sideBySide) {
                    // Keep the ribbon behind the sleeve. Fade it before the tablet controls
                    // so a vivid or pale album cannot compromise metadata contrast.
                    boolean rtl = getLayoutDirection() == LAYOUT_DIRECTION_RTL;
                    paint.setShader(new LinearGradient(rtl ? 270 : 130, 0, rtl ? 202 : 198, 0,
                            theme.base & 0xffffff, (theme.base & 0xffffff) | 0xd9000000, Shader.TileMode.CLAMP));
                    canvas.drawRect(0, 0, 400, 800, paint);
                }
            }
        }
        private void halo(Canvas c, Paint p, float x, float y, float radius, int color, float intensity) {
            p.setShader(new RadialGradient(x, y, radius, (color & 0xffffff) | ((int)(intensity * 255) << 24),
                    color & 0xffffff, Shader.TileMode.CLAMP));
            c.drawCircle(x, y, radius, p);
        }
        private void ribbon(Canvas c, Paint paint, int[] colors) {
            Path path = new Path();
            path.moveTo(-35, 93);
            path.cubicTo(210, 533, 269, 44, 443, 231);
            path.lineTo(435, 326);
            path.cubicTo(270, 132, 246, 619, -33, 210);
            path.close();
            paint.setShader(new LinearGradient(0, 90, 400, 353,
                    new int[]{colors[0], colors[1], theme.tokens.amber, colors[1], colors[0]},
                    null, Shader.TileMode.CLAMP));
            // Soften the folded edge once, in the bounded background. Keep text and transport sharp.
            c.save();
            c.scale(1, .91f);
            paint.setMaskFilter(new BlurMaskFilter(Math.max(10, field.getWidth() * .064f), BlurMaskFilter.Blur.NORMAL));
            paint.setAlpha(120);
            c.drawPath(path, paint);
            paint.setMaskFilter(null);
            paint.setAlpha(255);
            paint.setShader(null);
            c.restore();
        }
        @Override protected void onDraw(Canvas canvas) {
            if (field != null) canvas.drawBitmap(field, null, destination, image);
        }
        Drawable glass(View host, int radius) { return new Glass(this, host, theme.dp(radius)); }
    }

    /** The Android 13+ hardware path bends the same decorative field around the control rim.
        Native Canvas translucency and opaque high-contrast designs need no shader or blur. */
    private static final class Glass extends Drawable {
        final Scene scene;
        final View host;
        final float radius;
        final Paint fill = new Paint(Paint.ANTI_ALIAS_FLAG);
        final Paint rim = new Paint(Paint.ANTI_ALIAS_FLAG);
        final Paint sheen = new Paint(Paint.ANTI_ALIAS_FLAG);
        final RectF area = new RectF();
        final int[] xy = new int[2], origin = new int[2];
        Bitmap sampled;
        Shader lens;
        boolean unavailable;
        Glass(Scene scene, View host, float radius) {
            this.scene = scene; this.host = host; this.radius = radius;
            rim.setStyle(Paint.Style.STROKE);
            rim.setStrokeWidth(Math.max(1f, scene.theme.density * .8f));
        }
        @Override protected void onBoundsChange(Rect bounds) {
            area.set(bounds);
            area.inset(rim.getStrokeWidth() / 2, rim.getStrokeWidth() / 2);
            rim.setShader(null);
            if (!scene.theme.solid && bounds.height() > 0) {
                boolean dark = scene.theme.dark;
                rim.setShader(new LinearGradient(0, 0, bounds.width() * .34f, bounds.height(), new int[]{
                        dark ? 0x92ffffff : 0xfcffffff, scene.theme.stroke,
                        dark ? 0x55c3daff : 0x85ffffff}, null, Shader.TileMode.CLAMP));
                sheen.setShader(new LinearGradient(0, 0, 0, bounds.height(), dark ?
                        new int[]{0x25e8f2ff, 0x04e1f0ff, 0x12030c25, 0x12effaff} :
                        new int[]{0x92ffffff, 0x16ffffff, 0x0b324eab, 0x33ffffff},
                        new float[]{0, .36f, .89f, 1}, Shader.TileMode.CLAMP));
            } else rim.setColor(scene.theme.stroke);
        }
        @Override public void getOutline(Outline outline) { outline.setRoundRect(getBounds(), radius); }
        @Override public void draw(Canvas canvas) {
            Theme t = scene.theme;
            if (!t.solid && !unavailable && canvas.isHardwareAccelerated()
                    && Build.VERSION.SDK_INT >= 33 && scene.field != null) {
                try {
                    if (sampled != scene.field) {
                        sampled = scene.field;
                        lens = Lens.create(sampled);
                    }
                    host.getLocationInWindow(xy);
                    scene.getLocationInWindow(origin);
                    Lens.locate(lens, xy[0] - origin[0], xy[1] - origin[1], area.width(),
                            area.height(), scene, radius);
                    fill.setShader(lens);
                    canvas.drawRoundRect(area, radius, radius, fill);
                    fill.setShader(null);
                } catch (RuntimeException unsupported) { unavailable = true; fill.setShader(null); }
            }
            fill.setColor(t.frosted);
            fill.setAlpha(t.solid ? 255 : t.dark ? 165 : 178);
            canvas.drawRoundRect(area, radius, radius, fill);
            if (!t.solid) canvas.drawRoundRect(area, radius, radius, sheen);
            canvas.drawRoundRect(area, radius, radius, rim);
        }
        @Override public void setAlpha(int alpha) { }
        @Override public void setColorFilter(ColorFilter filter) { }
        @SuppressWarnings("deprecation") @Override public int getOpacity() { return PixelFormat.TRANSLUCENT; }
    }
    private static final class Lens {
        static Shader create(Bitmap field) {
            RuntimeShader lens = new RuntimeShader(
                "uniform shader field; uniform float2 scale; uniform float2 origin;" +
                "uniform float2 halfSize; uniform float radius;" +
                "half4 main(float2 p) {" +
                " float2 q = p - halfSize;" +
                " float2 d = max(abs(q) - (halfSize - radius), float2(0.0));" +
                " float bend = smoothstep(0.0, radius, length(d));" +
                " return field.eval((origin + p - sign(q) * d * bend * 0.62) * scale);" +
                "}");
            lens.setInputShader("field", new BitmapShader(field, Shader.TileMode.CLAMP, Shader.TileMode.CLAMP));
            return lens;
        }
        static void locate(Shader shader, float x, float y, float w, float h, Scene scene, float radius) {
            RuntimeShader lens = (RuntimeShader)shader;
            lens.setFloatUniform("origin", x, y);
            lens.setFloatUniform("halfSize", w / 2, h / 2);
            lens.setFloatUniform("radius", Math.min(radius, Math.min(w, h) / 2));
            lens.setFloatUniform("scale", (float)scene.field.getWidth() / scene.getWidth(),
                    (float)scene.field.getHeight() / scene.getHeight());
        }
    }
}
