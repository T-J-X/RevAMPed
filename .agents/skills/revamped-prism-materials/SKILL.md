---
name: revamped-prism-materials
description: Review and tune RevAMPed’s SwiftUI cover art, Liquid Glass controls, adaptive palettes and contrast. Use when a navigation surface, player, shelf or EQ control changes.
---

# Prism materials and colour

Begin with the [design study](../../../apps/ios/Features/DESIGN_STUDY.md), [typography](../revamped-native-typography/SKILL.md) and [recorded contrast checks](../../../docs/cloud/DESIGN_REVIEW.md). Keep one shared palette owner in DesignSystem. Follow the current SDK and Apple’s [Materials](https://developer.apple.com/design/human-interface-guidelines/materials), [Color](https://developer.apple.com/design/human-interface-guidelines/color) and [SwiftUI glass guidance](https://developer.apple.com/documentation/swiftui/applying-liquid-glass-to-custom-views).

## Compose the hierarchy

1. Keep a sharp square sleeve, a quiet title and artist, then one stable row of transport controls. Make the cover the strongest colour and preserve the original aspect ratio. Check absent artwork, stale downloads, dark edges and very bright covers. A replacement must match the current item, artwork revision and requested size before it paints.
2. Let system bars and menus supply native materials. Use a single glass layer for custom navigation or controls. Group related custom shapes in one GlassEffectContainer where available. Match spacing and shape at compact and expanded sizes. Reserve an interactive treatment for an actual action. Keep rows, labels and artwork clear of nested panes, permanent specular highlights and simulated glass borders.
3. Sample only authorized artwork locally. Reject nonfinite components, keep luminance bounded and retain a stable fallback. Use semantic foreground colours. Check player actions with the player tint and library actions with the library tint. Allow Increase Contrast and Reduce Transparency to select solid surfaces independently. Test Differentiate Without Color, VoiceOver and keyboard focus.
4. Route all service controls through Settings → Connected Services. A first launch can show one clear path there. A returning listener should reach music, downloads and the queue without a provider panel. CarPlay uses system templates.

## Review an actual change

Run `python3 -B scripts/verify-contracts.py` and the [portable verification](../../../TASKS.md) from the repository root. Inspect PlayerAtmosphereTests for palette bounds and adversarial RGB combinations. These measure source colours. They cannot certify a translucent composite.

On the authorized Apple build, inspect the same deterministic placeholder cover at phone, iPad split view and resizable Mac widths. Capture both colour schemes, enlarged text, reduced transparency, increased contrast and focused controls over the brightest and darkest underlying content. Require at least 4.5∶1 for ordinary text and 3∶1 for large text and essential controls. Measure the worst rendered state. Record the build, device class, view, settings and remaining defect. Keep screenshots private and free of accounts or personal artwork.
