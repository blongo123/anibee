import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:path_provider/path_provider.dart';

/// 0.2.62 — "open it and it's already there".
///
/// AniList answers are cached in memory for half an hour, which makes
/// re-opening a title inside one session instant — but that cache dies
/// with the process, so a cold launch asked AniList for everything
/// again: trending, the movies row, the family chain, the stats, the
/// stills. Each answer costs a round trip, and the screens showing them
/// sat empty until it landed.
///
/// This keeps the last good answer per query on disk. A value younger
/// than the caller's TTL is served with no network at all; an older one
/// is served immediately AND refreshed in the background, so a page is
/// never empty while it waits for the wire. One file, written lazily and
/// atomically, capped on entry count.
class JsonDiskCache {
  JsonDiskCache._(this._file, this._entries, this._maxEntries);

  /// Null when the device gave us no writable directory — the caller
  /// then simply runs without a disk cache.
  static Future<JsonDiskCache?> open(
    String name, {
    int maxEntries = 160,
    int maxBytes = 6 * 1024 * 1024,
  }) async {
    try {
      final Directory base = await getApplicationSupportDirectory();
      final Directory dir = Directory('${base.path}/respcache');
      if (!await dir.exists()) await dir.create(recursive: true);
      final File file = File('${dir.path}/$name.json');
      Map<String, dynamic> entries = <String, dynamic>{};
      try {
        if (await file.exists()) {
          // A runaway file must never be parsed into memory on launch.
          if (await file.length() <= maxBytes) {
            final dynamic decoded = jsonDecode(await file.readAsString());
            if (decoded is Map<String, dynamic>) entries = decoded;
          }
        }
      } catch (_) {
        entries = <String, dynamic>{};
      }
      return JsonDiskCache._(file, entries, maxEntries);
    } catch (_) {
      return null;
    }
  }

  final File _file;
  final Map<String, dynamic> _entries;
  final int _maxEntries;

  Timer? _flushTimer;
  bool _flushing = false;
  bool _dirty = false;

  String? _deviceId;

  /// A value only counts for the install that wrote it: if the key
  /// format ever changes (or an entry was written by an older build),
  /// the stale shape is dropped instead of being misread.
  void useFormat(String id) => _deviceId = id;

  Map<String, dynamic>? data(String key) {
    final dynamic record = _entries[key];
    if (record is! Map<String, dynamic>) return null;
    if (_deviceId != null && record['f'] != _deviceId) return null;
    final dynamic payload = record['d'];
    if (payload is! Map<String, dynamic>) return null;
    return payload;
  }

  DateTime? savedAt(String key) {
    final dynamic record = _entries[key];
    if (record is! Map<String, dynamic>) return null;
    if (_deviceId != null && record['f'] != _deviceId) return null;
    final int? ms = (record['at'] as num?)?.toInt();
    if (ms == null) return null;
    return DateTime.fromMillisecondsSinceEpoch(ms);
  }

  void put(String key, Map<String, dynamic> data) {
    _entries[key] = <String, dynamic>{
      'at': DateTime.now().millisecondsSinceEpoch,
      'f': _deviceId ?? '',
      'd': data,
    };
    if (_entries.length > _maxEntries) {
      // Oldest-out: the map is small enough that this stays cheap.
      final List<String> keys = _entries.keys.toList();
      keys.sort((String a, String b) {
        final int ta = _at(a);
        final int tb = _at(b);
        return ta.compareTo(tb);
      });
      for (int i = 0; i < keys.length - _maxEntries; i++) {
        _entries.remove(keys[i]);
      }
    }
    _dirty = true;
    _scheduleFlush();
  }

  int _at(String key) {
    final dynamic record = _entries[key];
    if (record is! Map<String, dynamic>) return 0;
    return (record['at'] as num?)?.toInt() ?? 0;
  }

  void _scheduleFlush() {
    _flushTimer?.cancel();
    _flushTimer = Timer(const Duration(milliseconds: 1200), () {
      unawaited(flush());
    });
  }

  /// Write the map out. Coalesced: many queries landing together cost
  /// one file write.
  Future<void> flush() async {
    if (_flushing || !_dirty) return;
    _flushing = true;
    _dirty = false;
    try {
      final File tmp = File('${_file.path}.tmp');
      await tmp.writeAsString(jsonEncode(_entries), flush: false);
      await tmp.rename(_file.path);
    } catch (_) {
      _dirty = true;
    } finally {
      _flushing = false;
    }
  }
}
