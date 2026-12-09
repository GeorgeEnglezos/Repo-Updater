import 'dart:io' show Platform;

/// Whether this runs on a phone, where the desktop install and download
/// controls are left out. Tests flip it to see the phone layout.
bool isAndroid = Platform.isAndroid;
