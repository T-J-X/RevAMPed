package dev.revamped;

import java.util.*;
import org.json.*;

/** Device-wide sound preferences. No track, provider, device name or network identity is stored. */
final class ToneBook {
    enum Output {
        DEFAULT("System default"), BUILTIN("Built-in"), WIRED("Wired"), USB("USB"), WIRELESS("Bluetooth");
        final String title;
        Output(String title) { this.title = title; }
    }
    static final int[] HZ = {31, 63, 125, 250, 500, 1000, 2000, 4000, 8000, 16000};
    // Android uses increasing upper edges, not the nominal centres shown on the graph.
    static final int[] EDGE = {44, 89, 177, 354, 707, 1414, 2828, 5657, 11314, 24000};
    static final int MAX_PRESETS = 24, PREAMP = -1;
    static final String FLAT = "Flat";
    static final Shape NEUTRAL = new Shape(new int[10], 0, true);
    static final class Shape {
        private final int[] bands;
        final int preamp;
        final boolean automatic;
        Shape(int[] bands, int preamp, boolean automatic) {
            if (bands.length != HZ.length || preamp < -24 || preamp > 0) throw new IllegalArgumentException();
            for (int gain : bands) if (gain < -12 || gain > 12) throw new IllegalArgumentException();
            this.bands = bands.clone();
            this.preamp = preamp;
            this.automatic = automatic;
        }
        int value(int index) { return index == PREAMP ? preamp : bands[index]; }
        Shape adjust(int index, int gain) {
            if (index == PREAMP) return new Shape(bands, gain, automatic);
            int[] copy = bands.clone();
            copy[index] = gain;
            return new Shape(copy, preamp, automatic);
        }
        Shape headroom(boolean active) { return new Shape(bands, preamp, active); }
        int maxBoost(int rate) {
            int max = 0;
            for (int i = 0; i < bands.length; i++) if (available(i, rate)) max = Math.max(max, bands[i]);
            return max;
        }
        int input(int rate) {
            int boost = maxBoost(rate);
            return automatic && boost > 0 ? Math.min(preamp, -boost - 1) : preamp;
        }
        int peak(int rate) { return input(rate) + maxBoost(rate); }
        boolean same(Shape other) {
            return other != null && preamp == other.preamp && automatic == other.automatic &&
                    Arrays.equals(bands, other.bands);
        }
        JSONObject json() throws JSONException {
            JSONArray values = new JSONArray();
            for (int value : bands) values.put(value);
            return new JSONObject().put("bands", values).put("preamp", preamp).put("auto", automatic);
        }
        static Shape read(JSONObject data) throws JSONException {
            JSONArray values = data.getJSONArray("bands");
            if (values.length() != HZ.length) throw new JSONException("Band count");
            int[] bands = new int[HZ.length];
            for (int i = 0; i < bands.length; i++) {
                if (!(values.get(i) instanceof Integer)) throw new JSONException("Band gain");
                bands[i] = values.getInt(i);
            }
            if (!(data.get("preamp") instanceof Integer) || !(data.get("auto") instanceof Boolean)) {
                throw new JSONException("Control range");
            }
            return new Shape(bands, data.getInt("preamp"), data.getBoolean("auto"));
        }
    }
    static boolean available(int index, int rate) {
        return index == PREAMP || rate == 0 || HZ[index] * 2 < rate;
    }
    static String label(int index) {
        if (index == PREAMP) return "Preamp";
        return HZ[index] < 1000 ? HZ[index] + " Hz" : HZ[index] / 1000 + " kHz";
    }
    static String db(int gain) { return (gain > 0 ? "+" : "") + gain + " dB"; }

