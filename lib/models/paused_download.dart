import 'project.dart';

/// A paused download as the library keeps it: what is needed to go on with it
/// after a restart. How far it got is the size of its half-finished file.
class PausedDownload {
  const PausedDownload({
    required this.projectId,
    required this.tag,
    required this.asset,
    required this.file,
    this.previousFile,
    this.platform,
    this.publishedAt,
    this.validator,
  });

  final String projectId;
  final String tag;
  final Asset asset;

  /// Where the finished file goes.
  final String file;
  final String? previousFile;
  final String? platform;
  final DateTime? publishedAt;

  /// Identifies the bytes on disk. Without it the download starts over.
  final String? validator;

  Map<String, Object?> toJson() => {
    'projectId': projectId,
    'tag': tag,
    'asset': asset.toJson(),
    'file': file,
    'previousFile': previousFile,
    'platform': platform,
    'publishedAt': publishedAt?.toIso8601String(),
    'validator': validator,
  };

  factory PausedDownload.fromJson(Map<String, Object?> j) => PausedDownload(
    projectId: j['projectId']! as String,
    tag: j['tag']! as String,
    asset: Asset.fromJson((j['asset']! as Map).cast<String, Object?>()),
    file: j['file']! as String,
    previousFile: j['previousFile'] as String?,
    platform: j['platform'] as String?,
    publishedAt: DateTime.tryParse(j['publishedAt'] as String? ?? ''),
    validator: j['validator'] as String?,
  );
}
