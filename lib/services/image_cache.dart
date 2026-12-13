import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:crypto/crypto.dart';
import 'package:http/http.dart' as http;
import 'package:path_provider/path_provider.dart';

/// 0.2.62 — artwork that stays on the phone.
///
/// Every cover, banner, still and avatar used to be an `Image.network`,
/// which keeps bytes only in Flutter's in-memory image cache: that cache
/// dies with the process, so a cold launch re-downloaded every poster on
/// the screen again. That re-download (dozens of TLS handshakes on a
/// phone connection) is most of the "why does it take so long" feeling,
/// even though the app itself has the data instantly.
///
/// This cache writes each image once to the app's support directory,
/// keyed by the SHA-1 of its URL, and hands the file straight back next
/// time — no network, no spinner, decoded off the local disk. It prunes
/// itself (age first, then oldest files past a cap) so it can never grow
/// without bound.
class ImageDiskCache {
  ImageDiskCache._();

  static final ImageDiskCache instance = ImageDiskCache._();

  /// Hard cap on stored artwork. At roughly 60-150 KB per AniList cover
  /// this is well under 60 MB — a rounding error next to the IPA and the
  /// episode downloads, and it covers months of browsing.
  static const int _maxFiles = 600;

  /// Anything untouched for this long is dropped on launch.
  static const int _maxAgeDays = 60;

  static const String _folder = 'artcache';
  static const String _suffix = '.img';

  final http.Client _client = http.Client();

  /// 0.2.11: a cap on parallel downloads — forty at once made each one
  /// slow, and stalled sockets held the rest. 0.2.20: ten, not six. The
  /// anime page asks for two dozen pictures at once (banner, cast, the
  /// recommendations); at six they queued in waves and the blocks sat
  /// grey for many seconds.
  static const int _maxDownloads = 10;
  int _activeDownloads = 0;

  /// One download per URL even when ten widgets ask for it at once.
  final Map<String, Future<File?>> _pending = <String, Future<File?>>{};

  Future<void> _acquireSlot() async {
    while (_activeDownloads >= _maxDownloads) {
      await Future<void>.delayed(const Duration(milliseconds: 20));
    }
    _activeDownloads++;
  }

  /// URLs that just failed, and when. A dead cover (deleted server-side,
  /// blocked CDN, no signal) used to be re-requested by every rebuild of
  /// every tile showing it. Remembering the failure for a few seconds
  /// turns a screenful of retries into one attempt — and 0.2.20 made the
  /// memory short (4 s, was a minute), so a picture that failed on a bad
  /// moment of the connection appears on the screen that is still open.
    final Map<String, int> _failedAt = <String, int>{};
  static const Duration _retryAfter = Duration(seconds: 4);

  Future<Directory?>? _dirFuture;
  bool _pruned = false;

  /// Bring the cache up (creates the folder, prunes old files) without
  /// blocking the first frame. Safe to call any number of times.
  Future<void> warmUp() async {
    await _dirOnce();
  }

  Future<Directory?> _dirOnce() {
    final Future<Directory?>? running = _dirFuture;
    if (running != null) return running;
    final Future<Directory?> f = _openDir();
    _dirFuture = f;
    return f;
  }

  Future<Directory?> _openDir() async {
    try {
      final Directory base = await getApplicationSupportDirectory();
      final Directory dir = Directory('${base.path}/$_folder');
      if (!await dir.exists()) await dir.create(recursive: true);
      if (!_pruned) {
        _pruned = true;
        unawaited(_prune(dir));
      }
      return dir;
    } catch (_) {
      return null;
    }
  }

  String _keyFor(String url) => sha1.convert(utf8.encode(url)).toString();

  /// The stored file for [url], or null when it was never fetched.
  Future<File?> existing(String url) async {
    if (url.isEmpty) return null;
    final Directory? dir = await _dirOnce();
    if (dir == null) return null;
    final File file = File('${dir.path}/${_keyFor(url)}$_suffix');
    try {
      if (await file.exists() && await file.length() > 0) return file;
    } catch (_) {
      // Unreadable file — treat it as a miss.
    }
    return null;
  }

