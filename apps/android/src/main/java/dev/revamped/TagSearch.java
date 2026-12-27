package dev.revamped;

import java.nio.charset.StandardCharsets;
import java.text.Normalizer;
import java.util.*;

/** Local contract parser and matcher. Never materialize a flat string from multiple fields.
 * A quoted phrase must stay within one tag. Only immutable display-independent facts enter here. */
final class TagSearch {
    static final int LIMIT = 32, BYTES = 512;
    private enum Field { ANY, TITLE, ARTIST, ALBUM, GENRE, YEAR, CODEC, FORMAT }
    static String fold(String raw) {
        if (raw == null || raw.isEmpty()) return "";
        String decomposed = Normalizer.normalize(raw, Normalizer.Form.NFKD)
                .toLowerCase(Locale.ROOT).replace("ß", "ss").replace('\u03c2', '\u03c3');
        StringBuilder result = new StringBuilder(decomposed.length());
        boolean space = false;
        for (int pos = 0; pos < decomposed.length();) {
            int c = decomposed.codePointAt(pos);
            pos += Character.charCount(c);
            int type = Character.getType(c);
            if (type == Character.NON_SPACING_MARK || type == Character.ENCLOSING_MARK ||
                    type == Character.COMBINING_SPACING_MARK) continue;
            if (Character.isWhitespace(c) || Character.isSpaceChar(c)) { space = result.length() > 0; continue; }
            if (space) { result.append(' '); space = false; }
            result.appendCodePoint(c);
        }
        return result.toString();
    }

    // Aliases for extractor-reported audio tracks only. Never use a filename or container
    // as evidence of a codec. Unrecognized values keep their supplied spelling.
    static String audioTag(String mime) {
        switch (mime.toLowerCase(Locale.ROOT)) {
            case "audio/raw": return "PCM";
            case "audio/flac": return "FLAC";
            case "audio/mpeg": return "MP3";
            case "audio/mp4a-latm": return "AAC";
            case "audio/opus": return "Opus";
            case "audio/vorbis": return "Vorbis";
            case "audio/ac3": return "AC3";
            case "audio/eac3": return "EAC3";
            case "audio/alac": return "ALAC";
            default: return mime;
        }
    }
    static final class Tags {
        final String title, artist, album, genre, yearText, codec, container;
        final int year;
        Tags(String title, String artist, String album, String genre, int year, String codec, String container) {
            this.title = fold(title);
            this.artist = fold(artist);
            this.album = fold(album);
            this.genre = fold(genre);
            this.year = year > 0 && year <= 9999 ? year : 0;
            yearText = this.year == 0 ? "" : Integer.toString(this.year);
            this.codec = fold(codec);
            this.container = fold(container);
        }
    }
    private static final class Term {
        final Field field;
        final String text;
        final int from, to;

        Term(String token, boolean literal) {
            int colon = literal ? -1 : token.indexOf(':');
            Field selected = Field.ANY;
            if (colon > 0) {
                String key = token.substring(0, colon);
                switch (key) {
                    case "title": selected = Field.TITLE; break;
                    case "artist": selected = Field.ARTIST; break;
                    case "album": selected = Field.ALBUM; break;
                    case "genre": selected = Field.GENRE; break;
                    case "year": selected = Field.YEAR; break;
                    case "codec": selected = Field.CODEC; break;
                    case "format": selected = Field.FORMAT; break;
                    default: break;
                }
            }
            field = selected;
            text = field == Field.ANY ? token : token.substring(colon + 1).trim();
            if (field == Field.YEAR) {
                int split = text.indexOf('-');
                from = number(split < 0 ? text : text.substring(0, split));
                to = split < 0 ? from : number(text.substring(split + 1));
            } else from = to = 0;
        }
        private static int number(String year) {
            if (year.isEmpty() || year.length() > 4) return 0;
            int value = 0;
            for (int i = 0; i < year.length(); i++) {
                int digit = year.charAt(i) - '0';
                if (digit < 0 || digit > 9) return 0;
                value = value * 10 + digit;
            }
            return value;
        }
        boolean matches(Tags row) {
            if (text.isEmpty()) return false;
            switch (field) {
                case TITLE: return row.title.contains(text);
                case ARTIST: return row.artist.contains(text);
                case ALBUM: return row.album.contains(text);
                case GENRE: return row.genre.contains(text);
                case YEAR: return from > 0 && row.year >= from && row.year <= to;
                case CODEC: return row.codec.equals(text);
                case FORMAT: return row.codec.equals(text) || row.container.equals(text);
                default: return row.title.contains(text) || row.artist.contains(text) || row.album.contains(text) ||
                        row.genre.contains(text) || row.yearText.contains(text) ||
                        row.codec.contains(text) || row.container.contains(text);
            }
        }
    }
    private final Term[] terms;
    final String error;
    private TagSearch(List<Term> terms, String error) {
        this.terms = terms.toArray(new Term[0]);
        this.error = error;
    }
    static TagSearch parse(String raw) {
        if (raw.length() > BYTES || raw.getBytes(StandardCharsets.UTF_8).length > BYTES) {
            return new TagSearch(Collections.emptyList(), "Shorten your search to 512 UTF-8 bytes.");
        }
        List<Term> terms = new ArrayList<>();
        String query = fold(raw);
        boolean quoted = false, literal = false;
        StringBuilder word = new StringBuilder();
        for (int i = 0; i <= query.length(); i++) {
            char c = i == query.length() ? ' ' : query.charAt(i);
            if (c == '"' || c == '\u201c' || c == '\u201d') {
                if (word.length() == 0) literal = true;
                quoted = !quoted;
            } else if (c == ' ' && (!quoted || i == query.length())) {
                String token = word.toString().trim();
                if (!token.isEmpty()) {
                    if (terms.size() == LIMIT) return new TagSearch(Collections.emptyList(), "Use up to 32 search terms.");
                    terms.add(new Term(token, literal));
                }
                word.setLength(0);
                literal = false;
            } else word.append(c);
        }
        return new TagSearch(terms, null);
    }
    boolean empty() { return error == null && terms.length == 0; }
    boolean matches(Tags row) {
        if (error != null) return false;
        for (Term term : terms) if (!term.matches(row)) return false;
        return true;
    }
    boolean matchesName(String name) {
        if (error != null) return false;
        if (terms.length == 0) return true;
        String key = fold(name);
        for (Term term : terms) if (term.field != Field.ANY || !key.contains(term.text)) return false;
        return true;
    }
}
