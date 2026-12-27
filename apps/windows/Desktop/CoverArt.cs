using System.Windows.Media;
using System.Windows.Media.Imaging;

namespace RevAMPed;

internal static partial class CoverArt
{
    public static string[] ExtractPalette(byte[] bytes)
    {
        using var input = new MemoryStream(bytes);
        var sample = new BitmapImage();
        sample.BeginInit();
        sample.CacheOption = BitmapCacheOption.OnLoad;
        const int side = ArtworkPalette.Side;
        sample.DecodePixelWidth = sample.DecodePixelHeight = side;
        sample.StreamSource = input;
        sample.EndInit();
        var rgb = new FormatConvertedBitmap(sample, PixelFormats.Bgra32, null, 0);
        byte[] pixels = new byte[side * side * 4];
        rgb.CopyPixels(pixels, side * 4, 0);
        return ArtworkPalette.Sample(pixels);
    }
}

internal static partial class CoverArt
{
    public static ImageSource Drawing(Track track)
    {
        var group = new DrawingGroup { ClipGeometry = new RectangleGeometry(new System.Windows.Rect(0, 0, 480, 480)) };
        using (var dc = group.Open())
        {
            foreach (var layer in Sleeve.Compose(track))
            {
                var brush = new LinearGradientBrush(AppearanceController.Parse(layer.Start),
                    AppearanceController.Parse(layer.End), layer.Horizontal ? 0 : 90) { Opacity = layer.Opacity };
                if (layer.Rotation != 0) dc.PushTransform(new RotateTransform(layer.Rotation, 240, 240));
                dc.DrawGeometry(layer.Stroke == 0 ? brush : null,
                    layer.Stroke != 0 ? new Pen(brush, layer.Stroke) : null, Geometry.Parse(layer.Path));
                if (layer.Rotation != 0) dc.Pop();
            }
        }
        var image = new DrawingImage(group);
        image.Freeze();
        return image;
    }
}

internal sealed class CoverCache(Vault vault, PlexSession? session = null,
    Action<CoverCache, string, CancellationToken>? paletteReady = null)
{
    private readonly Dictionary<string, ImageSource> images = [];
    private readonly SemaphoreSlim artLane = new(1);
    private int pending;
    private readonly Dictionary<string, string[]> palettes = [];
    public void Clear() { images.Clear(); palettes.Clear(); }
    public Track? Themed(Track? track) =>
        track is { Remote: true } && session?.Lifetime.IsCancellationRequested == false &&
        palettes.TryGetValue(track.AlbumKey, out var colours) ? track with { Art = colours } : track;

    private async Task FillRemote(Track track, string key, DrawingGroup drawing)
    {
        if (session == null || pending >= 80) return;
        bool Current() => images.TryGetValue(key, out var current) &&
            current is DrawingImage image && ReferenceEquals(image.Drawing, drawing);
        ++pending;
        var token = session.Lifetime;
        try
        {
            await artLane.WaitAsync(token);
            try
            {
                if (!Current()) return;
                var picture = await session.Artwork(track.Id, token);
                if (picture == null || token.IsCancellationRequested || !Current()) return;
                var (art, colours) = await Task.Run(() =>
                {
                    using var input = new MemoryStream(picture);
                    var frame = BitmapDecoder.Create(input, BitmapCreateOptions.DelayCreation, BitmapCacheOption.None).Frames[0];
                    if (frame.PixelWidth is < 1 or > 4096 || frame.PixelHeight is < 1 or > 4096 ||
                        (long)frame.PixelWidth * frame.PixelHeight > 12_000_000) throw new InvalidDataException();
                    input.Position = 0;
                    var bitmap = new BitmapImage();
                    bitmap.BeginInit();
                    bitmap.StreamSource = input;
                    bitmap.CacheOption = BitmapCacheOption.OnLoad;
                    if (frame.PixelWidth >= frame.PixelHeight) bitmap.DecodePixelWidth = Math.Min(frame.PixelWidth, 640);
                    else bitmap.DecodePixelHeight = Math.Min(frame.PixelHeight, 640);
                    bitmap.EndInit();
                    bitmap.Freeze();
                    return (bitmap, CoverArt.ExtractPalette(picture));
                }, token);
                if (token.IsCancellationRequested || !Current()) return;
                double size = 480.0 / Math.Max(art.PixelWidth, art.PixelHeight);
                double width = art.PixelWidth * size, height = art.PixelHeight * size;
                using (var paint = drawing.Open())
                {
                    paint.DrawRectangle(Brushes.Transparent, null, new System.Windows.Rect(0, 0, 480, 480));
                    paint.DrawImage(art, new System.Windows.Rect((480-width)/2, (480-height)/2, width, height));
                }
                palettes[key] = colours;
                paletteReady?.Invoke(this, key, token);
            }
            finally { artLane.Release(); }
        }
        catch (Exception) { /* Keep the original vector fallback when artwork is absent or unsupported. */ }
        finally { --pending; }
    }
    public ImageSource For(Track track, bool large = false, bool localOnly = false)
    {
        string key = track.Remote ? track.AlbumKey : (track.ToneHz != null ? track.AlbumKey : track.Id) + (large ? "/large" : "/small");
        if (images.TryGetValue(key, out var cached)) return cached;
        if (localOnly && track.Remote) return CoverArt.Drawing(track);
        if (images.Count >= 80)
        {
            string old = images.Keys.First();
            images.Remove(old);
            palettes.Remove(old);
        }
        if (track.Remote)
        {
            var drawing = new DrawingGroup();
            using (var pen = drawing.Open())
                pen.DrawImage(CoverArt.Drawing(track), new System.Windows.Rect(0, 0, 480, 480));
            var image = images[key] = new DrawingImage(drawing);
            if (track.Bytes > 0) _ = FillRemote(track, key, drawing);
            return image;
        }
        if (track.ToneHz == null)
        {
            var path = vault.CoverFor(track);
            try
            {
                var file = new FileInfo(path);
                if (file is { Exists: true, Length: > 0 and <= 2097152 } && !file.Attributes.HasFlag(FileAttributes.ReparsePoint))
                {
                    using var input = file.OpenRead();
                    var bitmap = new BitmapImage();
                    bitmap.BeginInit();
                    bitmap.CacheOption = BitmapCacheOption.OnLoad;
                    bitmap.StreamSource = input;
                    bitmap.DecodePixelWidth = large ? 720 : 110;
                    bitmap.EndInit();
                    bitmap.Freeze();
                    return images[key] = bitmap;
                }
            }
            catch (Exception) { /* Missing or damaged thumbnail falls back to the brand artwork. */ }
        }
        return images[key] = CoverArt.Drawing(track);
    }
}
