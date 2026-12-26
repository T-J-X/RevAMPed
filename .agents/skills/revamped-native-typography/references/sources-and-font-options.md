# Sources and deliberate family choices

Primary research checked 2026-09-30. Recommendations below are RevAMPed design judgements; they do not claim an app implementation, bundled font, latest binary version or tested renderer.

## Default direction

**SF default design is the first candidate** for the requested sharp native interface: a bold content title, restrained use of an expressive width and clear proportional reading text. Rounded is a coherent alternate accent when a warmer voice is wanted. Compare those native choices before adding another family. Keep the energy in colour, artwork, scale and purposeful hierarchy; a custom font does not require a muted palette or a web-style interface.

| Candidate | Genuine source capability | RevAMPed decision |
|---|---|---|
| Native SF default / rounded | System family with size-specific forms, native design/weight/width APIs and OS-managed script fallback | First comparison; no font assets needed. |
| Geist Sans | Official Vercel geometric sans; project supplies Sans, Mono and display Pixel families | Optional selected display treatment if an actual native comparison improves the product. Keep reading/controls native initially. |
| Inter | Official project offers text/display optical sizes, true italics, weight range 100–900 and tabular/OpenType features | Optional content/display candidate; test the chosen native binary's metrics, script fallback and applied axes. |

The official Geist and Inter projects use **SIL Open Font License 1.1**. An owned bundling packet must pin the actual file/release/hash, retain its copyright/license notices, use the real PostScript names, account for any modified/reserved-name terms, and prove target membership/registration. Researching the projects authorizes no download, font installation, dependency or asset rewrite here. A web CSS/npm recipe is not native SwiftUI font integration. These feature descriptions do not assert that SwiftUI applies every OpenType/variable-font feature automatically. [Geist repository](https://github.com/vercel/geist-font), [Geist license](https://github.com/vercel/geist-font/blob/main/OFL.txt), [Inter project](https://rsms.me/inter/), [Inter license](https://github.com/rsms/inter/blob/master/LICENSE.txt).

## Apple primary references

- [Typography HIG](https://developer.apple.com/design/human-interface-guidelines/typography) — readable hierarchy, platform sizing, text styles, accessibility, system/custom fonts. The current article's documented revision is 2025-12-16; inspect its [official DocC data](https://developer.apple.com/tutorials/data/design/human-interface-guidelines/typography.json) when the rendered page requires JavaScript.
- [Meet the expanded San Francisco font family, WWDC 2022](https://developer.apple.com/videos/play/wwdc2022/110381/) — how condensed/compressed/expanded widths change voice and fit, optical size and multilingual considerations. This explains expressive options; it does not prescribe one font for every role or claim widths launched in 2026.
- [The details of UI typography, WWDC 2020](https://developer.apple.com/videos/play/wwdc2020/10175/) — variable fonts, optical size, metrics and native text behavior.
- [Apple Fonts](https://developer.apple.com/fonts/) — family resources and developer font terms. Use public system font APIs in the app; do not embed SF files downloaded for design work.
- [Applying custom fonts to text](https://developer.apple.com/documentation/swiftui/applying-custom-fonts-to-text) and [relative text-style custom font](https://developer.apple.com/documentation/swiftui/font/custom(_:size:relativeto:)) — native custom font path. Actual installed signatures are captured in the companion recipes.

## Useful decision record

Capture a short choice: role and content; preferred native design; tested alternate; sizes/weight/width; actual font file and provenance if any; native layout and accessibility results; reason to accept it. Distinguish a cited capability, a proposed design and an observed native render. Keep future font assets/type tokens with their assigned owner and preserve all existing media/storage/playback authorities.
