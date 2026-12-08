# UI references

Use the [design guide](DESIGN.md) for product decisions and the [desktop decision record](UI-DECISION.md#m2-implementation-and-acceptance) for the first native-image check. The references below answer implementation questions for a particular slice.

| Task | Reference |
| --- | --- |
| Share a screen or check an available Material component | [Compose Multiplatform](https://www.jetbrains.com/help/kotlin-multiplatform-dev/compose-multiplatform-getting-started.html) · [Material 3 releases](https://developer.android.com/jetpack/androidx/releases/compose-material3) |
| Adapt navigation, input or pane layout | [Adaptive layout guidance](https://developer.android.com/develop/ui/compose/layouts/adaptive) · [Local adaptive skill](../.agents/skills/adaptive/SKILL.md) |
| Diagnose repeated recomposition or missed frames | [Local Compose performance skill](../.agents/skills/jetpack-compose-performance/SKILL.md) |
| Integrate Android playback or review hand-written native interop | [Media3](https://developer.android.com/media/media3) · [Local JNI review skill](../.agents/skills/android-jni-security/SKILL.md) |
| Package a desktop build | [Nucleus](https://github.com/kdroidFilter/Nucleus) · [GraalVM Native Image](https://www.graalvm.org/latest/reference-manual/native-image/) |
| Integrate UIKit or iOS system controls in M3 | [Compose and UIKit](https://www.jetbrains.com/help/kotlin-multiplatform-dev/compose-uikit-integration.html) · [Apple Human Interface Guidelines](https://developer.apple.com/design/human-interface-guidelines/) |

The adaptive and performance skills use short Vehicoule-specific entry points with reference material from the [pinned Android skills revision](https://github.com/android/skills/tree/7f7b21730a605d112ca9f79b6e40105ce7b670ee/jetpack-compose). Preserve the source revision and license files when refreshing those references. The JNI checklist is maintained here. Its bundled references come from Google’s Android documentation on [JNI](https://developer.android.com/ndk/guides/jni-tips), [native code](https://developer.android.com/privacy-and-security/risks/use-of-native-code) and [key storage](https://developer.android.com/privacy-and-security/risks/hardcoded-cryptographic-secrets).

The [PR review workflow](../.agents/skills/code-review/SKILL.md) applies across the repository.
