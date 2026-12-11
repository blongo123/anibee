import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:http/http.dart' as http;

import 'cast_relay.dart';

/// AirPlay hand-off for the iOS player (0.2.35, reworked 0.2.50, 0.2.53).
///
/// The app's player is mpv (media_kit), and mpv has no AirPlay route:
/// it renders into a Flutter texture, so iOS has nothing to send to a
/// TV. This service talks to a small native plugin
/// (`packages/anibee_airplay`) that:
///
///  1. keeps the stream that is playing RIGHT NOW registered
///     ([prepare]) — no UI, nothing visible;
///  2. hands that stream to an `AVPlayer` with `allowsExternalPlayback`
///     on, so the picture, the sound and the caption tracks go to the
///     TV while the app keeps its own screen. The native side gives
///     that player to the AirPlay route picker, because a picker
///     without a player only moves the AUDIO route — the TV then
///     shows its music-note screen while the video keeps playing on
///     the phone, which is the 0.2.52 bug this fixes;
///  3. reports `started` / `failed` / `closed` so the in-app player
///     pauses only once the TV really has the picture, and resumes
///     where it left off when the TV stops.
///
/// 0.2.65 — CAPTIONS ON THE TV. mpv draws subtitles into a Flutter
/// overlay, and an overlay on the phone can never appear on the TV, so
/// every episode handed over played without captions even though the
/// phone was showing them. The relay now publishes the caption track
/// the phone is showing as a WebVTT subtitle rendition inside the HLS
/// master playlist it serves, and the television renders the captions
/// itself. Pass the active track's [subtitleUrl] to [prepare] / [play];
/// a stream with captions off simply gets none.
///
/// 0.2.64 — THE END-OF-EPISODE BUG. While the TV had the picture this
/// app's own player (mpv) sat paused at the hand-off point, so it never
/// reached the end of the episode: nothing advanced, the TV's session
/// ended, and the phone restarted the same episode with its sound still
/// going out over AirPlay — the TV's music-note screen next to a picture
/// on the phone. The native side now reports `finished` when the TV
/// reaches the end (this service forwards it), hands the next episode to
/// the SAME player so the route is never dropped, and reports the TV's
/// last position on `closed` so playback resumes where it really was.
///
/// 0.2.56 — THE 127.0.0.1 MISTAKE. 0.2.53 pointed the TV player at a
/// LOOPBACK relay (`http://127.0.0.1:<port>/...`) so AVFoundation would
/// not have to send the CDN's `Referer` / `User-Agent` itself. That can
/// never work: in AirPlay external playback the RECEIVER loads the URL,
/// not the phone, and `127.0.0.1` on a TV is the TV itself. The receiver
/// failed to open the stream, iOS fell back to the phone's audio route,
/// and the TV showed its music-note screen while the picture stayed on
/// the phone — the exact report this release fixes.
///
/// The relay now binds on the PHONE'S LAN ADDRESS (the same relay the
/// Cast path has always used) and the TV is given
/// `http://<phone-lan-ip>:<port>/...`, which a receiver on the same
/// Wi-Fi can fetch. The relay adds the CDN headers on every upstream
/// request, so the receiver never has to.
///
/// Everything degrades quietly: on a build without the native plugin
/// every call returns false / no-ops.
/// 0.2.10 — the audio the phone is playing, in the shape the TV needs.
///
/// A hand-off used to carry the caption language only, so the television
/// chose its own audio track and a dub played in Japanese. [trackLanguage]
/// and [trackTitle] are the app player's current audio track; when it
/// names no language, the Sub/Dub choice decides (`en` for a dub,
/// `ja` for a sub). Pure — unit-tested.
({String language, String label}) airPlayAudioForTv({
  required String? trackLanguage,
  required String? trackTitle,
  required String subDub,
}) {
  final String label = (trackTitle ?? '').trim();
  String language = audioLanguageCode(trackLanguage ?? '');
  if (language.isEmpty) language = _audioCodeInLabel(label);
  if (language.isEmpty) language = subDub == 'Dub' ? 'en' : 'ja';
  return (language: language, label: label);
}

