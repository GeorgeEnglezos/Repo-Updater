import 'dart:io';

import 'package:url_launcher/url_launcher.dart';

import 'device.dart';
import 'installer.dart' show androidInstaller;

/// Release notes are third-party text, so a link in them must never start
/// anything but a browser.
bool isWebLink(String url) {
  final scheme = Uri.tryParse(url)?.scheme.toLowerCase();
  return scheme == 'http' || scheme == 'https';
}

/// Where [href], written in a project's README or notes, leads: a relative
/// one points into the repository at [repo], on its default branch.
String linkTarget(String repo, String href) {
  final uri = Uri.tryParse(href);
  if (uri == null || uri.hasScheme) return href;
  if (href.startsWith('#')) return '$repo$href';
  final host = Uri.parse(repo).host;
  // Forgejo is asked for `main`; it has no HEAD alias in links.
  final tree = switch (host) {
    'github.com' => 'blob/HEAD',
    'gitlab.com' => '-/blob/HEAD',
    _ => 'src/branch/main',
  };
  return Uri.parse('$repo/$tree/').resolve(href).toString();
}

/// Creates [folder] first: a project with no downloads yet has none. False
/// when it could not be created or opened.
Future<bool> openFolder(String folder) async {
  try {
    await Directory(folder).create(recursive: true);
    // Android won't open a folder by path, only its own Downloads screen.
    if (isAndroid) {
      await androidInstaller.invokeMethod<void>('openDownloads');
      return true;
    }
    return await launchUrl(Uri.directory(folder));
  } on Object {
    return false;
  }
}

/// False when the link is not a web link or nothing could open it.
Future<bool> openWebLink(String url) async {
  if (!isWebLink(url)) return false;
  try {
    return await launchUrl(Uri.parse(url));
  } on Object {
    return false;
  }
}
