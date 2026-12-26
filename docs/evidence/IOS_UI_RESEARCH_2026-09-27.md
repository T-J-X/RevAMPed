# iOS interface research and design decisions — 2026-09-27

Packet **R01.2**. This is a focused second research pass following the user's request to spend substantial time on the UI, their approval of native Liquid Glass bottom navigation, and their request for deeper research and relevant skills. It supplements [the original dossier](../UI_GUI_RESEARCH.md); it does not replace the product or release contract.

**Decision:** retain the five native destinations **Listen · Library · Playlists · Downloads · Search**, with the native mini-player accessory. Make the identity distinctive through artwork, album-derived atmosphere, composition and purposeful motion. Keep the navigation and the meaning of playback/editing controls familiar. The user's new optional standard/4K visualizer and app-wide album-palette direction is included below; it supersedes the older visualizer exclusion in the feature document.

## Method and evidence boundary

- Fetched **26 official URLs**, of which **25 contained substantive article/API text**: 14 Apple HIG/SwiftUI articles, five Apple rendering/energy references, and six Apple Music, Spotify and Plex workflow/product pages. The navigation-and-search landing index, A02, was HTTP 200 but contained no narrative article text; it is excluded from substantive-source claims.
- Read public Apple DocC JSON narrative and public workflow HTML; no account, authentication or secret was used. An HTTP success alone was insufficient.
- [Source manifest](../../research/ui/sources.json) preserves human URL, exact retrieval URL/time, title, HTTP status, byte count, response SHA-256, extracted-text SHA-256 and local text path. [Fetch script](../../research/ui/fetch_sources.py) reproduces the retrieval. Source identifiers below are local to this pass, independent of the older dossier's identifiers.
- Inspected actual RevAMPed DEBUG simulator screenshots of Listen, Library, iPad Listen, Player, Queue and Downloads. [Screenshot hashes](../../research/ui/screenshots.json) bind these observations to files. The six covers and music in these views are explicitly synthetic study content. These are composition observations, not real-Plex, physical glass or usability qualification.
- Read current `RootView.swift`, `ListeningViews.swift` and related navigation/search code. The experience owner continued editing during research; a finding against a captured screen is not proof that the latest source still has it.
- Independently challenged the navigation/search findings with a bounded read-only subagent. No competitor app was installed, personally interacted with or visually appraised. Official descriptions establish documented interactions; Plexamp's product page is marketing evidence.
- The active iOS SDK is 27.0. [SDK navigation excerpts](../../research/ui/sdk-navigation.txt) record the inspected interface path/hash and actual declarations. This pass makes no claim about an unavailable iOS 27.2 runtime.

## Skills used and remaining coverage

Read project-local `frontend-design`, `swift-development`, `swiftui-specialist`, `swiftui-whats-new-27`, `liquid-glass`, `apple-swiftui-custom-liquid-glass`, `liquid-glass-motion` and `apple-motion-feel` entrypoints. Routed reading included the SDK-27 availability firewall, custom-glass official article, glass accessibility and Reduce Motion references. The repository already vendors the necessary design/material/motion skills; **no skill was installed, replaced or downloaded**.

The remaining need is measurement and interaction evidence, not another generic design skill: representative artwork, large collections, VoiceOver traversal, device glass settings, user task trials and physical performance traces. A skill cannot supply those observations. A Metal-based visualizer implementation additionally needs its applicable rendering/resource/lifecycle skills when that implementation is chosen; this research does not select or implement a renderer.

### Two guidance discrepancies resolved

1. **Touch targets:** current Accessibility HIG lists iOS/iPadOS **44×44 pt default** and **28×28 pt minimum** (A05, extracted lines 76–95). The vendored glass accessibility reference calls 44 pt an Apple minimum. The current Buttons HIG separately retains a general 44×44 pt hit-region recommendation (A13). Keep **44×44 pt or greater as RevAMPed's ergonomic target** for transport and frequent touch actions, consistent with that button guidance; cite the specific source instead of presenting the Accessibility table as a universal 44 pt minimum. No locked skill was rewritten.
2. **Search appearance:** the June 2026 Search fields HIG explicitly supports a standard search tab with a landing page and a separate button appearance with immediate keyboard activation (A03). The adoption article (A09) and local toolbar guidance simplify semantic search to automatic separated placement. Use semantic `.search`, select the desired behavior deliberately, and test it on the active runtime; separated appearance is not a universal iOS 27 rule. The installed SDK really declares `tabViewSearchActivation(.searchTabSelection)` at iOS 26+ (A15 and SDK excerpt).