/// The language a track title names, e.g. `English 5.1` → `en`. Empty
/// when no word in [label] is a language. Pure — unit-tested.
String _audioCodeInLabel(String label) {
  final String whole = audioLanguageCode(label);
  if (whole.isNotEmpty) return whole;
  for (final String word in label.toLowerCase().split(RegExp('[^a-z]+'))) {
    if (word.isEmpty) continue;
    final String code = audioLanguageCode(word);
    if (code.length == 2) return code;
  }
  return '';
}

class AirPlayService {
  AirPlayService() {
    _installHandler();
  }

  static const MethodChannel _channel = MethodChannel('anibee/airplay');

  /// One relay for the whole app: the watch page and the full player
  /// both register streams through it, and a second source simply
  /// replaces the first. Loopback only — nothing is exposed to the
  /// network, and AVFoundation needs no Referer of its own.
  static final CastRelay _relay = CastRelay(prefetch: false);

  static bool _handlerInstalled = false;

  /// One shared set of events, because the page that registered the
  /// stream is not always the page that is on screen when a TV is
  /// picked (the watch page sits under the full player, for example).
  static final StreamController<void> _startedCtl =
      StreamController<void>.broadcast();

  /// The hand-off has begun but the TV does not own the picture yet.
  /// The app pauses its own player on this so the phone never keeps
  /// sending audio to the TV while the picture is still local.
  static final StreamController<void> _startingCtl =
      StreamController<void>.broadcast();
  static final StreamController<String> _failedCtl =
      StreamController<String>.broadcast();
  static final StreamController<int> _closedCtl =
      StreamController<int>.broadcast();

  /// 0.2.64: the episode reached its end ON THE TV. Carries the TV's
  /// position in milliseconds, so the app can record the finish and move
  /// on to the next episode instead of letting its own player — paused
  /// at the hand-off point — replay this one.
  static final StreamController<int> _finishedCtl =
      StreamController<int>.broadcast();

  static Stream<void> get starting => _startingCtl.stream;
  static Stream<void> get started => _startedCtl.stream;
  static Stream<String> get failed => _failedCtl.stream;
  static Stream<int> get finished => _finishedCtl.stream;

  /// The TV stopped (route lost, receiver asleep, AirPlay turned off).
  /// Carries the TV's last position in milliseconds.
  static Stream<int> get closed => _closedCtl.stream;

  /// 0.2.9 — THE TV BELONGS TO THE APP, NOT TO ONE SCREEN.
  ///
  /// The full player and the watch page used to stop the hand-off in
  /// their `dispose`, so leaving either screen ended the TV: the user
  /// could not use the rest of the app while an episode played. The
  /// session now survives screen changes, and these notifiers carry its
  /// state, so a screen opened later knows the TV has the picture — and
  /// pauses its own player instead of playing the episode twice.
  static final ValueNotifier<bool> onTv = ValueNotifier<bool>(false);

  /// The TV's own name, e.g. "[LG] webOS TV UM6900PUA", or null.
  static final ValueNotifier<String?> tvName = ValueNotifier<String?>(null);

  static void _installHandler() {
    if (_handlerInstalled) return;
    _handlerInstalled = true;
    _channel.setMethodCallHandler((MethodCall call) async {
      switch (call.method) {
        case 'starting':
          _startingCtl.add(null);
        case 'started':
          _startedCtl.add(null);
          onTv.value = true;
          unawaited(_readTvName());
        case 'failed':
          final Object? args = call.arguments;
          final String message = args is Map && args['message'] is String
              ? args['message'] as String
              : 'AirPlay could not play this episode.';
          _failedCtl.add(message);
          _forgetTv();
        case 'finished':
          _finishedCtl.add(_positionMs(call.arguments));
        case 'closed':
          _closedCtl.add(_positionMs(call.arguments));
          _forgetTv();
      }
      return null;
    });
  }

