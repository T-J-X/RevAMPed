package dev.revamped;

import android.app.AlertDialog;
import android.text.*;
import android.view.*;
import android.widget.*;
import java.util.*;
import static android.view.ViewGroup.LayoutParams.MATCH_PARENT;
import static dev.revamped.ToneBook.*;

/** A route-scoped editor. Updating a gain leaves its slider, focus and scroll position intact. */
final class ToneEditor {
    private final MainActivity ui;
    private final SoundEngine sound;
    private final ToneBook book;
    private final Slot slot;
    private final Output assigned, manual;
    private final Map<String, TextView> presetsByName = new LinkedHashMap<>();
    private final ToneGraph graph;
    private final TextView preset, summary, status, input, risk, headroom;
    private TextView toggle;
    private final TextView[] gains = new TextView[11];
    private final SeekBar[] sliders = new SeekBar[11];

    ToneEditor(MainActivity ui) {
        this.ui = ui;
        sound = ui.app.player.sound;
        book = sound.book;
        slot = sound.slot();
        assigned = book.assigned(sound.output);
        manual = book.manual;
        graph = new ToneGraph(ui, this::adjust);
        preset = ui.title("", 23);
        summary = ui.detail("");
        status = ui.detail("");
        status.setAccessibilityLiveRegion(View.ACCESSIBILITY_LIVE_REGION_POLITE);
        input = ui.text("", 14, 620, ui.theme.text);
        risk = ui.detail("");
        headroom = ui.text("", 15, 650, ui.theme.accent);
    }
    private boolean valid() { return ui.current(this) && slot == sound.slot(); }
    void show(LinearLayout page) {
        LinearLayout card = ui.column();
        ui.glass(card, 28);
        ui.inset(card, 16, 16);
        LinearLayout heading = ui.largeText ? ui.column() : ui.row();
        LinearLayout labels = ui.column();
        ui.span(labels, preset);
        ui.gap(labels, 3);
        ui.span(labels, summary);
        toggle = ui.action(book.enabled ? "Bypass" : "Enable", Glyph.Kind.EQ, true, () -> {
            if (!valid()) return;
            sound.toggle();
        });
        if (ui.largeText) {
            ui.span(heading, labels); ui.gap(heading, 8); ui.span(heading, toggle);
        } else { ui.grow(heading, labels); ui.gap(heading, 6); heading.addView(toggle); }
        ui.span(card, heading);
        ui.gap(card, 10);
        ui.span(card, status);
        ui.gap(card, 13);
        card.addView(graph, MATCH_PARENT, ui.dp(ui.largeText ? 157 : 122));
        ui.gap(card, 7);
        ui.span(card, ui.detail("Band gain · dB  /  Frequency · Hz"));
        ui.gap(card, 13);
        ui.span(card, input);
        ui.gap(card, 4);
        ui.span(card, risk);
        ui.span(page, card);
        ui.gap(page, 12);

        LinearLayout presets = ui.row();
        for (String name : book.factory.keySet()) {
            if (presets.getChildCount() > 0) ui.gap(presets, 7);
            TextView button = ui.action(name, null, false, () -> pick(name));
            presetsByName.put(name, button);
            presets.addView(button);
        }
        ui.span(page, ui.horizontal(presets));
        ui.span(page, ui.option("Presets", "Choose, save or reset a sound", this::manage));
        ui.span(page, ui.option("Output profile", book.manual == null ? "Automatic · " + assigned.title :
                "This session · " + assigned.title, this::outputs));
        ui.section(page, "Gain");
        LinearLayout auto = ui.row();
        ui.inset(auto, 6, 5);
        ui.grow(auto, ui.text("Auto headroom", 16, 620, ui.theme.text));
        auto.addView(headroom);
        ui.activate(auto, "Auto headroom", () -> {
            if (!valid()) return;
            slot.shape = slot.shape.headroom(!slot.shape.automatic);
            sound.changed();
        });
        ui.span(page, auto);
        addControl(page, PREAMP);
        ui.span(page, ui.detail("Auto lowers the input by the largest boost plus 1 dB when needed. " +
                "Your preamp can lower it further."));
        ui.section(page, "Bands");
        if (sound.rate == 0) {
            ui.span(page, ui.detail("Source rate unknown. Available high frequencies depend on the recording and output."));
        } else if (!available(9, sound.rate)) {
            ui.span(page, ui.detail("This source is " + sound.rate + " Hz. Higher bands are unavailable for this track."));
        }
        if (sound.rate == 0 || !available(9, sound.rate)) ui.gap(page, 12);
        LinearLayout bands = ui.column();
        ui.glass(bands, 24);
        ui.inset(bands, 10, 7);
        for (int i = 0; i < HZ.length; i++) addControl(bands, i);
        ui.span(page, bands);
        ui.gap(page, 14);
        ui.span(page, ui.detail("Drag a point or slider. Tap a value to enter a gain or reset it. " +
                "The graph shows requested band gains before input attenuation. " +
                "Android controls the actual filters and output rate."));
        ui.gap(page, 10);
        ui.span(page, ui.detail("Sound settings apply across libraries on this device. " +
                "Profiles use output categories. A manual choice lasts until you choose Automatic or the app restarts."));
        update();
    }
    private void addControl(LinearLayout parent, int index) {
        int n = index + 1;
        LinearLayout line = ui.row();
        TextView name = ui.text(label(index), 14, 610, ui.theme.text);
        TextView value = gains[n] = ui.text("", 14, 650, ui.theme.accent);
        name.setImportantForAccessibility(View.IMPORTANT_FOR_ACCESSIBILITY_NO);
        value.setGravity(Gravity.CENTER);
        ui.activate(value, "Adjust " + label(index), () -> numeric(index));
        SeekBar slider = sliders[n] = new SeekBar(ui);
        ui.styleSlider(slider);
        slider.setMin(index == PREAMP ? -24 : -12);
        slider.setMax(index == PREAMP ? 0 : 12);
        slider.setKeyProgressIncrement(1);
        slider.setContentDescription("Equalizer " + label(index));
        slider.setOnSeekBarChangeListener(new SeekBar.OnSeekBarChangeListener() {
            @Override public void onProgressChanged(SeekBar view, int gain, boolean user) {
                if (user) adjust(index, gain);
            }
            @Override public void onStartTrackingTouch(SeekBar view) { }
            @Override public void onStopTrackingTouch(SeekBar view) { }
        });
        if (ui.largeText || ui.width < 360) {
            ui.grow(line, name);
            line.addView(value);
            ui.span(parent, line);
            parent.addView(slider, MATCH_PARENT, ui.dp(48));
        } else {
            line.addView(name, ui.dp(67), ViewGroup.LayoutParams.WRAP_CONTENT);
            line.addView(slider, new LinearLayout.LayoutParams(0, ui.dp(48), 1f));
            line.addView(value, ui.dp(62), ViewGroup.LayoutParams.WRAP_CONTENT);
            ui.span(parent, line);
        }
    }
    private void adjust(int index, int gain) {
        if (!valid() || !available(index, sound.rate) || gain == slot.shape.value(index)) return;
        slot.shape = slot.shape.adjust(index, gain);
        sound.changed();
    }
    void update() {
        if (!valid()) return;
        Shape shape = slot.shape;
        graph.display(shape, sound.rate);
        preset.setText(slot.selection);
        summary.setText((book.edited(slot) ? "Edited · " : "") + assigned.title);
        if (!sound.status().contentEquals(status.getText())) status.setText(sound.status());
        String action = book.enabled ? "Bypass" : "Enable";
        if (!action.contentEquals(toggle.getText())) toggle.setText(action);
        toggle.setStateDescription(sound.status());
        for (Map.Entry<String, TextView> choice : presetsByName.entrySet()) {
            boolean selected = choice.getKey().equals(slot.selection) && !book.edited(slot);
            choice.getValue().setSelected(selected);
            choice.getValue().setStateDescription(selected ? "Selected" : null);
        }
        status.setTextColor(sound.state == SoundEngine.State.UNAVAILABLE ? ui.theme.danger : ui.theme.detail);
        input.setText("Input target  " + db(shape.input(sound.rate)) + "   ·   " +
                (shape.automatic ? "Auto headroom" : "Manual"));
        int peak = shape.peak(sound.rate);
        risk.setTextColor(peak > 0 ? ui.theme.danger : ui.theme.detail);
        risk.setText(peak > 0 ? "Clipping risk · " + db(peak) + " above unity" :
                peak == 0 ? "No boost above unity" :
                "Estimated margin · " + (-peak) + " dB");
        headroom.setText(shape.automatic ? "On" : "Off");
        ((View)headroom.getParent()).setStateDescription(headroom.getText());
        for (int i = PREAMP; i < HZ.length; i++) {
            SeekBar slider = sliders[i + 1];
            TextView value = gains[i + 1];
            boolean available = available(i, sound.rate);
            String gain = db(shape.value(i));
            value.setText(available ? gain : "N/A");
            value.setEnabled(available);
            slider.setEnabled(available);
            slider.setProgress(available ? shape.value(i) : 0);
            slider.setAlpha(available ? 1f : .36f);
            String description = available ? gain + ". " + sound.status() :
                    "Unavailable at this source rate. Saved " + gain + ". No gain applied.";
            slider.setStateDescription(description);
            value.setStateDescription(description);
        }
    }
    private void numeric(int index) {
        if (!valid() || !available(index, sound.rate)) return;
        int min = index == PREAMP ? -24 : -12, max = index == PREAMP ? 0 : 12;
        AlertDialog.Builder builder = ui.builder().setTitle(label(index) + " gain")
                .setMessage(min + " to " + max + " dB");
        EditText field = new EditText(builder.getContext());
        field.setInputType(InputType.TYPE_CLASS_NUMBER | InputType.TYPE_NUMBER_FLAG_SIGNED);
        field.setHint("Gain in dB");
        field.setText(String.valueOf(slot.shape.value(index)));
        field.selectAll();
        AlertDialog dialog = ui.show(builder.setView(field)
                .setNeutralButton("Reset", null)
                .setNegativeButton("Cancel", null).setPositiveButton("Apply", null));
        ui.dialogAction(dialog, AlertDialog.BUTTON_NEUTRAL, () -> adjust(index, 0));
        dialog.getButton(AlertDialog.BUTTON_POSITIVE).setOnClickListener(v -> {
            if (!ui.liveDialog(dialog, v)) return;
            try {
                int gain = Integer.parseInt(field.getText().toString().trim());
                if (gain < min || gain > max) throw new NumberFormatException();
                if (ui.consumeDialog(dialog, v)) adjust(index, gain);
            } catch (NumberFormatException invalid) { field.setError("Enter " + min + " to " + max + " dB"); }
        });
        field.requestFocus();
    }
    private void refresh() {
        sound.changed();
        if (!valid() || manual != book.manual || assigned != book.assigned(sound.output)) ui.reopenSound();
    }
    private void pick(String name) {
        if (!valid()) return;
        book.select(slot, name);
        refresh();
    }
    private void outputs() {
        ArrayList<String> choices = new ArrayList<>();
        choices.add("Automatic");
        for (Output route : Output.values()) choices.add(route.title);
        boolean canReset = assigned != Output.DEFAULT;
        if (canReset) choices.add("Remove " + assigned.title + " profile");
        ui.choose("Output profile", choices, i -> {
            if (!valid()) return;
            if (i == 0) { book.manual = null; refresh(); }
            else if (i <= Output.values().length) {
                Output route = Output.values()[i - 1];
                book.separate(route, true);
                book.manual = route;
                refresh();
            } else {
                ui.confirm("Remove this profile?", "This category will use System default. Named presets are kept.",
                        "Remove", () -> {
                            if (!valid()) return;
                            book.separate(assigned, false);
                            refresh();
                        });
            }
        });
    }
    private void manage() {
        ArrayList<String> choices = new ArrayList<>();
        if (!book.custom.isEmpty()) choices.add("Choose saved preset");
        if (book.custom.size() < MAX_PRESETS) choices.add(book.edited(slot) ? "Save as new preset" : "Duplicate preset");
        if (book.edited(slot)) choices.add("Revert edits");
        if (book.custom.containsKey(slot.selection)) {
            if (book.edited(slot)) choices.add("Update preset");
            choices.add("Rename preset");
            choices.add("Delete preset");
        }
        choices.add("Reset to Flat");
        ui.choose("Presets", choices, i -> {
            if (!valid()) return;
            switch (choices.get(i)) {
                case "Choose saved preset":
                    ArrayList<String> names = new ArrayList<>(book.custom.keySet());
                    ui.choose("Saved presets", names, selected -> pick(names.get(selected)));
                    break;
                case "Revert edits": pick(slot.selection); break;
                case "Update preset": book.replace(slot); refresh(); break;
                case "Rename preset": name(true); break;
                case "Delete preset":
                    String original = slot.selection;
                    Shape offered = book.custom.get(original);
                    ui.confirm("Delete preset?", "The current sound stays as an edit wherever it’s in use.",
                            "Delete", () -> {
                                if (!valid() || !slot.selection.equals(original) || book.custom.get(original) != offered) return;
                                book.delete(original);
                                refresh();
                            });
                    break;
                case "Reset to Flat": pick(FLAT); break;
                default: name(false);
            }
        });
    }
    private void name(boolean rename) {
        AlertDialog.Builder builder = ui.builder().setTitle(rename ? "Rename preset" : "Save preset");
        EditText field = new EditText(builder.getContext());
        field.setSingleLine(true);
        field.setHint("Preset name");
        field.setFilters(new InputFilter[]{new InputFilter.LengthFilter(40)});
        String original = slot.selection;
        Shape offered = book.custom.get(original);
        if (rename) { field.setText(original); field.selectAll(); }
        AlertDialog dialog = ui.show(builder.setView(field)
                .setNegativeButton("Cancel", null).setPositiveButton("Save", null));
        dialog.getButton(AlertDialog.BUTTON_POSITIVE).setOnClickListener(v -> {
            if (!ui.liveDialog(dialog, v)) return;
            if (!valid() || !slot.selection.equals(original) || rename && book.custom.get(original) != offered) {
                dialog.dismiss();
                return;
            }
            String name = field.getText().toString().trim();
            if (!book.canUse(name, rename ? original : null) || !rename && book.custom.size() >= MAX_PRESETS) {
                field.setError("Choose a different name, up to 40 characters");
                return;
            }
            if (!ui.consumeDialog(dialog, v)) return;
            if (rename) book.rename(original, name);
            else book.saveAs(slot, name);
            refresh();
        });
        field.requestFocus();
    }
}
