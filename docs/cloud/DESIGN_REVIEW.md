# RevAMPed · Design and accessibility review

Keep the [Prism sleeves composition](../../apps/ios/Features/DESIGN_STUDY.md). A sharp, square cover, an expressive field behind it and a stable transport give the music priority. Let the artwork supply the colour. Place glass on functional navigation and controls. Follow the [design direction](../DESIGN_DIRECTION.md), [component contract](../../contracts/components-v1.json) and [acceptance matrix](../ACCEPTANCE.md).

## Artwork, level demand and listening controls · 30 December 2026

Use synthetic colours and the checked-in local fixtures. Keep account actions in Settings → Connected Services. For each check record the platform, OS, device scale, appearance, accessibility settings, route and source revision. Save only anonymous observations and approved synthetic captures.

- On Mac, resize an album tile while it loads. A known cover can remain visible during a size change. Changing the person, collection or artwork identity must retire it immediately. An unsuccessful current device-file check must clear a retained bitmap. Check binary-identical derivatives across light and dark backgrounds.
- In both Mac visualizer surfaces and the phone player, withhold a drawable during playback. Motion may keep trying to render. Audio measurement must stop until a drawable of the selected dimensions returns. Repeat after a resolution change, pause, backgrounding and Reduce Motion. Confirm a late completion cannot restart sampling.
- Switch to Increase Contrast and Reduce Transparency separately. A solid EQ surface must request no decorative levels. Visible level meters still own their own demand. Confirm this with the on-device energy and accessibility tools.
- On iPhone and iPad, scrub Basic and Full controls through a route change. The curve keeps its height, drops stale values and shows the current playback rate. Try compact split view and every accessibility text size. Read the complete calculated range with VoiceOver when tight spacing removes intermediate marks. Repeat with bypass and a system-managed source.
- Refresh the library while a Song Mix menu is open, while checking a saved copy and while activating audio. The old action must leave playback unchanged. Repeat the same album title and title changes that revert before display. A new choice should play once.

The Linux tests exercise numeric colour mapping, label geometry, identity, queue admission and level-request decisions. The brightest tested dark-field target has relative luminance 0.095, giving white text a theoretical 7.24∶1 on that flat sample. Actual contrast after compositing glass, artwork and system controls, animation smoothness, GPU load and assistive technology still require device observations.

## Colour checks · 27 December 2026

The original Azure seed measures 4.26∶1 on Porcelain and 4.00∶1 on Ink. It remains a decorative colour. Small Apple actions now use a [dynamic tint](../../packages/DesignSystem/Sources/DesignSystem/Resources/Prism.xcassets/ActionTint.colorset/Contents.json) with four opaque sRGB variants. This preserves the six Prism brand colours. Run `python3 -B scripts/verify-contracts.py` from the repository root.

| Foreground and background | Light | Dark |
| --- | ---: | ---: |
| Apple action on the most adverse opaque artwork field | 6.39∶1 | 6.62∶1 |
| Apple action with Increase Contrast and artwork tint disabled | 11.40∶1 | 16.11∶1 |
| Player action over sampled colour gradients | 5.13∶1 | 6.45∶1 |
| Player action on the Increase Contrast solid field | 11.97∶1 | 15.99∶1 |
| Android primary label on opaque fill | 8.74∶1 | 12.34∶1 |
| Windows primary label on opaque fill | 8.21∶1 | 12.48∶1 |

The stronger Now Playing colour field needs its own [action tint](../../packages/DesignSystem/Sources/DesignSystem/Resources/Prism.xcassets/PlayerActionTint.colorset/Contents.json). In the earlier test, library blue fell to 2.96∶1 and the small Explicit and format labels reached 2.23∶1. Those captions now use primary text on the player. The [Swift checks](../../packages/DesignSystem/Tests/DesignSystemTests/PlayerAtmosphereTests.swift) exercise all 512 RGB corner combinations, nine stops, the solid fallback and interpolated colours. Increase Contrast selects the solid field. The figures above are mathematical results on the source colours, rounded to two decimal places.

These calculations use relative luminance and the known artwork blend limits. They exclude glass, moving ribbons, system tint adjustments, highlights and focus. Sample rendered frames separately. Require 4.5∶1 for body text and 3∶1 for essential controls and large text. Preserve semantic labels, touch targets and keyboard focus at every size.

### What prior review established

- **Android.** In the original C02b software tablet study the seek rail fell to 1.74∶1 over the ribbon. A wider backing lifted the minimum to 3.74∶1 against the backing and 3.46∶1 against the surround over 365 columns. The repeated-song move test initially lost focus despite identical captures. The corrected run restored focus by occurrence. Recheck with TalkBack, a physical keyboard, offscreen moves and Undo. See the [Android review](ANDROID_REVIEW.md) for the separate current test waves.
- **Windows.** The six original illustrations have distinct silhouettes. Check fine rain and road lines at 40 and 50 logical units. The first WPF study measured a focus border below 1.3∶1 against its primary fill. Inspect the current two-edge focus treatment on Mica and on the opaque fallback at high scale. See the [Windows review](WINDOWS_REVIEW.md).
- **Apple.** Source and numeric checks only in this session. Test actual toolbar, tabs, EQ title bar, seek rail, action tint and cursor focus on device. Keep every window's navigation independent while all transports operate on one player. CarPlay uses approved system templates. Setup stays on the parked phone.

### Colour stability · 28 December 2026

Translucent pixels with equal total coverage could choose different dominant colours when scanned in a different order. [ArtworkKit](../../packages/ArtworkKit/Sources/ArtworkKit/ArtworkPaletteExtractor.swift) now sums premultiplied sRGB samples as integer bytes. A region at exactly 2% of visible coverage qualifies. The original image decoder and the Prism fallback stay in place.

In the synthetic sweep, 160 of 720 tied permutations and 48 of 224 threshold cases changed the expected result before the fix. Both counts fell to zero. Run the [pixel tests](../../packages/ArtworkKit/Tests/ArtworkKitTests/ArtworkPalettePixelTests.swift) with `swift test --filter ArtworkPalettePixelTests`. Compare translucent and near-tied covers on native displays in D3. A stable numerical choice can still produce a visibly different field.

## Next installed-app checks

| Case | Journey and observation |
| --- | --- |
| D1 | Launch empty, import a purchase or follow the single Settings route. Cancel, reconnect and lock with test fixtures. Return to an artwork-led Listen with no private row after lock. |
| D2 | Open a long-title album and reorder A, B, A. Verify exact focus and selection after move, remove and Undo at maximum text, RTL, split view, desktop resizing and screen reader navigation. |
| D3 | Alternate black, white, saturated and missing covers. Toggle motion, transparency, contrast and low power while playing, covering the app and resuming. Inspect text on intermediate frames. Measure frame time and idle work on hardware. |
| D4 | Start offline, search and open a partial download. Check availability and repeat order. Confirm source, delivery, processing and output separately on the system player and Lock Screen. |
| D5 | Exercise CarPlay offline, interruption, lock and reconnect. Record simulator structure and physical audio focus separately. |

Keep private, per-case evidence as described in [release review](RELEASE_REVIEW.md). A still image cannot establish focus recovery or motion quality.
