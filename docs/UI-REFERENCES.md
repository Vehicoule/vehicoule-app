# UI references

For app architecture and milestone scope, see [PLAN.md](PLAN.md). For widget ownership, visual tokens, and iconography, see [DESIGN.md](DESIGN.md).

## First integration check

Start with the smallest usable macOS shell and player. Mount the shared NSH Library, play a real local track through DesktopHost and libmpv, then collapse and reopen the player without stopping playback or losing scroll position. Mount the same Library in the existing Android Compose host before adding more shared screens. Check touch, back, focus, accessibility, and real-device playback without copying the Library or player state. This is a compatibility check, not a change to the milestone order.

Longbridge is optional. Before making it a dependency, verify one representative control with the actual AppKit and Gradle/Compose hosts and one resolved NSH dependency set. The [NSH 0.8.0 Android registry fallback](https://github.com/longbridge/nsh/blob/v0.8.0/crates/nsh-platform-android/src/lib.rs#L52-L119) is why adding a TSX bundle alone does not register native kit components.

## Official documentation

| Target | References |
| --- | --- |
| NSH | [Embedding guide at v0.8.0](https://github.com/longbridge/nsh/blob/v0.8.0/website/docs/embedding.md), [platform guide](https://nsh.dev/docs/platforms/), [Longbridge component gallery](https://longbridge.github.io/nsh-longbridge/). Use the docs matching the actual resolved runtime. |
| macOS / iOS | [Apple Human Interface Guidelines](https://developer.apple.com/design/human-interface-guidelines/), [AppKit in SwiftUI](https://developer.apple.com/documentation/swiftui/nsviewrepresentable), [UIKit in SwiftUI](https://developer.apple.com/documentation/swiftui/uiviewrepresentable), [Xcode's built-in agent skills](https://developer.apple.com/documentation/Xcode/extending-and-customizing-agents). The Xcode skills remain in Xcode. |
| Android | [Google's agent skill catalog](https://developer.android.com/tools/agents/android-skills/browse), [Compose Material 3](https://developer.android.com/jetpack/androidx/releases/compose-material3), [using AndroidView in Compose](https://developer.android.com/develop/ui/compose/migrate/interoperability-apis/views-in-compose). |
| Linux | [GTK4/libadwaita adaptive panels](https://gnome.pages.gitlab.gnome.org/libadwaita/doc/main/adaptive-layouts.html) and the GTK example in the NSH embedding guide. Verify a GTK4 widget in-process under Wayland. |
| Windows | [Win32 HWND interop](https://learn.microsoft.com/en-us/windows/apps/winui/winui3/desktop-winui3-app-with-basic-interop), [WinUI 3 Gallery](https://learn.microsoft.com/en-us/windows/uwp/get-started/get-uwp-app-samples), and [Microsoft's WinUI agent plugin](https://learn.microsoft.com/en-us/windows/apps/develop/ai-assisted/winui-agent-plugin). Use the Gallery and the WinUI skills only if WinUI 3 is selected; the full plugin is not installed here. |

## Upstream skills in this repository

| Skill | Upstream snapshot |
| --- | --- |
| [nsh](../.agents/skills/nsh/SKILL.md) and [nsh-design-guides](../.agents/skills/nsh-design-guides/SKILL.md) | [longbridge/nsh v0.8.0](https://github.com/longbridge/nsh/tree/9a8afffa70042b74600217e0862ae7e364635e61/skills) |
| [nsh-longbridge](../.agents/skills/nsh-longbridge/SKILL.md) | [longbridge/nsh-longbridge](https://github.com/longbridge/nsh-longbridge/tree/b5a5b7610a47df05bd4efed613173aec000545e0/skills/nsh-longbridge). Reference for the optional kit, not a decision to add it. |
| [adaptive](../.agents/skills/adaptive/SKILL.md) and [jetpack-compose-performance](../.agents/skills/jetpack-compose-performance/SKILL.md) | [Google Android skills](https://github.com/android/skills/tree/7f7b21730a605d112ca9f79b6e40105ce7b670ee/jetpack-compose) |
| [appkit-interop](../.agents/skills/appkit-interop/SKILL.md), [window-management](../.agents/skills/window-management/SKILL.md), and [build-run-debug](../.agents/skills/build-run-debug/SKILL.md) | [OpenAI Build macOS Apps](https://github.com/openai/plugins/tree/981b02c0c44058b595f3b4180002c3ae3c806d40/plugins/build-macos-apps). Native windows, AppKit/SwiftUI interop, and launch verification. |
| [swiftui-ui-patterns](../.agents/skills/swiftui-ui-patterns/SKILL.md) | [OpenAI Build iOS Apps](https://github.com/openai/plugins/tree/981b02c0c44058b595f3b4180002c3ae3c806d40/plugins/build-ios-apps). SwiftUI navigation and composition. |
| [uikit-expert](../.agents/skills/uikit-expert/SKILL.md) | [Ivan Magda](https://github.com/ivan-magda/uikit-expert-skill/tree/f352d695cfa4c5c39d04838525f23cd9928ea50c/uikit-expert), community skill for UIKit and SwiftUI embedding. |
| [gtk-rs-development](../.agents/skills/gtk-rs-development/SKILL.md) | [Roberto Leinardi](https://github.com/leinardi/gtk-rs-skills/tree/99f4608a2b263f326be8ac2122bd3476395d41a1/skills/gtk-rs-development), community skill for GTK4 and libadwaita in Rust. |
| [winui-design](../.agents/skills/winui-design/SKILL.md) and [winui-code-review](../.agents/skills/winui-code-review/SKILL.md) | [Microsoft WinUI plugin source](https://github.com/microsoft/winappCli/tree/7486a0844ebff7919b14227e54a71dd3923769cf/plugins/winui/agent-plugin/skills). These two skills are only for WinUI 3, not for plain Win32. The complete plugin, its CLI, and packaging workflow are not installed. |

The snapshots include their bundled references and upstream licenses. Update a skill and its references together, record the new source revision here, and keep Vehicoule-specific guidance in the project docs rather than editing upstream copies.
