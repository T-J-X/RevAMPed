---
name: revamped-native-typography
description: Design and review RevAMPed typography on iPhone, iPad and Mac when changing font families, weights, widths, reading hierarchy or text-size behavior. Use native SF, intentional display treatments and actual localized layouts to keep vivid artwork and functional glass legible.
---

# RevAMPed native typography

Create a sharp, expressive music interface with a clear reading order: artwork and song title, artist/album, real controls, then supporting facts. Keep the vivid artwork and native glass brief. Typography should give the content character and make actual tasks easier.

## Choose a voice by role

Start with the native system **default design** for RevAMPed's sharper direction. Treat rounded as an intentional alternate voice for a chosen accent, rather than inheriting it across every screen. Compare designs using the same real text, size and weight before changing other variables.

| Role | RevAMPed starting direction |
|---|---|
| Player/collection display title | Default SF, bold; try condensed for a long title or expanded for a short title with room. Pick one expressive treatment per composition. |
| Song rows, artist/album, lyrics | Default SF at standard width; readable regular/medium weight and real wrapping. Active lyric emphasis preserves the line's layout. |
| Native menus, fields, buttons, tabs | Retain platform styles and sizes; style individual content Text rather than imposing a display font on the control tree. |
| Section labels and supporting facts | Clear size/weight separation; make errors, availability and quality limitations easy to read. |
| Time, EQ values and changing counts | Use `monospacedDigit()` where stable numeral advance helps. Keep names and prose proportional. |

SF's width styles and optical sizing are genuine native tools. Use width to shape a selected heading; compressed prose and global tracking overrides need particular scrutiny. Request system fonts through public APIs so the system can select its size-specific forms. [Apple's expanded SF session](https://developer.apple.com/videos/play/wwdc2022/110381/) explains the design choices.

## Protect reading and interaction

Use semantic text styles for iPhone/iPad content, support accessibility text sizes and Bold Text, and change layout before reducing important text. Give long user titles room; preserve original casing, diacritics and script shaping. Mac requires deliberate sizing: Apple's current guidance explicitly separates it from Dynamic Type. [Apple typography guidance](https://developer.apple.com/design/human-interface-guidelines/typography).

Keep normal-reading weights substantial enough over moving artwork/glass. Check actual critical small text in light/dark, Increase Contrast and Reduce Transparency. A heavier headline cannot repair an unreadable status or action label. Avoid clipping fixed-height rows; keep scrolling, keyboard/VoiceOver access and genuine actions reachable in compact player/lyrics states.

Read [native recipes](references/native-recipes.md) when choosing sizes, implementing SwiftUI font modifiers or adapting layout. Read [sources and font options](references/sources-and-font-options.md) when comparing families or considering a custom font. They separate Apple facts, project proposals and installed SDK evidence.

## Verify the choice

Compare a bounded native render with the same data, window/device size, appearance and backdrop: default versus rounded, then one width/weight variation. Include short and long album/song names, mixed scripts, repeated rows, timers/numbers, lyrics, empty/error states and the real controls. Inspect clipped glyphs and labels, line breaks, hierarchy and focus rather than judging a font specimen alone. Coordinate the repository's runtime owner before driving an app or simulator.

Record source/API checks, native static renders, interaction/accessibility results and physical-device proof separately. A declaration compile or font license does not prove that the chosen face loaded, its variable axes applied, or the interface reads well. A year label does not select a font. Bundle a custom family only through a deliberate owned asset/integration packet with a demonstrated benefit.
