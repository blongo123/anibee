import AVFoundation
import AVKit
import Flutter
import UIKit

/// AirPlay for the mpv player (0.2.45).
///
/// mpv renders into a Flutter texture, which iOS cannot hand to a TV.
/// The 0.2.35 bridge created a bare `AVPlayer`; with no video surface of
/// its own iOS routed only its *audio*, so the phone kept showing the
/// picture while the TV played sound.
///
/// This version plays the same stream through an `AVPlayerViewController`
/// inside a small container: a real video surface, owned by the system,
/// with `allowsExternalPlayback` on. When the AirPlay route is picked,
/// iOS moves the whole player — picture, sound and the stream's caption
/// renditions — to the receiver, which is the only arrangement that puts
/// subtitles on the TV too.
///
/// Flutter pauses mpv while this is up and gets a `closed` callback when
/// it goes away, so the in-app player resumes where the user left off.
public class AnibeeAirplayPlugin: NSObject, FlutterPlugin {
  private var player: AVPlayer?
  private var container: AirPlayPlayerContainer?
  private var channel: FlutterMethodChannel?

  public static func register(with registrar: FlutterPluginRegistrar) {
    let channel = FlutterMethodChannel(
      name: "anibee/airplay",
      binaryMessenger: registrar.messenger()
    )
    let instance = AnibeeAirplayPlugin()
    instance.channel = channel
    registrar.addMethodCallDelegate(instance, channel: channel)
  }

  public func handle(_ call: FlutterMethodCall, result: @escaping FlutterResult) {
    switch call.method {
    case "play":
      play(call: call, result: result)
    case "stop":
      dismissPlayer(notify: true)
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

  // MARK: - Playback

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

    configureAudioSession()

    var options: [String: Any] = [:]
    if !headers.isEmpty {
      options["AVURLAssetHTTPHeaderFieldsKey"] = headers
    }
    let asset = AVURLAsset(url: url, options: options)
    let newItem = AVPlayerItem(asset: asset)
    newItem.preferredForwardBufferDuration = 5

    let newPlayer = AVPlayer(playerItem: newItem)
    // The flags that make iOS hand a player to a TV, and keep it there:
    // external playback on, no falling back to the device while an
    // external screen is attached.
    newPlayer.allowsExternalPlayback = true
    newPlayer.usesExternalPlaybackWhileExternalScreenIsActive = true
    newPlayer.preventsDisplaySleepDuringVideoPlayback = true

    guard let host = topViewController() else {
      result(false)
      return
    }

    let box = AirPlayPlayerContainer()
    box.mainController.player = newPlayer
    box.mainController.allowsPictureInPicturePlayback = true
    // mpv owns the lock screen / Now Playing entry; two owners fight.
    box.mainController.updatesNowPlayingInfoCenter = false
    box.onClose = { [weak self] in
      self?.player?.pause()
      self?.player = nil
      self?.container = nil
      self?.channel?.invokeMethod("closed", arguments: nil)
    }

    selectSubtitles(item: newItem, asset: asset, language: language)

    player?.pause()
    player = newPlayer
    container = box

    box.modalPresentationStyle = .fullScreen
    host.present(box, animated: true) {
      newPlayer.play()
      result(true)
    }
  }

  private func dismissPlayer(notify: Bool) {
    let box = container
    container = nil
    player?.pause()
    player = nil
    guard let box = box else { return }
    if notify {
      box.reportClosed()
    } else {
      box.onClose = nil
    }
    box.dismiss(animated: true)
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

  /// Kept for the in-app "Choose a device" sheet: the system picker is
  /// the only way to list receivers, since iOS does not expose them.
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

/// A plain controller that hosts an `AVPlayerViewController` (Apple does
/// not support subclassing that one) and adds the only thing the system
/// player lacks here: a way back to AniBee.
final class AirPlayPlayerContainer: UIViewController {
  let mainController = AVPlayerViewController()
  var onClose: (() -> Void)?

  override func viewDidLoad() {
    super.viewDidLoad()
    view.backgroundColor = .black
    addChild(mainController)
    mainController.view.translatesAutoresizingMaskIntoConstraints = false
    view.addSubview(mainController.view)
    NSLayoutConstraint.activate([
      mainController.view.topAnchor.constraint(equalTo: view.topAnchor),
      mainController.view.bottomAnchor.constraint(equalTo: view.bottomAnchor),
      mainController.view.leadingAnchor.constraint(equalTo: view.leadingAnchor),
      mainController.view.trailingAnchor.constraint(equalTo: view.trailingAnchor),
    ])
    mainController.didMove(toParent: self)

    let done = UIButton(type: .system)
    done.setTitle("Done", for: .normal)
    done.setTitleColor(.white, for: .normal)
    done.titleLabel?.font = UIFont.systemFont(ofSize: 15, weight: .semibold)
    done.backgroundColor = UIColor(white: 0, alpha: 0.5)
    done.layer.cornerRadius = 16
    done.translatesAutoresizingMaskIntoConstraints = false
    done.addTarget(self, action: #selector(closeTapped), for: .touchUpInside)
    view.addSubview(done)
    NSLayoutConstraint.activate([
      done.topAnchor.constraint(
        equalTo: view.safeAreaLayoutGuide.topAnchor,
        constant: 10
      ),
      done.trailingAnchor.constraint(
        equalTo: view.safeAreaLayoutGuide.trailingAnchor,
        constant: -16
      ),
      done.widthAnchor.constraint(equalToConstant: 74),
      done.heightAnchor.constraint(equalToConstant: 34),
    ])
  }

  @objc private func closeTapped() {
    reportClosed()
    dismiss(animated: true)
  }

  /// Tells Flutter once that the TV player is gone.
  func reportClosed() {
    let callback = onClose
    onClose = nil
    callback?()
  }

  override func viewDidDisappear(_ animated: Bool) {
    super.viewDidDisappear(animated)
    if isBeingDismissed || presentingViewController == nil {
      reportClosed()
    }
  }
}
