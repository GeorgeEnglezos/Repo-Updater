import 'dart:io';

import 'package:path/path.dart' as p;

/// The release this copy was built from. CI sets VERSION from the release
/// tag; other builds use the default, kept in step with `version:` in
/// pubspec.yaml (a test checks it).
const appVersion = String.fromEnvironment('VERSION', defaultValue: '0.0.1');

/// Set by build.bat and build.sh with --dart-define=BUILD=...
const _defined = String.fromEnvironment('BUILD');

/// When this copy of the app was built, or null if that can't be told.
/// Without a defined BUILD (a plain `flutter run`) it uses the time the Dart
/// code was last compiled, so every run shows a fresh number.
// The fallback only finds the compiled code on Windows and Linux;
// macOS and Android debug runs show no build number.
final String? buildNumber = _defined.isNotEmpty ? _defined : _compiledAt();

String? _compiledAt() {
  try {
    final dir = File(Platform.resolvedExecutable).parent.path;
    final kernel = File(
      p.join(dir, 'data', 'flutter_assets', 'kernel_blob.bin'),
    );
    return buildStamp(kernel.lastModifiedSync());
  } catch (_) {
    return null;
  }
}

/// yyMMddHHmm, e.g. 2611081432 for 8 Nov 2026 at 14:32.
String buildStamp(DateTime t) => [
  t.year % 100,
  t.month,
  t.day,
  t.hour,
  t.minute,
].map((n) => '$n'.padLeft(2, '0')).join();
