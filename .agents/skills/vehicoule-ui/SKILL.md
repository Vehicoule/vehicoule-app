---
name: vehicoule-ui
description: "Build and review Vehicoule UI in an OS-native shell or shared NSH content. Use for window chrome, navigation, player panels, NSH screens, theme and icon assets, and host embedding."
---

# Vehicoule UI

Start with [PLAN.md](../../../docs/PLAN.md) for milestones and architecture and [DESIGN.md](../../../docs/DESIGN.md) for tokens, iconography, and UI ownership. Use this skill for implementation steps and references, not as a second design spec.

## Work one vertical slice at a time

1. Name the user flow and the kind of input it must handle. Keep native host code at the platform boundary. Use the existing semantic Rust snapshots and commands; do not add a second route, player state, or formatting path in the host or NSH.
2. Start M2 with the smallest usable macOS shell and player: host the shared Library list, play a real local track through DesktopHost and libmpv, then collapse and reopen the player without stopping playback or losing scroll position. This is a wiring and visual check, not an instruction to complete every desktop shell or the full Library before review.
3. Reuse that same Library view in the existing Android Compose host before adding more shared screens. Check mount/unmount, touch and back behavior; use the Android playback path for the real-device check. This checks portability early without moving the full mobile milestone ahead of desktop.
4. Check keyboard, focus, and accessibility where relevant, and capture real Light and Dark screenshots for visual sign-off. Cover the actual host/content seam, not only a standalone render. Use shared app glyphs where the design calls for them and let official widgets retain their system behavior.

## References by target

- **Shared NSH**: [embedding guide](https://github.com/longbridge/nsh/blob/v0.8.0/website/docs/embedding.md), [NSH coding skill](https://github.com/longbridge/nsh/blob/v0.8.0/skills/nsh/SKILL.md), and [NSH design skill](https://github.com/longbridge/nsh/blob/v0.8.0/skills/nsh-design-guides/SKILL.md) at the evaluated v0.8.0 baseline. Once the app pins NSH, use docs for its resolved version. The upstream design skill is a reference; Vehicoule's design rules take precedence.
- **macOS / iOS**: [Apple HIG](https://developer.apple.com/design/human-interface-guidelines/), [AppKit view in SwiftUI](https://developer.apple.com/documentation/swiftui/nsviewrepresentable), and [UIKit view in SwiftUI](https://developer.apple.com/documentation/swiftui/uiviewrepresentable). For agents running inside Xcode, see [Xcode's built-in skills and agent settings](https://developer.apple.com/documentation/Xcode/extending-and-customizing-agents); do not duplicate them in this repository. Start with the smallest native host the target needs.
- **Android**: [official Android skills](https://developer.android.com/tools/agents/android-skills/browse), [Compose Material 3](https://developer.android.com/jetpack/androidx/releases/compose-material3), and [Views in Compose](https://developer.android.com/develop/ui/compose/migrate/interoperability-apis/views-in-compose). Mount the NSH view using AndroidView; do not implement the Library in Compose.
- **Linux**: [libadwaita adaptive panels](https://gnome.pages.gitlab.gnome.org/libadwaita/doc/main/adaptive-layouts.html) and the GTK example in the NSH embedding guide. Verify a real GTK4 widget under Wayland.
- **Windows**: [Win32 window interop](https://learn.microsoft.com/en-us/windows/apps/winui/winui3/desktop-winui3-app-with-basic-interop) and the Windows example in the NSH embedding guide. Consult the [WinUI 3 Gallery](https://learn.microsoft.com/en-us/windows/uwp/get-started/get-uwp-app-samples#winui-3-gallery) and [Microsoft's WinUI agent plugin](https://learn.microsoft.com/en-us/windows/apps/develop/ai-assisted/winui-agent-plugin) if the shell chooses WinUI 3.
- **Web**: follow the [NSH platform guide](https://nsh.dev/docs/platforms/) for browser behavior. Keep the shared content and use browser-native navigation conventions.

## Optional Longbridge kit

Use the [Longbridge component catalog](https://longbridge.github.io/nsh-longbridge/) and [upstream Longbridge skill](https://github.com/longbridge/nsh-longbridge/blob/main/skills/nsh-longbridge/SKILL.md) only if the slice has a concrete need. Try one control (for example sort) before adopting the kit. A TSX bundle alone does not register native kit components in the Android runtime: inspect the [v0.8.0 registry fallback](https://github.com/longbridge/nsh/blob/v0.8.0/crates/nsh-platform-android/src/lib.rs#L52-L119), use one resolved NSH dependency set, and verify the same control in the actual AppKit and Gradle/Compose hosts. If the kit blocks the slice, use the NSH primitives and leave the kit out.

These resources are read-only references. Do not copy upstream agent instructions into the repository or run their installer commands as part of this workflow. Keep tooling changes subject to the repository's Nix rules.
