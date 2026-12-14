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

  /// 0.2.10 — THE DUB PLAYED IN JAPANESE ON THE TV. A dual-audio stream
  /// lists both languages and AVPlayer plays whichever the stream marks
  /// as default, which on several sources is the Japanese track. These
  /// carry the audio the PHONE is playing, so the same one is selected
  /// on the television.
  private var preparedAudioLanguage: String?
  private var preparedAudioLabel: String = ""

  private var videoPlayer: AVPlayer?
  private var surface: UIView?
  private var playerLayer: AVPlayerLayer?
  private var statusObservation: NSKeyValueObservation?
  private var externalObservation: NSKeyValueObservation?
  private var routeObserver: NSObjectProtocol?
  private var handOffTimeout: DispatchWorkItem?
  private var startedOnTV = false

  /// 0.2.60 — the TV used to drop out after a few seconds. Three things
  /// now keep the session alive:
  ///  * a 2 s keep-alive that re-asserts the audio session (mpv's
  ///    pause can deactivate it, which kills the AirPlay route) and
  ///    resumes the remote player if it was paused behind our back;
  ///  * the last played position, so a mid-stream failure RESUMES the
  ///    same episode instead of ending the AirPlay session;
  ///  * a one-shot item rebuild when the asset itself fails.
  private var keepAliveTimer: Timer?
  private var timeObserver: Any?
  private var lastPositionMs: Int = 0
  private var retriedItem = false
  private var stallObservers: [NSObjectProtocol] = []
  private var routeRecheck: DispatchWorkItem?

  /// 0.2.7 — THE EPISODE ENDED ON THE TV, THE ROUTE DID NOT.
  /// When an AVPlayerItem plays to its end iOS drops
  /// `isExternalPlaybackActive` for a moment even though the TV is still
  /// connected on the same Wi-Fi. The 2 s route re-check read that as
  /// "the TV went away", tore the remote player down and sent `closed`,
  /// so the app restored the picture on the phone and replayed the
  /// episode that had just finished — the report "AirPlay does not go to
  /// the next episode automatically". While this flag is set an ended
  /// item is NOT a lost route: the session is held open so the next
  /// episode can replace the item on the SAME player. A hold timer ends
  /// it if no next episode ever arrives.
  private var endedOnTV = false
  private var endHold: DispatchWorkItem?

  /// 0.2.8 — THE SYSTEM'S OWN TV BUTTON. A TV can also be picked from
  /// the Lock Screen / Control Center "Now Playing" card. That route
  /// change arrives while no picker is open, so the hand-off player has
  /// to exist BEFORE the pick; it is built (paused, muted) as soon as
  /// the episode is prepared. `handOffRetried` allows one rebuilt
  /// player if that first attempt still does not reach the TV.
  private var handOffRetried = false
  private weak var pickerContainer: UIViewController?
  private weak var pickerView: AVRoutePickerView?

  /// 0.2.9 — THE PHONE STAYS AWAKE WHILE THE TV PLAYS.
  ///
  /// During a hand-off the app's own picture is paused, and iOS used the
  /// pause as a reason to let the phone go dark and lock mid-episode.
  /// A locked phone cannot show the app (the report: "the screen goes
  /// black and I can't interact"), and a locked app can have its stream
  /// relay suspended. The idle timer is held off while the TV has the
  /// picture and released the moment the session ends.
  private var holdsScreenAwake = false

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
    case "position":
      updatePosition(call: call)
      result(nil)
    case "showPicker":
      showPicker(result: result)
    // 0.2.65: the TV's own name, so the app can say where the picture is
    // going instead of showing an anonymous AirPlay icon.
    case "routeName":
      result(currentRouteName())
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
    checkRoute(attempt: 0)
  }

  /// 0.2.8: `currentRoute` can still report the old output for a moment
  /// after the notification, which made a pick from the system's Now
  /// Playing card look dead. Look again a few times before deciding.
  private func checkRoute(attempt: Int) {
    if isAirPlayRouteActive() {
      // 0.2.67: a TV was picked but this app has no stream registered —
      // without a word the tap looked dead. Say what is missing instead
      // (the app then reloads the episode and can be sent again).
      if preparedURL == nil {
        if attempt < 4 {
          retryRouteCheck(attempt + 1)
          return
        }
        channel?.invokeMethod(
          "failed",
          arguments: ["message": "Your TV is connected, but nothing is playing yet. Start the episode, then tap the TV button again."]
        )
        return
      }
      startHandOff()
      return
    }
    if attempt < 4 {
      retryRouteCheck(attempt + 1)
      return
    }
    // Only a session the TV really had needs stopping. The player that
    // 0.2.8 prepares in advance stays ready for the next pick.
    if startedOnTV || (videoPlayer?.isExternalPlaybackActive ?? false) {
      // The TV route went away (or the user switched back to the
      // phone): drop the remote player and let the app resume.
      teardown(notify: true)
    }
  }

  private func retryRouteCheck(_ attempt: Int) {
    DispatchQueue.main.asyncAfter(deadline: .now() + 0.5) { [weak self] in
      self?.checkRoute(attempt: attempt)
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
      positionMs: args["positionMs"] as? Int ?? 0,
      audioLanguage: args["audioLanguage"] as? String,
      audioLabel: args["audioLabel"] as? String ?? ""
    )
    // 0.2.33 — THE FROZEN PICTURE.
    //
    // This used to build an AVPlayer on the SAME HLS stream here, plus set
    // and activate the app's audio session, on every episode the app opens
    // (the watch page prepares AirPlay for the whole episode, not only when
    // a TV is used). The phone then ran two media stacks on one stream while
    // mpv played it: the AVPlayer fetched the playlist, sought to the resume
    // spot and held a video layer, and the audio session was taken over.
    // mpv's audio kept going from its own decoder while its picture stopped —
    // the exact report. The official AniBee app has no such helper.
    //
    // The player is built when a TV is really used: `showPicker()` and
    // `startHandOff()` call `ensureVideoPlayer()` themselves.
    handOffRetried = false
    // A TV is already selected (Control Center, the in-app picker, or
    // the next episode): hand the new stream over right away.
    if isAirPlayRouteActive() {
      startHandOff()
    }
    // 0.2.9: this stream is for a screen that was just opened (another
    // episode, another player) while the TV already has the picture —
    // say so again, so that screen pauses its own picture and shows the
    // TV card instead of playing the episode twice.
    if startedOnTV {
      channel?.invokeMethod("started", arguments: nil)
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
      positionMs: args["positionMs"] as? Int ?? 0,
      audioLanguage: args["audioLanguage"] as? String,
      audioLabel: args["audioLabel"] as? String ?? ""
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
    positionMs: Int,
    audioLanguage: String? = nil,
    audioLabel: String = ""
  ) {
    preparedURL = url
    preparedHeaders = headers
    preparedLanguage = language
    preparedPositionMs = max(0, positionMs)
    preparedAudioLanguage = audioLanguage
    preparedAudioLabel = audioLabel
    guard let current = videoPlayer,
          let asset = current.currentItem?.asset as? AVURLAsset else {
      return
    }
    // 0.2.60: compare host + path, NOT the whole URL. The CDN URLs
    // carry a token in the query string; a refreshed token is the
    // SAME video and must never tear the TV session down.
    let sameVideo = asset.url.host == url.host && asset.url.path == url.path
    if sameVideo {
      // 0.2.10: the SAME video can now arrive with a different audio
      // (Sub → Dub inside one file) — move the TV to that track.
      if startedOnTV, let item = current.currentItem {
        reapplyAudioSelection(item: item)
      }
      return
    }
    // 0.2.64 — THE END-OF-EPISODE BUG. The next episode arrives while
    // the TV owns the picture: replace the item on the SAME player.
    // Tearing the player down dropped external playback for a moment,
    // iOS fell back to the app's AUDIO route (the TV showed its
    // music-note screen) and the phone's own player — paused at the
    // hand-off point — restarted the episode that had just ended. A
    // replaced item keeps the route, so picture and sound stay on the TV.
    if startedOnTV {
      replaceItem(
        url: url,
        headers: headers,
        language: language,
        positionMs: max(0, positionMs),
        audioLanguage: audioLanguage,
        audioLabel: audioLabel
      )
      return
    }
    // Not on the TV yet: the old remote player has nothing worth keeping,
    // so the next hand-off starts clean.
    teardown(notify: true)
  }

  /// 0.2.8 — the second the phone is on, so a hand-off started from the
  /// system's Now Playing card continues there instead of at 00:00.
  private func updatePosition(call: FlutterMethodCall) {
    guard
      let args = call.arguments as? [String: Any],
      let ms = args["positionMs"] as? Int,
      ms > 0
    else { return }
    // Only remember it: seeking the idle player on every tick would
    // pull data over the phone's Wi-Fi for a picture nobody watches.
    // `startHandOff` seeks once, at the moment the TV takes it.
    preparedPositionMs = ms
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
    // 0.2.8: start where the phone is (the Lock Screen pick has no other
    // way to know the second). Only before the TV owns the picture.
    if !startedOnTV && preparedPositionMs > 0 {
      player.seek(
        to: CMTime(value: CMTimeValue(preparedPositionMs), timescale: 1000),
        toleranceBefore: .zero,
        toleranceAfter: .zero
      )
    }
    player.play()
    if !player.isExternalPlaybackActive && !startedOnTV {
      armHandOffTimeout()
    }
  }

  /// Create the player that owns the stream (once per episode), with a
  /// video layer iOS can route. Silent until the TV takes the picture.
  private func ensureVideoPlayer() -> AVPlayer? {
    if let existing = videoPlayer {
      return existing
    }
    // 0.2.8: a player can exist without a view. A pick from the Lock
    // Screen happens while the app is in the background — returning nil
    // there is why that pick did nothing at all.
    guard let url = preparedURL else {
      return nil
    }

    let item = makeItem(
      url: url,
      headers: preparedHeaders,
      language: preparedLanguage,
      audioLanguage: preparedAudioLanguage,
      audioLabel: preparedAudioLabel
    )

    let newPlayer = AVPlayer(playerItem: item)
    newPlayer.allowsExternalPlayback = true
    newPlayer.usesExternalPlaybackWhileExternalScreenIsActive = true
    newPlayer.preventsDisplaySleepDuringVideoPlayback = true
    newPlayer.automaticallyWaitsToMinimizeStalling = true
    // 0.2.66: the app decides which caption track the TV shows. Without
    // this iOS re-applies the user's system language preference on top
    // of the selection made below, and the TV ended up with no captions.
    newPlayer.appliesMediaSelectionCriteriaAutomatically = false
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
    // When there is no view (Lock Screen pick), the player is still
    // usable for external playback — only the local picture is missing.
    var box: UIView?
    var layer: AVPlayerLayer?
    if let host = hostView() {
      let newBox = UIView(frame: host.bounds)
      newBox.isUserInteractionEnabled = false
      // Fully opaque but BEHIND the Flutter surface: iOS is happy to
      // route a player whose layer is really in the window, and a layer
      // that reads as "almost invisible" is one more reason a receiver
      // can refuse the picture.
      newBox.alpha = 1.0
      newBox.backgroundColor = .black
      newBox.autoresizingMask = [.flexibleWidth, .flexibleHeight]
      let newLayer = AVPlayerLayer(player: newPlayer)
      newLayer.frame = newBox.bounds
      newLayer.videoGravity = .resizeAspect
      newBox.layer.addSublayer(newLayer)
      host.insertSubview(newBox, at: 0)
      host.sendSubviewToBack(newBox)
      box = newBox
      layer = newLayer
    }

    observeItem(item)

    // Remember where the TV is, so a failure resumes there instead of
    // dropping the whole session.
    timeObserver = newPlayer.addPeriodicTimeObserver(
      forInterval: CMTime(seconds: 1, preferredTimescale: 1000),
      queue: .main
    ) { [weak self] time in
      guard let self else { return }
      let ms = Int(time.seconds * 1000)
      if ms > 0 { self.lastPositionMs = ms }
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
    retriedItem = false
    endedOnTV = false
    return newPlayer
  }

  // MARK: - Items (0.2.64)

  /// One AVPlayerItem for [url], with the CDN's headers and the caption
  /// track the app is showing.
  private func makeItem(
    url: URL,
    headers: [String: String],
    language: String?,
    audioLanguage: String? = nil,
    audioLabel: String = ""
  ) -> AVPlayerItem {
    var options: [String: Any] = [:]
    if !headers.isEmpty {
      options["AVURLAssetHTTPHeaderFieldsKey"] = headers
      if let agent = headers["User-Agent"] {
        options["AVURLAssetHTTPUserAgentKey"] = agent
      }
    }
    let asset = AVURLAsset(url: url, options: options)
    let item = AVPlayerItem(asset: asset)
    // 0.2.60: let AVFoundation size its own buffer (a fixed 5 s starved
    // the TV when the phone's relay was a segment behind).
    item.preferredForwardBufferDuration = 0
    selectSubtitles(item: item, asset: asset, language: language)
    // 0.2.10: the TV's audio follows the phone's (a dub stays a dub).
    selectAudio(
      item: item,
      asset: asset,
      language: audioLanguage ?? preparedAudioLanguage,
      label: audioLabel.isEmpty ? preparedAudioLabel : audioLabel
    )
    return item
  }

  /// Everything that watches ONE item: a stream the system player cannot
  /// open (reported instead of leaving the app paused forever), stalls, a
  /// failed end, and — 0.2.64 — the end of the episode itself, which is
  /// what lets AirPlay move on to the next one.
  private func observeItem(_ item: AVPlayerItem) {
    statusObservation = item.observe(\.status, options: [.new]) {
      [weak self] observed, _ in
      // 0.2.66: the caption group can appear only once the item is
      // ready. A selection made while it was still loading was lost, so
      // the TV played the episode with no captions at all.
      if observed.status == .readyToPlay {
        DispatchQueue.main.async {
          self?.reapplySubtitleSelection(item: observed)
          self?.reapplyAudioSelection(item: observed)
        }
        return
      }
      guard observed.status == .failed else { return }
      let message = observed.error?.localizedDescription
        ?? "AirPlay could not play this episode."
      DispatchQueue.main.async {
        self?.handleItemFailure(message)
      }
    }
    // A stall / a failed end is recoverable: nudge the player on.
    let stalled = NotificationCenter.default.addObserver(
      forName: AVPlayerItem.playbackStalledNotification,
      object: item,
      queue: .main
    ) { [weak self] _ in
      self?.recoverPlayback()
    }
    let failedEnd = NotificationCenter.default.addObserver(
      forName: AVPlayerItem.failedToPlayToEndTimeNotification,
      object: item,
      queue: .main
    ) { [weak self] _ in
      self?.recoverPlayback()
    }
    let playedToEnd = NotificationCenter.default.addObserver(
      forName: .AVPlayerItemDidPlayToEndTime,
      object: item,
      queue: .main
    ) { [weak self] _ in
      self?.itemPlayedToEnd()
    }
    stallObservers = [stalled, failedEnd, playedToEnd]
  }

  /// The episode finished ON THE TV. Flutter decides what happens next
  /// (the up-next card, or straight on to the following episode); this
  /// side stays alive so that decision never costs the AirPlay route.
  private func itemPlayedToEnd() {
    // 0.2.67: report the end even when the flag never flipped — the app
    // decides what to do with it, and a missing "finished" is exactly
    // why the TV stopped after one episode with no next one queued.
    let seconds = videoPlayer?.currentItem?.duration.seconds ?? 0
    if seconds.isFinite && seconds > 0 {
      lastPositionMs = Int(seconds * 1000)
    }
    // 0.2.7: hold the TV session open until the next episode arrives
    // (see `endedOnTV`). One minute is far more than the app needs to
    // resolve and load the next episode; after that the session is
    // given up normally.
    endedOnTV = true
    armEndHold()
    channel?.invokeMethod("finished", arguments: ["positionMs": lastPositionMs])
  }

  /// 0.2.7 — how long an ended item may hold the TV session open.
  private func armEndHold() {
    endHold?.cancel()
    let work = DispatchWorkItem { [weak self] in
      guard let self, self.endedOnTV, self.videoPlayer != nil else { return }
      self.endedOnTV = false
      self.teardown(notify: true)
    }
    endHold = work
    DispatchQueue.main.asyncAfter(deadline: .now() + 60, execute: work)
  }

  /// Follow a new episode on the player the TV is already watching.
  /// Replacing the item keeps external playback — and with it the
  /// picture on the TV — instead of dropping back to the app's audio
  /// route, which is what made the TV show its music-note screen while
  /// the phone replayed the episode that had just ended.
  private func replaceItem(
    url: URL,
    headers: [String: String],
    language: String?,
    positionMs: Int,
    audioLanguage: String? = nil,
    audioLabel: String = ""
  ) {
    guard let player = videoPlayer else { return }
    handOffTimeout?.cancel()
    handOffTimeout = nil
    routeRecheck?.cancel()
    routeRecheck = nil
    for observer in stallObservers {
      NotificationCenter.default.removeObserver(observer)
    }
    stallObservers = []
    statusObservation?.invalidate()
    statusObservation = nil
    retriedItem = false
    // 0.2.7: a new episode is on its way — the held-open session is a
    // session again, not an ended item.
    endedOnTV = false
    endHold?.cancel()
    endHold = nil
    lastPositionMs = max(0, positionMs)
    let item = makeItem(
      url: url,
      headers: headers,
      language: language,
      audioLanguage: audioLanguage ?? preparedAudioLanguage,
      audioLabel: audioLabel.isEmpty ? preparedAudioLabel : audioLabel
    )
    observeItem(item)
    player.replaceCurrentItem(with: item)
    if positionMs > 0 {
      player.seek(
        to: CMTime(value: CMTimeValue(positionMs), timescale: 1000),
        toleranceBefore: .zero,
        toleranceAfter: .zero
      )
    }
    player.play()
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
        handOffRetried = false
        holdScreenAwake(true)
        // The device list is no longer needed once the TV has it.
        pickerContainer?.dismiss(animated: true)
        pickerContainer = nil
        startKeepAlive()
        // Flutter pauses its own picture from here on.
        channel?.invokeMethod("started", arguments: nil)
      }
      // 0.2.7 — CAPTIONS ON THE TV. The caption list can appear after
      // the selection made at load time (and iOS can drop it when the
      // route moves to the receiver), so it is re-applied once the TV
      // really owns the picture. Without this a tablet handed the TV a
      // stream that carries captions but never selected one, and the TV
      // showed none while the phone showed them.
      if let item = player.currentItem {
        reapplySubtitleSelection(item: item)
        reapplyAudioSelection(item: item)
      }
    } else if startedOnTV {
      // 0.2.7: the item simply ENDED. iOS clears the external flag at
      // the end of an item while the TV is still connected, so this is
      // not a lost route — keep the session and wait for the next
      // episode (the end hold ends it if none arrives).
      if endedOnTV { return }
      // 0.2.60: the flag flickers while the TV re-buffers, and the
      // route flaps when the app's own player pauses. Give it two
      // seconds and look again before giving up the TV.
      routeRecheck?.cancel()
      let work = DispatchWorkItem { [weak self] in
        guard let self, let player = self.videoPlayer else { return }
        guard !player.isExternalPlaybackActive, self.startedOnTV else {
          return
        }
        self.teardown(notify: true)
      }
      routeRecheck = work
      DispatchQueue.main.asyncAfter(deadline: .now() + 2, execute: work)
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
      // The picture is moving somewhere — the flag is just late.
      if player.timeControlStatus == .playing || strongSelf.lastPositionMs > 1000 {
        return
      }
      guard strongSelf.isAirPlayRouteActive() else {
        strongSelf.teardown(notify: false)
        return
      }
      // 0.2.8: one rebuilt player before giving up. A TV picked from the
      // system's Now Playing card only attaches to a player that was
      // already there; the first attempt can miss it, and the user then
      // had to come back into the app and tap its own AirPlay button.
      if !strongSelf.handOffRetried {
        strongSelf.teardown(notify: false)
        strongSelf.handOffRetried = true
        _ = strongSelf.ensureVideoPlayer()
        strongSelf.startHandOff()
        return
      }
      strongSelf.fail(
        "Your TV got only the sound. Tap the AirPlay button again and pick the TV there."
      )
    }
    handOffTimeout = work
    DispatchQueue.main.asyncAfter(deadline: .now() + 20, execute: work)
  }

  /// 0.2.60: a mid-stream item failure gets one rebuild at the same
  /// second before the session is given up. This is the difference
  /// between "the TV skipped a beat" and "AirPlay stopped".
  private func handleItemFailure(_ message: String) {
    guard startedOnTV, !retriedItem, let player = videoPlayer else {
      fail(message)
      return
    }
    retriedItem = true
    guard let url = preparedURL else {
      fail(message)
      return
    }
    var options: [String: Any] = [:]
    if !preparedHeaders.isEmpty {
      options["AVURLAssetHTTPHeaderFieldsKey"] = preparedHeaders
    }
    let asset = AVURLAsset(url: url, options: options)
    let item = AVPlayerItem(asset: asset)
    item.preferredForwardBufferDuration = 0
    selectSubtitles(item: item, asset: asset, language: preparedLanguage)
    selectAudio(
      item: item,
      asset: asset,
      language: preparedAudioLanguage,
      label: preparedAudioLabel
    )
    player.replaceCurrentItem(with: item)
    statusObservation?.invalidate()
    statusObservation = item.observe(\.status, options: [.new]) {
      [weak self] observed, _ in
      guard observed.status == .failed else { return }
      let text = observed.error?.localizedDescription
        ?? "AirPlay could not play this episode."
      DispatchQueue.main.async {
        self?.fail(text)
      }
    }
    let resume = lastPositionMs
    if resume > 0 {
      player.seek(
        to: CMTime(value: CMTimeValue(resume), timescale: 1000),
        toleranceBefore: .zero,
        toleranceAfter: .zero
      )
    }
    player.play()
    channel?.invokeMethod("starting", arguments: nil)
  }

  /// Keep the picture moving without dropping the session.
  private func recoverPlayback() {
    guard startedOnTV, let player = videoPlayer else { return }
    if player.timeControlStatus == .paused {
      player.play()
    }
  }

  /// 0.2.60: hold the audio session open while the TV plays. Pausing
  /// the app's own (mpv) player can deactivate the shared session,
  /// which is what silently killed the AirPlay route a few seconds in.
  private func startKeepAlive() {
    keepAliveTimer?.invalidate()
    let timer = Timer.scheduledTimer(withTimeInterval: 2, repeats: true) {
      [weak self] _ in
      guard let self, self.startedOnTV else { return }
      self.configureAudioSession()
      self.recoverPlayback()
    }
    RunLoop.main.add(timer, forMode: .common)
    keepAliveTimer = timer
  }

  private func stopKeepAlive() {
    keepAliveTimer?.invalidate()
    keepAliveTimer = nil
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
    let positionMs = lastPositionMs
    handOffTimeout?.cancel()
    handOffTimeout = nil
    routeRecheck?.cancel()
    routeRecheck = nil
    stopKeepAlive()
    for observer in stallObservers {
      NotificationCenter.default.removeObserver(observer)
    }
    stallObservers = []
    if let observer = timeObserver, let player = videoPlayer {
      player.removeTimeObserver(observer)
    }
    timeObserver = nil
    retriedItem = false
    endedOnTV = false
    endHold?.cancel()
    endHold = nil
    statusObservation?.invalidate()
    statusObservation = nil
    externalObservation?.invalidate()
    externalObservation = nil
    let hadPlayer = videoPlayer != nil
    let wasStarted = startedOnTV
    startedOnTV = false
    holdScreenAwake(false)
    videoPlayer?.pause()
    videoPlayer?.isMuted = true
    videoPlayer = nil
    playerLayer?.removeFromSuperlayer()
    playerLayer = nil
    surface?.removeFromSuperview()
    surface = nil
    // A fresh session may try the rebuild once again (0.2.8).
    handOffRetried = false
    if notify && hadPlayer && wasStarted {
      // 0.2.64: say where the TV was, so the app's own player resumes
      // the same second instead of restarting the episode.
      channel?.invokeMethod("closed", arguments: ["positionMs": positionMs])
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
  ///
  /// 0.2.65: the relay now publishes the app's own subtitle file as
  /// that single legible rendition, so this is also what puts the
  /// captions on the TV. It no longer needs a language to act: a stream
  /// with exactly one caption track shows it, whatever the TV's own
  /// language settings say (a TV set to another language would
  /// otherwise leave the captions off — the report this fixes).
  private func selectSubtitles(
    item: AVPlayerItem,
    asset: AVURLAsset,
    language: String?
  ) {
    asset.loadValuesAsynchronously(
      forKeys: ["availableMediaCharacteristicsWithMediaSelectionOptions"]
    ) {
      DispatchQueue.main.async {
        guard
          let group = asset.mediaSelectionGroup(
            forMediaCharacteristic: .legible
          ),
          !group.options.isEmpty
        else { return }
        if let language = language, !language.isEmpty {
          let matches = AVMediaSelectionGroup.mediaSelectionOptions(
            from: group.options,
            with: Locale(identifier: language)
          )
          if let option = matches.first {
            item.select(option, in: group)
            return
          }
        }
        if group.options.count == 1, let only = group.options.first {
          item.select(only, in: group)
        }
      }
    }
  }

  /// 0.2.66 — select the caption track once the item is READY.
  ///
  /// `selectSubtitles` runs while the item is still loading, where the
  /// media selection group is often not built yet; the selection then did
  /// nothing and the television showed no captions. This runs from the
  /// status observer, when the group really exists.
  private func reapplySubtitleSelection(item: AVPlayerItem) {
    guard
      let group = item.asset.mediaSelectionGroup(
        forMediaCharacteristic: .legible
      ),
      !group.options.isEmpty
    else { return }
    // Already chosen (the early selection worked) — leave it alone.
    if item.currentMediaSelection.selectedMediaOption(in: group) != nil {
      return
    }
    if let language = preparedLanguage, !language.isEmpty {
      let matches = AVMediaSelectionGroup.mediaSelectionOptions(
        from: group.options,
        with: Locale(identifier: language)
      )
      if let option = matches.first {
        item.select(option, in: group)
        return
      }
    }
    // One caption track is the only choice there is: take it.
    if let first = group.options.first {
      item.select(first, in: group)
    }
  }

  // MARK: - Audio (0.2.10)

  /// Select the AUDIO track the phone is playing, the first time the
  /// stream is loaded. `selectAudio` and `reapplyAudioSelection` are
  /// the same job at two moments: the media selection groups exist only
  /// after the item starts loading, so both are needed.
  private func selectAudio(
    item: AVPlayerItem,
    asset: AVURLAsset,
    language: String?,
    label: String
  ) {
    asset.loadValuesAsynchronously(
      forKeys: ["availableMediaCharacteristicsWithMediaSelectionOptions"]
    ) {
      DispatchQueue.main.async {
        self.applyAudioSelection(item: item, language: language, label: label)
      }
    }
  }

  /// Select the phone's audio track once the item is READY. Without
  /// this the television kept the source's own default audio — the dub
  /// played in Japanese even though the phone had the English track.
  private func reapplyAudioSelection(item: AVPlayerItem) {
    applyAudioSelection(
      item: item,
      language: preparedAudioLanguage,
      label: preparedAudioLabel
    )
  }

  /// The real selection: the track whose language matches, else the one
  /// whose name contains the label, else nothing (a stream with a single
  /// audio track needs no choice).
  private func applyAudioSelection(
    item: AVPlayerItem,
    language: String?,
    label: String
  ) {
    guard
      let asset = item.asset as? AVURLAsset,
      let group = asset.mediaSelectionGroup(forMediaCharacteristic: .audible),
      group.options.count > 1
    else { return }
    if let language = language, !language.isEmpty {
      let matches = AVMediaSelectionGroup.mediaSelectionOptions(
        from: group.options,
        with: Locale(identifier: language)
      )
      if let option = matches.first {
        selectIfNeeded(item: item, option: option, group: group)
        return
      }
    }
    let wanted = label.lowercased()
    if !wanted.isEmpty,
       let byName = group.options.first(where: {
         $0.displayName.lowercased().contains(wanted)
           || wanted.contains($0.displayName.lowercased())
       }) {
      selectIfNeeded(item: item, option: byName, group: group)
    }
  }

  /// Select [option] unless it is already the one playing.
  private func selectIfNeeded(
    item: AVPlayerItem,
    option: AVMediaSelectionOption,
    group: AVMediaSelectionGroup
  ) {
    if item.currentMediaSelection.selectedMediaOption(in: group) == option {
      return
    }
    item.select(option, in: group)
    // The TV's player must keep playing through the track change.
    videoPlayer?.play()
  }

  // MARK: - Route helpers

  /// The in-app "Choose a device" button: the system picker is the only
  /// way to list receivers, since iOS does not expose them.
  private func showPicker(result: @escaping FlutterResult) {
    guard let host = topViewController() else {
      result(false)
      return
    }
    // The stream's player is built HERE (0.2.33) — `prepare()` no longer
    // builds one, see its note. The route change needs a player to hand
    // the picture to. (On iOS the
    // picker cannot be bound to a player — `AVRoutePickerView.player`
    // is macOS-only; `allowsExternalPlayback` does the hand-off.)
    guard let player = ensureVideoPlayer() else {
      result(false)
      return
    }
    configureAudioSession()
    // 0.2.67 — "NOT PLAYING" IN THE DEVICE LIST. Console showed a plain
    // "Not Playing" card above the TV list, and picking a TV from that
    // card did nothing: iOS moves the picture only for a player that is
    // actually PLAYING, and the hand-off player was created paused and
    // silent. Start it here (muted, so the phone makes no sound) and the
    // card shows the episode, and the pick moves the whole picture.
    player.isMuted = true
    if preparedPositionMs > 0, (player.currentItem?.currentTime().seconds ?? 0) < 1 {
      player.seek(
        to: CMTime(value: CMTimeValue(preparedPositionMs), timescale: 1000),
        toleranceBefore: .zero,
        toleranceAfter: .zero
      )
    }
    if player.timeControlStatus == .paused {
      player.play()
    }

    let picker = AVRoutePickerView(frame: .zero)
    picker.prioritizesVideoDevices = true
    picker.tintColor = .white
    picker.activeTintColor = .white
    picker.translatesAutoresizingMaskIntoConstraints = false
    NSLayoutConstraint.activate([
      picker.widthAnchor.constraint(equalToConstant: 96),
      picker.heightAnchor.constraint(equalToConstant: 96),
    ])

    pickerView = picker

    let title = UILabel(frame: .zero)
    title.text = "Choose your TV"
    title.textColor = .white
    title.font = UIFont.systemFont(ofSize: 16, weight: .semibold)
    title.textAlignment = .center
    title.numberOfLines = 1

    let hint = UILabel(frame: .zero)
    hint.text = "Your TVs appear in this list. Tap one to start."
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
    // 0.2.9: open the device list for the user instead of asking for a
    // second tap on the AirPlay glyph inside this panel. The delay lets
    // the panel finish presenting first.
    DispatchQueue.main.asyncAfter(deadline: .now() + 0.45) { [weak self] in
      self?.openRouteList()
    }
    result(true)
  }

  /// Hold the phone's screen on while a TV has the picture (0.2.9), and
  /// release it only if this plugin was the one holding it.
  private func holdScreenAwake(_ awake: Bool) {
    if awake {
      if !UIApplication.shared.isIdleTimerDisabled {
        UIApplication.shared.isIdleTimerDisabled = true
        holdsScreenAwake = true
      }
      return
    }
    if holdsScreenAwake {
      UIApplication.shared.isIdleTimerDisabled = false
      holdsScreenAwake = false
    }
  }

  /// 0.2.9 — ONE TAP TO THE TV LIST.
  ///
  /// iOS gives an app no way to list AirPlay receivers, so the app cannot
  /// show a TV list of its own; the system picker is the only place they
  /// appear. Tapping AniBee's AirPlay button used to open a panel that
  /// still needed the picker's own glyph, and only then the TV — three
  /// taps. This sends that glyph a tap as soon as the panel is up, so the
  /// next tap is the TV itself.
  ///
  /// The button inside `AVRoutePickerView` is private, so this walks the
  /// view for the control it contains. If a future iOS renames or hides
  /// it, nothing happens and the visible button still works: this can
  /// only ever save a tap, never remove one.
  private func openRouteList() {
    guard let picker = pickerView else { return }
    if let control = firstControl(in: picker) {
      control.sendActions(for: .touchUpInside)
    }
  }

  private func firstControl(in view: UIView) -> UIControl? {
    if let control = view as? UIControl { return control }
    for sub in view.subviews {
      if let control = firstControl(in: sub) { return control }
    }
    return nil
  }

  private func isAirPlayRouteActive() -> Bool {
    let route = AVAudioSession.sharedInstance().currentRoute
    return route.outputs.contains { $0.portType == .airPlay }
  }

  /// The name of the AirPlay receiver currently playing, e.g.
  /// "[LG] webOS TV UM6900PUA". nil when no TV is connected. iOS owns
  /// route discovery, so this reports the connected one; it cannot pick
  /// a different one on the app's behalf.
  private func currentRouteName() -> String? {
    let route = AVAudioSession.sharedInstance().currentRoute
    return route.outputs.first { $0.portType == .airPlay }?.portName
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