  /// The position the native side attached to an event (0 when absent).
  static int _positionMs(Object? args) {
    if (args is Map && args['positionMs'] is num) {
      return (args['positionMs'] as num).toInt();
    }
    return 0;
  }

  /// 0.2.9: the TV stopped — no screen is playing to it any more.
  static void _forgetTv() {
    onTv.value = false;
    tvName.value = null;
  }

  /// Ask the native side for the TV's name and keep it for the UI.
  static Future<void> _readTvName() async {
    try {
      final String? name = await _channel.invokeMethod<String>('routeName');
      if (name != null && name.trim().isNotEmpty) tvName.value = name;
    } catch (_) {
      // The name is a nicety; the session works without it.
    }
  }

  bool _supported = true;

  /// True when iOS has moved the PICTURE to the receiver, not just the
  /// audio route — the check that tells the two AirPlay modes apart.
  Future<bool> isExternalPlaybackActive() async {
    try {
      return await _channel.invokeMethod<bool>('isExternalPlaybackActive') ??
          false;
    } on MissingPluginException {
      _supported = false;
      return false;
    } on PlatformException {
      return false;
    }
  }

  /// False once a call proved the native side is missing.
  bool get isSupported => _supported;

  /// Opens the system route picker — the same list every iOS app shows,
  /// so ANY AirPlay / AirPlay 2 receiver appears. The picker is bound to
  /// the video player, so picking a TV sends the picture, not just the
  /// sound; the hand-off then starts automatically.
  Future<bool> showPicker() async {
    try {
      final bool? shown = await _channel.invokeMethod<bool>('showPicker');
      _supported = shown ?? false;
      return _supported;
    } on MissingPluginException {
      _supported = false;
      return false;
    } on PlatformException {
      return false;
    }
  }

  /// 0.2.65 — the name of the TV the phone is playing to, or null when
  /// no AirPlay route is active (the system owns route discovery; this
  /// only reports the one that is connected).
  Future<String?> currentRouteName() async {
    try {
      return await _channel.invokeMethod<String>('routeName');
    } on MissingPluginException {
      _supported = false;
      return null;
    } on PlatformException {
      return null;
    }
  }

  /// 0.2.49 — register the stream that is playing RIGHT NOW as the one
  /// to hand to a TV. Nothing visible happens; the native side keeps it
  /// and, the moment the user picks a TV/AirPlay receiver, it starts
  /// that stream on the receiver automatically.
  Future<void> prepare({
    required String url,
    Map<String, String> headers = const <String, String>{},
    String? language,
    int positionMs = 0,
    String? subtitleUrl,
    String subtitleLabel = 'English',
    int durationMs = 0,
    int subtitleDelayMs = 0,
    String? audioLanguage,
    String audioLabel = '',
  }) async {
    await _registerSubtitles(
      subtitleUrl: subtitleUrl,
      subtitleLabel: subtitleLabel,
      language: language,
      headers: headers,
      durationMs: durationMs,
      subtitleDelayMs: subtitleDelayMs,
    );
    // 0.2.10: a dual-audio stream must offer the phone's audio (the dub)
    // to the TV as its default, not the source's own default.
    _relay.setAudioLanguage(audioLanguage);
    final ({String url, Map<String, String> headers}) target =
        await _videoTarget(url, headers);
    try {
      await _channel.invokeMethod<void>('prepare', <String, Object?>{
        'url': target.url,
        'headers': target.headers,
        if (language != null && language.isNotEmpty) 'language': language,
        if (positionMs > 0) 'positionMs': positionMs,
        if (audioLanguage != null && audioLanguage.isNotEmpty)
          'audioLanguage': audioLanguage,
        if (audioLabel.isNotEmpty) 'audioLabel': audioLabel,
      });
    } on MissingPluginException {
      _supported = false;
    } on PlatformException {
      // AirPlay stays unavailable; playback is unaffected.
    }
  }

