import 'package:flutter/services.dart';

/// Tactile feedback (0.2.63).
///
/// This is the one thing YouTube Plus (YTLite) does that people notice
/// immediately and that AniBee had nowhere: the phone answering your
/// finger. A light tap when a destination changes, a firmer knock when
/// the picture moves (seek, skip, snap to 2x), and a single heavier buzz
/// when something failed.
///
/// Everything goes through [enabled], which mirrors the "Haptic
/// feedback" switch in Settings → Player settings (default ON), and
/// through a small time gate: a swipe fires dozens of updates and a
/// phone that buzzes on every frame is worse than a silent one.
class Haptics {
  Haptics._();

  /// Set from [SettingsStore.load] and [SettingsStore.setHaptics].
  static bool enabled = true;

  /// When the last buzz happened, for the time gates below.
  static DateTime _lastAt = DateTime.fromMillisecondsSinceEpoch(0);

  static bool _allow(int minGapMs) {
    if (!enabled) return false;
    final DateTime now = DateTime.now();
    if (now.difference(_lastAt).inMilliseconds < minGapMs) return false;
    _lastAt = now;
    return true;
  }

  // Every call is fire-and-forget, stated explicitly with .ignore() so
  // the analyzer cannot read them as dropped futures (the CI build
  // treats an analyzer note as a failure).

  /// A destination or an option changed (nav pill, pickers).
  static void select() {
    if (!_allow(40)) return;
    HapticFeedback.selectionClick().ignore();
  }

  /// A tap that opens something (a poster, a row, an episode).
  static void tap() {
    if (!_allow(40)) return;
    HapticFeedback.lightImpact().ignore();
  }

  /// The picture is about to move — hold-to-2x engaged, speed changed.
  static void impact() {
    if (!_allow(60)) return;
    HapticFeedback.mediumImpact().ignore();
  }

  /// A seek landed: a double-tap skip or a finished swipe.
  static void seek() {
    if (!_allow(60)) return;
    HapticFeedback.mediumImpact().ignore();
  }

  /// Something went wrong (stream died, server refused).
  static void error() {
    if (!_allow(200)) return;
    HapticFeedback.heavyImpact().ignore();
  }
}
