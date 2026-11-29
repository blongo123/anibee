import AVFoundation
import AVKit
import Flutter
import UIKit

/// AirPlay for the mpv player (0.2.35).
///
/// mpv renders into a Flutter texture, which iOS cannot hand to a TV,
/// so AirPlay needs a second player. This plugin:
///
///  * `showPicker` presents the system `AVRoutePickerView` — the same
///    device list every iOS app shows, so every AirPlay / AirPlay 2
///    receiver works, whatever the server is (the app hands over the
///    resolved HLS / MP4 URL, headers included).
///  * `play` starts an `AVPlayer` with `allowsExternalPlayback`, which
///    is what makes the picture appear on the TV. The stream's English
///    subtitle rendition is selected first, so captions that the
///    stream carries travel with it to the TV.
///  * `stop` tears the remote player down; `isActive` reports whether
///    the current audio route is an AirPlay receiver.
public class AnibeeAirplayPlugin: NSObject, FlutterPlugin {
  private var player: AVPlayer?
  private var item: AVPlayerItem?

  public static func register(with registrar: FlutterPluginRegistrar) {
    let channel = FlutterMethodChannel(
      name: "anibee/airplay",
      binaryMessenger: registrar.messenger()
    )
    let instance = AnibeeAirplayPlugin()
    registrar.addMethodCallDelegate(instance, channel: channel)
  }

  public func handle(_ call: FlutterMethodCall, result: @escaping FlutterResult) {
    switch call.method {
    case "showPicker":
      showPicker(result: result)
    case "play":
      play(call: call, result: result)
    case "stop":
      player?.pause()
      player = nil
      item = nil
      result(nil)
    case "isActive":
      result(isAirPlayRouteActive())
    default:
      result(FlutterMethodNotImplemented)
    }
  }

  // MARK: - Route picker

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

  // MARK: - Remote playback

  private func play(call: FlutterMethodCall, result: @escaping FlutterResult) {
    guard
      let args = call.arguments as? [String: Any],
      let urlString = args["url"] as? String,
      let url = URL(string: urlString)
    else {
      result(
        FlutterError(
          code: "bad_args",
          message: "A stream URL is required.",
          details: nil
        )
      )
      return
    }
    let headers = args["headers"] as? [String: String] ?? [:]
    let language = args["language"] as? String

    do {
      let session = AVAudioSession.sharedInstance()
      try session.setCategory(.playback, mode: .moviePlayback, options: [.allowAirPlay])
      try session.setActive(true)
    } catch {
      // Playback still works if the session tweak is refused.
    }

    var options: [String: Any] = [:]
    if !headers.isEmpty {
      options["AVURLAssetHTTPHeaderFieldsKey"] = headers
    }
    let asset = AVURLAsset(url: url, options: options)
    let newItem = AVPlayerItem(asset: asset)
    selectSubtitles(item: newItem, asset: asset, language: language)

    player?.pause()
    let newPlayer = AVPlayer(playerItem: newItem)
    newPlayer.allowsExternalPlayback = true
    newPlayer.usesExternalPlaybackWhileExternalScreenIsActive = true
    newPlayer.automaticallyWaitsToMinimizeStalling = true
    item = newItem
    player = newPlayer
    newPlayer.play()
    result(true)
  }

  /// Select the caption track for [language] (an ISO code such as
  /// "en") when the asset embeds one — the TV then shows the same
  /// captions the stream carries.
  private func selectSubtitles(item: AVPlayerItem, asset: AVURLAsset, language: String?) {
    guard
      let language = language,
      !language.isEmpty,
      let group = asset.mediaSelectionGroup(forMediaCharacteristic: .legible)
    else {
      return
    }
    let options = AVMediaSelectionGroup.mediaSelectionOptions(
      from: group.options,
      with: Locale(identifier: language)
    )
    if let option = options.first {
      item.select(option, in: group)
    }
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
