import 'dart:io' show Platform;

/// Whether this runs on a phone, where the desktop install and download
/// controls are left out. Tests flip it to see the phone layout.
bool isAndroid = Platform.isAndroid;

/// How long a system tool may take to answer before it counts as no answer.
/// Unpacking gets longer, and what waits for a person has no limit.
const toolTimeout = Duration(minutes: 1);
