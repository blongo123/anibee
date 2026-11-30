import AVFoundation
import AVKit
import Flutter
import UIKit

/// AirPlay for the mpv player (0.2.50, corrected 0.2.53).
///
/// mpv renders into a Flutter texture, which iOS cannot hand to a TV, so
/// without this plugin a TV can only be given the app's AUDIO — the
/// receiver shows its music-note screen and the picture keeps playing on
/// the phone. That is exactly the 0.2.52 report.
///
/// 0.2.53 has three deliberate differences from 0.2.52, each of which is
/// a way for "sound on the TV, picture on the phone" to happen:
///
/// 1. THE PICKER IS A VIDEO PICKER. On iOS `AVRoutePickerView` has no
///    `player` property (it is macOS-only) — that line does not even
///    compile here. The picker is built with `prioritizesVideoDevices`
///    and the hand-off itself is `AVPlayer.allowsExternalPlayback`:
///    once the receiver is the audio route, iOS moves the picture to it.
/// 2. THE STREAM IS A LAN URL. Flutter registers the stream through a
///    relay on the phone's Wi-Fi address (see
///    `lib/services/airplay_service.dart`), so the RECEIVER — which is
///    the device that actually loads the URL — can reach it, and the
///    relay adds the CDN's Referer / User-Agent on every upstream
///    fetch. A loopback URL (0.2.53) could never work: 127.0.0.1 on a
///    TV is the TV itself, so the receiver failed, iOS fell back to the
///    app's audio route, and the phone kept the picture.
/// 3. THE APP'S PLAYER PAUSES ONLY WHEN THE PICTURE IS ACTUALLY ON THE
///    TV. The hand-off is driven by `isExternalPlaybackActive`; the
///    remote player stays muted until then (no doubled audio), and a TV
///    that only takes the sound is reported instead of being hidden.
public class AnibeeAirplayPlugin: NSObject, FlutterPlugin {
  private var channel: FlutterMethodChannel?

  private var preparedURL: URL?
  private var preparedHeaders: [String: String] = [:]
  private var preparedLanguage: String?
  private var preparedPositionMs: Int = 0

  private var videoPlayer: AVPlayer?
  private var surface: UIView?
  private var playerLayer: AVPlayerLayer?
  private var statusObservation: NSKeyValueObservation?
  private var externalObservation: NSKeyValueObservation?
  private var routeObserver: NSObjectProtocol?
  private var handOffTimeout: DispatchWorkItem?
  private var startedOnTV = false
  private weak var pickerContainer: UIViewController?

  public static func register(with registrar: FlutterPluginRegistrar) {
    let channel = FlutterMethodChannel(
      name: "anibee/airplay",
      binaryMessenger: registrar.messenger()
    )
    let instance = AnibeeAirplayPlugin()
    instance.channel = channel
    registrar.addMethodCallDelegate(instance, channel: channel)
    instance.observeRoutes()
  }

  deinit {
    if let observer = routeObserver {
      NotificationCenter.default.removeObserver(observer)
    }
    statusObservation?.invalidate()
    externalObservation?.invalidate()
    handOffTimeout?.cancel()
  }

  public func handle(_ call: FlutterMethodCall, result: @escaping FlutterResult) {
    switch call.method {
    case "play":
      play(call: call, result: result)
    case "prepare":
      prepare(call: call, result: result)
    case "stop":
      teardown(notify: true)
      result(nil)
    case "isActive":
      result(isAirPlayRouteActive())
    case "isExternalPlaybackActive":
      result(videoPlayer?.isExternalPlaybackActive ?? false)
    case "showPicker":
      showPicker(result: result)
    default:
      result(FlutterMethodNotImplemented)
    }
  }

  // MARK: - Registration

  /// Watch the audio route: picking a TV is the ONLY signal iOS gives an
  /// app, so that is what starts the hand-off (Control Center included).
  private func observeRoutes() {
    if routeObserver != nil { return }
    routeObserver = NotificationCenter.default.addObserver(
      forName: AVAudioSession.routeChangeNotification,
      object: nil,
      queue: .main
    ) { [weak self] _ in
      self?.routeChanged()
    }
  }

  private func routeChanged() {
    if isAirPlayRouteActive() {
      startHandOff()
    } else if videoPlayer != nil {
      // The TV route went away (or the user switched back to the
      // phone): drop the remote player and let the app resume.
      teardown(notify: true)
    }
  }

