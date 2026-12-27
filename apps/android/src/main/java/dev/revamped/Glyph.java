package dev.revamped;

import android.graphics.*;
import android.graphics.drawable.Drawable;

/** Small original monochrome transport and navigation glyphs, drawn in a 24-unit grid. */
final class Glyph extends Drawable {
    enum Kind { LISTEN, LIBRARY, PLAYLISTS, DOWNLOADS, SEARCH, SETTINGS, QUEUE, PLAY, PAUSE,
        PREVIOUS, NEXT, BACK, DISCLOSE, MORE, ADD, HEART, SAVED, CLOSE, EQ }
    final Kind kind;
    final Paint p = new Paint(Paint.ANTI_ALIAS_FLAG);
    final int size;
    Glyph(Kind kind, int color, int size) {
        this.kind = kind;
        this.size = size;
        p.setColor(color);
        p.setStrokeWidth(1.9f);
        p.setStrokeCap(Paint.Cap.ROUND);
        p.setStrokeJoin(Paint.Join.ROUND);
    }
    @Override public int getIntrinsicWidth() { return size; }
    @Override public int getIntrinsicHeight() { return size; }
    @Override public void draw(Canvas c) {
        c.save();
        c.translate(getBounds().left, getBounds().top);
        c.scale(getBounds().width() / 24f, getBounds().height() / 24f);
        if ((kind == Kind.BACK || kind == Kind.DISCLOSE) &&
                getLayoutDirection() == android.view.View.LAYOUT_DIRECTION_RTL) c.scale(-1, 1, 12, 12);
        p.setStyle(Paint.Style.STROKE);
        switch (kind) {
            case EQ:
                for (int i = 0; i < 3; i++) {
                    int x = 5 + 7 * i, y = i == 1 ? 8 : 15;
                    c.drawLine(x, 3, x, y - 2.5f, p);
                    c.drawCircle(x, y, 2.5f, p);
                    c.drawLine(x, y + 2.5f, x, 21, p);
                }
                break;
            case LISTEN:
                c.drawArc(3, 3, 21, 21, 180, 180, false, p);
                c.drawRoundRect(3, 12, 7, 20, 2, 2, p);
                c.drawRoundRect(17, 12, 21, 20, 2, 2, p); break;
            case LIBRARY:
                c.drawRoundRect(3, 4, 7, 20, 1, 1, p);
                c.drawLine(11, 4, 11, 20, p);
                c.drawLine(16, 5, 20, 19, p); break;
            case PLAYLISTS:
                for (int y = 6; y <= 18; y += 6) c.drawLine(3, y, 10, y, p);
                c.drawLine(17, 5, 17, 17, p);
                c.drawLine(17, 5, 21, 7, p);
                p.setStyle(Paint.Style.FILL); c.drawOval(12, 15, 18, 20, p); break;
            case DOWNLOADS:
                c.drawLine(12, 3, 12, 15, p); c.drawLine(7, 10, 12, 15, p); c.drawLine(17, 10, 12, 15, p);
                c.drawLine(4, 20, 20, 20, p); break;
            case SEARCH:
                c.drawCircle(10, 10, 7, p); c.drawLine(15, 15, 21, 21, p); break;
            case SETTINGS:
                c.drawCircle(12, 12, 3, p);
                c.drawCircle(12, 12, 7.5f, p);
                p.setStrokeWidth(2.8f);
                for (int i = 0; i < 8; i++) { c.drawLine(12, 2.5f, 12, 4.5f, p); c.rotate(45, 12, 12); }
                p.setStrokeWidth(1.9f); break;
            case QUEUE:
                for (int y = 6; y <= 18; y += 6) {
                    c.drawLine(9, y, 21, y, p); c.drawCircle(4, y, .6f, p);
                } break;
            case PLAY: case NEXT: case PREVIOUS:
                if (kind == Kind.PREVIOUS) c.scale(-1, 1, 12, 12);
                p.setStyle(Paint.Style.FILL_AND_STROKE);
                float x = kind == Kind.PLAY ? 6 : 4;
                Path triangle = new Path();
                triangle.moveTo(x, 5); triangle.lineTo(x + 12, 12); triangle.lineTo(x, 19); triangle.close();
                c.drawPath(triangle, p);
                if (kind != Kind.PLAY) c.drawLine(19, 5, 19, 19, p);
                break;
            case PAUSE:
                p.setStyle(Paint.Style.FILL);
                c.drawRoundRect(5, 4, 10, 20, 1, 1, p); c.drawRoundRect(14, 4, 19, 20, 1, 1, p); break;
            case BACK:
                c.drawLine(4, 12, 20, 12, p); c.drawLine(11, 5, 4, 12, p); c.drawLine(4, 12, 11, 19, p); break;
            case DISCLOSE:
                c.drawLine(9, 5, 16, 12, p); c.drawLine(16, 12, 9, 19, p); break;
            case MORE:
                p.setStyle(Paint.Style.FILL); for (int x0 = 5; x0 <= 19; x0 += 7) c.drawCircle(x0, 12, 1.8f, p); break;
            case ADD: c.drawLine(12, 4, 12, 20, p); c.drawLine(4, 12, 20, 12, p); break;
            case HEART: case SAVED:
                if (kind == Kind.SAVED) p.setStyle(Paint.Style.FILL);
                Path heart = new Path(); heart.moveTo(12, 20);
                heart.cubicTo(-8, 7, 7, -1, 12, 7);
                heart.cubicTo(17, -1, 32, 7, 12, 20); c.drawPath(heart, p); break;
            case CLOSE: c.drawLine(5, 5, 19, 19, p); c.drawLine(5, 19, 19, 5, p); break;
        }
        c.restore();
    }
    @Override public void setAlpha(int value) { p.setAlpha(value); }
    @Override public void setColorFilter(ColorFilter filter) { p.setColorFilter(filter); }
    @SuppressWarnings("deprecation") @Override public int getOpacity() { return PixelFormat.TRANSLUCENT; }
}
