# Native typography recipes

This is an implementation starting point, not a product-wide font replacement. Read the closest platform contract and SwiftUI specialist localization/modifier references when generating view code.

## Hierarchy and size

**Project proposals for an actual comparison:** iPhone/iPad content uses semantic `.body`, `.headline`, `.title` or `.largeTitle` roles. On Mac, start ordinary music text around 13–15 pt, supporting facts around 12–13 pt, section headings around 18–24 pt and a main player title around 28–40 pt where the window has room. These Mac ranges are proposed samples, not Apple specifications or locked product tokens. Keep native control sizing intact and evaluate compact windows at their real supported bounds.

Apple lists default/minimum sizes of 17/11 pt for iOS/iPadOS and 13/10 pt for Mac. Minimums are limits, not a target for important content. Its Mac section says macOS does not support Dynamic Type. Therefore phone text-category tests do not qualify Mac sizing; test deliberate Mac layouts and actual available OS accessibility settings independently. [Current HIG typography](https://developer.apple.com/design/human-interface-guidelines/typography).

For long titles, try a multiline standard/condensed heading before shrinking it. For larger phone text categories, stack artist/album and secondary actions, reduce grid columns and allow vertical growth. Use `minimumScaleFactor` only for a narrowly justified display label; never apply it as a universal reading/accessibility workaround. Lyrics need enough leading for several lines and intact combining marks. Avoid forcing an active cue into a different width or size that makes the paragraph jump.

## Small, native SwiftUI choices

```swift
// Content heading: deliberate width, system text-style scaling where supported.
Text(albumTitle)
    .font(.system(.title, design: .default, weight: .bold))
    .fontWidth(.condensed)

// Reading content remains proportional at its native semantic size.
Text(artistName)
    .font(.body)
    .fontDesign(.default)

// Numerals can stay stable without making the whole interface monospace.
Text(elapsedDescription)
    .font(.callout)
    .monospacedDigit()
```

For a bespoke phone display size, `@ScaledMetric(relativeTo: .largeTitle)` can scale the chosen base size before `Font.system(size:weight:design:)`. Prefer a semantic style when it meets the composition. This wrapper's Mac symbol availability does not establish a system Dynamic Type control there. Use actual point sizes, not a web pixel scale copied into native code.

An optional rounded accent can use `.system(.headline, design: .rounded, weight: .semibold)`. Evaluate width variants primarily with SF's default design; a width modifier's existence does not promise every font family supplies that axis. Match symbol emphasis with nearby text and preserve genuine native button focus/pressed/disabled feedback.

## Custom-font path, in an owned asset packet

```swift
// Replace only with an actual registered PostScript name from the pinned font.
Text(collectionTitle)
    .font(.custom(approvedPostScriptName, size: 22, relativeTo: .title2))
```

`relativeTo:` supplies the chosen scaling reference where supported. `fixedSize:` deliberately fixes the size and is inappropriate for scalable primary reading content. Verify actual face registration and fallback; successful initialization/typecheck cannot demonstrate that a custom face loaded. Custom font accessibility, Bold Text, weight selection, native metrics and script coverage require their own checks. See [Apple's custom-font guide](https://developer.apple.com/documentation/swiftui/applying-custom-fonts-to-text) and [font API](https://developer.apple.com/documentation/swiftui/font/custom(_:size:relativeto:)).

## Installed SDK boundary — inspected 2026-09-30

Actual selected Xcode27.0 uses macOS/iPhoneSimulator SDK27.0. Public declarations are in **SwiftUICore**, re-exported by SwiftUI. These are existing APIs, not invented SDK27.2 additions:

| API | Declared availability relevant to RevAMPed |
|---|---|
| `Font.system(_:design:weight:)`, `system(size:weight:design:)` | iOS16 / macOS13 |
| `Font.width(_:)`, `Font.Width` and Text/View `fontWidth(_:)` | iOS16 / macOS13 |
| Text/View `fontDesign(_:)` | iOS16.1 / macOS13 |
| `Font.custom(_:size:relativeTo:)`, `custom(_:fixedSize:)` | iOS14 / macOS11 |
| `ScaledMetric` | iOS14 / macOS11 |

`Font.Width` exposes `.compressed`, `.condensed`, `.standard`, `.expanded`. `Font.Design` includes `.default`, `.rounded`, `.serif`, `.monospaced`; this enum is a system-design choice, not a font download or custom-family registry. Recheck the selected SDK before a later migration and record discrepancies.

## Real evidence

Use the actual player/library/lyrics flows, not placeholder Latin alone. Include Arabic with marks and RTL, CJK, Latin diacritics, emoji and long localized actions; compare baseline, fallback weight, glyph bounds and wrapping. Prefer leading/trailing alignment and localization-aware strings. Do not uppercase arbitrary imported names or letter-space joining scripts.

For each comparison record font API/role/size/weight/width, actual appearance/window bounds/text settings, source identity and whether the face/axis truly rendered. Check important status, availability, Add/Save/Cancel, selectors, timer and EQ facts over the brightest/darkest real backdrop. Test readability at native display scale, then compact scrolling and keyboard/VoiceOver tasks. Separate a static image judgement from interactions and formal accessibility qualification.
