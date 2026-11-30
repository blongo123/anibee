# AniBee

Personal iOS-only anime app. Miruro-linked, AniList-powered. Not for
distribution — built for one user, sideloaded with ESign.

Current build: whatever `version:` says in `pubspec.yaml` (0.2.58 as of
this writing); the release tag matches the version, e.g. `v0.2.58`.

## Browse

- **Home**: hero banner (tap → detail), Continue Watching (real resume
  positions, per-title remove, Clear All), **For You** (ranked from what
  the viewer watched and liked; a dislike hides that title and its
  relatives), **Recent Releases** (only today's episodes, shuffled, each
  one auto-previews muted YouTube-feed style — one video at a time),
  Trending, Top Airing.
- **Search**: title search + genre chips + Year / Status / Format
  filters, recent searches, AniList-backed results. Cards show the
  poster and the anime name only (no "Ep 7 • 9min left" line).
- **Collection**: My List (AniList / MyAnimeList statuses) + Continue
  Watching.
- **Schedule**: the airing calendar, from today out through the week,
  with countdowns.
- **Detail**: trailer preview inline via libmpv (media_kit) and a
  full-screen button; server picker above the synopsis; like / dislike;
  add-to-list; the episode list (below); per-episode comments; related /
  more like this.

## Watch

- **Watch screen**: inline player, series info, actions, comments,
  episode list.
- **Full-screen player** (YouTube-shaped): top row is autoplay on/off,
  closed-captions, AirPlay and the settings gear; centre play/pause with
  10 s skips; bottom row is More episodes, lock and the previous / next
  episode arrows with their EP labels.
- **Video settings sheet** (the gear): quality, speed, volume, sleep
  timer, aspect ratio, subtitle track, audio track (sub / dub), server,
  cast, AirPlay, picture-in-picture, lock controls. Nothing else is
  crowded onto the picture.
- **Gestures**: double-tap far left = −10 s, far right = +10 s on both
  the full-screen and the inline player, with a YouTube-style flash
  badge; vertical drag for brightness (left) and volume (right); pinch
  to zoom; swipe down to shrink into the mini box.
- **Subtitles**: the app's own overlay — font, size, colour,
  background, position, delay, preferred language, "subtitles on dub",
  and a CC button that turns captions on or off for subs and dubs alike.
- **Autoplay next episode** with a countdown and Up-next card, sleep
  timer (including "end of episode"), Skip Intro via AniSkip, and resume
  where you stopped.
- **Sources**: Miruro, AniKage, AniSuge and AnimeSama resolvers,
  preferred server with a fallback order, mirror rotation, debrid
  (TorBox / Real-Debrid) through the relay, and a download button for
  any episode.
- **Mini player**: floating box you can drag, expand or close. Only one
  video plays at a time — Recent Releases refuses to start while the
  mini box is playing.
- **Casting and continuity**: AirPlay to an Apple TV through the LAN
  relay in `packages/anibee_airplay` (the TV is handed the phone's LAN
  URL, never loopback), Chromecast through `cast_relay.dart`, and
  picture-in-picture through the native PiP bridge. The phone stays the
  remote.

## Library & device

- **Downloads**: real background downloads with quality choice,
  Wi-Fi-only, auto-delete watched, and a Downloads tab with progress.
- **Accounts**: AniList and MyAnimeList OAuth in an in-app web view, with
  list and progress sync.
- **Backup**: export / import watch history plus settings.
- **Notifications**: local airing-episode alerts.
- **App Lock**: 4-digit passcode + Face ID, with a lock screen.
- **Updates**: in-app check against GitHub releases, with skip-this-
  version.
- **Appearance**: Dark / Light / System, accent colour, text size,
  background, and navigation style (Liquid Glass / Blurry / Clear) plus
  navigation colour.
- **Tablet-aware**: width-driven grids, a side rail, and
  `test/tablet_layout_test.dart` guarding the breakpoints.

