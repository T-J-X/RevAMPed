package dev.revamped;

import android.app.Activity;
import android.content.res.ColorStateList;
import android.graphics.*;
import android.graphics.drawable.*;
import android.text.Editable;
import android.text.TextWatcher;
import android.util.TypedValue;
import android.view.*;
import android.view.accessibility.AccessibilityNodeInfo;
import android.widget.*;

import java.util.function.Consumer;
import static android.view.ViewGroup.LayoutParams.*;

/** Shared interaction and type primitives. All interactive hit regions are at least 48 dp. */
abstract class Chrome extends Activity {
    RevAMPed app;
    Prism.Theme theme;
    Prism.Scene scene;
    final Sleeves sleeves = new Sleeves();
    int width, height;
    boolean wide, largeText;
    int dp(float n) { return theme.dp(n); }
    LinearLayout box(boolean horizontal) {
        LinearLayout group = new LinearLayout(this);
        group.setOrientation(horizontal ? LinearLayout.HORIZONTAL : LinearLayout.VERTICAL);
        group.setGravity(horizontal ? Gravity.CENTER_VERTICAL : Gravity.START);
        return group;
    }
    LinearLayout row() { return box(true); }
    LinearLayout column() { return box(false); }
    void inset(View view, int h, int v) { view.setPaddingRelative(dp(h), dp(v), dp(h), dp(v)); }
    void span(LinearLayout parent, View child) { parent.addView(child, MATCH_PARENT, WRAP_CONTENT); }
    void grow(LinearLayout group, View child) {
        boolean row = group.getOrientation() == LinearLayout.HORIZONTAL;
        group.addView(child, new LinearLayout.LayoutParams(row ? 0 : MATCH_PARENT, row ? WRAP_CONTENT : 0, 1f));
    }
    void gap(LinearLayout parent, int space) {
        parent.addView(new Space(this), dp(space), dp(space));
    }
    void glass(View view, int radius) {
        view.setBackground(scene.glass(view, radius));
        if (!theme.solid) view.setElevation(dp(radius >= 30 ? 4 : 2));
    }
    GradientDrawable rounded(int color, int radius) {
        GradientDrawable result = new GradientDrawable();
        result.setColor(color);
        result.setCornerRadius(dp(radius));
        return result;
    }
    void activate(View target, String description, Runnable action) {
        Library scope = app.library;
        if (description != null) target.setContentDescription(description);
        target.setMinimumHeight(dp(48));
        target.setMinimumWidth(dp(48));
        target.setFocusable(true);
        target.setClickable(true);
        target.setOnClickListener(v -> {
            if (scope == app.library && !isFinishing() && v.isAttachedToWindow()) action.run();
        });
        target.setAccessibilityDelegate(new View.AccessibilityDelegate() {
            @Override public void onInitializeAccessibilityNodeInfo(View host, AccessibilityNodeInfo info) {
                super.onInitializeAccessibilityNodeInfo(host, info);
                info.setClassName(Button.class.getName());
            }
        });
        target.setDefaultFocusHighlightEnabled(false);
        feedback(target, 22);
    }
    void unavailable(View target, String reason) {
        target.setOnClickListener(null);
        target.setClickable(false);
        target.setFocusable(false);
        target.setEnabled(false);
        target.setStateDescription(reason);
        target.setAlpha(theme.high ? .72f : .52f);
    }
    private void feedback(View target, int radius) {
        target.setForeground(new RippleDrawable(ColorStateList.valueOf(theme.dark ? 0x35ffffff : 0x29194379),
                focusRing(radius), rounded(Color.WHITE, radius)));
    }
    StateListDrawable focusRing(int radius) {
        StateListDrawable focus = new StateListDrawable();
        GradientDrawable outer = rounded(Color.TRANSPARENT, radius);
        GradientDrawable inner = rounded(Color.TRANSPARENT, radius - 2);
        outer.setStroke(dp(2), theme.focus);
        inner.setStroke(dp(2), theme.focusInner);
        focus.addState(new int[]{android.R.attr.state_focused}, new LayerDrawable(new Drawable[]{
                outer, new InsetDrawable(inner, dp(2))}));
        focus.addState(new int[0], new ColorDrawable(Color.TRANSPARENT));
        return focus;
    }
    void styleSlider(SeekBar seek) {
        seek.setMinimumHeight(dp(48));
        seek.setForeground(focusRing(20));
        seek.setDefaultFocusHighlightEnabled(false);
        seek.setMinHeight(dp(8));
        seek.setMaxHeight(dp(8));
        GradientDrawable backing = rounded(theme.base, 4);
        backing.setSize(0, dp(8));
        GradientDrawable rail = rounded(theme.seekRemaining, 3);
        GradientDrawable played = rounded(theme.seekPlayed, 3);
        rail.setSize(0, dp(4));
        played.setSize(0, dp(4));
        LayerDrawable progress = new LayerDrawable(new Drawable[]{backing, rail,
                new ClipDrawable(played, Gravity.START, ClipDrawable.HORIZONTAL)});
        progress.setId(1, android.R.id.background);
        progress.setId(2, android.R.id.progress);
        for (int i = 0; i < 3; i++) {
            progress.setLayerGravity(i, Gravity.CENTER_VERTICAL | Gravity.FILL_HORIZONTAL);
            progress.setLayerHeight(i, dp(i == 0 ? 8 : 4));
        }
        seek.setProgressDrawable(progress);
        seek.setProgressBackgroundTintList(android.content.res.ColorStateList.valueOf(theme.seekRemaining));
        seek.setProgressTintList(android.content.res.ColorStateList.valueOf(theme.seekPlayed));
        GradientDrawable thumb = new GradientDrawable();
        thumb.setShape(GradientDrawable.OVAL);
        thumb.setSize(dp(20), dp(20));
        thumb.setColor(theme.focusInner);
        thumb.setStroke(dp(3), theme.seekPlayed);
        seek.setThumbTintList(null);
        seek.setThumb(thumb);
        seek.setThumbOffset(dp(10));
        seek.setSplitTrack(false);
    }
    TextView text(String value, int sp, int weight, int color) {
        TextView label = new TextView(this);
        label.setText(value);
        label.setTextColor(color);
        label.setTextSize(TypedValue.COMPLEX_UNIT_SP, sp);
        label.setTypeface(Typeface.create(Typeface.DEFAULT, weight, false));
        label.setIncludeFontPadding(false);
        label.setLineSpacing(dp(1), 1f);
        return label;
    }
    TextView detail(String value) { return text(value, 14, 450, theme.detail); }
    TextView title(String value, int sp) {
        TextView heading = text(value, sp, 750, theme.text);
        heading.setLetterSpacing(-.025f);
        heading.setAccessibilityHeading(true);
        return heading;
    }
    TextView section(LinearLayout parent, String label) {
        gap(parent, 22);
        TextView heading = title(label, 22);
        span(parent, heading);
        gap(parent, 10);
        return heading;
    }
    TextView action(String label, Glyph.Kind icon, boolean primary, Runnable run) {
        TextView button = text(label, 15, 650, primary ? theme.onAccent : theme.accent);
        inset(button, 14, 10);
        if (icon != null) {
            button.setCompoundDrawablesRelativeWithIntrinsicBounds(
                    new Glyph(icon, button.getCurrentTextColor(), dp(20)), null, null, null);
            button.setCompoundDrawablePadding(dp(8));
        }
        button.setGravity(Gravity.CENTER);
        if (primary) button.setBackground(rounded(theme.accent, 26));
        else glass(button, 26);
        activate(button, null, run);
        return button;
    }
    ImageView icon(Glyph.Kind kind, String description, Runnable action) {
        ImageView icon = new ImageView(this);
        icon.setImageDrawable(new Glyph(kind, theme.text, dp(24)));
        icon.setScaleType(ImageView.ScaleType.CENTER);
        activate(icon, description, action);
        icon.setTooltipText(description);
        return icon;
    }
    ImageView playIcon(boolean pause, Runnable run, boolean primary) {
        ImageView icon = icon(pause ? Glyph.Kind.PAUSE : Glyph.Kind.PLAY, pause ? "Pause" : "Play", run);
        icon.setImageDrawable(new Glyph(pause ? Glyph.Kind.PAUSE : Glyph.Kind.PLAY,
                primary ? theme.onAccent : theme.text, dp(primary ? 34 : 26)));
        if (primary) {
            icon.setMinimumWidth(dp(64)); icon.setMinimumHeight(dp(64));
            icon.setBackground(rounded(theme.accent, 36));
            feedback(icon, 32);
        }
        return icon;
    }
    // Hardware outline clipping is unavailable on a software Canvas. Preserve the sleeve in both modes.
    ImageView roundedImage(int radius) {
        return new ImageView(this) {
            final Path boundary = new Path();
            @Override protected void onSizeChanged(int w, int h, int oldW, int oldH) {
                super.onSizeChanged(w, h, oldW, oldH);
                boundary.rewind();
                boundary.addRoundRect(0, 0, w, h, dp(radius), dp(radius), Path.Direction.CW);
            }
            @Override protected void onDraw(Canvas canvas) {
                if (canvas.isHardwareAccelerated()) { super.onDraw(canvas); return; }
                int layer = canvas.save();
                canvas.clipPath(boundary);
                super.onDraw(canvas);
                canvas.restoreToCount(layer);
            }
        };
    }
    ImageView cover(Track track, int side) {
        int radius = side >= 180 ? 19 : side >= 90 ? 13 : 8;
        ImageView image = roundedImage(radius);
        image.setScaleType(ImageView.ScaleType.FIT_CENTER);
        image.setBackground(rounded(track.art[2], radius));
        image.setClipToOutline(true);
        image.setImportantForAccessibility(View.IMPORTANT_FOR_ACCESSIBILITY_NO);
        image.setLayoutParams(new LinearLayout.LayoutParams(dp(side), dp(side)));
        sleeves.bind(image, track, app.vault, side >= 180, app.services);
        return image;
    }
    LinearLayout pair(String heading, String supporting) {
        LinearLayout labels = column();
        span(labels, text(heading, 16, 620, theme.text));
        if (supporting != null && !supporting.isEmpty()) {
            gap(labels, 3); span(labels, detail(supporting));
        }
        return labels;
    }
    LinearLayout option(String heading, String supporting, Runnable run) {
        LinearLayout item = row();
        grow(item, pair(heading, supporting));
        inset(item, 6, 12);
        if (run != null) {
            disclose(item);
            activate(item, supporting == null ? heading : heading + ". " + supporting, run);
        }
        return item;
    }
    void disclose(LinearLayout item) {
        gap(item, 10);
        ImageView arrow = new ImageView(this);
        arrow.setImportantForAccessibility(View.IMPORTANT_FOR_ACCESSIBILITY_NO);
        arrow.setImageDrawable(new Glyph(Glyph.Kind.DISCLOSE, theme.accent, dp(22)));
        item.addView(arrow, dp(22), dp(22));
    }
    LinearLayout selection(String heading, String supporting, Runnable run) {
        LinearLayout item = option(heading, supporting, run);
        inset(item, 16, 14);
        glass(item, 20);
        return item;
    }
    EditText field(String hint, String initial, Consumer<String> change) {
        EditText input = new EditText(this);
        input.setSaveEnabled(false);
        input.setImportantForAutofill(View.IMPORTANT_FOR_AUTOFILL_NO);
        input.setImportantForContentCapture(View.IMPORTANT_FOR_CONTENT_CAPTURE_NO);
        input.setImeOptions(android.view.inputmethod.EditorInfo.IME_ACTION_SEARCH |
                android.view.inputmethod.EditorInfo.IME_FLAG_NO_PERSONALIZED_LEARNING);
        input.setInputType(android.text.InputType.TYPE_CLASS_TEXT | android.text.InputType.TYPE_TEXT_FLAG_NO_SUGGESTIONS);
        input.setHint(hint);
        input.setText(initial);
        input.setSingleLine(true);
        input.setTextColor(theme.text);
        input.setHintTextColor(theme.detail);
        input.setMinimumHeight(dp(50));
        input.setTextSize(TypedValue.COMPLEX_UNIT_SP, 16);
        input.setBackground(rounded(theme.frosted, 21));
        input.setDefaultFocusHighlightEnabled(false);
        input.setForeground(focusRing(21));
        inset(input, 16, 10);
        input.setCompoundDrawablesRelativeWithIntrinsicBounds(
                new Glyph(Glyph.Kind.SEARCH, theme.detail, dp(21)), null, null, null);
        input.setCompoundDrawablePadding(dp(8));
        input.addTextChangedListener(new TextWatcher() {
            public void beforeTextChanged(CharSequence s, int start, int count, int after) {}
            public void onTextChanged(CharSequence s, int start, int before, int count) { change.accept(s.toString()); }
            public void afterTextChanged(Editable text) {}
        });
        return input;
    }
    /** Fit complete controls to the actual pane, including split layouts and system insets. */
    ViewGroup actionRows(int spacing) {
        final int gap = dp(spacing);
        return new ViewGroup(this) {
            @Override protected void onMeasure(int widthSpec, int heightSpec) {
                int width = MeasureSpec.getSize(widthSpec);
                int limit = MeasureSpec.makeMeasureSpec(width, MeasureSpec.AT_MOST);
                for (int i = 0; i < getChildCount(); i++) {
                    getChildAt(i).measure(limit, MeasureSpec.makeMeasureSpec(0, MeasureSpec.UNSPECIFIED));
                }
                setMeasuredDimension(width, resolveSize(arrange(width, false), heightSpec));
            }
            @Override protected void onLayout(boolean changed, int l, int t, int r, int b) {
                arrange(r - l, true);
            }
            private int arrange(int width, boolean place) {
                int x = 0, y = 0, line = 0, first = 0;
                for (int i = 0; i < getChildCount(); i++) {
                    View child = getChildAt(i);
                    int w = child.getMeasuredWidth(), h = child.getMeasuredHeight();
                    // Keep the last two together when leaving one alone would be avoidable.
                    boolean pair = i == getChildCount() - 2 && i - first >= 2;
                    int remaining = pair ? w + gap + getChildAt(i + 1).getMeasuredWidth() : w;
                    if (x > 0 && x + (remaining <= width ? remaining : w) > width) {
                        first = i;
                        x = 0;
                        y += line + gap;
                        line = 0;
                    }
                    if (place) {
                        int left = getLayoutDirection() == LAYOUT_DIRECTION_RTL ? width - x - w : x;
                        child.layout(left, y, left + w, y + h);
                    }
                    line = Math.max(line, h);
                    x += w + gap;
                }
                return y + line;
            }
        };
    }
    HorizontalScrollView horizontal(LinearLayout content) {
        HorizontalScrollView shelf = new HorizontalScrollView(this);
        shelf.setHorizontalScrollBarEnabled(false);
        shelf.addView(content, new FrameLayout.LayoutParams(WRAP_CONTENT, WRAP_CONTENT));
        return shelf;
    }
}