    static final class Slot {
        String selection;
        Shape shape;
        Slot(String name, Shape shape) { selection = name; this.shape = shape; }
        Slot copy() { return new Slot(selection, shape); }
    }
    final Map<String, Shape> factory = new LinkedHashMap<>();
    final Map<String, Shape> custom = new LinkedHashMap<>();
    final Map<Output, Slot> profiles = new EnumMap<>(Output.class);
    boolean enabled;
    Output manual;
    ToneBook() {
        factory.put(FLAT, NEUTRAL);
        factory.put("Warm", new Shape(new int[]{2,3,2,1,0,0,0,-1,-1,0}, 0, true));
        factory.put("Vocal", new Shape(new int[]{-2,-2,-1,0,1,2,2,1,0,-1}, 0, true));
        factory.put("Air", new Shape(new int[]{0,0,-1,-1,0,0,1,2,2,1}, 0, true));
        profiles.put(Output.DEFAULT, new Slot(FLAT, NEUTRAL));
    }
    Shape preset(String name) { return factory.containsKey(name) ? factory.get(name) : custom.get(name); }
    boolean edited(Slot slot) { return !slot.shape.same(preset(slot.selection)); }
    Output assigned(Output actual) {
        if (manual != null && profiles.containsKey(manual)) return manual;
        return profiles.containsKey(actual) ? actual : Output.DEFAULT;
    }
    Slot active(Output actual) { return profiles.get(assigned(actual)); }
    void separate(Output category, boolean separate) {
        if (category == Output.DEFAULT) return;
        if (separate) profiles.putIfAbsent(category, profiles.get(Output.DEFAULT).copy());
        else {
            profiles.remove(category);
            if (manual == category) manual = null;
        }
    }
    void select(Slot slot, String name) {
        Shape chosen = preset(name);
        if (chosen == null) return;
        slot.selection = name;
        slot.shape = chosen;
    }
    boolean canUse(String name, String except) {
        if (name == null || name.isEmpty() || name.length() > 40 || !name.equals(name.trim()) ||
                name.matches("(?s).*[\\p{Cntrl}\\p{Cf}].*")) return false;
        for (String existing : factory.keySet()) if (existing.equalsIgnoreCase(name)) return false;
        for (String existing : custom.keySet()) {
            if (!existing.equals(except) && existing.equalsIgnoreCase(name)) return false;
        }
        return true;
    }
    boolean saveAs(Slot slot, String name) {
        if (custom.size() == MAX_PRESETS || !canUse(name, null)) return false;
        custom.put(name, slot.shape);
        slot.selection = name;
        return true;
    }
    void replace(Slot slot) {
        Shape original = custom.get(slot.selection);
        if (original == null) return;
        custom.put(slot.selection, slot.shape);
        for (Slot other : profiles.values()) {
            if (other.selection.equals(slot.selection) && other.shape.same(original)) other.shape = slot.shape;
        }
    }
    boolean rename(String source, String name) {
        if (!custom.containsKey(source) || !canUse(name, source)) return false;
        custom.put(name, custom.remove(source));
        for (Slot slot : profiles.values()) if (slot.selection.equals(source)) slot.selection = name;
        return true;
    }
    void delete(String name) {
        if (custom.remove(name) == null) return;
        // Preserve the audible curve as an edit. Deleting a preset never jumps the output.
        for (Slot slot : profiles.values()) if (slot.selection.equals(name)) slot.selection = FLAT;
    }
    String encode() {
        try {
            JSONArray saved = new JSONArray();
            for (Map.Entry<String, Shape> preset : custom.entrySet()) {
                saved.put(preset.getValue().json().put("name", preset.getKey()));
            }
            JSONObject slots = new JSONObject();
            for (Map.Entry<Output, Slot> entry : profiles.entrySet()) {
                Slot slot = entry.getValue();
                slots.put(entry.getKey().name(), slot.shape.json().put("preset", slot.selection));
            }
            return new JSONObject().put("version", 1).put("enabled", enabled).put("custom", saved)
                    .put("outputs", slots).toString();
        } catch (JSONException impossible) { throw new IllegalStateException("Sound settings unavailable"); }
    }
    static ToneBook read(String encoded) {
        ToneBook book = new ToneBook();
        if (encoded == null || encoded.length() > 64 << 10) return book;
        try {
            JSONObject root = new JSONObject(encoded);
            if (!Integer.valueOf(1).equals(root.opt("version")) || !(root.get("enabled") instanceof Boolean)) return book;
            JSONArray custom = root.getJSONArray("custom");
            if (custom.length() > MAX_PRESETS) return book;
            for (int i = 0; i < custom.length(); i++) {
                JSONObject data = custom.getJSONObject(i);
                if (!(data.get("name") instanceof String)) throw new JSONException("Preset name");
                String name = data.getString("name");
                if (!book.canUse(name, null)) throw new JSONException("Preset name");
                book.custom.put(name, Shape.read(data));
            }
            JSONObject profiles = root.getJSONObject("outputs");
            if (!profiles.has(Output.DEFAULT.name())) throw new JSONException("Missing default");
            for (Output route : Output.values()) {
                if (!profiles.has(route.name())) continue;
                JSONObject saved = profiles.getJSONObject(route.name());
                String preset = saved.getString("preset");
                if (book.preset(preset) == null) throw new JSONException("Preset absent");
                book.profiles.put(route, new Slot(preset, Shape.read(saved)));
            }
            book.enabled = root.getBoolean("enabled");
            return book;
        } catch (JSONException | RuntimeException invalid) { return new ToneBook(); }
    }
}