Design: Frost Glass style, dark mode default, **solid** dark cards in dark
mode (no glassy panels), liquid glass **only** on the bottom navigation
pill. Display name **AniBee**, bundle id `com.toji.anibee`. The in-app
logo loads from `https://raw.githubusercontent.com/sezkc16/anibee/main/assets/logo.jpg`
with the bundled `assets/logo.jpg` as fallback (home-screen icon stays
bundled — iOS rule). The nav bar lives in `MaterialApp.builder`
(`lib/app_chrome.dart`) so it survives tab pushes and hides itself only
on the player screens, the splash, the lock screen and dialogs.

## Build

Push to `main` → GitHub Actions builds the unsigned IPA
(`.github/workflows/ios.yml`, Flutter 3.47.7, Xcode latest-stable,
`flutter build ios --release --no-codesign`). The IPA is published as a
release asset tagged from `pubspec.yaml` (for example `v0.2.58`) and also
uploaded as a workflow artifact. Sign it with ESign and install.

Releases are cut by small `apply-0NN.yml` workflows: the patch is uploaded
as gzip chunks to the `lists-import` branch, the workflow rebuilds and
hash-checks it, applies it to `main` and pushes. That keeps every shipped
version reproducible from two commits.

## Remote fix system (M1)

Provider definitions (domains, endpoints, mirrors) live in ONE public JSON:
`https://raw.githubusercontent.com/sezkc16/anibee-config/main/providers.json`
(repo: `sezkc16/anibee-config`, public — the app repo is private, so its
raw URL would 404 without auth).

- The app fetches it on launch (5 s timeout), caches the last-good copy,
  and falls back to the bundled `assets/providers.json` when offline.
- `lib/services/provider_config.dart` — loader, mirror rotation
  (next Miruro mirror on failure), provider fallback (Miruro down → next
  enabled provider). Settings > About shows `Provider config vN • remote|cached|bundled`.
- The resolvers that consume it are `miruro_resolver.dart`,
  `anikage_resolver.dart`, `anisuge_resolver.dart` and
  `animesama_resolver.dart`, all behind `app_services.dart` with an 8
  minute stream cache so a re-open does not re-resolve.
- **One JSON fix updates every install:** domain/endpoint change → edit
  `providers.json`, bump `version`, every AniBee install picks it up on
  next launch, no app update. Big changes (redesign, stricter Cloudflare)
  still need an app update.

## Episode list (M1)

- Long anime (> 24 episodes): 5-column NUMBER grid (AniWaves style) —
  Sub & Dub filter, range dropdown (001-100, 101-200...), "Find number"
  search, grid/list toggle. See `lib/widgets/episode_list.dart`.
- Short anime: Miruro-style CARDS — thumbnail with "EP n" badge, title,
  2-line synopsis, date, subtitle icon; sort, watched/eye toggle, grid
  toggle; next-episode countdown bar at the bottom when ongoing.
- In the player, the same episodes become the **More episodes** carousel
  and the prev / next arrows.
- Sources stay plain default order (Miruro, AniKoto, AllAnime...),
  user-reorderable — no episode-count ranking.

## What's next

0.2.x has the watching part where it should be: any show, any server,
full-screen, on the TV, in the corner of another screen. The next
milestone is about never losing your place and never waiting on a spinner.

1. **Offline that actually works.** Season-at-once download queue,
   surviving an app kill, and playing straight off disk with an "Offline"
   badge when the network is gone. Downloads exist today; they need to be
   the thing you trust on a plane.
2. **Progress that syncs itself.** Push the episode and timestamp to
   AniList the moment an episode ends, pull lists and progress on launch,
   and settle conflicts with "farthest wins" so two devices can never
   rewind each other.
3. **Failover you never see.** If a stream stalls for more than a few
   seconds mid-episode, switch to the next server silently and land on the
   same timestamp. No dialog, no lost scene.
4. **Alerts that open the episode.** Airing notifications should deep-link
   to the watch screen with the new episode queued, not just announce it.
5. **A real Up-next queue.** Remember where you stopped per series and
   offer the next three episodes, YouTube-style, instead of only the one
   that follows.

Stretch: a tvOS companion that uses the same LAN relay, so the phone hands
the episode to the TV and stops being the screen.
