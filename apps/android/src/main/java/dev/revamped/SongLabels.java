package dev.revamped;

import java.nio.charset.StandardCharsets;
import java.text.NumberFormat;
import java.util.Locale;

/** Compact source facts only. A container, title or file path is never evidence for a badge. */
final class SongLabels {
    final boolean explicit, codec, quality;

    SongLabels(boolean explicit, boolean codec, boolean quality) {
        this.explicit = explicit;
        this.codec = codec;
        this.quality = quality;
    }

    static boolean declaredExplicit(Object value) {
        if (!(value instanceof String)) return false;
        String text = (String)value;
        return text.length() <= 64 && text.getBytes(StandardCharsets.UTF_8).length <= 64 &&
                "explicit".equalsIgnoreCase(text.trim());
    }

    static String compactCodec(String raw) {
        if (raw == null || raw.length() > 32 || raw.getBytes(StandardCharsets.UTF_8).length > 32) return "";
        switch (raw.trim().toLowerCase(Locale.ROOT)) {
            case "alac": return "ALAC";
            case "flac": return "FLAC";
            case "lpcm": case "pcm": case "pcm_s16le": case "pcm_s24le": case "pcm_s32le":
            case "pcm_s16be": case "pcm_s24be": case "pcm_s32be": case "pcm_f32le": case "pcm_f64le":
                return "PCM";
            case "mp3": case ".mp3": return "MP3";
            case "aac": case "aac-lc": return "AAC";
            case "he-aac": return "HE-AAC";
            case "aac-eld": return "AAC-ELD";
            case "opus": return "Opus";
            case "vorbis": return "Vorbis";
            case "wavpack": return "WavPack";
            case "ape": return "APE";
            case "tta": return "TTA";
            case "ac3": case "ac-3": return "AC-3";
            case "eac3": case "ec-3": return "E-AC-3";
            default: return "";
        }
    }

    String format(Track track) {
        java.util.StringJoiner labels = new java.util.StringJoiner(" · ");
        if (explicit && track.explicit) labels.add("Explicit");
        if (codec) {
            String known = compactCodec(track.study() ? "PCM" :
                    track.remote ? track.codec : TagSearch.audioTag(track.codec));
            if (!known.isEmpty()) labels.add(known);
        }
        if (quality) {
            if (track.sourceBits > 0) labels.add(track.sourceBits + "-bit");
            if (track.labelRate > 0) {
                NumberFormat number = NumberFormat.getNumberInstance();
                number.setMaximumFractionDigits(3);
                number.setGroupingUsed(false);
                labels.add(number.format(track.labelRate / 1000d) + " kHz");
            } else if (track.sourceBits == 0 && track.sourceKbps > 0) labels.add(track.sourceKbps + " kbps");
        }
        return labels.toString();
    }
}