## Source-backed decisions

| Decision | Evidence and distinction | Concrete implication |
|---|---|---|
| Native stable bottom navigation | A01 says tabs navigate among top-level sections, preserve each section's navigation state, remain visible when content is unavailable, and use labels. It warns against overflow, rather than prescribing four tabs. | Five user-confirmed destinations remain available before login and offline. Empty/failure guidance lives inside the destination. Library is the Plex collection; Downloads is confirmed local possession. |
| Native iPad adaptation | A01 explicitly describes top tab bars and optional sidebar adaptation on iPad. A14 requires layout to respond to available size, rather than device/orientation assumptions. | Preserve `.sidebarAdaptable`; do not force the phone's bottom bar onto iPad. Keep the same destinations and playback authority. |
| One mini-player accessory | A11–A12 document placement above normal tabs and inline with collapsed tabs, including a placement environment value. | Use the actual accessory API; avoid an independently positioned imitation. Do not opt into minimization until the inline layout and accessible hit targets are verified. It is optional, not an Apple requirement. |
| Glass on controls and navigation | A04 distinguishes functional Liquid Glass from the content layer; A09 explains native adoption and safe areas. A10 requires purposeful grouping and warns about too many effects. | Album covers remain intact, unblurred content. Native tab bars, toolbars, sheets and control groups supply the glass. Avoid adding glass to every album card or track row. |
| Controlled color on tabs | A01 advises monochromatic tabs or a clearly differentiated accent when the content beneath is vividly colored. A05 requires more than color alone to communicate state. | Keep selected shape/label semantics. Test azure selection over orange, cyan, blue and white covers; consider a neutral adaptive tab tint while keeping stronger color on the primary Play action. Do not force opacity to repair native glass. |
| Fast, honest search | A03 distinguishes global search from inline filtering and says the placeholder should clarify scope. A15 documents explicit search activation. | The current empty landing offers little discovery. Prefer immediate lookup on iPhone if runtime behavior is correct; keep iPad's virtual keyboard from unexpectedly obscuring content. Until server-wide search exists, name loaded-library scope and include the loaded count in no-results, with Load more where available. |
| Album browsing is scannable | A14 says align related content and group related actions; A06 calls for a stable type hierarchy. | Keep expressive tilt on the hero, with aligned square covers and title starts in collection grids. Long metadata wraps; it must not push sibling artwork to a different baseline. |
| Downloads stays a music destination | M02 separates downloaded music from downloading progress; M03 describes per-item ready/unavailable states and offline scope. | Artwork-led collection, local search and useful ready/partial states come first. Transfers opens a supporting tray. A top-level Downloads destination is the user's RevAMPed requirement, not a copied competitor rule. |
| Queue commands retain exact meaning | M01 documents Play Next vs adding to the end, reorder/remove/history; M04 makes queue access available from Now Playing and post-add feedback. | Provide distinct Play next, Add to queue, and Replace queue actions where supported. Preserve duplicate occurrences and offer visible queue access; editing a queue must not silently edit its source playlist. |
| Route and playback stay trustworthy | A08 specifies system routing/volume, headphone-disconnect expectations, and commands that preserve their normal meanings. | Keep transport separate from palette/visualizer state. The system route picker remains available; a decorative waveform never implies verified output quality. |
| Motion earns its place | A07 supports brief precise feedback, cancellation and platform adaptation; A05 requires reduced automatic/repetitive motion. | One prominent artwork composition at a time. Prefer native transitions; stop ambient drawing when not visible. Full motion, Reduce Motion and inactive states are separate designs to test. |

The documented Spotify subscription/device/30-day licensing restrictions are **not** RevAMPed policy. Plex Downloads descriptions concern Plex-supported apps and permissions; they do **not** establish a third-party API entitlement or prove selectable server conversion is implemented. Plexamp's advertised gapless, fades, precaching, visualizers and EQ establish product expectations, not its private architecture or our implementation status.

## Critique of actual rendered study screens

