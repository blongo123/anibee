import 'dart:async';

import 'package:flutter/services.dart';

/// AirPlay hand-off for the iOS player (0.2.35, reworked 0.2.50).
///
/// The app's player is mpv (media_kit), and mpv has no AirPlay route:
/// it renders into a Flutter texture, so iOS has nothing to send to a
/// TV. This bridge talks to a small native plugin
/// (`packages/anibee_airplay`) that:
///
///  1. keeps the stream that is playing RIGHT NOW registered
///     ([prepare]) — no UI, nothing visible;
///  2. watches the system audio route: the moment a TV/AirPlay
///     receiver is selected (Control Center's Now Playing card, the
///     system route picker, or the AirPlay button in the app) it
///     starts that stream in an `AVPlayer` with
///     `allowsExternalPlayback` on, bound to a hidden 2x2 layer, so
///     the picture, the sound and the caption tracks go to the TV
///     while the app keeps its own screen. That is the 0.2.50 fix:
///     0.2.45 presented a SECOND full-screen player, which looked
///     like "a different anime screen" and played nothing when the
///     stream could not be handed over;
///  3. reports `started` / `failed` / `closed` so the in-app player
///     pauses while the TV plays and resumes where it left off when
///     the TV stops.
///
/// Everything degrades quietly: on a build without the native plugin
/// every call returns false / no-ops.
class AirPlayService {
  AirPlayService() {
    _installHandler();
  }

  static const MethodChannel _channel = MethodChannel('anibee/airplay');

  static bool _handlerInstalled = false;

  /// One shared set of events, because the page that registered the
  /// stream is not always the page that is on screen when a TV is
  /// picked (the watch page sits under the full player, for example).
  static final StreamController<void> _startedCtl =
      StreamController<void>.broadcast();
  static final StreamController<String> _failedCtl =
      StreamController<String>.broadcast();
  static final StreamController<void> _closedCtl =
      StreamController<void>.broadcast();

  static Stream<void> get started => _startedCtl.stream;
  static Stream<String> get failed => _failedCtl.stream;
  static Stream<void> get closed => _closedCtl.stream;

  static void _installHandler() {
    if (_handlerInstalled) return;
    _handlerInstalled = true;
    _channel.setMethodCallHandler((MethodCall call) async {
      switch (call.method) {
        case 'started':
          _startedCtl.add(null);
        case 'failed':
          final Object? args = call.arguments;
          final String message = args is Map && args['message'] is String
              ? args['message'] as String
              : 'AirPlay could not play this episode.';
          _failedCtl.add(message);
        case 'closed':
          _closedCtl.add(null);
      }
      return null;
    });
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
  /// so ANY AirPlay / AirPlay 2 receiver appears. Picking one triggers
  /// the hand-off automatically (see [prepare]).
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

  /// 0.2.49 — register the stream that is playing RIGHT NOW as the one
  /// to hand to a TV. Nothing visible happens; the native side keeps it
  /// and, the moment the user picks a TV/AirPlay receiver, it starts
  /// that stream on the receiver automatically.
  Future<void> prepare({
    required String url,
    Map<String, String> headers = const <String, String>{},
    String? language,
  }) async {
    try {
      await _channel.invokeMethod<void>('prepare', <String, Object?>{
        'url': url,
        'headers': headers,
        if (language != null && language.isNotEmpty) 'language': language,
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
  }) async {
    try {
      final bool? ok = await _channel.invokeMethod<bool>('play', <String, Object?>{
        'url': url,
        'headers': headers,
        if (language != null && language.isNotEmpty) 'language': language,
      });
      return ok ?? false;
    } on MissingPluginException {
      _supported = false;
      return false;
    } on PlatformException {
      return false;
    }
  }

  /// Stop the remote player (the caller resumes its own player).
  Future<void> stop() async {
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
}