  /// Remember what is playing, without showing anything.
  private func prepare(
    call: FlutterMethodCall,
    result: @escaping FlutterResult
  ) {
    guard
      let args = call.arguments as? [String: Any],
      let urlString = args["url"] as? String,
      let url = URL(string: urlString)
    else {
      result(nil)
      return
    }
    store(
      url: url,
      headers: args["headers"] as? [String: String] ?? [:],
      language: args["language"] as? String,
      positionMs: args["positionMs"] as? Int ?? 0
    )
    // A playback session that allows AirPlay, so the system route
    // picker actually offers TVs while the episode is playing.
    configureAudioSession()
    // A TV is already selected (Control Center, the in-app picker, or
    // the next episode): hand the new stream over right away.
    if isAirPlayRouteActive() {
      startHandOff()
    }
    result(nil)
  }

  private func play(call: FlutterMethodCall, result: @escaping FlutterResult) {
    guard
      let args = call.arguments as? [String: Any],
      let urlString = args["url"] as? String,
      let url = URL(string: urlString)
    else {
      result(false)
      return
    }
    store(
      url: url,
      headers: args["headers"] as? [String: String] ?? [:],
      language: args["language"] as? String,
      positionMs: args["positionMs"] as? Int ?? 0
    )
    // No TV route: nothing to hand over. The app shows its route
    // picker instead, and the hand-off starts the moment one is picked.
    guard isAirPlayRouteActive() else {
      result(false)
      return
    }
    startHandOff()
    result(true)
  }

  private func store(
    url: URL,
    headers: [String: String],
    language: String?,
    positionMs: Int
  ) {
    if let current = videoPlayer,
       let asset = current.currentItem?.asset as? AVURLAsset,
       asset.url != url {
      // A different episode: the TV follows it from the start of the
      // new stream, so the old remote player goes away first.
      teardown(notify: true)
    }
    preparedURL = url
    preparedHeaders = headers
    preparedLanguage = language
    preparedPositionMs = max(0, positionMs)
  }

  // MARK: - Hand-off

  private func startHandOff() {
    guard let player = ensureVideoPlayer() else { return }
    configureAudioSession()
    // 0.2.56: tell Flutter the picture is about to move BEFORE the TV
    // has it. The app pauses its own (mpv) player on this signal, so the
    // phone stops streaming its audio to the TV while the picture is
    // still local — the "sound on the TV, picture on the phone" state
    // the user kept hitting. If the hand-off fails, the app resumes.
    channel?.invokeMethod("starting", arguments: nil)
    player.play()
    if !player.isExternalPlaybackActive {
      armHandOffTimeout()
    }
  }

  /// Create the player that owns the stream (once per episode), with a
  /// video layer iOS can route. Silent until the TV takes the picture.
  private func ensureVideoPlayer() -> AVPlayer? {
    if let existing = videoPlayer {
      return existing
    }
    guard
      let url = preparedURL,
      let host = hostView()
    else {
      return nil
    }

    var options: [String: Any] = [:]
    if !preparedHeaders.isEmpty {
      options["AVURLAssetHTTPHeaderFieldsKey"] = preparedHeaders
      if let agent = preparedHeaders["User-Agent"] {
        options["AVURLAssetHTTPUserAgentKey"] = agent
      }
    }
    let asset = AVURLAsset(url: url, options: options)
    let item = AVPlayerItem(asset: asset)
    item.preferredForwardBufferDuration = 5

    let newPlayer = AVPlayer(playerItem: item)
    newPlayer.allowsExternalPlayback = true
    newPlayer.usesExternalPlaybackWhileExternalScreenIsActive = true
    newPlayer.preventsDisplaySleepDuringVideoPlayback = true
    // Never heard on top of the app's own audio: it unmutes itself the
    // moment the TV really has the picture.
    newPlayer.isMuted = true
    if preparedPositionMs > 0 {
      let time = CMTime(
        value: CMTimeValue(preparedPositionMs),
        timescale: 1000
      )
      newPlayer.seek(to: time, toleranceBefore: .zero, toleranceAfter: .zero)
    }

    // A video layer inside the app's own view. iOS needs one before it
    // will route the player; it sits behind Flutter and is invisible.
    let box = UIView(frame: host.bounds)
    box.isUserInteractionEnabled = false
    // Fully opaque but BEHIND the Flutter surface: iOS is happy to
    // route a player whose layer is really in the window, and a layer
    // that reads as "almost invisible" is one more reason a receiver
    // can refuse the picture.
    box.alpha = 1.0
    box.backgroundColor = .black
    box.autoresizingMask = [.flexibleWidth, .flexibleHeight]
    let layer = AVPlayerLayer(player: newPlayer)
    layer.frame = box.bounds
    layer.videoGravity = .resizeAspect
    box.layer.addSublayer(layer)
    host.insertSubview(box, at: 0)
    host.sendSubviewToBack(box)

    selectSubtitles(item: item, asset: asset, language: preparedLanguage)

    // A stream the system player cannot open must not leave the app
    // paused forever: report it and let the in-app player resume.
    statusObservation = item.observe(\.status, options: [.new]) {
      [weak self] observed, _ in
      guard observed.status == .failed else { return }
      let message = observed.error?.localizedDescription
        ?? "AirPlay could not play this episode."
      DispatchQueue.main.async {
        self?.fail(message)
      }
    }

    // The only signal that the TV has the PICTURE, not just the sound.
    externalObservation = newPlayer.observe(
      \.isExternalPlaybackActive,
      options: [.new]
    ) { [weak self] player, _ in
      DispatchQueue.main.async {
        self?.externalPlaybackChanged(player)
      }
    }

    videoPlayer = newPlayer
    surface = box
    playerLayer = layer
    startedOnTV = false
    return newPlayer
  }

