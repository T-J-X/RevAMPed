# Native visualizer validation — 2026-09-27

## Scope and API

`PrismVisualizerView(palette:rms:peak:quality:isActive:status:)` is a shared SwiftUI wrapper over native `MTKView`, using a Metal 3 fullscreen-triangle render pipeline. It has no PlaybackKit dependency. The shader is a Swift string compiled asynchronously once per renderer; no package resources or manifest change are required.

- `PrismVisualizerQuality.standard`: **1920 × 1080**, Full HD.
- `PrismVisualizerQuality.fourK`: **3840 × 2160**, 4K.
- Both request **30 fps**; this is not a measured sustained frame-rate claim.
- `PrismVisualizerStatus` exposes requested dimensions, optional observed dimensions, `detail`, `failure`, and `isAnimating`. Observed dimensions are published after the matching GPU command completes. No silent resolution fallback is used.
- `isActive` requests animation. An eligible visible paused view renders one still frame. The feature removes the view when its optional visualizer is Off.
- The wrapper gates drawing by scene activity, SwiftUI/scroll visibility, Low Power Mode, and serious/critical thermal state. Reduce Motion permits a still frame without automatic drawing.
- Both finite RMS and peak must be supplied to enable level response. Missing/nonfinite levels produce ambient illustration. No FFT, spectrum measurement, audio fidelity, or fabricated meter data is claimed.

## Environment

Host macOS **27.2 (26B5091g)**, arm64; Xcode **27.0 (27A5252f)**; macOS SDK **27.0** and iPhoneSimulator SDK **27.0**; Apple Swift **6.4 (swiftlang-6.4.0.33.1)**, Swift 6 language mode. The probes ran on the native Mac, without modifying or launching an iOS simulator. Native Mac GPU output is not physical iPhone or display-fidelity qualification.

## Results

| Check | Result | Evidence boundary |
| --- | --- | --- |
| macOS and iOS simulator Swift 6 typechecks | PASS | All three visualizer source files, actual Domain module |
| Runtime Metal source compilation and render pipeline | PASS | Native Metal library and pipeline creation |
| Actual CAMetalLayer drawable dimensions | PASS | Acquired textures measured 1920 × 1080 and 3840 × 2160 |
| GPU render and readback at both sizes | PASS | Commands completed; 247 distinct byte values; all RGB bytes ≤ alpha; uniform stride 80 bytes |
| Production MTKView renderer, fixed sizes | PASS | Both dimensions observed after one still-frame command; `autoResizeDrawable == false`, `isPaused == true`, requested FPS 30 |
| Renderer shutdown | PASS | Delegate detached and view paused |
| Extracted palette | PASS | Actual ArtworkPaletteExtractor output from the orange synthetic Study 03 sleeve crop; native GPU frame visually inspected |
| Near-black / near-white palettes | PASS | Native GPU frames visually inspected; restrained neutral highlights preserve monochrome character |
| App integration and native glass overlap | NOT RUN in these probes | Platform owners verify their actual sheets/views |
| Physical iOS energy, thermal, background, Reduce Motion, and scrolling | NOT RUN | Requires device interaction and sustained playback |
| Sustained Full HD / 4K 30 fps, GPU time, memory, energy | NOT RUN | No Instruments or sustained frame-pacing capture in this packet |
| GPU validation layer / shader validation | NOT RUN | Normal native GPU command completion was checked |

The production renderer admits at most two in-flight frames using a zero-timeout semaphore check; there is no CPU wait for GPU completion. Metal drawable acquisition itself can block until its system timeout. Metal 3 command buffers retain their encoded resources; completion handlers only signal the permit and hop to MainActor for first-frame verification or failure. Uniform values are copied with `setFragmentBytes`; no application texture/buffer creation occurs in the frame callback. Normal Metal command-buffer/encoder objects are created per frame.

The app view and CAMetalLayer are nonopaque and participate in ordinary compositing. The shader encodes sRGB before alpha premultiplication into BGRA8Unorm, and adds static sub-byte dithering to limit dark-gradient banding. Production uses `framebufferOnly = true`; only the standalone readback probe disables it. This is SDR app content, not HDR or direct-to-display output.

## Commands actually run

From repository root:

```sh
xcrun swiftc -typecheck -swift-version 6 -target arm64-apple-macos27.0 \
  -I packages/RevAMPedDomain/.build/out/Products/Debug \
  packages/DesignSystem/Sources/DesignSystem/Visualizer/*.swift

xcrun swiftc -typecheck -swift-version 6 -target arm64-apple-ios27.0-simulator \
  -sdk '/Applications/Xcode-beta 2.app/Contents/Developer/Platforms/iPhoneSimulator.platform/Developer/SDKs/iPhoneSimulator27.0.sdk' \
  -I artifacts/build/Build/Products/Provisional27-iphonesimulator \
  packages/DesignSystem/Sources/DesignSystem/Visualizer/*.swift

xcrun swiftc -swift-version 6 -target arm64-apple-macos27.0 \
  -I packages/RevAMPedDomain/.build/out/Products/Debug \
  -L packages/RevAMPedDomain/.build/out/Products/Debug -lRevAMPedDomain \
  packages/DesignSystem/Sources/DesignSystem/Visualizer/PrismVisualizerShader.swift \
  packages/ArtworkKit/Sources/ArtworkKit/ArtworkPaletteExtractor.swift \
  packages/ArtworkKit/Sources/ArtworkKit/ArtworkDecoder.swift \
  /tmp/revamped-metal-visualizer-probe/Probe.swift \
  -o /tmp/revamped-metal-visualizer-probe/probe
/tmp/revamped-metal-visualizer-probe/probe

xcrun swiftc -swift-version 6 -target arm64-apple-macos27.0 \
  -I packages/RevAMPedDomain/.build/out/Products/Debug \
  -L packages/RevAMPedDomain/.build/out/Products/Debug -lRevAMPedDomain \
  packages/DesignSystem/Sources/DesignSystem/Visualizer/*.swift \
  /tmp/revamped-metal-visualizer-probe/ViewProbe.swift \
  -o /tmp/revamped-metal-visualizer-probe/view-probe
/tmp/revamped-metal-visualizer-probe/view-probe
```

`Probe.swift` uses actual CAMetalLayer textures and performs synchronous GPU readback only in the test harness. `ViewProbe.swift` attaches the production MTKView to a hidden programmatic NSWindow, waits asynchronously for status, verifies both fixed sizes and paused still rendering, then checks shutdown. Neither is a physical-display screenshot or an end-to-end music playback test.

Temporary evidence is under `/tmp/revamped-metal-visualizer-probe/`: the two probe sources, binaries, `frame-1920x1080.png`, `frame-3840x2160.png`, `extracted-study-1920x1080.png`, `near-black-1920x1080.png`, and `near-white-1920x1080.png`. The synthetic extraction input is `/tmp/revamped-artwork-review/contact-sheet.png` (Study 03 crop at x=676, y=12, 320 × 320). These temporary files are not durable repository artifacts until retained by the integration owner.

SDK declarations inspected: MetalKit `MTKView.h` for main-actor delegate callbacks, fixed drawable sizing and preferred frame rate; QuartzCore `CAMetalLayer.h` for drawable ownership, timeout, compositing and colorspace; Metal `MTLCommandBuffer.h` and `MTLRenderCommandEncoder.h` for completion and copied inline uniforms. Metal 3 presentation uses `command.present(drawable)` followed by `commit()`; Metal 4 queue APIs are not mixed in.
