package dev.revamped;

import java.nio.ByteBuffer;
import java.nio.ByteOrder;
import java.nio.charset.StandardCharsets;

/** A single low-level calibration tone, never a melody or recording. */
final class StudyTone {
    static final int RATE = 44100;
    static int size(int ms) { return 44 + (int)((long) RATE * ms / 1000) * 2; }

    static byte[] render(Track track) {
        if (!track.study()) throw new IllegalArgumentException("Not a study tone");
        int size = size(track.durationMs);
        ByteBuffer out = ByteBuffer.allocate(size).order(ByteOrder.LITTLE_ENDIAN);
        out.put("RIFF".getBytes(StandardCharsets.US_ASCII)).putInt(size - 8)
           .put("WAVEfmt ".getBytes(StandardCharsets.US_ASCII)).putInt(16)
           .putShort((short)1).putShort((short)1).putInt(RATE).putInt(RATE * 2)
           .putShort((short)2).putShort((short)16)
           .put("data".getBytes(StandardCharsets.US_ASCII)).putInt(size - 44);
        int samples = (size - 44) / 2;
        for (int n = 0; n < samples; n++) {
            double edge = Math.min(1, Math.min(n, samples - 1 - n) / 2205.0);
            double sample = StrictMath.sin((2 * StrictMath.PI * track.toneHz * n) / RATE);
            out.putShort((short)Math.round(1250 * sample * edge));
        }
        return out.array();
    }
}
