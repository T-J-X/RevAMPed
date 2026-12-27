package dev.revamped;

import java.util.List;
import java.util.Locale;
import org.json.JSONArray;
import org.json.JSONObject;
import org.junit.Test;
import static org.junit.Assert.*;

/** Label selection uses source metadata independently of any effect or output route. */
public class SongLabelsTest {
    private JSONObject facts() {
        return new JSONObject().put("id","b".repeat(64)).put("title","Explicit 96kHz.flac")
                .put("container","FLAC").put("durationMs",12000).put("bytes",512)
                .put("art",new JSONArray(List.of("#101426","#521776","#124680")));
    }

    @Test public void titleContainerNumbersAndUnknownRatingsNeverImplyAnAdvisoryOrCodec() throws Exception {
        SongLabels all = new SongLabels(true,true,true);
        for (Object invalid : List.of("clean","Explicit lyrics",1,"1","TV-MA",true," ".repeat(65)+"explicit")) {
            Track track = new Track(facts().put("advisory",invalid).put("codec","private-unverified")
                    .put("sourceRate",100).put("sourceBits",65).put("sourceKbps",1000001),false);
            assertTrue(all.format(track).isEmpty());
        }
        assertEquals("Explicit",all.format(new Track(facts().put("advisory","  ExPlicit "),false)));
        assertEquals("",all.format(new Track(facts(),false)));
        assertEquals("AAC",SongLabels.compactCodec("aac-lc"));
        assertEquals("WavPack",SongLabels.compactCodec("wavpack"));
        assertEquals("",SongLabels.compactCodec("UNKNOWN"));
        assertEquals("",SongLabels.compactCodec("音".repeat(32)+"pcm"));
    }

    @Test public void preferenceIndependenceAndLocalizedSourceQualityOmitFallbackBitrateWhenKnown() throws Exception {
        Locale before=Locale.getDefault();
        try {
            Locale.setDefault(Locale.US);
            JSONObject item = facts().put("codec","audio/flac").put("advisory","explicit").put("sourceKbps",708);
            SongLabels quality = new SongLabels(false,false,true);
            SongLabels all = new SongLabels(true,true,true);
            Track bitrate = new Track(item,false);
            assertEquals("708 kbps",quality.format(bitrate));
            assertEquals("Explicit · FLAC · 708 kbps",all.format(bitrate));
            Track source = new Track(item.put("sourceBits",24).put("sourceRate",44100),false);
            assertEquals("24-bit · 44.1 kHz",quality.format(source));
            assertEquals("FLAC",new SongLabels(false,true,false).format(source));
            assertEquals("Explicit",new SongLabels(true,false,false).format(source));
            assertEquals("",new SongLabels(false,false,false).format(source));
            Locale.setDefault(Locale.GERMANY);
            assertEquals("Explicit · FLAC · 24-bit · 44,1 kHz",all.format(new Track(source.json(),false)));
        } finally { Locale.setDefault(before); }
    }
}
