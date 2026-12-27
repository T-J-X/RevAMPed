using System.Globalization;
using System.Text;
using System.Text.Json;
using System.Text.Json.Serialization;

namespace RevAMPed;

public enum ContentAdvisory { Clean, Explicit }

// A number in a file or remote record has no universal advisory meaning.
// Keep persisted labels text-only, including when old manifests are opened.
internal sealed class AdvisoryConverter : JsonConverter<ContentAdvisory?>
{
    public override ContentAdvisory? Read(ref Utf8JsonReader reader, Type type, JsonSerializerOptions options)
    {
        if (reader.TokenType == JsonTokenType.String) return SongLabels.Declared(reader.GetString());
        reader.Skip();
        return null;
    }

    public override void Write(Utf8JsonWriter writer, ContentAdvisory? advisory, JsonSerializerOptions options)
    {
        if (advisory == ContentAdvisory.Explicit) writer.WriteStringValue("explicit");
        else if (advisory == ContentAdvisory.Clean) writer.WriteStringValue("clean");
        else writer.WriteNullValue();
    }
}

// An encoding is a source fact. Neither the stream's file extension nor
// playback through the Windows mixer can establish any of these facts.
public sealed record SourceQuality(int? Bits, double? Hertz, int? Kbps)
{
    public static SourceQuality? FromSource(long? bits, double? rate, long? kbps)
    {
        int? depth = bits is >= 1 and <= 64 ? (int)bits : null;
        double? hz = rate is >= 1000 and <= 1_536_000 ? rate : null;
        int? bitrate = kbps is >= 1 and <= 1_000_000 ? (int)kbps : null;
        return depth == null && hz == null && bitrate == null ? null : new(depth, hz, bitrate);
    }

    internal static SourceQuality? FromWindows(uint bits, uint hertz, uint bitsPerSecond) =>
        FromSource(bits, hertz, bitsPerSecond < 1000 ? null : (bitsPerSecond + 500L) / 1000);
}

internal readonly record struct SongLabels(string Text, string Spoken)
{
    internal static ContentAdvisory? Declared(string? text)
    {
        if (text == null || text.Length > 64 || Encoding.UTF8.GetByteCount(text) > 64) return null;
        return text.Trim().ToLowerInvariant() switch
        {
            "explicit" => ContentAdvisory.Explicit, "clean" => ContentAdvisory.Clean, _ => null
        };
    }

    internal static string? CompactCodec(string? value)
    {
        if (value == null || value.Length > 32 || Encoding.UTF8.GetByteCount(value) > 32) return null;
        return value.Trim().ToLowerInvariant() switch
        {
            "alac" => "ALAC", "flac" => "FLAC",
            "lpcm" or "pcm" or "pcm_s16le" or "pcm_s24le" or "pcm_s32le" or "pcm_s16be" or
                "pcm_s24be" or "pcm_s32be" or "pcm_f32le" or "pcm_f64le" => "PCM",
            "mp3" or ".mp3" => "MP3", "aac" or "aac-lc" => "AAC",
            "he-aac" => "HE-AAC", "aac-eld" => "AAC-ELD", "opus" => "Opus",
            "vorbis" => "Vorbis", "wavpack" => "WavPack", "ape" => "APE", "tta" => "TTA",
            "ac-3" or "ac3" => "AC-3", "eac3" or "ec-3" => "E-AC-3", _ => null
        };
    }

    internal static SongLabels For(Track song, Preferences options, CultureInfo? locale = null)
    {
        bool advisory = options.ShowExplicit && song.Advisory == ContentAdvisory.Explicit;
        string? codec = options.ShowCodec ? CompactCodec(song.Codec) : null;
        var quality = options.ShowQuality ? song.Quality : null;
        if (!advisory && codec == null && quality == null) return new("", "");
        var visible = new List<string>(4);
        var spoken = new List<string>(4);
        void Add(string label, string expanded) { visible.Add(label); spoken.Add(expanded); }
        if (advisory) Add("Explicit", "Explicit content");
        if (codec != null) Add(codec, "Source codec " + codec);
        if (quality != null)
        {
            int count = visible.Count;
            if (quality.Bits is >= 1 and <= 64)
                Add($"{quality.Bits}-bit", $"{quality.Bits} bit");
            if (quality.Hertz is >= 1000 and <= 1_536_000)
            {
                var number = (quality.Hertz.Value / 1000).ToString("0.###", locale ?? CultureInfo.CurrentCulture);
                Add(number + " kHz", number + " kilohertz");
            }
            if (visible.Count == count && quality.Kbps is >= 1 and <= 1_000_000)
                Add($"{quality.Kbps} kbps", $"{quality.Kbps} kilobits per second");
        }
        return new(string.Join(" · ", visible), string.Join(", ", spoken));
    }

    internal string After(string value) => string.IsNullOrEmpty(Spoken) ? value : value + ", " + Spoken;
}

// Optional provider facts never convert an invalid or absent field into a
// quality or advisory claim. Required identity and transport checks stay strict.
internal static class PlexTags
{
    internal static ContentAdvisory? Advisory(JsonElement item)
    {
        var field = item.Field("contentRating");
        return field.ValueKind == JsonValueKind.String ? SongLabels.Declared(field.GetString()) : null;
    }

    private static double? Number(JsonElement source, string key)
    {
        if (source.ValueKind != JsonValueKind.Object) return null;
        var field = source.Field(key);
        if (field.ValueKind == JsonValueKind.Number && field.TryGetDouble(out var n) && double.IsFinite(n)) return n;
        return field.ValueKind == JsonValueKind.String && field.GetString() is { Length: <= 24 } text &&
            double.TryParse(text, NumberStyles.AllowDecimalPoint, CultureInfo.InvariantCulture, out n) &&
            double.IsFinite(n) ? n : null;
    }

    private static int? Whole(JsonElement source, string key) =>
        Number(source, key) is >= 1 and <= 1_000_000 and var n && n == Math.Truncate(n) ? (int)n : null;

    internal static int? Rating(JsonElement item) => Whole(item, "userRating") is <= 10 and var rating ? rating : null;
    internal static SourceQuality? Quality(JsonElement stream, JsonElement version) =>
        SourceQuality.FromSource(Whole(stream, "bitDepth"), Number(stream, "samplingRate"),
            Whole(stream, "bitrate") ?? Whole(version, "bitrate"));
}