  private func externalPlaybackChanged(_ player: AVPlayer) {
    guard player === videoPlayer else { return }
    if player.isExternalPlaybackActive {
      handOffTimeout?.cancel()
      handOffTimeout = nil
      player.isMuted = false
      player.play()
      if !startedOnTV {
        startedOnTV = true
        // The device list is no longer needed once the TV has it.
        pickerContainer?.dismiss(animated: true)
        pickerContainer = nil
        // Flutter pauses its own picture from here on.
        channel?.invokeMethod("started", arguments: nil)
      }
    } else if startedOnTV {
      // The TV let go of the picture: the app's own player takes over.
      teardown(notify: true)
    }
  }

  /// A TV route can take minutes to accept a session, but a picture that
  /// has not moved after this long is not coming — say so instead of
  /// leaving the app silent about it.
  private func armHandOffTimeout() {
    handOffTimeout?.cancel()
    let work = DispatchWorkItem { [weak self] in
      guard let strongSelf = self else { return }
      guard let player = strongSelf.videoPlayer else { return }
      guard !player.isExternalPlaybackActive else { return }
      guard strongSelf.isAirPlayRouteActive() else {
        strongSelf.teardown(notify: false)
        return
      }
      strongSelf.fail(
        "Your TV got only the sound. Tap the AirPlay button again and pick the TV there."
      )
    }
    handOffTimeout = work
    DispatchQueue.main.asyncAfter(deadline: .now() + 12, execute: work)
  }

  private func fail(_ message: String) {
    let wasStarted = startedOnTV
    teardown(notify: false)
    if wasStarted {
      channel?.invokeMethod("closed", arguments: nil)
    }
    channel?.invokeMethod("failed", arguments: ["message": message])
  }

  private func teardown(notify: Bool) {
    handOffTimeout?.cancel()
    handOffTimeout = nil
    statusObservation?.invalidate()
    statusObservation = nil
    externalObservation?.invalidate()
    externalObservation = nil
    let hadPlayer = videoPlayer != nil
    let wasStarted = startedOnTV
    startedOnTV = false
    videoPlayer?.pause()
    videoPlayer?.isMuted = true
    videoPlayer = nil
    playerLayer?.removeFromSuperlayer()
    playerLayer = nil
    surface?.removeFromSuperview()
    surface = nil
    if notify && hadPlayer && wasStarted {
      channel?.invokeMethod("closed", arguments: nil)
    }
  }

  private func configureAudioSession() {
    do {
      let session = AVAudioSession.sharedInstance()
      try session.setCategory(.playback, mode: .moviePlayback, options: [])
      try session.setActive(true)
    } catch {
      // Playback still works if the session tweak is refused.
    }
  }

  /// Select the caption track for [language] when the stream carries
  /// one. With a single legible option that is the only choice there
  /// is, so it is taken — a TV showing no captions at all is the worse
  /// outcome for an anime episode.
  private func selectSubtitles(
    item: AVPlayerItem,
    asset: AVURLAsset,
    language: String?
  ) {
    guard let language = language, !language.isEmpty else { return }
    asset.loadValuesAsynchronously(
      forKeys: ["availableMediaCharacteristicsWithMediaSelectionOptions"]
    ) {
      DispatchQueue.main.async {
        guard
          let group = asset.mediaSelectionGroup(
            forMediaCharacteristic: .legible
          )
        else { return }
        let matches = AVMediaSelectionGroup.mediaSelectionOptions(
          from: group.options,
          with: Locale(identifier: language)
        )
        if let option = matches.first {
          item.select(option, in: group)
          return
        }
        if group.options.count == 1, let only = group.options.first {
          item.select(only, in: group)
        }
      }
    }
  }

