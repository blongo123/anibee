import AVFoundation
import AVKit
import Flutter
import UIKit

/// AirPlay for the mpv player (0.2.50).
///
/// mpv renders into a Flutter texture, which iOS cannot hand to a TV.
///
/// 0.2.45 played the stream in a presented `AVPlayerViewController`.
/// That is what the user saw as "a different anime screen": the phone
/// switched to Apple's full-screen player and the episode often never
/// started there (a black screen, a 0-length scrubber, nothing on the
/// TV) because the stream needs the app's playback session and headers
/// and the presentation raced the route change.
///
/// 0.2.50 keeps ONE screen — the app's own. The stream is registered by
/// Flutter ([prepare]), the audio route is watched, and when a TV /
/// AirPlay receiver is selected the stream is played by an `AVPlayer`
/// with `allowsExternalPlayback` on, bound to a hidden 2x2 layer inside
/// the app's own view. iOS then puts the PICTURE, the sound and the
/// stream's caption renditions on the receiver while the app keeps its
/// normal UI. `started` / `failed` / `closed` tell Flutter when to
/// pause or resume the local player.
public class AnibeeAirplayPlugin: NSObject, FlutterPlugin {
  private var player: AVPlayer?
  private var surface: UIView?
  private var playerLayer: AVPlayerLayer?
  private var statusObservation: NSKeyValueObservation?
  private var channel: FlutterMethodChannel?

