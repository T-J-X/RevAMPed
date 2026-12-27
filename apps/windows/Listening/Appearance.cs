namespace RevAMPed;

public sealed record Palette(string Canvas, string Ink, string Muted, string Accent, string Emphasis, string OnEmphasis)
{
    public static Palette For(bool dark) => dark
        ? new(Prism.Tokens.Ink, "#F7F9FF", "#CBD6EF", "#9CE4FF", Prism.Tokens.Glacier, "#07132B")
        : new(Prism.Tokens.Porcelain, Prism.Tokens.Ink, "#303C54", "#14348F", "#1545B6", "#FFFFFF");
}

public sealed record EffectPolicy(bool Glass, bool Motion, bool Colour)
{
    public static EffectPolicy Resolve(Preferences options, bool highContrast, bool allowTransparency,
        bool animations, bool accelerated, bool savingPower) =>
        new(!highContrast && options.Transparent && allowTransparency && accelerated && !savingPower,
            !highContrast && options.Motion && animations && accelerated && !savingPower,
            !highContrast && options.ArtworkColour);
}
