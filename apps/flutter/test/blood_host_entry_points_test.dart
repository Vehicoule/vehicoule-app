import 'dart:io';

import 'package:flutter_test/flutter_test.dart';

/// Focused regression guard for the BloodHostApp entry points in lib/main.dart.
///
/// The Android (`openHostAsync`) and macOS (`openHost`) closures built in
/// `main()` must always open the Blood host with `cleanApp: true`, no matter
/// how `VEHICOULE_PROVIDER_LIVE` (`_providerLiveMode`) is set, while still
/// forwarding `providerLiveMode: _providerLiveMode` so provider selection is
/// preserved.
///
/// These closures cannot be invoked from a test: they call
/// `BloodCoreHost.openNative`, which resolves real native dylibs and the
/// production support directory. This test therefore pins the wiring at the
/// source level: it locates the `BloodHostApp` construction inside `main()`
/// and checks every `BloodCoreHost.openNative(...)` call site there.
///
/// Run from the apps/flutter package root: `flutter test --no-pub test/blood_host_entry_points_test.dart`.
void main() {
  final mainDart = File('${Directory.current.path}/lib/main.dart');

  /// Returns the text inside the balanced parentheses opening at [openParen].
  String extractParenthesized(String source, int openParen) {
    var depth = 0;
    for (var i = openParen; i < source.length; i++) {
      final char = source[i];
      if (char == '(') depth++;
      if (char == ')') {
        depth--;
        if (depth == 0) return source.substring(openParen + 1, i);
      }
    }
    throw StateError('Unbalanced parentheses at offset $openParen');
  }

  /// Returns the argument text of every `BloodCoreHost.openNative(...)` call
  /// in [source] (tear-off references without a call parenthesis are ignored).
  List<String> openNativeCallArguments(String source) {
    const signature = 'BloodCoreHost.openNative(';
    final arguments = <String>[];
    var searchFrom = 0;
    while (true) {
      final start = source.indexOf(signature, searchFrom);
      if (start == -1) return arguments;
      final openParen = start + signature.length - 1;
      final args = extractParenthesized(source, openParen);
      arguments.add(args);
      searchFrom = openParen + args.length + 2;
    }
  }

  String normalize(String text) => text.replaceAll(RegExp(r'\s+'), ' ');

  test('lib/main.dart exists at the package root', () {
    expect(
      mainDart.existsSync(),
      isTrue,
      reason: 'Run flutter test from the apps/flutter package root.',
    );
  });

  test('both BloodHostApp entry points always use cleanApp: true', () {
    final source = mainDart.readAsStringSync();

    // Global guard: cleanApp must never be coupled to provider live mode.
    expect(
      source.contains('cleanApp: _providerLiveMode'),
      isFalse,
      reason: 'cleanApp must not depend on _providerLiveMode anywhere in main.dart.',
    );

    // Scope to the BloodHostApp wiring inside main().
    final hostBlockStart = source.indexOf('if (useBloodHost) {');
    expect(hostBlockStart, isNot(-1), reason: 'main() must gate the Blood host on useBloodHost.');
    final appStart = source.indexOf('BloodHostApp(', hostBlockStart);
    expect(
      appStart,
      isNot(-1),
      reason: 'main() must construct BloodHostApp when useBloodHost is set.',
    );
    final appArgs = extractParenthesized(source, appStart + 'BloodHostApp'.length);

    // Both platform entry points must still be wired.
    expect(appArgs, contains('openHostAsync:'), reason: 'Android async entry point missing.');
    expect(appArgs, contains('openHost:'), reason: 'macOS sync entry point missing.');

    final callArguments = openNativeCallArguments(appArgs);
    expect(
      callArguments,
      hasLength(2),
      reason:
          'Expected exactly two BloodCoreHost.openNative call sites '
          '(Android openHostAsync + macOS openHost).',
    );

    final normalized = callArguments.map(normalize).toList();
    for (final args in normalized) {
      expect(
        args,
        contains('cleanApp: true'),
        reason: 'Every entry point must pass cleanApp: true. Args: $args',
      );
      expect(
        args,
        contains('providerLiveMode: _providerLiveMode'),
        reason: 'Provider selection must still forward _providerLiveMode. Args: $args',
      );
      expect(
        args,
        isNot(contains('cleanApp: _providerLiveMode')),
        reason: 'cleanApp must not be coupled to _providerLiveMode. Args: $args',
      );
    }

    // Exactly one Android (async, resolves a support directory) and one
    // macOS (sync, default support directory) call site must remain.
    final androidCalls = normalized.where((args) => args.contains('supportDirectory: supportDir'));
    final macosCalls = normalized.where((args) => !args.contains('supportDirectory: supportDir'));
    expect(androidCalls, hasLength(1), reason: 'Android openHostAsync call site missing.');
    expect(macosCalls, hasLength(1), reason: 'macOS openHost call site missing.');
  });
}
