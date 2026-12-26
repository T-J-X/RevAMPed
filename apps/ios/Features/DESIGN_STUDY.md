# Prism sleeves — interface study

This is a development design study, not live Plex verification. The DEBUG study harness uses synthetic music, original abstract covers, and a visible study label. Production never receives a fabricated catalogue or fabricated artist photographs.

## Three compositions considered

1. **Prism sleeves.** A record sleeve floats in a folded spectrum; the cover is large enough to recognise, with album and artist as its typographic spine. One asymmetrical stage leads into much quieter collection rails. The player repeats the sleeve-and-ribbon relationship at an intimate scale. Native chrome provides the functional glass.
2. **Live room.** A full-bleed, artwork-derived colour field surrounds a small cover and near-bottom transport. Visually immersive, but small covers lose identity and difficult artwork can threaten control contrast. Keep the colour depth, not the dependence on an ideal cover.
3. **Collection atlas.** Interleaved wide collection rows and compact sleeve grids, like browsing a personal record shelf. Excellent variety for an extensive library; insufficient focal hierarchy for Now Playing. Adopt a compact shelf after the lead sleeve, rather than making every item a competing hero.

**Selected: Prism sleeves, with the atlas shelf.** The signature is a folded chromatic stage behind the real sleeve. Spend visual boldness there; navigation, search, menus, queue editing and quality details stay predictable. No fake popularity, recommendations or listening history supports the composition.

## Tokens and hierarchy

- Deep ink `#101426` and porcelain blue `#F4F7FF` define separate night and daylight fields.
- Electric azure `#246BFD`, hot orchid `#D936AA`, solar amber `#FFB52E`, glacier `#7FE5E0` form the ribbon. Rich colour belongs to content; semantic foregrounds remain adaptive.
- Rounded SF display is reserved for short stage headings. Standard SF body establishes a precise reading rhythm. Monospaced digits serve time and real measured values.
- Large sleeves carry detail; the secondary shelf is horizontally browsable and uses smaller proportions. Albums remain square and are not recoloured or stretched.
- Native tabs, toolbars, menus, sheets and buttons supply Liquid Glass. There is no frosted-card grid or glass artwork.

## Verification boundary

Review populated Listen, Library, Downloads and Player at iPhone and iPad widths in both appearances and accessibility text sizes. Test functionality, label truth, empty/failure states and navigation separately from visual critique. Screenshots establish composition only; physical glass, audio fidelity, background playback and rendering performance require separate evidence.

## Revisions from actual simulator critique

- Preserve the five native destinations and native bottom accessory. Use the native soft bottom scroll edge; do not add a second glass layer or a bespoke cover-up for the simulator’s refraction.
- Compact Listen uses an inline navigation title and a 210-point leading sleeve, making room for the record shelf. iPad uses a bounded sleeve/metadata split with Play grouped beside the information it acts on.
- Give all grid cells top alignment; expressive asymmetry belongs in the lead composition, not in a browse grid’s cover baselines.
- Accessibility text switches collection browsing to actual list rows. The header reflows storage and transfers vertically. Multiline text has its natural height. Only the compact, system-height player accessory limits text to xxxLarge, omits its visible secondary line at accessibility sizes, and retains the full spoken track/artist label. Full player and library text remain unrestricted.
- The small development banner lives inside navigation content rather than over native toolbar buttons.
- `SecondaryText` has four real semantic asset variants. Against the designated light/dark content fields, calculated contrast is 5.60:1 (light), 8.80:1 (dark), 10.24:1 (light increased contrast), and 11.42:1 (dark increased contrast). Native glass accessory foregrounds retain system adaptation. Recheck rendered pixels after any field-colour change.
- The optional ribbon drift is an 18-second geometry cycle at a maximum 30 update requests per second. It runs only during actual playback, while visible and active, with the preference enabled. Reduce Motion, Low Power Mode and serious/critical thermal state stop it. The covered Listen stage stops while the full player is open. This is ambient brand motion, never measured audio, and its physical rendering cost remains unqualified.
- Album/artist selection and a new playback track now select an extracted artwork palette. The ribbon uses those swatches; the content field blends them into bounded ink/porcelain tones. Covers remain unchanged. Calculated worst-case regular secondary-caption contrast, considering pure black and white extracted palettes, is 4.83:1 in light mode and 5.24:1 in dark mode. Native material pixels and actual device accessibility still require inspection.
- The optional visualiser is a separate player destination and defaults Off. Standard requests a 1920×1080 Metal drawable; 4K requests 3840×2160. The UI reports observed render-buffer dimensions after GPU completion and explains that rendering resolution is separate from the physical display. Abstract light ribbons react only to actual measured playback levels; unavailable levels are described as artwork ambience. This has no fabricated spectrum or endpoint-fidelity claim.