  /// Start the registered stream on the current AirPlay route. Returns
  /// false when there is no active TV route to hand it to.
  Future<bool> play({
    required String url,
    Map<String, String> headers = const <String, String>{},
    String? language,
    int positionMs = 0,
    String? subtitleUrl,
    String subtitleLabel = 'English',
    int durationMs = 0,
    int subtitleDelayMs = 0,
    String? audioLanguage,
    String audioLabel = '',
  }) async {
    await _registerSubtitles(
      subtitleUrl: subtitleUrl,
      subtitleLabel: subtitleLabel,
      language: language,
      headers: headers,
      durationMs: durationMs,
      subtitleDelayMs: subtitleDelayMs,
    );
    _relay.setAudioLanguage(audioLanguage);
    final ({String url, Map<String, String> headers}) target =
        await _videoTarget(url, headers);
    try {
      final bool? ok =
          await _channel.invokeMethod<bool>('play', <String, Object?>{
        'url': target.url,
        'headers': target.headers,
        if (language != null && language.isNotEmpty) 'language': language,
        if (positionMs > 0) 'positionMs': positionMs,
        if (audioLanguage != null && audioLanguage.isNotEmpty)
          'audioLanguage': audioLanguage,
        if (audioLabel.isNotEmpty) 'audioLabel': audioLabel,
      });
      return ok ?? false;
    } on MissingPluginException {
      _supported = false;
      return false;
    } on PlatformException {
      return false;
    }
  }

  /// 0.2.8 — keep the hand-off player on the second the phone is on.
  ///
  /// A TV can be picked from the Lock Screen / Control Center "Now
  /// Playing" card, and that hand-off uses the position stored by
  /// [prepare] (the start of the episode) because nothing on the phone
  /// has told it otherwise. The episode then restarted on the TV. This
  /// keeps it in step; the native side seeks its still-paused player.
  /// Throttled (5 s, 1 s of movement) and silent on failure.
  static int _lastSyncMs = 0;
  static DateTime _lastSyncAt = DateTime.fromMillisecondsSinceEpoch(0);

  Future<void> syncPosition(int positionMs) async {
    if (positionMs <= 0) return;
    final DateTime now = DateTime.now();
    if (now.difference(_lastSyncAt).inSeconds < 5) return;
    if ((positionMs - _lastSyncMs).abs() < 1000) return;
    _lastSyncAt = now;
    _lastSyncMs = positionMs;
    try {
      await _channel.invokeMethod<void>('position', <String, Object?>{
        'positionMs': positionMs,
      });
    } on MissingPluginException {
      _supported = false;
    } on PlatformException {
      // Best-effort: a missed tick is fixed by the next one.
    }
  }

  /// Stop the remote player (the caller resumes its own player). The
  /// relay stays warm: the page underneath may hand its stream over
  /// next, and a fresh [prepare] re-points it at the new source.
  Future<void> stop() async {
    _forgetTv();
    try {
      await _channel.invokeMethod<void>('stop');
    } on MissingPluginException {
      _supported = false;
    } on PlatformException {
      // Nothing to stop.
    }
  }

  /// True while the current audio route is an AirPlay receiver.
  Future<bool> isActive() async {
    try {
      return await _channel.invokeMethod<bool>('isActive') ?? false;
    } on MissingPluginException {
      _supported = false;
      return false;
    } on PlatformException {
      return false;
    }
  }

