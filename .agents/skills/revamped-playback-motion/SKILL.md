---
name: revamped-playback-motion
description: Implement and verify RevAMPed transport transitions, artwork changes, EQ movement and visualizer activity without compromising audio continuity or accessibility.
---

# Motion that follows playback

Read [player experience](../revamped-player-experience/SKILL.md), [audio fidelity](../revamped-audio-fidelity/SKILL.md) and Apple’s [Motion](https://developer.apple.com/design/human-interface-guidelines/motion) guidance. Inspect [PrismVisualizer](../../../packages/DesignSystem/Sources/DesignSystem/Visualizer/PrismVisualizer.swift) and [Mac EQ policy](../../../apps/macos/Sources/Views/EQReactivePolicy.swift) before choosing an animation.

## Keep the listener oriented

- Preserve the play target, scrubber, title baseline and keyboard focus across compact and expanded layouts. Match a sleeve transition to the occurrence and view identity. A second tap, drag reversal or skip must interrupt cleanly at the presented state. Use system transitions for standard navigation.
- Let manipulation track the pointer directly. Animate the release once. Avoid bouncing time labels, repeated springs during a drag and delayed Play or Pause to accommodate an animation. Treat Reduce Motion as a live change. Use an immediate stable state or short opacity change without parallax, zoom or perpetual shimmer.
- Separate the audio clock from UI refresh. Read a bounded existing signal snapshot off the audio callback. Match account, occurrence, playback generation and monotonic clock. Zero stale or invalid levels. Never manufacture a beat when the route has no meter. Preserve a static field for system-managed audio.
- Stop display work on pause, loss of visibility, background, window occlusion and teardown. Re-evaluate on resume without carrying hidden time into the next frame. Respect energy limits and reduce contrast-sensitive motion. No polling to keep a dormant surface alive.

## Prove interruption and recovery

Use [portable checks](../../../TASKS.md) for VisualizerClockTests, MacListeningTests and PlayerAtmosphereTests. Exercise Play → Pause → Play, duplicate occurrences, delayed artwork, old meter frames, window hide and restore, sleep, timeline reversal, invalid numbers and a changed output. Log counts and reasons only.

For native acceptance, use deterministic test metadata, synthetic impulses and silence. Trace the player and EQ while scrubbing, opening the queue, crossfading, changing routes and toggling accessibility settings mid-transition. Compare frame pacing, input delay, display callbacks and audio underruns on the same device and build. Confirm zero continuing meter work for a retired view. Test the silent fallback and keyboard navigation separately. Record missing hardware or GPU evidence explicitly.
