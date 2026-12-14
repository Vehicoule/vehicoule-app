---
name: flutter-ui
description: Build or adapt Vehicoule Flutter screens, Material controls, gestures and responsive layouts. Use flutter-performance for measured frame issues.
---

Start with [Design](../../../docs/DESIGN.md) and the affected widget. Use the [Flutter shell](../../../README.md) and check `flutter --version`, `pubspec.lock` and the package roots in `.dart_tool/package_config.json`. Inspect the resolved constructor, defaults and example before claiming a control exists or is missing. Identify SDK, separate official package and community APIs explicitly. Check [breaking changes](https://docs.flutter.dev/release/breaking-changes) for migrations.

Prefer the theme and existing controls. When a gesture spans widgets, test who owns it on reversal, cancellation and nested scroll. For resize changes, cross the breakpoint both ways and check focus, selection, queue and navigation.

From the package root run `flutter analyze` and the affected `flutter test` cases. Check both themes and localized labels at large text size. Review intentional visual changes before updating goldens. See [Flutter's widget testing guide](https://docs.flutter.dev/cookbook/testing/widget/introduction) as needed.
