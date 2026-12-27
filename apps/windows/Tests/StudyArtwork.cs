using System.Globalization;
using System.Text;
using RevAMPed;

internal static class StudyArtwork
{
    // Portable preview/export of the exact native drawing inputs. No artist or
    // personal data is accepted. Each 480-unit vector canvas renders at any size.
    internal static void Export(string destination)
    {
        CultureInfo.CurrentCulture = CultureInfo.InvariantCulture;
        Directory.CreateDirectory(destination);
        foreach (var t in Contracts.Read<Study>("study-v1.json").Tracks.DistinctBy(x => x.AlbumID))
        {
            if (t.AlbumID is not ("a01" or "a02" or "a03" or "a04" or "a05" or "a06")) throw new InvalidDataException();
            using var svg = new StreamWriter(Path.Combine(destination, t.AlbumID + ".svg"), false, new UTF8Encoding(false))
                { NewLine = "\n" };
            svg.WriteLine("""<svg width="960" height="960" viewBox="0 0 480 480" xmlns="http://www.w3.org/2000/svg">""");
            int n = 0;
            foreach (var layer in Sleeve.Compose(t))
            {
                string gradient = layer.Horizontal ? "x2='1' y2='0'" : "x2='0' y2='1'";
                svg.WriteLine($"<defs><linearGradient id='g{n}' {gradient}><stop stop-color='{layer.Start}' offset='0'/><stop stop-color='{layer.End}' offset='1'/></linearGradient></defs>");
                string mode = layer.Stroke > 0
                    ? $"fill='none' stroke='url(#g{n})' stroke-width='{layer.Stroke}'"
                    : $"fill='url(#g{n})'";
                svg.WriteLine($"<path {mode} opacity='{layer.Opacity}' transform='rotate({layer.Rotation},240,240)' d='{layer.Path}'/>");
                n++;
            }
            svg.WriteLine("</svg>");
        }
    }
}
