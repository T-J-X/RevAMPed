package dev.revamped;

import org.json.JSONArray;
import org.json.JSONException;
import org.json.JSONObject;
import java.util.*;

/**
 * Device-only, opt-in qualified plays. Credit belongs to a single pass through a queue occurrence.
 * There is no event for a tap, a queue edit, a seek or an unverified media completion.
 */
final class ListeningHistory {
    static final int MAX_EVENTS = 10_000, DAYS = 365;
    private static final int MAX_INTERVAL_MS = 2000;
    static final class Event {
        final String track;
        final int day;
        final boolean finished;
        Event(String track, int day, boolean finished) {
            this.track = track; this.day = day; this.finished = finished;
        }
    }
    static final class Evidence {
        int count, age;
        Evidence(int age) { this.age = age; }
    }
    private final ArrayList<Event> events = new ArrayList<>();
    private String occurrence;
    private boolean enabled, counted;
    private int credit, lastPosition;
    private long lastElapsed = -1, lastUptime;
    boolean enabled() { return enabled; }
    int count() { return events.size(); }
    static int today() { return (int)Math.floorDiv(System.currentTimeMillis(), 86400000L); }
    void collect(boolean on) {
        enabled = on;
        interrupt();
    }
    void clear() {
        events.clear();
        resetPass();
    }
    void interrupt() { lastElapsed = -1; }
    void resetPass() {
        interrupt();
        occurrence = null;
        credit = 0;
        counted = false;
    }
    void finish(Library.Entry current) {
        if (enabled && counted && current != null && current.uid.equals(occurrence) && !events.isEmpty()) {
            int last = events.size() - 1;
            Event previous = events.get(last);
            if (previous.track.equals(current.id)) events.set(last, new Event(previous.track, previous.day, true));
        }
        resetPass();
    }
    // Elapsed time includes sleep. Uptime excludes it. Both must agree with actual media progress.
    boolean observe(Library.Entry entry, int duration, int position, long elapsed, long uptime, int day) {
        if (!enabled || entry == null || duration <= 0 || position < 0 || position > duration) {
            interrupt();
            return false;
        }
        if (!entry.uid.equals(occurrence)) {
            resetPass();
            occurrence = entry.uid;
        }
        if (counted) return false;
        long interval = elapsed - lastElapsed, awake = uptime - lastUptime;
        int advance = position - lastPosition;
        boolean canCredit = lastElapsed >= 0 && interval > 0 && interval <= MAX_INTERVAL_MS &&
                awake > 0 && Math.abs(interval - awake) <= 50 && advance > 0 && advance <= interval + 120;
        lastPosition = position;
        lastElapsed = elapsed;
        lastUptime = uptime;
        if (!canCredit) return false;
        credit += (int)Math.min(advance, Math.min(awake, interval));
        int threshold = (int)Math.min(240_000L, ((long)duration + 1) / 2);
        if (credit < threshold) return false;
        counted = true;
        credit = threshold;
        events.add(new Event(entry.id, day, false));
        prune(day);
        return true;
    }
    boolean prune(int day) {
        int size = events.size();
        events.removeIf(e -> (long)day - e.day >= DAYS);
        if (events.size() > MAX_EVENTS) events.subList(0, events.size() - MAX_EVENTS).clear();
        return size != events.size();
    }
    Map<String, Evidence> evidence(int day) {
        Map<String, Evidence> result = new HashMap<>();
        for (Event e : events) {
            long age = (long)day - e.day;
            if (age < 0 || age >= DAYS) continue;
            Evidence signal = result.computeIfAbsent(e.track, key -> new Evidence((int)age));
            signal.count++;
            signal.age = Math.min(signal.age, (int)age);
        }
        return result;
    }
    List<String> finished(int day) {
        List<String> ids = new ArrayList<>();
        for (int i = events.size() - 1; i >= 0 && ids.size() < 100; i--) {
            Event e = events.get(i);
            if (e.finished && e.day <= day && (long)day - e.day < DAYS) ids.add(e.track);
        }
        Collections.reverse(ids);
        return ids;
    }
    // Deliberately omit even hashed recording IDs. Array position groups events only inside this export.
    byte[] export(int today) throws JSONException {
        Map<String, JSONArray> groups = new HashMap<>();
        for (Event e : events) {
            if (e.day > today || (long)today - e.day >= DAYS) continue;
            groups.computeIfAbsent(e.track, unused -> new JSONArray()).put(
                    new JSONObject().put("utcDay", java.time.LocalDate.ofEpochDay(e.day).toString())
                            .put("finished", e.finished));
        }
        List<JSONArray> entries = new ArrayList<>(groups.values());
        Collections.shuffle(entries);
        return new JSONObject().put("schemaVersion", 1).put("playsByRecording", new JSONArray(entries))
                .toString().getBytes(java.nio.charset.StandardCharsets.UTF_8);
    }
    ListeningHistory copy() {
        ListeningHistory result = new ListeningHistory();
        result.events.addAll(events);
        result.enabled = enabled;
        result.counted = counted;
        result.credit = credit;
        result.occurrence = occurrence;
        return result;
    }
    JSONObject json() throws JSONException {
        JSONArray stored = new JSONArray();
        for (Event e : events) stored.put(new JSONArray().put(e.track).put(e.day).put(e.finished));
        return new JSONObject().put("events", stored)
                .put("occurrence", occurrence == null ? "" : occurrence)
                .put("counted", counted).put("credit", credit);
    }
    void read(JSONObject json, Library library) throws JSONException {
        if (json == null) return;
        // Legacy snapshots may contain a positive preference. Loading data grants no consent.
        enabled = false;
        JSONArray stored = json.getJSONArray("events");
        if (stored.length() > MAX_EVENTS) throw new JSONException("Invalid history length");
        for (int i = 0; i < stored.length(); i++) {
            JSONArray item = stored.getJSONArray(i);
            if (!library.tracks.containsKey(item.getString(0))) throw new JSONException("Unknown recording");
            events.add(new Event(item.getString(0), item.getInt(1), item.getBoolean(2)));
        }
        String uid = json.getString("occurrence");
        if (library.queue.current() != null && library.queue.current().uid.equals(uid)) {
            occurrence = uid;
            counted = json.getBoolean("counted");
            credit = json.getInt("credit");
            if (credit < 0 || credit > 240_000) throw new JSONException("Invalid listening progress");
        }
    }
}