  /// 0.2.49 — the stream the app is playing right now. Registered by
  /// Flutter on every load; when the user picks a TV/AirPlay receiver
  /// this is what gets handed to it, with no in-app button in between.
  private var preparedURL: URL?
  private var preparedHeaders: [String: String] = [:]
  private var preparedLanguage: String?
  private var routeObserver: NSObjectProtocol?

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
  }

  public func handle(_ call: FlutterMethodCall, result: @escaping FlutterResult) {
    switch call.method {
    case "play":
      play(call: call, result: result)
    case "prepare":
      prepare(call: call, result: result)
    case "stop":
      stopExternal(notify: true)
      result(nil)
    case "isActive":
      result(isAirPlayRouteActive())
    case "isExternalPlaybackActive":
      result(player?.isExternalPlaybackActive ?? false)
    case "showPicker":
      showPicker(result: result)
    default:
      result(FlutterMethodNotImplemented)
    }
  }

  // MARK: - Auto hand-off

  /// Watch the audio route: picking a TV is the ONLY signal iOS gives
  /// an app, so that is what starts the hand-off.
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
      // A receiver is selected and nothing is playing on it yet: send
      // the registered stream to the TV automatically.
      if player == nil, let url = preparedURL {
        _ = startExternal(
          url: url,
          headers: preparedHeaders,
          language: preparedLanguage
        )
      }
    } else if player != nil {
      // The TV route went away (or the user switched back to the
      // phone): drop the remote player and let the app resume.
      stopExternal(notify: true)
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
    preparedURL = url
    preparedHeaders = args["headers"] as? [String: String] ?? [:]
    preparedLanguage = args["language"] as? String
    // A playback session that allows AirPlay, so the system route
    // picker actually offers TVs while the episode is playing.
    configureAudioSession()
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
    let headers = args["headers"] as? [String: String] ?? [:]
    let language = args["language"] as? String
    // No TV route: nothing to hand over. The app shows its route
    // picker instead, and the hand-off starts the moment one is picked.
    guard isAirPlayRouteActive() else {
      prepare(url: url, headers: headers, language: language)
      result(false)
      return
    }
    result(startExternal(url: url, headers: headers, language: language))
  }

  private func prepare(
    url: URL,
    headers: [String: String],
    language: String?
  ) {
    preparedURL = url
    preparedHeaders = headers
    preparedLanguage = language
  }

  // MARK: - Playback

  /// Hand [url] to the active TV route and keep the app's own screen.
  /// Returns false when there is no window to attach the hidden layer
  /// to.
  @discardableResult
  private func startExternal(
    url: URL,
    headers: [String: String],
    language: String?
  ) -> Bool {
    prepare(url: url, headers: headers, language: language)
    configureAudioSession()

    var options: [String: Any] = [:]
    if !headers.isEmpty {
      options["AVURLAssetHTTPHeaderFieldsKey"] = headers
    }
    let asset = AVURLAsset(url: url, options: options)
    let item = AVPlayerItem(asset: asset)
    item.preferredForwardBufferDuration = 5

    let newPlayer = AVPlayer(playerItem: item)
    newPlayer.allowsExternalPlayback = true
    newPlayer.usesExternalPlaybackWhileExternalScreenIsActive = true
    newPlayer.preventsDisplaySleepDuringVideoPlayback = true

    guard let host = topViewController() else { return false }

    // A 2x2, invisible, non-interactive video surface inside the app's
    // own view. iOS needs SOME video layer before it will hand a
    // player to a TV; this one can never be seen on the phone.
    let box = UIView(frame: CGRect(x: 0, y: 0, width: 2, height: 2))
    box.isUserInteractionEnabled = false
    box.alpha = 0.01
    box.backgroundColor = .clear
    let layer = AVPlayerLayer(player: newPlayer)
    layer.frame = box.bounds
    layer.videoGravity = .resizeAspect
    box.layer.addSublayer(layer)
    host.view.addSubview(box)
    host.view.sendSubviewToBack(box)

    selectSubtitles(item: item, asset: asset, language: language)

    stopExternal(notify: false)
    player = newPlayer
    surface = box
    playerLayer = layer

    // A stream the system player cannot open must not leave the app
    // paused forever: report it and let the in-app player resume.
    statusObservation?.invalidate()
    statusObservation = item.observe(\.status, options: [.new]) {
      [weak self] observed, _ in
      guard observed.status == .failed else { return }
      DispatchQueue.main.async {
        self?.channel?.invokeMethod(
          "failed",
          arguments: [
            "message": observed.error?.localizedDescription
              ?? "AirPlay could not play this episode."
          ]
        )
        self?.stopExternal(notify: true)
      }
    }

    newPlayer.play()
    channel?.invokeMethod("started", arguments: nil)
    return true
  }

  private func stopExternal(notify: Bool) {
    let hadPlayer = player != nil
    statusObservation?.invalidate()
    statusObservation = nil
    player?.pause()
    player = nil
    playerLayer?.removeFromSuperlayer()
    playerLayer = nil
    surface?.removeFromSuperview()
    surface = nil
    if notify && hadPlayer {
      channel?.invokeMethod("closed", arguments: nil)
    }
  }

  private func configureAudioSession() {
    do {
      let session = AVAudioSession.sharedInstance()
      try session.setCategory(
        .playback,
        mode: .moviePlayback,
        options: [.allowAirPlay]
      )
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
    let picker = AVRoutePickerView(frame: .zero)
    picker.tintColor = .white
    picker.activeTintColor = .white
    picker.prioritizesVideoDevices = true
    picker.translatesAutoresizingMaskIntoConstraints = false
    NSLayoutConstraint.activate([
      picker.widthAnchor.constraint(equalToConstant: 72),
      picker.heightAnchor.constraint(equalToConstant: 72),
    ])

    let label = UILabel(frame: .zero)
    label.text = "Choose a TV or AirPlay device"
    label.textColor = .white
    label.font = UIFont.systemFont(ofSize: 14, weight: .semibold)
    label.textAlignment = .center
    label.numberOfLines = 2

    let stack = UIStackView(arrangedSubviews: [label, picker])
    stack.axis = .vertical
    stack.alignment = .center
    stack.spacing = 10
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
    ])
    container.modalPresentationStyle = .popover
    container.preferredContentSize = CGSize(width: 300, height: 150)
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
