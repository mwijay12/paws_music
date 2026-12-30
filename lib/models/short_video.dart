/// A portrait (vertical) video found on-device, backing the Library
/// Shorts feed. Mirrors the `scanDeviceVideos` MediaStore payload from
/// the native media scanner channel.
class ShortVideoItem {
  const ShortVideoItem({
    required this.id,
    required this.contentUri,
    required this.path,
    required this.title,
    required this.displayName,
    required this.width,
    required this.height,
    required this.durationMs,
    required this.sizeBytes,
    required this.dateAdded,
    required this.mimeType,
  });

  final int id;
  final String contentUri;
  final String path;
  final String? title;
  final String? displayName;
  final int width;
  final int height;
  final int durationMs;
  final int sizeBytes;
  final int dateAdded;
  final String mimeType;

  factory ShortVideoItem.fromMap(Map<dynamic, dynamic> map) {
    int asInt(Object? value) =>
        value is num ? value.toInt() : int.tryParse('$value') ?? 0;
    String asString(Object? value) => value?.toString() ?? '';

    return ShortVideoItem(
      id: asInt(map['id']),
      contentUri: asString(map['contentUri']),
      path: asString(map['path']),
      title: asString(map['title']).trim().isEmpty
          ? null
          : asString(map['title']).trim(),
      displayName: asString(map['displayName']).trim().isEmpty
          ? null
          : asString(map['displayName']).trim(),
      width: asInt(map['width']),
      height: asInt(map['height']),
      durationMs: asInt(map['durationMs']),
      sizeBytes: asInt(map['sizeBytes']),
      dateAdded: asInt(map['dateAdded']),
      mimeType: asString(map['mimeType']),
    );
  }

  bool get isPortrait => height > width && width > 0;

  /// Best playable source: MediaStore content URI when available
  /// (works under scoped storage), otherwise the raw file path.
  String get playableSource =>
      contentUri.isNotEmpty ? contentUri : path;

  bool get isContentUri => playableSource.startsWith('content://');

  String get displayTitle {
    final t = title?.trim() ?? '';
    if (t.isNotEmpty) return t;
    final name = displayName?.trim() ?? '';
    if (name.isNotEmpty) {
      final dot = name.lastIndexOf('.');
      return dot > 0 ? name.substring(0, dot) : name;
    }
    return 'Short';
  }

  Duration get duration => Duration(milliseconds: durationMs);

  String get formattedDuration {
    final totalSeconds = duration.inSeconds;
    final minutes = totalSeconds ~/ 60;
    final seconds = (totalSeconds % 60).toString().padLeft(2, '0');
    return '$minutes:$seconds';
  }

  String get formattedSize {
    if (sizeBytes <= 0) return '';
    if (sizeBytes < 1024 * 1024) {
      return '${(sizeBytes / 1024).toStringAsFixed(0)} KB';
    }
    return '${(sizeBytes / (1024 * 1024)).toStringAsFixed(1)} MB';
  }

  double get aspectRatio =>
      height > 0 && width > 0 ? width / height : 9 / 16;

  @override
  bool operator ==(Object other) =>
      other is ShortVideoItem &&
      other.id == id &&
      other.contentUri == contentUri &&
      other.path == path;

  @override
  int get hashCode => Object.hash(id, contentUri, path);
}