  /// Disk first, network second. Null means "nothing to show" (offline,
  /// deleted server-side, dead URL) and the caller paints its fallback.
  Future<File?> resolve(String url) async {
    final File? cached = await existing(url);
    if (cached != null) {
      _failedAt.remove(url);
      return cached;
    }
    if (_recentlyFailed(url)) return null;
    return fetch(url);
  }

  bool _recentlyFailed(String url) {
    final int? at = _failedAt[url];
    if (at == null) return false;
    final int age = DateTime.now().millisecondsSinceEpoch - at;
    if (age < _retryAfter.inMilliseconds) return true;
    _failedAt.remove(url);
    return false;
  }

  /// Download [url] once (shared with every widget asking for it) and
  /// keep it on disk.
  Future<File?> fetch(String url) {
    if (url.isEmpty) return Future<File?>.value();
    final Future<File?>? running = _pending[url];
    if (running != null) return running;
    final Future<File?> f = _download(url).then((File? file) {
      if (file == null) {
        _failedAt[url] = DateTime.now().millisecondsSinceEpoch;
        // Only ever a handful of dead links in a run; never grow forever.
        if (_failedAt.length > 200) _failedAt.clear();
      } else {
        _failedAt.remove(url);
      }
      return file;
    }).whenComplete(() => _pending.remove(url));
    _pending[url] = f;
    return f;
  }

  Future<File?> _download(String url) async {
    await _acquireSlot();
    try {
      final http.Response resp = await _client
          .get(
            Uri.parse(url),
            headers: const <String, String>{'User-Agent': 'AniBee/0.2.62'},
          )
          .timeout(const Duration(seconds: 10));
      if (resp.statusCode != 200 || resp.bodyBytes.isEmpty) return null;
      final Directory? dir = await _dirOnce();
      if (dir == null) return null;
      final File file = File('${dir.path}/${_keyFor(url)}$_suffix');
      // Write to a temp name first: a widget can be handed the path the
      // moment this completes, and a half-written file would decode as
      // a broken image.
      final File tmp = File('${file.path}.tmp');
      await tmp.writeAsBytes(resp.bodyBytes, flush: false);
      await tmp.rename(file.path);
      return file;
    } catch (_) {
      return null;
    } finally {
      _activeDownloads--;
    }
  }

  /// Quietly pull [urls] in ahead of the user (Home's first row, the
  /// next episode's still) so the screen they open next paints from
  /// disk. Best-effort, never awaited by the UI.
  Future<void> prefetch(Iterable<String?> urls) async {
    for (final String? url in urls) {
      if (url == null || url.isEmpty) continue;
      unawaited(resolve(url));
    }
  }

  Future<void> _prune(Directory dir) async {
    try {
      final List<File> files = <File>[];
      await for (final FileSystemEntity entity in dir.list()) {
        if (entity is File && entity.path.endsWith(_suffix)) {
          files.add(entity);
        } else if (entity is File && entity.path.endsWith('.tmp')) {
          // Leftover from a write that was interrupted by a kill.
          try {
            await entity.delete();
          } catch (_) {}
        }
      }
      final DateTime now = DateTime.now();
      final Duration maxAge = const Duration(days: _maxAgeDays);
      final List<({File file, DateTime at})> stamped =
          <({File file, DateTime at})>[];
      for (final File file in files) {
        try {
          final DateTime at = (await file.stat()).modified;
          if (now.difference(at) > maxAge) {
            await file.delete();
            continue;
          }
          stamped.add((file: file, at: at));
        } catch (_) {}
      }
      if (stamped.length <= _maxFiles) return;
      stamped.sort(
        (({File file, DateTime at}) a, ({File file, DateTime at}) b) =>
            a.at.compareTo(b.at),
      );
      final int excess = stamped.length - _maxFiles;
      for (int i = 0; i < excess; i++) {
        try {
          await stamped[i].file.delete();
        } catch (_) {}
      }
    } catch (_) {
      // A cache that cannot clean itself is still a working cache.
    }
  }
}