| Captured surface | Observed strength | Revision or verification |
|---|---|---|
| iPhone Listen, initial light capture | The tilted record sleeve and chromatic ribbon create a recognizable focal point; native tabs and accessory visibly belong to a different functional layer. | Maintain one focal composition. Keep the primary action within the metadata cluster and avoid adding more decorative badges. Initial study-label/toolbar overlap is known to have been fixed subsequently; the old capture is not current evidence. |
| iPhone Library, initial dark capture | Covers are dominant and readable; this has the scale of a personal record collection. | The first row has different artwork/title baselines. Align grid cells, reserving asymmetry for the hero. Current azure selection over orange art also warrants the adaptive-tint check above. |
| iPad Listen, initial light capture | The larger canvas preserves the sleeve's identity without stretching it. | Metadata and Play were spread across excessive width. Group them into a bounded cluster. The experience owner has already changed source in response; recapture before accepting. Additional space may show useful queue context, but must not be filled with invented listening history. |
| Player, UI-test `981A870D…png` | Clear cover → title/artist/album → position → transport → utilities hierarchy. Queue, Equalizer and Details have visible labels. | Preserve this hierarchy as palette/visualizer options arrive. Do not displace Play or scrubber to make room for effects. Verify route/volume remain reachable and that large type can scroll all controls into view. |
| Queue, UI-test `0580B9D7…png` | Direct, readable occurrence list; Shuffle, Repeat and Undo are legible. Its restrained editing surface appropriately differs from the expressive player. | Confirm non-drag reorder and exact duplicate selection; show success in context after changes. The screenshot alone cannot establish undo correctness or whether all reordering routes work. |
| Downloads, UI-test `C614E334…png` | Confirmed local track count and storage appear separately from Transfers, followed by rich album browsing. | A large empty top reservation precedes the study banner. Investigate large-title space where the title is intentionally empty; an inline title mode can reclaim collection space. Ensure the final item can scroll fully above both accessory and tabs. |

The synthetic covers are unusually coordinated. Add near-white, near-black, highly saturated, busy photographic/typographic and missing-artwork cases before approving palette contrast. Keep artwork geometry stable while loading; an unavailable cover must never show an unrelated previously loaded image.

## Ranked revision packet for the experience owner

1. **Correct spacing and grouping at actual sizes.** Remove the Downloads blank title reservation, keep the iPad Play action beside its metadata, align collection covers/title starts, and ensure the last row clears native bottom chrome. Re-capture compact and regular layouts plus largest Dynamic Type. A14; screenshot evidence.
2. **Make search fast and scope truthful.** Choose deliberate activation on iPhone, preserve iPad keyboard expectations, label loaded coverage, and give incomplete no-results a continuation path. A03/A15; current code reads only loaded tracks.
3. **Make the album palette continuous without changing semantic meaning.** Apply it to the background atmosphere and signature ribbon across destinations; retain contrast-safe text, selection and status tokens. Test bright/dark/missing covers and late responses. A01/A04/A05; explicit new user direction.
4. **Integrate visualizers as an optional listening surface.** Keep Off, Standard and 4K understandable, with real dimensions and energy adaptation; preserve transport and Reduce Motion behavior. A07/V01–V05; explicit new user direction.
5. **Finish the competence pass.** Queue history/undo/save, local-vs-Plex playlist labels, download readiness and error/retry states must remain understandable with large text and VoiceOver. No hidden gesture is the sole route to a required action. A05/M01–M04; full release brief.

Items 1–2 were sent to the experience owner during the research, rather than waiting for this document. They are revisions to verify, not a claim that all remain unfixed or that the UI is accepted.

## Optional visualizers and app-wide album palettes

This section records the user's new direction from the lead's coordination update. The same decision is in [Mac coordination](../MACOS_COORDINATION.md). It keeps a shared product language with native per-platform navigation and one palette extraction owner.

### Palette behavior

- **Selection and playback are different contexts.** Selecting an album can change the app atmosphere without changing the queue. A clear context policy should choose the inspected album while inspecting it and the current playing album in the player. Navigating away should not randomly switch colors because a background thumbnail finished loading.
- Extract a small bounded palette from the actual authorized, decoded artwork once; cache by account, artwork identity/revision and extraction version. Do not decode a full cover on every animation frame. The same shared palette data should feed iOS and Mac; do not fork independent extraction pipelines.
- Separate content colors from semantic colors. Album atmosphere can be vivid while text, selected state, destructive actions, download readiness and warning meanings stay legible and stable. Preserve original cover pixels; palette adoption is not a recoloring operation.
- Choose usable light and dark variants independently. Very pale, monochrome, mostly transparent, corrupt or missing images need an intentional brand-derived fallback, with no implication that colors were successfully extracted.
- Apply updates on the current selection generation; an older image request must not recolor the newly selected album. Respect the user's preference, Reduce Motion and increased contrast. A palette transition is app-authored motion, not something the system automatically adapts for us.

