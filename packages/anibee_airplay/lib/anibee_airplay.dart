/// AniBee AirPlay bridge (iOS only).
///
/// The native side lives in `ios/Classes/AnibeeAirplayPlugin.swift` and
/// is reached by the app through the `anibee/airplay` method channel —
/// see `lib/services/airplay_service.dart` in the app. This file only
/// exists so the package is a normal Flutter plugin.
class AnibeeAirplay {
  const AnibeeAirplay._();
}
