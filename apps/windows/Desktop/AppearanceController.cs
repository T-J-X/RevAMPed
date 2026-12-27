using System.ComponentModel;
using System.Runtime.InteropServices;
using System.Windows;
using System.Windows.Interop;
using System.Windows.Media;
using Windows.UI.ViewManagement;

namespace RevAMPed;

internal sealed class AppearanceController : IDisposable
{
    private readonly Window window;
    private readonly UISettings settings = new();
    private readonly Action refresh;
    private bool disposed;
    public EffectPolicy Policy { get; private set; } = new(false, false, false);
    internal static Color Parse(string value) => (Color)ColorConverter.ConvertFromString(value);
    internal static Color Alpha(Color value, byte alpha) => Color.FromArgb(alpha, value.R, value.G, value.B);
    internal static Color Blend(Color a, Color b, double weight)
    {
        byte Channel(byte x, byte y) => (byte)Math.Round(x + weight * (y - x));
        return Color.FromRgb(Channel(a.R, b.R), Channel(a.G, b.G), Channel(a.B, b.B));
    }

    public AppearanceController(Window window, Action refresh)
    {
        this.window = window;
        this.refresh = refresh;
        settings.AdvancedEffectsEnabledChanged += EffectsChanged;
        settings.AnimationsEnabledChanged += EffectsChanged;
        settings.ColorValuesChanged += EffectsChanged;
        settings.TextScaleFactorChanged += EffectsChanged;
        SystemParameters.StaticPropertyChanged += SystemChanged;
        RenderCapability.TierChanged += RenderChanged;
    }

    private void EffectsChanged(UISettings sender, object args) => RequestRefresh();
    private void SystemChanged(object? sender, PropertyChangedEventArgs args) => RequestRefresh();
    private void RenderChanged(object? sender, EventArgs args) => RequestRefresh();
    private bool queued;
    private void RequestRefresh()
    {
        if (disposed || window.Dispatcher.HasShutdownStarted) return;
        window.Dispatcher.InvokeAsync(() =>
        {
            if (queued || disposed) return;
            queued = true;
            window.Dispatcher.InvokeAsync(() =>
            {
                queued = false;
                if (!disposed) refresh();
            });
        });
    }

    [DllImport("dwmapi.dll")]
    private static extern int DwmSetWindowAttribute(IntPtr hwnd, int attribute, ref int value, int size);

    private bool ApplyBackdrop(bool dark)
    {
        var handle = new WindowInteropHelper(window).Handle;
        if (handle == IntPtr.Zero || !OperatingSystem.IsWindowsVersionAtLeast(10, 0, 22621)) return false;
        int mode = dark ? 1 : 0;
        DwmSetWindowAttribute(handle, 20, ref mode, sizeof(int)); // DWMWA_USE_IMMERSIVE_DARK_MODE
        int backdrop = Policy.Glass ? 2 : 1; // DWMSBT_MAINWINDOW or DWMSBT_NONE
        bool mica = DwmSetWindowAttribute(handle, 38, ref backdrop, sizeof(int)) == 0 && Policy.Glass;
        if (HwndSource.FromHwnd(handle)?.CompositionTarget is { } target)
            target.BackgroundColor = mica ? Colors.Transparent : SystemColors.WindowColor;
        return mica;
    }

    public double TextScale(Preferences options)
        => Math.Clamp(settings.TextScaleFactor, 1, 2.25) * (options.LargeText ? 1.12 : 1);

