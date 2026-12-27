package dev.revamped;

import android.graphics.*;
import android.view.*;
import java.util.function.BiConsumer;
import static dev.revamped.ToneBook.*;

/** Requested pre-EQ band levels, on the same upper edges supplied to DynamicsProcessing.
 * No spectrum sampling, smoothing fiction or hardware-response estimate. */
final class ToneGraph extends View {
    private final Prism.Theme theme;
    private final Paint p = new Paint(Paint.ANTI_ALIAS_FLAG);
    private final Path line = new Path(), fill = new Path();
    private final BiConsumer<Integer, Integer> change;
    private final float labelSize;
    private float left, right, middle, unit;
    private int rate, dragging = -1;
    private Shape shape = NEUTRAL;

    ToneGraph(MainActivity activity, BiConsumer<Integer, Integer> change) {
        super(activity);
        this.change = change;
        theme = activity.theme;
        labelSize = activity.text("Hz", 11, 550, theme.detail).getTextSize();
        p.setTextSize(labelSize);
        setImportantForAccessibility(IMPORTANT_FOR_ACCESSIBILITY_NO);
    }
    void display(Shape value, int rate) {
        shape = value;
        this.rate = rate;
        invalidate();
    }
    private float x(int hz) {
        return left + (right - left) * (float)(Math.log(hz / 20d) / Math.log(24000d / 20));
    }
    private float y(int gain) { return middle - unit * gain; }
    @Override protected void onDraw(Canvas canvas) {
        int w = getWidth(), h = getHeight();
        left = p.measureText("−12") + theme.dp(9);
        right = w - theme.dp(10);
        middle = (h - labelSize * 1.7f) * .5f;
        unit = (middle - labelSize * .75f) / 12;
        if (unit <= 0 || right < left + theme.dp(40)) return;
        p.setTextAlign(Paint.Align.RIGHT);
        for (int gain = -12; gain <= 12; gain += 6) {
            float y = y(gain);
            p.setColor(gain == 0 ? theme.seekRemaining : theme.stroke);
            p.setStrokeWidth(theme.dp(1));
            canvas.drawLine(left, y, right, y, p);
            if (gain % 12 == 0) {
                p.setColor(theme.detail);
                canvas.drawText(gain == 0 ? "0" : gain < 0 ? "−12" : "+12",
                        left - theme.dp(7), y + labelSize * .34f, p);
            }
        }
        p.setTextAlign(Paint.Align.CENTER);
        int stride = right - left > labelSize * 28 ? 2 : 3;
        for (int i = 0; i < HZ.length; i += stride) {
            p.setColor(theme.detail);
            canvas.drawText(HZ[i] < 1000 ? Integer.toString(HZ[i]) : HZ[i] / 1000 + "k",
                    x(HZ[i]), h - labelSize * .2f, p);
        }
        line.rewind();
        float end = left;
        for (int i = 0; i < HZ.length && available(i, rate); i++) {
            float y = y(shape.value(i));
            if (i == 0) line.moveTo(left, y); else line.lineTo(end, y);
            end = x(rate == 0 ? EDGE[i] : Math.min(rate / 2, EDGE[i]));
            line.lineTo(end, y);
        }
        if (!theme.solid) {
            fill.set(line);
            fill.lineTo(end, y(-12));
            fill.lineTo(left, y(-12));
            fill.close();
            p.setShader(new LinearGradient(left, y(8), right, y(-12),
                    (theme.tokens.orchid & 0xffffff) | 0x48_000000,
                    (theme.tokens.azure & 0xffffff) | 0x12_000000, Shader.TileMode.CLAMP));
            canvas.drawPath(fill, p);
            p.setShader(null);
        }
        p.setStyle(Paint.Style.STROKE);
        p.setStrokeJoin(Paint.Join.ROUND);
        p.setStrokeWidth(theme.dp(2));
        p.setColor(theme.accent);
        canvas.drawPath(line, p);
        p.setStyle(Paint.Style.FILL);
        for (int i = 0; i < HZ.length && available(i, rate); i++) {
            float x = x(HZ[i]), y = y(shape.value(i));
            p.setColor(theme.accent);
            canvas.drawCircle(x, y, theme.dp(i == dragging ? 7 : 4.5f), p);
            p.setColor(theme.focusInner);
            canvas.drawCircle(x, y, theme.dp(2), p);
        }
    }
    @Override public boolean onTouchEvent(MotionEvent event) {
        if (event.getActionMasked() == MotionEvent.ACTION_DOWN) {
            dragging = -1;
            float distance = theme.dp(22);
            for (int i = 0; i < HZ.length && available(i, rate); i++) {
                float d = (float)Math.hypot(x(HZ[i]) - event.getX(), y(shape.value(i)) - event.getY());
                if (d < distance) { distance = d; dragging = i; }
            }
            if (dragging < 0) return false;
            getParent().requestDisallowInterceptTouchEvent(true);
            invalidate();
            return true;
        }
        if (dragging < 0) return false;
        if (event.getActionMasked() == MotionEvent.ACTION_MOVE && unit > 0) {
            int gain = Math.max(-12, Math.min(12, Math.round((middle - event.getY()) / unit)));
            change.accept(dragging, gain);
        }
        if (event.getActionMasked() == MotionEvent.ACTION_UP || event.getActionMasked() == MotionEvent.ACTION_CANCEL) {
            dragging = -1;
            getParent().requestDisallowInterceptTouchEvent(false);
            invalidate();
        }
        return true;
    }
}
