# iOS provisional implementation — 2026-09-27

The selected toolchain is Xcode 27.0 (27A5252f), Swift 6.4. Release intent remains iOS 27.2. `Provisional27` is a separate development configuration with deployment floor 27.0. `Release27_2` retains 27.2. No SDK, runtime or device claim is inferred from a deployment setting.

Native Xcode application plus embedded WidgetKit extension consume six separate Swift packages, each with one active writer. The installed XcodeGen 2.46.0 generates the checked-in native project from a small specification to keep extension embedding and the two configuration sets reproducible. It is a development tool, not a runtime dependency; the generated project opens/builds directly in Xcode. No generator or dependency is installed as part of this work.

C00.1 lives in RevAMPedDomain. Account/server/library/item identities, media parts, playlist occurrences, queue occurrences and quality facts are separate values. Credentials are held by PlexKit and never enter persisted domain values. Every media/artwork transfer restricts credentials to one selected HTTPS origin and rejects redirects. A shared package change is owned by its registered writer; public domain changes require integration-owner approval.

The initial native backend is a measured vertical-slice candidate, not a declaration of the complete gapless/crossfade/EQ contract. Installed SDK 27 exposes streaming audio-mix taps; further runtime testing decides whether this supplies the required DSP path. Real credentials, signing, physical iPhone and CarPlay provisioning are absent. Their dependent gates remain open. Required features are not removed by this sequencing.