    public void Apply(Preferences options, Track? focus)
    {
        bool contrast = SystemParameters.HighContrast;
        var systemBackground = settings.GetColorValue(UIColorType.Background);
        bool dark = options.Theme == Appearance.Dark ||
            (options.Theme == Appearance.System && systemBackground.G < 128);
        bool powerSaving = SystemParameters.PowerLineStatus == PowerLineStatus.Offline ||
            SystemParameters.IsRemoteSession;
        Policy = EffectPolicy.Resolve(options, contrast, settings.AdvancedEffectsEnabled,
            settings.AnimationsEnabled && SystemParameters.ClientAreaAnimation,
            RenderCapability.Tier >> 16 >= 2, powerSaving);
        var app = Application.Current;
        // WPF currently labels the code setter experimental. Keep this single
        // adaptation point isolated. The default is also declared in App.xaml.
#pragma warning disable WPF0001
        var theme = contrast ? ThemeMode.System : options.Theme switch
        {
            Appearance.Dark => ThemeMode.Dark,
            Appearance.Light => ThemeMode.Light,
            _ => ThemeMode.System
        };
        if (app.ThemeMode != theme) app.ThemeMode = theme;
#pragma warning restore WPF0001
        bool mica = ApplyBackdrop(dark);
        var palette = Palette.For(dark);
        var prism = Prism.Tokens;
        var colours = Policy.Colour && focus != null ? focus.Art : [prism.Azure, prism.Orchid, prism.Ink];
        var first = Parse(colours[0]);
        var second = Parse(colours[1]);
        Color bg = Parse(palette.Canvas);
        Color text = Parse(palette.Ink);
        Color light = dark ? Parse("#222B48") : Colors.White;
        Color accent = Parse(palette.Accent);

        void Put(string key, Brush value, Color accessible)
        {
            Brush brush = contrast ? new SolidColorBrush(accessible) : value;
            brush.Freeze();
            app.Resources[key] = brush;
        }
        void Solid(string key, Color value, Color accessible) => Put(key, new SolidColorBrush(value), accessible);
        var hc = SystemColors.WindowColor;
        var fg = SystemColors.WindowTextColor;
        Solid("Ink", text, fg);
        Solid("Muted", Parse(palette.Muted), fg);
        Solid("Accent", accent, fg);
        Solid("Emphasis", Parse(palette.Emphasis), SystemColors.HighlightColor);
        Solid("OnEmphasis", Parse(palette.OnEmphasis), SystemColors.HighlightTextColor);
        Solid("Focus", dark ? Parse(prism.Amber) : Parse("#791166"), fg);
        Solid("Selected", Blend(bg, accent, .13), SystemColors.HighlightColor);
        Solid("OnSelected", text, SystemColors.HighlightTextColor);
        Solid("RowSelected", Blend(bg, accent, .13), hc);
        Solid("SelectedBand", accent, SystemColors.HighlightColor);
        Solid("Chip", Blend(bg, accent, .09), hc);
        Solid("Hover", Alpha(text, 16), Alpha(fg, 16));
        Solid("Pressed", Alpha(text, 31), Alpha(fg, 31));
        Solid("Edge", Alpha(text, dark ? (byte)45 : (byte)27), fg);
        Solid("Canvas", mica ? Colors.Transparent : bg, hc);
        Solid("Paper", bg, hc);
        Solid("Ridge", Alpha(first, 36), Colors.Transparent);

        byte fieldAlpha = mica ? (byte)236 : byte.MaxValue;
        var field = new LinearGradientBrush { StartPoint = new(0, 0), EndPoint = new(.93, 1) };
        field.GradientStops.Add(new(Alpha(Blend(bg, first, .09), fieldAlpha), 0));
        field.GradientStops.Add(new(Alpha(bg, fieldAlpha), .54));
        field.GradientStops.Add(new(Alpha(Blend(bg, second, .09), fieldAlpha), 1));
        Put("Atmosphere", field, hc);
        var ribbon = new LinearGradientBrush(Blend(bg, first, .09), Blend(bg, second, .085), 12);
        ribbon.GradientStops.Add(new(Blend(bg, Parse(prism.Glacier), .075), .32));
        ribbon.GradientStops.Add(new(Blend(bg, first, .14), .63));
        Put("RibbonColour", ribbon, Colors.Transparent);
        var surface = new LinearGradientBrush { StartPoint = new(0, 0), EndPoint = new(.58, 1) };
        surface.GradientStops.Add(new(Alpha(Blend(light, first, .045), 234), 0));
        surface.GradientStops.Add(new(Alpha(light, dark ? (byte)178 : (byte)198), .37));
        surface.GradientStops.Add(new(Alpha(Blend(light, second, .05), 224), 1));
        Put("Glass", Policy.Glass ? surface : new SolidColorBrush(light), hc);
    }

    public void Dispose()
    {
        disposed = true;
        settings.AdvancedEffectsEnabledChanged -= EffectsChanged;
        settings.AnimationsEnabledChanged -= EffectsChanged;
        settings.ColorValuesChanged -= EffectsChanged;
        settings.TextScaleFactorChanged -= EffectsChanged;
        SystemParameters.StaticPropertyChanged -= SystemChanged;
        RenderCapability.TierChanged -= RenderChanged;
    }
}
