import 'package:flutter/services.dart';

/// AirPlay hand-off for the iOS player (0.2.35).
///
/// The app's player is mpv (media_kit), and mpv has no AirPlay route:
/// it renders into a Flutter texture, so iOS has nothing to send to a
/// TV. This bridge talks to a small native plugin
/// (`packages/anibee_airplay`) that:
///
///  1. shows the system AirPlay route picker (`AVRoutePickerView`) —
///     the same list every iOS app shows, so ANY AirPlay / AirPlay 2
///     receiver appears, on any network;
///  2. when a route is active, plays the resolved stream URL in an
///     `AVPlayer` with `allowsExternalPlayback = true`. That is the
///     only path iOS will hand to a TV, and it works for any server
///     that returns an HLS / MP4 URL (every resolver in the app does);
///  3. selects the stream's English subtitle rendition before the
///     hand-off, so the captions ride along to the TV when the stream
///     carries them (HLS subtitle renditions).
///
/// Everything degrades quietly: on a build without the native plugin
/// every call returns false / no-ops, and the player simply does not
/// show the AirPlay button.
class AirPlayService {
  AirPlayService({MethodChannel? channel})
    : _channel = channel ?? const MethodChannel('anibee/airplay') {
    // 0.2.45: the native player is a full-screen AVPlayerViewController,
    // so it can be closed by its own Done button or a swipe. The native
    // side reports that once, here, and the in-app player resumes.
    _channel.setMethodCallHandler((MethodCall call) async {
      if (call.method == 'closed') onClosed?.call();
    });
  }

  final MethodChannel _channel;
  bool _supported = true;

  /// Fired when the native TV player goes away (0.2.45).
  void Function()? onClosed;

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

  /// Opens the system route picker. Returns false when AirPlay is not
  /// available on this build/device.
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
  /// and, the moment the user picks a TV/ AirPlay receiver from Control
  /// Center's Now Playing card (or the route picker), it starts that
  /// stream on the receiver automatically — no in-app button needed.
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

  /// Hand [url] to the active AirPlay route. [headers] are the
  /// Referer / Origin / UA the stream needs; [language] is the caption
  /// language to select when the stream embeds one.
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
