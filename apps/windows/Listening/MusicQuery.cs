using System.Globalization;
using System.Text;

namespace RevAMPed;

internal enum MusicField { Any, Title, Artist, Album, Genre, Year, Codec, Format }

// Parse once per edit. Matches are local to a single recording and never
// include display fallbacks, identifiers, paths, technical summaries or activity.
internal sealed class MusicQuery
{
    internal const int MaxTerms = 32;
    internal const int MaxBytes = 512;
    private static readonly UTF8Encoding Utf8 = new(false, true);
    private readonly Term[] terms = [];
    internal bool TooLong { get; }
    internal bool InvalidYear { get; }
    internal bool IsEmpty => !TooLong && terms.Length == 0;
    internal string? Problem => TooLong ? "Use up to 32 terms and 512 UTF-8 bytes. Shorten the search and try again."
        : InvalidYear ? "Use a year from 1 to 9999 or an ascending range, such as year:1990-1999." : null;

    private readonly record struct Term(MusicField Field, string Text, int First = 0, int Last = 0)
    {
        internal static Term Parse(string text)
        {
            int split = text.IndexOf(':');
            if (split <= 0 || split == text.Length - 1) return new(MusicField.Any, text);
            var field = text[..split] switch
            {
                "title" => MusicField.Title, "artist" => MusicField.Artist, "album" => MusicField.Album,
                "genre" => MusicField.Genre, "year" => MusicField.Year, "codec" => MusicField.Codec,
                "format" => MusicField.Format, _ => MusicField.Any
            };
            if (field == MusicField.Any) return new(field, text);
            string value = text[(split + 1)..];
            if (field != MusicField.Year) return new(field, value);
            static int Year(ReadOnlySpan<char> digits) =>
                int.TryParse(digits, NumberStyles.None, CultureInfo.InvariantCulture, out int year)
                    && year is >= 1 and <= 9999 && digits.IndexOfAnyExceptInRange('0', '9') < 0 ? year : 0;
            int dash = value.IndexOf('-');
            int first = Year(dash < 0 ? value : value.AsSpan(0, dash));
            int last = dash < 0 ? first : Year(value.AsSpan(dash + 1));
            return new(field, value, first, last);
        }
    }

    internal MusicQuery(string input)
    {
        // Check the original input before trimming, folding or opening a scan.
        try { TooLong = input.Length > MaxBytes || Utf8.GetByteCount(input) > MaxBytes; }
        catch (EncoderFallbackException) { TooLong = true; }
        if (TooLong) return;
        var clauses = new List<Term>();
        var word = new StringBuilder();
        bool phrase = false;
        void Complete()
        {
            if (word.Length == 0) return;
            clauses.Add(Term.Parse(word.ToString()));
            word.Clear();
        }
        foreach (char c in Fold(input))
        {
            if (c is '"' or '“' or '”') phrase = !phrase;
            else if (!phrase && c == ' ') Complete();
            else word.Append(c);
        }
        Complete();
        if (clauses.Count > MaxTerms) { TooLong = true; return; }
        terms = clauses.ToArray();
        InvalidYear = terms.Any(t => t.Field == MusicField.Year && (t.First == 0 || t.Last < t.First));
    }

    internal bool Matches(Track track) => Matches(new MusicTags(track));
    internal bool MatchesName(string name)
    {
        if (TooLong || InvalidYear || MusicTags.UnsafeLabel(name)) return false;
        var label = Fold(name);
        foreach (var term in terms)
            if (term.Field is not (MusicField.Any or MusicField.Title) || !label.Contains(term.Text)) return false;
        return true;
    }