  /// 0.2.65 — fetch the caption track the phone is showing and hand it
  /// to the relay, so the TV gets the same captions. Best-effort in every
  /// direction: no URL, a failed fetch or a format WebVTT cannot express
  /// all mean "no captions on the TV", never a failed hand-off.
  Future<void> _registerSubtitles({
    required String? subtitleUrl,
    required String subtitleLabel,
    required String? language,
    required Map<String, String> headers,
    required int durationMs,
    int subtitleDelayMs = 0,
  }) async {
    if (subtitleUrl == null || subtitleUrl.isEmpty) {
      _relay.setSubtitles(const <RelaySubtitle>[]);
      return;
    }
    try {
      final String? body = await _subtitleBody(subtitleUrl, headers);
      if (body == null) {
        _relay.setSubtitles(const <RelaySubtitle>[]);
        return;
      }
      final String? vtt = castRelayToWebVtt(body);
      if (vtt == null) {
        _relay.setSubtitles(const <RelaySubtitle>[]);
        return;
      }
      final String code = (language ?? 'en').split('-').first.toLowerCase();
      _relay.setSubtitles(
        <RelaySubtitle>[
          RelaySubtitle(
            label: subtitleLabel.trim().isEmpty ? 'English' : subtitleLabel,
            language: code.isEmpty ? 'en' : code,
            webVtt: vtt,
          ),
        ],
        durationSeconds: durationMs > 0 ? durationMs ~/ 1000 : 1440,
        // 0.2.67: the same Delay the phone's captions use, so a laptop
        // and a TV title land on the same word.
        delayMs: subtitleDelayMs,
      );
    } catch (_) {
      _relay.setSubtitles(const <RelaySubtitle>[]);
    }
  }

  /// The caption file's text: fetched from the CDN, or read from the
  /// phone's own storage for an offline download (`file://`). Null when
  /// it cannot be read. Best-effort — captions never fail a hand-off.
  static Future<String?> _subtitleBody(
    String url,
    Map<String, String> headers,
  ) async {
    try {
      if (url.startsWith('file://')) {
        final File file = File(Uri.parse(url).toFilePath());
        if (!await file.exists()) return null;
        return await file.readAsString();
      }
      final http.Response response = await http
          .get(Uri.parse(url), headers: headers)
          .timeout(const Duration(seconds: 8));
      if (response.statusCode != 200) return null;
      return utf8.decode(response.bodyBytes, allowMalformed: true);
    } catch (_) {
      return null;
    }
  }

  /// 0.2.66 — one short line explaining the last hand-off failure, from
  /// what the relay itself saw. "The TV never reached this phone" and
  /// "the source refused the phone" look identical on screen otherwise,
  /// and they need opposite fixes. Null when there is nothing to add.
  String? lastHandOffNote() {
    final CastRelayDiagnostics diag = _relay.snapshot();
    if (!diag.running) return 'The stream relay did not start.';
    final int? status = diag.lastUpstreamStatus;
    if (status != null && status != 200) {
      return 'The source refused this phone (HTTP $status).';
    }
    if (diag.requestCount == 0) {
      return 'Your TV never asked this phone for the video — check that both are on the same Wi-Fi.';
    }
    return null;
  }

  /// The URL the TV player should load.
  ///
  /// HLS goes through the loopback relay, because AVFoundation cannot
  /// send the headers these CDNs require (403 without them) and mpv is
  /// the only player that has them. Anything else — a plain file, a
  /// direct link — is handed over untouched with its own headers.
  Future<({String url, Map<String, String> headers})> _videoTarget(
    String url,
    Map<String, String> headers,
  ) async {
    if (!_isPlaylist(url)) {
      return (url: url, headers: headers);
    }
    try {
      final String? relayed = await _relay.start(
        sourceUrl: url,
        referer: headers['Referer'] ?? headers['referer'] ?? kCastRelayReferer,
        extraHeaders: headers,
      );
      if (relayed != null) {
        return (url: relayed, headers: const <String, String>{});
      }
    } catch (_) {
      // The relay could not start: fall back to the CDN URL with its
      // headers, exactly like 0.2.52 did.
    }
    return (url: url, headers: headers);
  }

  static bool _isPlaylist(String url) {
    final Uri? uri = Uri.tryParse(url);
    if (uri == null) return false;
    final String path = uri.path.toLowerCase();
    return path.endsWith('.m3u8') || path.endsWith('/playlist');
  }
}
