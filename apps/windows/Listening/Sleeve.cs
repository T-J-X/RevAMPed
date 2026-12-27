namespace RevAMPed;

// Original study illustrations. Paths share the WPF/SVG path subset on a 480 unit
// canvas. No bitmap or fabricated portrait is substituted for personal artwork.
public sealed record Layer(string Path, string Start, string End, double Opacity = 1, double Stroke = 0,
    double Rotation = 0, bool Horizontal = false);

public static class Sleeve
{
    public static IEnumerable<Layer> Compose(Track track)
    {
        var (a, b, ink) = (track.Art[0], track.Art[1], track.Art[2]);
        const string paper = "#FFF8E9";
        const string square = "M0 0 H480 V480 H0 Z";
        static string Sun(int x, int y, int r) =>
            $"M{x-r} {y} A{r} {r} 0 1 1 {x+r} {y} A{r} {r} 0 1 1 {x-r} {y} Z";
        switch (track.ToneHz == null ? null : track.AlbumID)
        {
            case "a01": // First light through a folded mountain pass
                yield return new(square, ink, a);
                yield return new(Sun(322, 162, 96), paper, b);
                for (int i = 0; i < 11; i++)
                    yield return new($"M0 {278+i*3} L{96+i*9} {144+i*15} L480 {336+i*9} V480 H0 Z",
                        i % 2 == 0 ? ink : a, i % 2 == 0 ? a : ink, .84, Horizontal: true);
                yield return new("M0 480 L480 186 L480 480 Z", b, ink, Horizontal: true);
                for (int i = 0; i < 14; i++)
                    yield return new($"M{-30+i*18} 480 L480 {195+i*9}", paper, b, .72, 1.6);
                yield return new("M0 480 L480 323 V480 Z", a, ink);
                break;
            case "a02": // Tidal geometry
                yield return new(square, ink, a);
                for (int i = 0; i < 21; i++)
                {
                    int y = 12 + i * 21;
                    yield return new($"M-40 {y+82} C184 {y-145} 254 {y+164} 534 {y-41}",
                        b, paper, .18 + i * .027, 2 + i / 4.0, Horizontal: true);
                }
                yield return new(Sun(208, 217, 144), b, a);
                yield return new(Sun(233, 207, 118), ink, a, .91);
                for (int i = 0; i < 8; i++)
                    yield return new($"M-26 {302+i*21} Q146 {122+i*26} 300 {296+i*26} T536 {255+i*28} V560 H-26 Z",
                        i % 2 == 0 ? b : a, ink, .91);
                break;
            case "a03": // Concentric offset cams
                yield return new(square, b, a);
                for (int i = 0; i < 25; i++)
                    yield return new("M240 21 C312 25 408 159 303 240 C218 302 148 208 169 130 Z",
                        i % 2 == 0 ? ink : a, i % 2 == 0 ? b : ink, .92, Rotation: i * 14.4);
                yield return new(Sun(240, 240, 93), ink, a);
                yield return new(Sun(240, 240, 58), paper, b);
                yield return new(Sun(240, 240, 29), a, ink);
                break;
            case "a04": // Rain against faceted panes
                yield return new(square, ink, b);
                yield return new(Sun(122, 138, 102), paper, b, .83);
                for (int i = 0; i < 15; i++)
                {
                    int x = i * 38 - 30;
                    yield return new($"M{x} 0 H{x+38} L{x-60} 480 H{x-98} Z", a, b, .75, Horizontal: true);
                }
                yield return new("M0 295 L132 170 L480 403 V480 H0 Z", a, ink, .81);
                yield return new("M0 416 L480 143 V480 H0 Z", b, ink, .76);
                for (int i = 0; i < 33; i++)
                {
                    int y = i * 83 % 400;
                    yield return new($"M{i*16} {y} l-17 82", b, paper, .67, 2);
                }
                break;
            case "a05": // The last ferry
                yield return new(square, ink, a);
                yield return new(Sun(278, 228, 154), b, a);
                yield return new("M0 246 L120 252 L212 286 L312 267 L480 211 V480 H0 Z", a, ink);
                yield return new("M0 280 H480 V480 H0 Z", ink, a);
                for (int i = 1; i < 24; i++)
                {
                    int left = 185 + i * 57 % 115;
                    yield return new($"M{left} {280+i*8} h{45+i*37%86}", a, b, .77, 2 + i / 8.0, Horizontal: true);
                }
                yield return new("M42 274 H155 L128 295 H62 Z M80 262 V249 H126 V273 H80 Z M104 249 V215 H108 V249 Z", ink, ink);
                break;
            case "a06": // Perspective at the north platform
                yield return new(square, a, b);
                yield return new(Sun(330, 184, 105), paper, b, .94);
                yield return new("M0 295 H480 V480 H0 Z", ink, a);
                yield return new("M0 0 H450 L216 150 L206 304 H183 V161 L0 276 Z", ink, a);
                yield return new("M0 0 H412 L0 242 Z", ink, ink);
                yield return new("M0 305 L342 299 L84 480 H0 Z", b, ink);
                for (int i = 0; i < 9; i++)
                    yield return new($"M342 299 L{115+i*80} 480", paper, b, .8, 3);
                for (int i = 0; i < 6; i++)
                {
                    int x = 396 - i * 56;
                    yield return new($"M{x} 0 L0 {x*3/5}", b, a, .74, 3);
                }
                break;
            default:
                yield return new(square, ink, a);
                yield return new("M-60 376 C116 -73 140 588 306 158 C386 -17 453 348 544 173", a, b, .95, 86, Horizontal: true);
                yield return new("M-60 322 C116 -127 140 534 306 104 C386 -71 453 294 544 119", b, paper, .86, 3, Horizontal: true);
                break;
        }
    }
}