    internal bool Matches(in MusicTags song)
    {
        if (TooLong || InvalidYear) return false;
        foreach (var term in terms)
        {
            string text = term.Text;
            bool found = term.Field switch
            {
                MusicField.Title => song.Title.Contains(text),
                MusicField.Artist => song.Artist.Contains(text),
                MusicField.Album => song.Album.Contains(text),
                MusicField.Genre => song.Genre.Contains(text),
                MusicField.Codec => song.Codec == text,
                MusicField.Format => song.Codec == text || song.Container == text,
                MusicField.Year => song.Year >= term.First && song.Year <= term.Last,
                _ => song.Title.Contains(text) || song.Artist.Contains(text) || song.Album.Contains(text) ||
                     song.Genre.Contains(text) || song.Codec.Contains(text) || song.Container.Contains(text) ||
                     song.YearText.Contains(text)
            };
            if (!found) return false;
        }
        return true;
    }

    internal static string Fold(string? input)
    {
        if (string.IsNullOrEmpty(input)) return "";
        var span = input.AsSpan();
        if (span.IndexOfAnyExceptInRange(' ', '~') < 0 && span[0] != ' ' && span[^1] != ' ' && !input.Contains("  "))
            return input.ToLowerInvariant();
        string normalized;
        try { normalized = input.Normalize(NormalizationForm.FormKD); }
        catch (ArgumentException) { return ""; }
        var result = new StringBuilder(input.Length);
        bool space = false;
        Span<char> scratch = stackalloc char[2];
        foreach (var rune in normalized.EnumerateRunes())
        {
            if (Rune.IsWhiteSpace(rune)) { space = result.Length > 0; continue; }
            if (Rune.GetUnicodeCategory(rune) is UnicodeCategory.NonSpacingMark or UnicodeCategory.EnclosingMark)
                continue;
            if (space) { result.Append(' '); space = false; }
            var lower = Rune.ToLowerInvariant(rune);
            if (lower.Value == 'ß') result.Append("ss");
            else if (lower.Value == 'ς') result.Append('σ');
            else result.Append(scratch[..lower.EncodeToUtf16(scratch)]);
        }
        return result.ToString();
    }
}

internal readonly struct MusicTags
{
    internal readonly string Title, Artist, Album, Genre, YearText, Codec, Container;
    internal readonly int Year;
    internal int Characters => Title.Length + Artist.Length + Album.Length + Genre.Length + YearText.Length + Codec.Length + Container.Length;

    internal static bool UnsafeLabel(string input)
    {
        string text = input.Trim();
        return text.Contains("://", StringComparison.Ordinal) || text.StartsWith('/') ||
            text.StartsWith('\\') || (text.Length >= 3 && char.IsAsciiLetter(text[0]) && text[1] == ':' && text[2] is '\\' or '/');
    }

    internal MusicTags(Track track, Dictionary<string, string>? batch = null)
    {
        string Tag(string? value)
        {
            if (string.IsNullOrEmpty(value) || UnsafeLabel(value)) return "";
            if (batch == null || value.Length > 256) return MusicQuery.Fold(value);
            if (batch.TryGetValue(value, out var cached)) return cached;
            if (batch.Count >= 1024) batch.Clear();
            return batch[value] = MusicQuery.Fold(value);
        }
        // Before title provenance was recorded, imported device titles could
        // be filenames. An unproven legacy title stays out of the index.
        bool known = track.TitleFromTag ?? (track.Digest.Length == 0 || track.Id != track.Digest);
        Title = known && !UnsafeLabel(track.Title) ? MusicQuery.Fold(track.Title) : "";
        Artist = track.ArtistID == null && string.Equals(track.Artist, "Unknown artist", StringComparison.OrdinalIgnoreCase)
            ? "" : Tag(track.Artist);
        Album = track.AlbumID == null && string.Equals(track.Album, "Unknown album", StringComparison.OrdinalIgnoreCase)
            ? "" : Tag(track.Album);
        Genre = Tag(track.Genre);
        if (track.AdditionalGenres is { Length: > 0 } more)
            Genre = string.Join('\u001f', more.Select(Tag).Prepend(Genre));
        Year = track.Year is >= 1 and <= 9999 ? track.Year.Value : 0;
        YearText = Year > 0 ? Year.ToString(CultureInfo.InvariantCulture) : "";
        Codec = Tag(track.Codec);
        Container = Tag(track.Container);
    }
}