  // MARK: - Route helpers

  /// The in-app "Choose a device" button: the system picker is the only
  /// way to list receivers, since iOS does not expose them.
  private func showPicker(result: @escaping FlutterResult) {
    guard let host = topViewController() else {
      result(false)
      return
    }
    // The stream's player must exist before a TV is picked, so the
    // route change has something to hand the picture to. (On iOS the
    // picker cannot be bound to a player — `AVRoutePickerView.player`
    // is macOS-only; `allowsExternalPlayback` does the hand-off.)
    guard ensureVideoPlayer() != nil else {
      result(false)
      return
    }
    configureAudioSession()

    let picker = AVRoutePickerView(frame: .zero)
    picker.prioritizesVideoDevices = true
    picker.tintColor = .white
    picker.activeTintColor = .white
    picker.translatesAutoresizingMaskIntoConstraints = false
    NSLayoutConstraint.activate([
      picker.widthAnchor.constraint(equalToConstant: 96),
      picker.heightAnchor.constraint(equalToConstant: 96),
    ])

    let title = UILabel(frame: .zero)
    title.text = "Play this on your TV"
    title.textColor = .white
    title.font = UIFont.systemFont(ofSize: 16, weight: .semibold)
    title.textAlignment = .center
    title.numberOfLines = 1

    let hint = UILabel(frame: .zero)
    hint.text = "Tap the AirPlay button, then pick your TV."
    hint.textColor = UIColor(white: 0.8, alpha: 1.0)
    hint.font = UIFont.systemFont(ofSize: 13, weight: .regular)
    hint.textAlignment = .center
    hint.numberOfLines = 2

    let stack = UIStackView(arrangedSubviews: [title, picker, hint])
    stack.axis = .vertical
    stack.alignment = .center
    stack.spacing = 6
    stack.translatesAutoresizingMaskIntoConstraints = false

    let container = UIViewController()
    container.view.backgroundColor = UIColor(white: 0.08, alpha: 1.0)
    container.view.addSubview(stack)
    NSLayoutConstraint.activate([
      stack.centerXAnchor.constraint(equalTo: container.view.centerXAnchor),
      stack.centerYAnchor.constraint(equalTo: container.view.centerYAnchor),
      stack.leadingAnchor.constraint(
        greaterThanOrEqualTo: container.view.leadingAnchor,
        constant: 16
      ),
      stack.trailingAnchor.constraint(
        lessThanOrEqualTo: container.view.trailingAnchor,
        constant: -16
      ),
    ])
    container.modalPresentationStyle = .popover
    container.preferredContentSize = CGSize(width: 320, height: 230)
    pickerContainer = container
    if let pop = container.popoverPresentationController {
      pop.sourceView = host.view
      pop.sourceRect = CGRect(
        x: host.view.bounds.midX,
        y: host.view.bounds.maxY - 40,
        width: 1,
        height: 1
      )
      pop.permittedArrowDirections = []
      pop.backgroundColor = UIColor(white: 0.08, alpha: 1.0)
    }
    host.present(container, animated: true)
    result(true)
  }

  private func isAirPlayRouteActive() -> Bool {
    let route = AVAudioSession.sharedInstance().currentRoute
    return route.outputs.contains { $0.portType == .airPlay }
  }

  /// The Flutter view controller's view: the video layer belongs there,
  /// behind the app's own UI, even while a route picker is presented.
  private func hostView() -> UIView? {
    let scenes = UIApplication.shared.connectedScenes.compactMap {
      $0 as? UIWindowScene
    }
    let window = scenes.flatMap { $0.windows }.first { $0.isKeyWindow }
    if let view = window?.rootViewController?.view {
      return view
    }
    return topViewController()?.view
  }

  private func topViewController() -> UIViewController? {
    let scenes = UIApplication.shared.connectedScenes.compactMap {
      $0 as? UIWindowScene
    }
    let window = scenes.flatMap { $0.windows }.first { $0.isKeyWindow }
    var top = window?.rootViewController
    while let presented = top?.presentedViewController {
      top = presented
    }
    return top
  }
}