These are RevAMPed design/engineering decisions grounded in A04–A07 and reliability requirements; Apple does not prescribe this extraction algorithm.

### What Standard, 4K and audio-reactive mean

| Term | Proposed user-visible contract | Required evidence |
|---|---|---|
| Off | Still artwork and atmosphere; no visualizer frame loop. Music remains fully functional. | Confirm timers/display callbacks/render requests stop, including background and covered view states. |
| Standard | Efficient display-appropriate rendering, with actual resolution/cadence chosen by the renderer and device policy. | Record chosen render dimensions, drawable/display dimensions and measured cadence. Do not invent a fixed quality guarantee. |
| 4K | Explicit high-resolution rendering at a documented target, conventionally **3840×2160**, or **2160×3840** if a portrait variant is deliberately supported. | Demonstrate the actual render target dimensions. A point-space frame, a label, or enlarging a smaller buffer is not 4K rendering. State downsampling when the physical display cannot show all pixels. |
| Artwork-colored ambient | Color and motion derived from cover palette and time, without measured audio signal. | Describe it as ambient artwork animation. Do not say it follows the beat. |
| Audio-reactive | Visual state derives from actual current playback signal data, such as bounded envelope/band-energy samples. | Bind samples to the active playback generation, document pre/post-DSP location and cadence, and prove silence/pause/seek behavior. A timer-driven waveform is insufficient. |

MetalKit's `drawableSize` describes texture dimensions in **native pixels** (V02). `preferredFramesPerSecond` is a requested cadence; the system chooses a supported rate near it (V03). These are useful semantic references, **not a decision that RevAMPed must adopt MetalKit**. Any selected rendering backend needs equivalent evidence. “4K” describes image resolution, not audio quality, frame rate, HDR or guaranteed external-display resolution.

Start optional effects with bounded effort and measure before claiming smoothness. High thermal states require reducing resource use (V04); Low Power Mode calls for reduced activity and live response to state changes (V05). The archived energy guide explicitly advises stopping invisible drawing and reducing unnecessary redraws (V01; historical 2016 guidance, not a current Metal architecture reference). Dynamic glass over moving content also incurs compositing work; do not add independent full-resolution visualizers beneath every tab and sheet.

The product should retain a clear Standard/4K preference while stating temporary energy adaptation honestly. A stored “4K” preference is not proof that the current frame is rendered at 4K. No physical 4K rendering, energy or audio-reactivity result is claimed by this research pass.

## Validation handoff

The lead owns simulator/XCUITest and physical-device coordination. Suggested focused tasks:

- Enter an album, switch among all five tabs, return, and verify preserved selection/navigation position. Repeat before login and with a failed server refresh.
- Open Search from another tab; verify keyboard activation, cancel return behavior and loaded-library no-results. Repeat on iPad with software keyboard and a narrow window.
- Scroll the final Downloads album and final queue row fully above the player/tab chrome. Test missing artwork and long album/artist names at the largest accessibility text size.
- Play, pause, seek, change route, open/close Queue, change a duplicate occurrence, undo, and save a queue. Visualizer/palette state must not alter playback identity or edit semantics.
- Exercise light/dark, Increase Contrast, Reduce Transparency, Reduce Motion and the actual glass appearance setting. Inspect native controls with VoiceOver and keyboard access; screenshots do not prove traversal/focus.
- Verify palette generation/cancellation and standard/4K render metadata independently of visual preference. Measure visible vs hidden energy/render cadence on representative physical hardware. Keep simulator composition, audio signal tests and hardware performance results separate.

**PASS:** public-source retrieval/extraction and local screenshot inspection for this research scope. **NOT RUN by this packet:** live Plex interaction, competitor usability testing, physical Liquid Glass evaluation, VoiceOver user task study, 4K renderer verification, audio-reactivity measurement or energy/performance profiling. No release gate is closed by this document alone.

