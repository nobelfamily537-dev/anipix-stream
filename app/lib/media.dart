import 'dart:io';

import 'package:flutter/services.dart';

/// One video file found on the phone.
class LocalVideo {
  final String name;
  final String path;
  final String uri;
  final String folder;
  final int size;
  final int durationMs;

  const LocalVideo({
    required this.name,
    required this.path,
    required this.uri,
    required this.folder,
    required this.size,
    required this.durationMs,
  });

  String get durationLabel {
    final d = Duration(milliseconds: durationMs);
    final h = d.inHours;
    final m = d.inMinutes.remainder(60).toString().padLeft(2, '0');
    final s = d.inSeconds.remainder(60).toString().padLeft(2, '0');
    return h > 0 ? '$h:$m:$s' : '$m:$s';
  }

  String get sizeLabel {
    if (size <= 0) return '';
    final mb = size / (1024 * 1024);
    if (mb < 1024) return '${mb.toStringAsFixed(0)} MB';
    return '${(mb / 1024).toStringAsFixed(1)} GB';
  }
}

/// Reads the phone's video library (read only — nothing is uploaded).
class MediaService {
  static const MethodChannel _ch = MethodChannel('anipix/ads');

  static Future<bool> ensurePermission() async {
    if (!Platform.isAndroid) return false;
    try {
      return await _ch.invokeMethod<bool>('mediaPermission') ?? false;
    } catch (_) {
      return false;
    }
  }

  /// Ask before writing a download to storage.
  static Future<bool> ensureStorage() async {
    if (!Platform.isAndroid) return true;
    try {
      return await _ch.invokeMethod<bool>('storagePermission') ?? true;
    } catch (_) {
      return true;
    }
  }

  static final Map<String, String?> _thumbCache = {};

  /// Local file path of a generated thumbnail (cached in memory + on disk).
  static Future<String?> thumbFor(LocalVideo v) async {
    if (_thumbCache.containsKey(v.uri)) return _thumbCache[v.uri];
    _thumbCache[v.uri] = null;
    try {
      final path = await _ch.invokeMethod<String>('videoThumb', {
        'uri': v.uri,
        'id': v.uri.hashCode & 0x7fffffff,
      });
      _thumbCache[v.uri] = path;
      return path;
    } catch (_) {
      return null;
    }
  }

  static Future<List<LocalVideo>> listVideos() async {
    if (!Platform.isAndroid) return const [];
    try {
      final raw = await _ch.invokeMethod<List<dynamic>>('listVideos') ?? const [];
      return raw.whereType<Map>().map((e) {
        final m = Map<String, dynamic>.from(e);
        return LocalVideo(
          name: (m['name'] ?? 'video').toString(),
          path: (m['path'] ?? '').toString(),
          uri: (m['uri'] ?? '').toString(),
          folder: (m['folder'] ?? 'Videos').toString(),
          size: (m['size'] as num?)?.toInt() ?? 0,
          durationMs: (m['duration'] as num?)?.toInt() ?? 0,
        );
      }).toList();
    } catch (_) {
      return const [];
    }
  }
}
