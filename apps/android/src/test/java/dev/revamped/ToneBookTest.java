package dev.revamped;

import org.json.JSONObject;
import org.junit.Test;
import static org.junit.Assert.*;
import static dev.revamped.ToneBook.*;
import static dev.revamped.ToneBook.Output.*;

public class ToneBookTest {
    @Test public void bypassStartsFlatAndManualControlsCannotExceedTheirRanges() {
        ToneBook book = ToneBook.read(null);
        assertFalse(book.enabled);
        Shape neutral = book.active(DEFAULT).shape;
        assertTrue(neutral.automatic);
        assertEquals(0, neutral.input(44100));
        assertEquals(0, neutral.peak(44100));
        assertEquals(10, HZ.length);
        for (int i = 0; i < 10; i++) {
            assertEquals(0, neutral.value(i));
            assertTrue(HZ[i] < EDGE[i] && (i == 0 || HZ[i] > EDGE[i - 1]));
            assertEquals(-12, neutral.adjust(i, -12).value(i));
            assertEquals(-13, neutral.adjust(i, 12).input(44100));
            int band = i;
            assertThrows(IllegalArgumentException.class, () -> neutral.adjust(band, 13));
            assertThrows(IllegalArgumentException.class, () -> neutral.adjust(band, -13));
        }
        assertThrows(IllegalArgumentException.class, () -> neutral.adjust(PREAMP, 1));
        assertThrows(IllegalArgumentException.class, () -> neutral.adjust(PREAMP, -25));
    }
    @Test public void conservativeInputNeverRaisesManualPreampAndNyquistLimitedBandsAreNeutralized() {
        Shape treble = NEUTRAL.adjust(8, 4).adjust(9, 12);
        assertEquals(-13, treble.input(44100));
        assertEquals(-5, treble.input(32000));
        assertEquals(0, treble.input(16000));
        assertEquals(-13, treble.input(0));
        assertEquals(-24, treble.adjust(PREAMP, -24).input(44100));
        assertEquals(12, treble.headroom(false).peak(44100));
        assertEquals(-1, treble.peak(44100));
        SoundEngine.Frame frame = new SoundEngine.Frame(treble, 32000);
        assertEquals(0, frame.gain[9], 0);
        assertEquals(4, frame.gain[8], 0);
        assertEquals(-5, frame.input, 0);
        assertEquals(12, treble.value(9));
        SoundEngine.Frame other = new SoundEngine.Frame(treble.adjust(8, -4).adjust(9, 0), 48000);
        for (int i = 0; i < 7; i++) {
            SoundEngine.Frame ramp = new SoundEngine.Frame(frame, other, i / 6f);
            for (float gain : ramp.gain) assertTrue(Float.isFinite(gain) && gain + ramp.input <= 0);
        }
    }
    @Test public void profilePrecedenceAndNamedCurvesRoundTripWithoutTheManualSessionChoice() {
        ToneBook book = new ToneBook();
        book.enabled = true;
        Slot shared = book.active(DEFAULT);
        book.select(shared, "Vocal");
        book.separate(WIRED, true);
        Slot wired = book.active(WIRED);
        wired.shape = wired.shape.adjust(4, 8).adjust(PREAMP, -10);
        assertTrue(book.edited(wired));
        assertTrue(book.saveAs(wired, "Train"));
        assertFalse(book.edited(wired));
        assertFalse(book.saveAs(shared, "tRain"));
        assertFalse(book.rename("Train", "FlAt"));
        book.separate(USB, true);
        book.select(book.active(USB), "Train");
        book.separate(BUILTIN, true);
        book.select(book.active(BUILTIN), "Train");
        book.active(BUILTIN).shape = book.active(BUILTIN).shape.adjust(4, -9);
        wired.shape = wired.shape.adjust(4, 7);
        book.replace(wired);
        assertEquals(-9, book.active(BUILTIN).shape.value(4));
        assertEquals(7, book.active(USB).shape.value(4));
        assertTrue(book.rename("Train", "Quiet"));
        book.manual = WIRED;
        assertSame(wired, book.active(DEFAULT));
        assertSame(wired, book.active(BUILTIN));
        ToneBook loaded = ToneBook.read(book.encode());
        assertNull(loaded.manual);
        assertTrue(loaded.enabled);
        assertEquals("Quiet", loaded.active(WIRED).selection);
        assertSame(loaded.active(DEFAULT), loaded.active(WIRELESS));
        assertFalse(loaded.edited(loaded.active(USB)));
        assertTrue(loaded.edited(loaded.active(BUILTIN)));
        loaded.delete("Quiet");
        assertEquals(7, loaded.active(USB).shape.value(4));
        assertTrue(loaded.edited(loaded.active(USB)));
        loaded.manual = WIRED;
        loaded.separate(WIRED, false);
        assertNull(loaded.manual);
        assertEquals("Vocal", loaded.active(WIRED).selection);
        assertFalse(loaded.custom.containsKey("Quiet"));
    }
    @Test public void malformedSavedEffectsFailToBypassAndPresetNamesAreBounded() throws Exception {
        ToneBook book = new ToneBook();
        book.enabled = true;
        Slot slot = book.active(DEFAULT);
        for (String invalid : new String[]{"", " ", "line\nbreak", "\u202etext", "x".repeat(41), "warm"}) {
            assertFalse(book.saveAs(slot, invalid));
        }
        for (int i = 0; i < MAX_PRESETS; i++) assertTrue(book.saveAs(slot, "Sound " + i));
        assertFalse(book.saveAs(slot, "Remaining"));
        assertEquals(MAX_PRESETS, ToneBook.read(book.encode()).custom.size());
        JSONObject root = new JSONObject(book.encode());
        root.getJSONObject("outputs").getJSONObject("DEFAULT").getJSONArray("bands").put(3, 2.5);
        for (String invalid : new String[]{root.toString(), "{}", "[", "x".repeat(66000),
                book.encode().replace("\"enabled\":true", "\"enabled\":1")}) {
            ToneBook recovered = ToneBook.read(invalid);
            assertFalse(recovered.enabled);
            assertTrue(recovered.custom.isEmpty());
            assertTrue(NEUTRAL.same(recovered.active(DEFAULT).shape));
        }
    }
}