## Primary source index

All retrieved on 2026-09-27; hashes and UTC times are in the manifest. `research/ui/<ID>.txt` contains the extracted text actually read.

| ID | Primary source | Role |
|---|---|---|
| A01 | [Tab bars](https://developer.apple.com/design/human-interface-guidelines/tab-bars) | Stable navigation, contrast, iPhone/iPad adaptation. |
| A03 | [Search fields](https://developer.apple.com/design/human-interface-guidelines/search-fields) | Current search appearances, scope and keyboard behavior. |
| A04 | [Materials](https://developer.apple.com/design/human-interface-guidelines/materials) | Functional glass versus content, regular/clear distinction. |
| A05 | [Accessibility](https://developer.apple.com/design/human-interface-guidelines/accessibility) | Targets, contrast, assistive alternatives, Reduce Motion. |
| A06 | [Typography](https://developer.apple.com/design/human-interface-guidelines/typography) | Legibility, hierarchy and larger text. |
| A07 | [Motion](https://developer.apple.com/design/human-interface-guidelines/motion) | Purpose, precision and cancellation. |
| A08 | [Playing audio](https://developer.apple.com/design/human-interface-guidelines/playing-audio) | Expected route, volume and remote-control behavior. |
| A09 | [Adopting Liquid Glass](https://developer.apple.com/documentation/technologyoverviews/adopting-liquid-glass) | Native controls, navigation layers, safe areas; search simplification noted above. |
| A10 | [Applying Liquid Glass to custom views](https://developer.apple.com/documentation/swiftui/applying-liquid-glass-to-custom-views) | Containers, material transitions and performance. |
| A11 | [tabViewBottomAccessory(content:)](https://developer.apple.com/documentation/swiftui/view/tabviewbottomaccessory(content:)) | Native accessory placement. |
| A12 | [TabViewBottomAccessoryPlacement](https://developer.apple.com/documentation/swiftui/tabviewbottomaccessoryplacement) | Inline/expanded content adaptation. |
| A13 | [Buttons](https://developer.apple.com/design/human-interface-guidelines/buttons) | Recognizable actions and hierarchy. |
| A14 | [Layout](https://developer.apple.com/design/human-interface-guidelines/layout) | Alignment, grouping, size classes and safe areas; updated September 2026. |
| A15 | [tabViewSearchActivation(_:)](https://developer.apple.com/documentation/swiftui/view/tabviewsearchactivation(_:)) | Actual API for activation policy. |
| V01 | [Avoid Extraneous Graphics and Animations](https://developer.apple.com/library/archive/documentation/Performance/Conceptual/EnergyGuide-iOS/AvoidExtraneousGraphicsAndAnimations.html) | Archived energy principles; updated 2016. |
| V02 | [MTKView.drawableSize](https://developer.apple.com/documentation/metalkit/mtkview/drawablesize) | Actual texture dimensions. |
| V03 | [MTKView.preferredFramesPerSecond](https://developer.apple.com/documentation/metalkit/mtkview/preferredframespersecond) | Requested versus supported cadence. |
| V04 | [ProcessInfo.thermalState](https://developer.apple.com/documentation/foundation/processinfo/thermalstate-swift.property) | Reduce resource usage at high thermal states. |
| V05 | [ProcessInfo.isLowPowerModeEnabled](https://developer.apple.com/documentation/foundation/processinfo/islowpowermodeenabled) | Live power state and reduced activity. |
| M01 | [Apple Music: iPhone queue](https://support.apple.com/guide/iphone/queue-up-your-music-ipha4521ef7d/ios) | Next/end, reorder, remove, history. |
| M02 | [Apple Music: download and listen offline](https://support.apple.com/guide/iphone/add-and-download-music-iph0cff2d191/ios) | Downloaded content versus transfer progress. |
| M03 | [Spotify: Listen offline](https://support.spotify.com/us/article/listen-offline/) | Ready/unavailable states and offline-only scope. |
| M04 | [Spotify: Play Queue](https://support.spotify.com/us/article/play-queue/) | Queue access and editing. |
| M05 | [Plexamp](https://www.plex.tv/plexamp/) | Marketing feature expectations only. |
| M06 | [Plex: Downloads Overview](https://support.plex.tv/articles/downloads-overview/) | Documented own-app capability and permission context. |
