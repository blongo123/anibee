# AniBee

Personal iOS-only anime app. Miruro-linked, AniList-powered. Not for
distribution — built for one user, sideloaded with ESign.

Current build: whatever `version:` says in `pubspec.yaml` (0.2.6 as of
this writing); the release tag matches the version, e.g. `v0.2.6`. The
iOS build number keeps counting up (`+76` here) so an install always
replaces the old one.

Version numbers go up one step at a time, by request: 0.2.5, 0.2.6 …
0.2.9, then 0.3.0 … 0.9.9, then 1.0.0, and so on.

## What 0.2.74 changed

The hero poster fills the whole width, has no blur behind it, and the
page no longer bounces past the top of it.

0.2.73 made the poster big but kept it at about 80% of the screen
width, padded 16 pt on each side, with a blurred copy of the same art
filling the rest of the box. Blurry bands showed beside the poster.

The poster now runs edge to edge: full screen width, its own shape
(width ÷ height 0.70), starting below the AniBee bar so the bar never
covers it, and shown whole with no crop. The blurred copy and the
gradient wash over it are gone; the space around it is the plain page
colour. The hero is exactly as tall as the bar space, the full-width
poster and the title block below it.

Scrolling up now stops at the top. The home list clamps instead of
bouncing, so you cannot pull the page down past the top of the hero
and open empty space above it.

Untested on a phone here — no iPhone or iPad is available in this
environment.

## What 0.2.73 changed

Big hero posters again, still never cropped, and the bar still never
covers them.

0.2.72 showed the whole cover, but it shrank the art to fit a short
hero: the poster sat small in the middle of a black band, with empty
space above and below it. That is not what "show the whole poster"
should look like.

The hero is now as tall as the poster needs. Its height is worked out
from the poster itself: the art takes about 80% of the screen width,
the hero adds the wordmark bar above it and the title, labels and
buttons below it, and stops at 86% of the screen on a short phone so
the next row still peeks out. The poster box keeps the shape of the
artwork (width ÷ height 0.70, the shape of an AniList cover), so the
cover fills that box whole: no crop at the top, no crop at the sides,
no black band above or below it. A phone and an iPad both get the
biggest poster that fits under the bar.

## What 0.2.72 changed

Everything that comes from AniList loads quickly now, the hero shows the
whole cover, and the bars behave like YouTube's.

**Why the rest of the page was slow.** AniList allows 30 requests a
minute. AniBee was spending that allowance before the user asked for
anything: Home pre-loaded twelve anime pages as a guess, and "For You"
walked up to ten queries one after another. The request the user was
waiting for then came back rate-limited, the app waited out a cooldown,
and the blocks on screen arrived a minute late — which is why leaving
the page and coming back showed them, by then the answer was cached.
Three changes fix it: requests are paced to 24 a minute (under the
limit, so a rate limit should not happen at all), a rate-limited request
now retries once by itself, and the launch guesses are gone. "For You"
asks at most three titles, all at the same time. The detail page no
longer asks AniList twice for the same entry, and the random feed at the
bottom of Home starts with the page instead of when you scroll to it.

**The hero shows the whole cover.** It used to fill the box and crop the
top and bottom, and the top of a key visual is where the title logo
sits — behind the wordmark bar. The cover is now shown whole, under the
bar, over a blurred copy of the same art that fills the rest of the box.

**The bars work like YouTube.** Scroll down: the AniBee bar (logo,
bell, search) slides away and the navigation bar goes with it. Scroll up
even a little, or reach the top: both come back. Opening an anime or
changing tab always brings them back.

Untested on a phone here — no iPhone or iPad is available in this
environment.

## What 0.2.71 changed

Home opens faster, and the preview feed at the bottom is random now.

**Why the original AniBee opened faster.** Its Home page draws a list
that is stored inside the app, so the page is full on the first frame
and nothing waits for the internet. AniBee's Home waits for one feed
request before it draws any row, so on a fresh install the page is a
spinner until that answer lands. AniBee now keeps a copy of that feed
inside the app: the first frame is a full page, and the live answer
replaces it a moment later. Nothing else about the rows changed.

**The preview feed is random anime.** It used to list only the episodes
that came out today, so on a quiet day it stopped after four cards and
nothing more would load. It now asks AniList for a random page of titles
of any format — TV, movie, OVA, ONA, special — so it is different every
time AniBee opens. Scrolling to the end loads another random batch, and
a "More random anime" button under the last card always adds more.

Each card still plays by itself when you rest on it: muted, subtitles
on, never fullscreen, and it stops at the end of the episode.

Untested on a phone here — no iPhone or iPad is available in this
environment.

## What 0.2.70 changed

Turning the phone now picks the view.

**Landscape is the landscape view.** Turn the phone on its side while an
episode is open and the picture fills the screen with the player's
controls over it — the same as pressing full screen. Turn the phone
upright again and the picture goes back into the page. A page opened
while the phone is already sideways starts in the landscape view.

**The picture now fills the screen after a turn.** The rectangle the
picture is drawn in was read from the window's own box during the
build, which happens BEFORE the new window is laid out. After a turn it
therefore used the size the phone had a moment ago: a portrait-sized
picture centred in a landscape window, of which only a strip was visible
in the bottom-left of a black screen. It now takes the new window's size
directly, so it fills the screen at once.

Two smaller fixes come with it: closing the player with the phone still
sideways keeps the page in that shape (it does not jump back into full
screen), and a phone on its side no longer takes the iPad's side-rail
layout — only a real tablet does.

Untested on a phone here — no iPhone or iPad is available in this
environment.

## What 0.2.33 changed

The 0.2.32 changes did not fix the freeze. This build removes the two
things this app does around playback that the public AniBee repo (Toji's
build) does not do at all. Both are in the path that runs when an episode
opens.

**No second media player on the same stream.** The AirPlay helper built an
`AVPlayer` for the episode in `prepare()` and set/activated the app's audio
session — and the watch page calls `prepare()` for every episode it opens,
not only when a TV is used. So the phone ran two media stacks on one HLS
stream while mpv played it: the AVPlayer fetched the playlist, seeked to the
resume spot and held a video layer of its own. mpv's sound kept going from
its own decoder while its picture stopped. `prepare()` now only remembers
the stream; the player is built when a TV is really used (`showPicker()` and
`startHandOff()` build it themselves, so the TV button and the route picker
still work).

**The decoder is `videotoolbox-copy`, not `auto`.** On iOS the zero-copy
VideoToolbox path is the fragile one: a decoder that never delivers a frame
leaves the sound running and the picture on one frame. The copy path is what
this app's own PiP player and the Zeus builds use, and it is the value
media_kit recommends for iOS. Settings → Player still switches hardware
decoding off (then mpv decodes in software), and the picture guard still
falls back to software by itself.

Untested on a phone here — no iPhone or iPad is available in this
environment.

## What 0.2.32 changed

The picture stopped but the sound kept playing when an episode was opened.
The cause was found by comparing the code with the official public AniBee
repo (Toji's build, 2.5.0), which plays online episodes without this freeze.

**The app no longer seeks before the stream is ready.** Opening an episode
sought to the saved resume spot in the same breath as `open()`. A seek into
an HLS stream before mpv has loaded the playlist is the classic "picture
stops, sound keeps playing" (this app's own 0.2.29 note). The official app
never does it: it plays first and seeks later, only once the player reports
a real duration. This build does the same — the resume spot is remembered
and applied when mpv reports a duration (or playback is clearly running),
never within 20 s of the end, then verified once that it stuck.

**mpv gets a real stream buffer.** The official build plays with
`cache=yes` and `cache-pause=yes` (its own note: without them a gap
"freezes video while audio runs on"). This app never set them. They are
now written once before the first stream opens: 90 s readahead, a 96 MiB
cache, and a gap now pauses to buffer instead of leaving one frame on
screen with the sound running on.

Untested on a phone here — no iPhone or iPad is available in this
environment.

## What 0.2.31 changed

The picture is not moved any more — it grows.

Opening an episode and tapping full screen pushed a second page, flew the
picture through a Hero overlay, and turned the phone at the same moment. On
the phone libmpv then stopped painting: the sound ran on, the picture stayed
on one frame. Every build from 0.2.22 tried to wake the old surface up (a
seek, a `vid` reset, a pause/play, a hardware-decoder switch, the flight
itself) and none of them could work, because the picture had already changed
owner.

**One picture layer.** The episode is drawn once, by the watch page, in a
layer over the page (`_WatchScreenState._buildPictureLayer`). Its rectangle
is interpolated from the 16:9 slot to the whole window, so full screen is a
320 ms growth of the SAME widget. The player screen on top
(`FullPlayerScreen` with `pictureInPage: true`) draws only its controls, its
subtitles, its panels and its gestures, on a transparent route
(`FadePageRoute(opaque: false)`).

**Nothing is written to mpv.** `expandToFull` and the 0.2.30 pause/play
re-prime no longer run when the page owns the picture, and closing full
screen no longer stops and reloads the stream. The player is never touched,
so there is nothing for the picture to lose.

**What still works.** Play/pause, seek, speed, audio, quality, subtitles, the
side panels, the episode carousel, Skip Intro, PiP, Cast, AirPlay, the aspect
button and pinch zoom (the layer's `fit`/`scale` ARE the player's own
notifiers). The Hero flight and the flight shuttle are gone.

Untested on a phone here — no iPhone or iPad is available in this
environment.

## What 0.2.30 changed

Two things from the phone: the full screen still opened upright, and the
picture in it was still frozen (the landscape picture now sits in the
right place, so 0.2.29's layout work held).

**The player asks for landscape when the fade is done**

0.2.29 asked inside `initState`, which is the middle of the route
animation. iOS drops that request, so the screen stayed upright. The
request now runs 320 ms after the player opens, and if the phone is still
upright 450 ms later it is asked again, then once more with a single
direction (some devices only answer the second ask).

**The picture gets one pause/play on the new surface**

This is the change aimed at the frozen picture. The full screen's video
surface is built after `initState`; on iOS mpv can hand it the frame it
was on and then stop painting — sound goes on, picture does not. 450 ms
in, the player pauses for 120 ms and plays again, which makes mpv rebuild
its video output and paint a fresh frame. Nothing reloads, the position
stays, and the cost is one blink.

If the picture is still frozen after this, the answer is not in the
hand-over at all — the next step is to see whether the page's own picture
(behind the player) also stops, which the phone can show in one look.

## What 0.2.29 changed

**Full screen works the way it did in 0.2.69 (and the way YouTube does)**

The 0.2.22–0.2.28 attempts changed three things at once and none of them
fixed the freeze. This build puts back the code from the last builds that
did work together, as three separate pieces:

* **The picture flies.** The watch page's picture and the full screen
  carry the same Hero tag again (0.2.61–0.2.69, removed in 0.2.22), so
iOS moves one video texture from the small box out to the whole screen
and back. Nothing rebinds the picture to a second surface, so it cannot
stay on one frame with the sound still playing.
* **Full screen asks for landscape.** Opening the player turns the phone
sideways and closing it turns the phone upright, like YouTube's full
screen button. The watch page asks for no shape at all (since 0.2.28), so
only one screen owns the orientation and nothing fights it — no stripe in
the middle, no small picture in a corner.
* **One hand-off, no seek.** The player hands the running stream over with
the 0.2.69 call. The 900 ms seek "nudge" of 0.2.25 is gone: a seek into an
HLS stream can stall the picture while the audio keeps going.

**The full-screen button is back on the picture**

It sits at the right end of the bottom row, next to the gear, where
YouTube puts it. The gear menu still has "Picture → Full screen" as well.

## What 0.2.28 changed

**An episode no longer expands by itself**

The full-screen button sat on the picture, in the row a thumb lands on,
so opening an episode could expand it by accident. It is gone from the
picture. The full screen now lives in the gear menu on the video
("Picture → Full screen"), so it opens only when you ask for it.

**No part of the app holds the phone upright any more**

The watch page asked for portrait while the full screen asked for
landscape. The two requests fought over the shape of the window, and the
video was laid out for one shape while the screen was the other: that is
the small picture in a corner, the stripe across a black screen and the
picture that stopped moving. The app follows the phone in every screen
now, like the builds before 0.2.22. Turn the phone and the picture turns
with it.

**The picture is re-bound when the window changes size**

A turn of the phone now gives the video a fresh widget bound to the new
box, so the picture always fills the whole screen. It also waits one
frame before the full screen puts its picture up, so the two screens
never draw the same video at the same moment (that is how the picture
was lost, frozen, with the sound still playing).

## What 0.2.27 changed

**"Apothecary Diaries season 3 is completely muted" — found and fixed**

A newer source packs its sound into a SEPARATE audio stream, and the
video stream behind it carries no sound at all. The app expanded the
source's master playlist and played the video stream directly, so the
picture played and the phone stayed silent — at any volume, on any
server. That is why this one show was muted while season 1 and the other
shows were fine (they carry the sound inside the video stream).

The app now plays the master playlist itself when the sound is separate:
mpv reads the audio stream with the video, so the show has sound.

**The picture was small, in a corner, or a thin stripe, and did not
follow the window**

The video was drawn at the size the player's rendering surface reported,
not at the size of the picture. When the phone turned, that number went
stale, so the video drew small in a corner of a black screen (or as a
thin stripe) and never filled the window again. The picture box now uses
the video's own width and height, so it always has the right shape and
fills the screen in portrait and in landscape.

## What 0.2.26 changed

**The full screen could not turn, and froze**

- The episode page kept asking iOS for portrait while the full screen was
  open and asking for landscape. The two requests fought: the phone would
  not stay in landscape in the player, and every turn rebuilt the video
  surface — a frozen picture with the sound still playing. The page is now
  silent about the window shape while the player is up.

**The episode page opened as a player**

- The full-screen button moved from the top-right of the picture (right
  under the status bar, where most taps land) to the bottom row next to
  the gear.
- The full screen arms 1.5 s after the page opens, so the tap that opens
  an episode — or a tap while the page is still sliding in — can no longer
  expand the picture.

**Still some episodes with no sound**

- The player now asks mpv for a stereo downmix before a stream opens. A
  release with 5.1 audio (many dubs) can open silently on a phone: the
  audio output cannot open six channels.
- A few seconds after a load, the page checks whether the stream has any
  audio track at all. If it has none, it moves to the next provider once,
  at the same second, and says so ("No sound on X — trying Y").

## What 0.2.25 changed

**Faster, in five places**

- The app now loads what a tap is likely to open while you read Home: the
  whole hero row (six titles), the first two of the rows beside it, and
  the poster pictures of the hero and Trending. Opening an anime page is
  then instant instead of filling in block by block.
- AniList requests run eight at a time instead of four, and the wait
  after each answer is 20 ms instead of 90 ms. A page that asks for six
  things no longer pays half a second of queue on top of the network.
- A title's AniList id is remembered for the session, so the second visit
  skips the search step (it was two round trips before the page could
  even start).

**The episode page is a page**

- The tab bar, the status bar and portrait come back on entry, and again
  after the full player closes and after a Sub/Dub switch. The resume
  path (Continue Watching / Watch Now) used to leave the bar hidden, so
  the episode page read as the full-screen player.
- "Is this a tablet?" now looks at the SHORT side of the screen. A phone
  held sideways is ~844 pt wide and was treated as an iPad, so the page
  refused to turn back to portrait and the 16:9 picture filled the screen.

**The full screen**

- The turn to landscape and the immersive switch now wait for the fade to
  finish (~320 ms). They used to run while the route was still animating,
  which is how iOS ended up with a stale video surface: frozen picture,
  sound still playing.
- Opening the full screen no longer writes the volume, the playlist mode
  and a play() into a stream that is already playing. It only takes the
  surface.
- 900 ms after the handover, one seek to the second already playing makes
  mpv paint a fresh frame on the new surface. Nothing about `vo` / `vid`
  is written (that is the 0.2.11 freeze).

**The silence**

- After every load, the player checks its audio: volume not 0, and a real
  audio track picked. A dub stream whose sound sits in a separate HLS
  group could open with no track at all and play silently; the player now
  picks the first real track, or lets mpv choose again.

## What 0.2.24 changed

- **Home no longer depends on one server.** The hero, Trending Now,
  Popular This Season, Top Rated, Top Upcoming and Trending Movies all
  came from a single host (`api.animetsu.site`). When it answers
  nothing — down, rate limited, or blocked on the phone's network —
  the whole page stayed on the hero spinner and only "Airing Soon"
  appeared, because that row is AniList. Home now asks AniList for the
  same six rows in the same order when the catalogue host does not
  answer, so the page fills. A real catalogue answer still replaces it
  as soon as it lands.
- **The hero says what happened.** If both sources fail, the hero shows
  "Couldn't load the home feed — Check your connection" and a Try again
  button instead of spinning for ever.
- A failed request can no longer end the load in silence: the load is
  guarded, retried (3 attempts), and the fallback runs behind it.

## What 0.2.23 changed

0.2.22 did not fix the phone. This time the three reports were traced
back through the earlier builds to the code that really runs.

- **The Dub button in the player could never work.** The player re-asked
the app for an episode but the request carried the episode only: the
audio the user picked was dropped, and the resolve used the episode
page's own choice — still "Sub". The player then renamed that same
Japanese stream "Dub". The audio now travels with the request, and the
label follows the audio that really came back; a dub-less episode says
"This episode has no dub — playing with subtitles".
- **The freeze was a repair timer, not the decoder.** 0.2.11 added a
watchdog that read the video texture every 3 seconds and, when iOS had
not filled it in yet, wrote mpv's `vid` off and on again as a "repair".
Writing `vid` rebuilds the video output on the frame it sits on: the
picture stays frozen while the audio plays. That is the freeze, and it
fired on a healthy picture too. The timer is gone; nothing writes `vid`
during playback now. (0.2.22's `hwdec` and `Hero` changes stay.)
- **A landscape phone came back to a landscape page.** The player asks
for landscape and hands every orientation back when it closes. A phone
still held sideways kept the episode page in landscape, where the 16:9
picture fills the width and the page reads as the player. The page now
asks for portrait again whenever the shape changes, and it states that
the tab bar is on screen for every way into it.

## What 0.2.22 changed

Three reports from the phone: it went full screen on its own, the full
screen froze, and the Dub pill did not switch the audio.

- **A download opens the episode page, not the player.** Tapping a
  downloaded episode jumped straight into the full-screen player — the
  only place left that did. It now opens the same page as an online
  episode: picture inline at the top, the episode and its actions below.
- **The episode page is a page.** It keeps the tab bar (the reference
  screenshot has it) and it asks for portrait on a phone, so a sideways
  phone cannot make the 16:9 picture look like a full screen. Tablets
  keep every orientation.
- **The frozen full screen.** Two causes removed. (a) The picture was
  handed between the page and the player with a `Hero` flight, which
  draws the same mpv texture a third time while the route moves — the
  picture could stay on its last frame after landing while the audio
  went on. The flight is gone; one `Video` widget draws the texture.
  (b) Opening the player re-wrote mpv's `hwdec` setting over a running
  stream, which rebuilds the decoder and the video output. The setting
  is now written just before the next stream opens, never over a
  playing one.
- **Dub that says what it does.** Every source tries the dub and then
  falls back to the sub silently, so the pill could read "Dub" while
  the episode still spoke Japanese. A stream now carries the audio it
  really plays (`ResolvedStream.audio`, filled by the Miruro and
  Anikoto chains), the pill follows it, and a switch to a dub that does
  not exist says "This episode has no dub — playing with subtitles"
  instead of pretending.

## What 0.2.21 changed

Aim: the page should look like animetsu's — full the moment it opens.

- **No grey banner hole.** The banner box paints the poster at once (it
  is already on the phone, from the card that was tapped) and the wide
  banner fades in over it.
- **The trailer card has a picture at once.** It showed the wide banner,
  so it stayed a dark box with the red play badge. It now uses YouTube's
  own small still (about 15 KB) for the trailer.
- **Pictures are decoded at the size they are drawn.** `NetImage` used a
  flat 700 px for every picture — a 54 pt cast photo, a 40 pt face and a
  96 pt thumbnail all cost ten times the pixels they needed, dozens per
  page. The decode now follows the box (120–900 px).
- **The hero decodes at 900 px**, not at the cover's full size.
- **The first two trending titles are fetched after Home lands**, so the
  page is ready when one of them is tapped.

## What 0.2.20 changed

Three speed reports: My List slow, the anime page grey until you leave and
come back, and episode stills showing the cover until the same trip.

- **The anime page is ONE request.** It used to ask AniList five separate
  times (media, overview facts, stats, characters/staff, more like this)
  through a queue of two. One query (`detailBundle`) now carries every
  field, so the banner, trailer, cast, related and more-like-this blocks
  land together instead of one by one.
- **The page starts loading on the tap.** `_openAnime` fires the bundle
  and the episode-still request while the page animates in.
- **Pictures are pulled ahead.** The banner, cast photos and
  recommendations from that answer are fetched into the disk cache at
  once; parallel downloads went from 6 to 10, the per-image timeout from
  20 s to 10 s, and a failed picture is retried after 4 s instead of a
  minute — that was most of the "everything grey, then fine later".
- **My List is not held behind the filter fill-in.** `enrichLibrary` (a
  second round trip for Format / Status / Country) runs in the
  background, and a failed pull now retries once by itself instead of
  waiting out the 15 minute window.
- AniList lanes went from 2 to 4, so the requests beside the page (the
  season chain, the rows) do not queue behind it.

## What 0.2.19 changed

Three reports: the logo moved with the page, Home opened on the old
anime, and the app felt slow.

- **The wordmark is locked at the top.** It already sat at a fixed spot
  but had no surface of its own, so the moment the page scrolled the
  logo was floating over the posters underneath it. It now draws its own
  page-coloured bar; the rows slide beneath it and it never moves.
- **Home opens on the real feed.** Every row (and the movies row) used
  to fall back to the bundled catalogue until the feed answered, so the
  app showed old titles first and swapped them a second later. That
  fallback is gone. The feed the last session saved is painted on the
  first frame (`AnimetsuService.cachedHome`, no network), and the fresh
  answer replaces it when it lands. While there is nothing to show yet
  the hero shows a quiet spinner and the rows stay hidden.
- **A feed that never arrived now retries by itself** (twice, 4 s apart).
  Before, Home stayed on the bundled list until the app was killed and
  reopened — that is why a restart "fixed" it.
- **Faster launch.** Flutter's `IndexedStack` builds every child, so all
  five tabs used to start their own work at launch. A tab is now built
  on its first visit and stays alive after that. The hero's 5 s carousel
  no longer rebuilds the whole page (dots only), the bundled catalogue is
  no longer rebuilt several times per frame, and Home's extra AniList
  "trending movies" request at launch is gone.

## What 0.2.18 changed

Two reports: a "new version" popup on launch, and a login window that
would not scroll.

- **The launch popup is gone.** The app checked another project's public
  GitHub releases on every cold start, so it always offered a build the
  user does not have. The check and its dialog are removed; AniBee now
  changes only when a new IPA is installed.
- **The MyAnimeList / AniList login is a full-screen page.** It used to
  open in a bottom sheet; on iOS the sheet's own drag held the first
  vertical touch, so the provider's page never scrolled and the password
  box and the Login button stayed off screen (worst on a tablet). The
  login page now fills the screen with a back arrow, the page scrolls
  normally, and the "paste code" line and Close stay at the bottom.
- On a wide screen the page is centred in a readable column (max 900).

## What 0.2.10 changed

One request: the dub did not work on the TV.

- **The TV plays the audio the phone is playing.** A hand-off carried
  the caption language only, so the television chose its own audio: a
  stream with both languages played the Japanese track while the phone
  had the dub. The audio language (and the track's name) now travels
  with the hand-off, the native player selects that track of an
  `.audible` group, and the relay moves the `DEFAULT` flag of a
  multi-audio HLS playlist to the dubbed rendition.
- **A Sub → Dub switch keeps the TV.** The episode is re-resolved in the
  new audio, so the hand-off session ends on purpose; when it was
  playing on the TV, the new stream is sent back to the same TV instead
  of leaving the picture on the phone.
- **The audio track picker follows the TV.** Choosing an audio track in
  the player's own panel while the TV has the picture sends that choice
  to the television too.

## What 0.2.17 changed

One report: My List's filter sheet only showed Genre and Year.

- **Format, Status and Country now fill in.** Titles that came from
  MyAnimeList (or the bundled catalogue) had no format, airing status or
  country stored, so those three blocks had nothing to offer. My List now
  asks AniList for them once, in batches, and keeps them with the list —
  the five blocks appear together.
- **The MAL list carries the format and the airing state.** A MAL title
  now arrives as TV Show / Movie / ONA / OVA / Special and as Finished or
  Airing, without waiting for the AniList lookup.
- Country still comes from AniList only: MAL does not report it.

## What 0.2.16 changed

One request: the funnel on My List now opens the site's filter sheet.

- **Format, Status, Country, Genre and Year**, each a block you can
  fold, each option with the number of titles that carry it. Nothing is
  picked at the start, so My List opens on the whole list.
- Every block is a multi-pick: TV Show and Movie together, Airing and
  Finished together. All picked blocks must match at once.
- **A value that no title in the list holds is not offered at all.** A
  list with no OVA never shows OVA; the same for Movie, TV Show, a
  status, a country, a genre or a year.
- Status offers the two the user asked for: **Finished** and **Airing**.
- **Country comes from AniList's `countryOfOrigin`**, now carried on
  every title (and saved with the list). Japan is the normal case; a
  Chinese, Korean or Taiwanese title lands in its own country instead.
- Counts are taken over the whole list, and a tap applies to the grid
  behind the sheet at once. "Clear all" appears once anything is picked.

## What 0.2.15 changed

One request: the funnel in the search bar.

- **The search field has the site's funnel in its right corner.** Tap
  it: the search card closes, the keyboard goes away, and the app lands
  on Browse — the same place the little bar under the field goes.

## What 0.2.14 changed

One request: the top artwork, My List, and the schedule in the bar.

- **The hero art is the site's art.** Home's big top picture used the
  wide AniList banner (1900x400). A tall hero shows only about a fifth of
  that strip, so the art looked zoomed in and was upscaled — the "low
  quality" on screen. It now uses the title's portrait cover, the same
  picture animetsu paints, cropped to a hero that is 0.53 of the screen
  height (the site's size).
- **Every hero slide uses the same art as its poster** — the list no
  longer prefers titles that happen to have a banner, so no slide shows a
  different picture from the one below it.
- **Collection is My List.** The third bottom destination now reads My
  List with the site's bar-chart icon. The page has icons in every list
  pill (All / Planning / Watching / On hold / Dropped / Finished /
  Rewatching), and under them the site's three controls: a funnel that
  filters by format, "Sort by", and an arrow that flips the order.
- **Schedule is in the bottom bar** (second destination, before Browse),
  where animetsu keeps it, and no longer in Home's top-right corner.
- **Downloads left the bar.** The site has no Downloads destination;
  downloads stay one tap away in Settings → Downloads.

## What 0.2.13 changed

Search is now the small animetsu card, and the bottom bar says Browse.

- **The card is small.** It sits near the top of the page, is only as tall
  as its answer needs, and the page behind it is blurred. With nothing
  typed it is one line: "What do you wanna watch today?".
- **The magnifier becomes an X.** While the card is open on Home, the
  top-bar magnifier turns into an X. Tap the X to close the card and the
  magnifier comes back.
- **The little bar under the field goes to Browse.** Tap the short line
  under the search field: the card closes and the app lands on Browse.
- **The bottom bar now reads Browse** (grid icon) where it used to read
  Search. The page it opens is the same catalogue page as before.

## What 0.2.12 changed

One request: search should open as a pop-up, like animetsu.

- **The magnifier opens a search sheet.** Home and every title page now
  have the magnifier in their top bar. Tapping it opens a sheet over the
  page: a text field, then results underneath, and an X to close. The
  field is ready to type into at once.
- **Nothing loads until you type.** The sheet asks for an answer only
  after two letters, then one request per pause in typing (220 ms). It
  does not load a catalogue first — that was the "always loaded"
  feeling.
- **The results look like the site's.** Poster, title, then
  "TV Show · 24 Episodes · FINISHED" and "Fall 2023". The answers come
  from animetsu's own search; AniList stands behind it when that answer
  is empty or unreachable, so the sheet still works on a bad connection.
- The Browse tab stays as it was: the full catalogue page. The pop-up is
  the quick search.

## What 0.2.11 changed

Five reports: the wrong Home rows, no episode pictures, dead season taps,
a black full screen, and an app that felt slow.

- **Home is the site's Home.** The rows now come from animetsu's own
  feed (`api.animetsu.site/api/home`), in the site's order: Trending
  Now, Popular This Season, Top Rated, Top Upcoming, Trending Movies.
  The old rows asked AniList for a single sort order and could keep a
  stale answer, which is why the page showed titles nobody was watching
  any more.
- **Every episode has its own picture.** The still comes from animetsu's
  episode list (`img`, a screencap per episode), with title, short
  description and air date. AniList's few `streamingEpisodes` stills and
  the poster stay as the fallback only.
- **A season tap always opens that season.** Both the "Next season" card
  under the episodes and the season tiles on the Related tab switched
  only after an AniList round trip, and did nothing when that answer was
  slow or empty. The page now opens from the season data already on
  screen, and the full entry fills in behind it. Animetsu's own season
  list is the fallback.
- **Full screen keeps the picture.** Opening the episode full screen
  re-opened the stream the page was already playing: the output went
  black while the sound continued, and the episode restarted. The same
  stream is now handed over without a reload, the watch page stops
  drawing its own copy of the video while the full player is up, and a
  watchdog rebuilds a dead video output at the same second.
- **Faster.** One request paints Home instead of four; the Kitsu episode
  request is skipped when animetsu already answered; episode stills and
  metadata are cached on disk; artwork downloads run six at a time
  instead of forty.

## What 0.2.9 changed

Three requests.

- **The captions look like the TV's.** White words, bold, no black box,
  a thin dark edge, 20 pt, at the bottom — the look the user pointed at
  in a photo of the TV. The app's own overlay is set to it once per
  device; the subtitle panel still changes any part of it.
- **Captions are not late any more.** The app silently started every cue
  200 ms late — its own default `sub-delay`, sent to mpv on the phone and
  applied to the WebVTT the relay serves to the TV. That default is now
  0, so phone and TV land on the same word; the Delay slider is still
  there for a source that really is off.
- **One tap to the TV, and the phone stays usable.** The AirPlay button
  now opens the system device list straight away, so the next tap is the
  TV itself, and picking it starts the hand-off. While the TV plays, the
  phone's screen no longer goes dark (the idle timer is held off), the
  player shows a "Playing on <TV>" card with a Stop button instead of a
  black picture, and the hand-off is no longer ended when the player or
  the episode page closes — the user can browse the app while the
  episode runs on the TV.

## What 0.2.8 changed

Two requests.

- **The TV can be picked from the phone's own "Now Playing" screen.**
  Before, the AirPlay hand-off player was built only after a TV had been
  chosen, so a pick made in the Lock Screen / Control Center card found
  no player to move and the phone stayed on its own sound; the in-app
  AirPlay button was the only way. The player now exists (paused, muted)
  as soon as an episode is prepared, the route is re-checked for two
  seconds after a pick (iOS reports the old route for a moment), the
  hand-off works with the app in the background, one rebuild is tried
  before giving up, and the phone's live position is sent along so the
  TV continues where the viewer is instead of at 00:00.
- **Home and Browse list the same anime as the site.** Browse used to
  show only AniBee's own 39 bundled titles until a word was typed;
  animetsu opens `/browse` on a full AniList list ("Sort: Popularity",
  5000 titles). Browse now asks AniList for that list at once, with a
  Sort pill (Popularity / Trending / Top Rated / Newest) beside Year,
  Status and Format, and those filters narrow the list with no search
  word. The bundled list stays only as the offline fallback. Home's
  "Trending Movies" row now uses the trending order of MOVIE titles,
  which is the row the site shows.

## What 0.2.7 changed

Six fixes from one phone-and-tablet report.

- **The next season sits at the bottom of the episodes.** The episode
  page ends with a "Next season" card — the next season, or the movie /
  OVA that continues the story — with its cover, its release date and
  its episode count. One tap opens it.
- **A finished season carries on by itself.** When the last episode of
  a season ends — inline on the phone, in full screen, or on the TV —
  the next season's first episode starts, when autoplay is on.
- **AirPlay goes on to the next episode.** iOS clears the "picture is on
  the TV" flag when an item reaches its end, and the app read that as a
  lost route: it dropped the TV session, put the picture back on the
  phone and replayed the episode that had just finished. An ended item
  now HOLDS the session open for a minute, so the next episode replaces
  the item on the same player and the TV keeps playing.
- **Captions reach the TV when this device has none selected.** mpv
  picks a subtitle track per device, so a tablet could sit on "auto"
  with nothing chosen while the phone had one — and the TV was handed no
  captions at all. The stream's own caption file is used in that case,
  and the caption track is selected again once the TV owns the picture.
- **Captions look the way they were asked for:** bold white words with
  no background box, on the phone and on the TV. A device that still had
  the old black box is moved over once.
- **Nothing is cut off.** Posters no longer print a title on the art (the
  tile cropped it) and the title under a poster gets two lines; the
  episode pills wrap instead of hiding "Download" past the screen edge;
  grid cells are tall enough that one row cannot sit on the row below;
  and the pages keep more room under the last item for the navigation
  bar.

## What 0.2.6 changed

0.2.6 is built from a full capture of animetsu.site (every page saved
as HTML, including the sheets and the small player). Each screen below
was compared with that capture, item by item, and only the differences
were changed.

- **Home rows are the site's, in the site's order**: Trending Now,
  Popular This Season, Top Rated, Trending Movies and Top Upcoming.
  "Popular This Season" asks AniList for the season airing now;
  "Top Upcoming" asks for titles that have not started yet, most
  anticipated first. Each row's arrow opens the same 40-title grid.
- **My List** now has the site's seven pills — All, Planning, Watching,
  On hold, Dropped, Finished, Rewatching — a "Sort by" pill
  (Recently added, Title A–Z, Score, Year) and the site's empty state
  ("Nothing here yet :("). On hold and Rewatching are real list states
  now: they can be picked on an anime page and they sync to AniList
  (REPEATING).
- **Settings** got the site's pill strip under the profile: Account,
  Playback, Servers, Downloads, App. It filters the page; every row and
  every handler is unchanged. Rows the site explains with a grey line
  now have one (skip intro, autoplay next, theme, preferred server,
  download quality, auto-delete, Face ID, passcode, import).
- **Schedule** matches the site: "Estimated Schedule", a live
  "(GMT-05:00) 12/10/2026, 12:49:01 PM" line, 21 two-line day pills
  ("Sun" over "Nov 29"), one bold time header per air time, and
  "Ep 11 aired at 07:31 AM" / "Ep 7 airing at 02:00 PM" wording.
- **The episode page** follows the site's order: episode title, a grey
  meta line, a two-line description with "...more", then the six
  action pills Watching · Dub · Server · Download · Share · Report, the
  orange server hint, the comments prompt "What do you think about the
  story progression?", the pill tabs, and "N Episodes" with a grey
  "Recently Updated" tag on an airing series and a "1 - 50" pager.

Known gap: the site's episode meta line shows a view count and the site
labels a dub with a DUB badge; AniBee has neither a view counter nor a
dub flag from the schedule, so those two are not invented.

## What 0.2.5 changed

animetsu's look now covers every page that was still using the old blue
and frosted style. The anime page, the episode page, Home, the You tab
and Settings already had it in 0.2.4.

- **Browse** (search): flat black page, a grey rounded search bar, grey
  genre chips that turn into a white pill when selected, plain recent
  search rows with hairline dividers, and the Home card shape for
  results (poster, grey meta line, white title). The "see all" grid
  matches.
- **Schedule**: day pills with the selected day in white, then one flat
  card per airing episode (poster, white title, grey "Ep N · 09:00",
  green countdown for the next 24 hours).
- **My List**: status pills with a white selected pill, the Home poster
  grid, white empty-state button.
- **Downloads**: flat cards, white progress bar, grey icons.
- **Sources**: plain rows with hairline dividers and a white/grey
  switch.
- **The player**: white play disc, white progress bar and time text,
  flat dark menus for episodes, volume, server, quality, subtitles and
  audio, a flat Cast panel, and a flat Player Settings page. No control
  or gesture was removed.
- **Shared pieces**: buttons, chips, cards, the comments box, the server
  sheet, the toast, the premium picker, the lock screen and poster
  progress bars lost their blue accent, blur and shadows.

## What 0.2.4 changed

animetsu's look now covers the whole app, not only Home. Version numbers
restart at 0.2.4 by request; the build number is 74.

- **The anime page** (tap any poster): back arrow with bell and search
  over flat black, a wide banner artwork with rounded corners, then the
  poster beside the status pill (green AIRING), the title, and the chips
  "TV Show / Fall / 2026". Synopsis in white, then a white "Watch Now"
  pill with round buttons for My List, share, AniList and MAL. The tabs
  Overview / Episodes / Related / More like this are plain text with a
  white underline.
- **The episode page**: full-width artwork at the top, then the round
  poster, the title and a white "Add to List" pill. Flat dark action
  pills (like/dislike, Dub, Server, Download, share). An orange server
  hint you can close. A flat Comments block. Episode tabs as pills, then
  "N Episodes" with two square sort/retry buttons and episode cards that
  look like animetsu's: small thumbnail with an "Ep N" badge, title and
  grey description.
- **The You tab**: a big round avatar with the name and "Sign in
  required", three stats (minutes watched, episodes watched, total
  anime), History and Watchlist blocks with "View all" pills and
  "Nothing's here yet", then Settings.
- **Settings**: flat black rows with hairline dividers instead of
  frosted cards. Every option and toggle is unchanged.
- No blue accent colour is used on these pages any more: white text,
  grey secondary text, #1C1C1F surfaces.

## What 0.2.69 changed

Home is animetsu's page now, with animetsu's data.

- **The hero fills the top of the screen.** The banner art runs edge to
  edge behind the wordmark, the title sits on the artwork, and the
  labels "TV Show", "AIRING" (green), and the year sit under it. Below
  them: one white "Watch Now" pill and a round "+" that puts the title
  on Plan to Watch. Page dots under the hero instead of counters on it.
- **All the anime below are real rows now.** "Trending Now", "Popular",
  "Top Rated" and "Newest" come from AniList in AniList's own order —
  not from a local list re-sorted by year or score. Each row has the
  thin arrow animetsu uses, and the arrow opens that row as a full grid
  of 40 titles.
- **One card shape.** Poster, then the small grey line ("TV  •  2024")
  over two lines of title. The Airing Soon card shows its countdown in
  the same line ("EP 12 · in 2d 4h").
- **The tab bar and poster grid are gone.** They are replaced by the
  rows above; Continue Watching, For You, Airing Soon, Movies and the
  live release feed stay, in that order.
- Offline, each row falls back to the bundled catalogue, so Home is
  never empty.

## What 0.2.68 changed

Two things: the bar, and the Home page.

- **The navigation bar looks like animetsu's.** One flat surface across
  the full width, a hairline along the top edge, icon over label for
  every destination, white for the current tab and grey for the rest.
  No pill, no blur, no floating margin. It is the default style;
  Settings → Style → Navigation style still offers the old pill shapes.
- **The bar comes back when you leave a show.** The bar was hidden with
  a running number that each screen raised and lowered. One missed
  lower (a failed clean-up, a double hide) left the number above zero
  for the rest of the session, and the bar never returned. Each screen
  now hides under its own name, and the counter is cleared whenever the
  app is back on a tab. The bar is also restored at the START of a
  screen's close, so a failure later in that clean-up cannot keep it
  away.
- **Home wears the animetsu look.** The genre chip row is gone — the
  wordmark is followed by artwork. Section titles are plain white text
  ("Continue Watching", "For You", "Airing Soon", "Movies") instead of
  uppercase labels with an accent bar. The NEWEST / POPULAR / TRENDING /
  TOP RATED tabs are plain labels with a short accent line under the
  active one. Posters are rounder, carry no score badge, and read meta
  line (year • episodes) above the title, two lines of title below —
  the animetsu card.

## What 0.2.67 changed

Five fixes from one report, plus a look pass:

- **The next episode now follows the TV's end.** The TV's "finished"
  event is reported even when the route flag never flipped, and the
  full player and the episode page both start the up-next card fresh —
  the phone's own player is paused while a TV plays, so its "3 s before
  the end" trigger never fired and the TV stopped between episodes.
- **The TV button works when the device list says "Not Playing".** iOS
  moves the PICTURE only for a player that is actually playing, and the
  hand-off player was created paused and silent — so the list showed
  "Not Playing" and picking a TV did nothing. The player now plays
  muted while the list is open, so the card shows the episode and the
  pick moves the picture. A TV picked with nothing registered says so
  instead of doing nothing.
- **Captions look like Crunchyroll's.** The TV's own settings put a
  black box behind every line; a WebVTT `STYLE` block now travels with
  the caption track and asks for bold white words with a dark edge and
  no box. The phone's captions default to the same look (bold, no box)
  once, on update — Settings → Player still overrides it.
- **The Delay setting reaches the TV.** Cue times are shifted by the
  same Delay the phone's player uses, so both pictures agree.
- **Watching resumes where you stopped.** The inline player's `startAt`
  seek was dropped by mpv right after opening (it now re-applies once),
  Sub ↔ Dub and another server keep the exact second (the TV's one when
  a TV has the picture), and the TV's position is stored when its
  session ends — Continue Watching no longer starts from the beginning.
- **Look and feel** (Animetsu reference): 20 px cards, soft lift under
  dark cards, bolder titles, 16 px posters and tiles, a gentler press
  dip and a slightly slower page fade; poster and thumbnail images sit
  in their own repaint layer.

## What 0.2.66 changed

0.2.65's captions never reached the TV. One thing was wrong, and it was
enough to hide every caption:

- **The relay served a playlist that had nowhere to put captions.** In
  HLS only a MASTER playlist can declare caption tracks, and every
  source hands the app the best VARIANT (a media playlist) instead of
  the master. The relay served that variant at `master.m3u8`, so the
  caption track was silently dropped and the TV received the episode
  with no captions at all. The relay now wraps such a source in a
  one-variant master (`v.m3u8`) that carries the caption rendition, so
  the television really does receive one.
- **ASS/SSA subtitles convert now.** Several sources ship `.ass`, which
  0.2.65 refused outright — those episodes now get captions too (the
  dialogue is kept; styling, fonts and positions are dropped).
- **The caption track is selected when the TV player is READY.** The
  selection used to run while the item was still loading, where iOS has
  not built the caption list yet, so it did nothing. It is re-applied
  once the item is ready, and iOS no longer overrides it with the
  device's own language preference.
- **Offline downloads can send captions too** — the caption file is read
  from the phone instead of downloaded for those.
- **A failed hand-off now says why**, from what the relay itself saw:
  "your TV never asked this phone for the video" (both devices are not
  on the same Wi-Fi) versus "the source refused this phone" (HTTP
  status). Those two need opposite fixes and looked identical before.

## What 0.2.65 changed

Subtitles on AirPlay, and one tap to play on a TV that is already
connected.

- **Captions reach the TV.** mpv draws subtitles in a Flutter overlay,
  which cannot appear on a television — so every episode handed over
  played without captions however they looked on the phone. The relay
  that already serves the episode to the TV now publishes the caption
  track on screen as a WebVTT subtitle rendition inside the HLS master
  playlist, and the TV renders the captions itself. `.srt` and `.vtt`
  tracks are converted on the way in; a track that cannot be expressed
  as WebVTT (ASS/SSA, encrypted) still plays on the phone only. With
  captions off, the TV gets none — as before.
- **The TV picks the caption track automatically.** The native side no
  longer requires a language match to take a caption track: a stream
  with exactly one caption rendition shows it, whichever language the
  TV itself is set to.
- **One tap when the TV is already connected.** The TV button used to
  open Apple's device list every single time, even with the TV already
  picked — so "play on my TV" read as "choose a TV again". A connected
  TV now gets the episode straight from the tap, captions included,
  and the app shows the TV's own name ("Playing on [LG] webOS TV …").
  With no TV connected it opens Apple's list, which is the only place
  iOS lets a TV be chosen.

0.2.64 never produced an installable build: it shipped a compile error
(a handler called with no argument after `closed` started carrying the
TV's position), so the build died at the analyse step. That is fixed
here, so this release carries the end-of-episode AirPlay fix as well.

## What 0.2.64 changed

AirPlay, at the end of an episode. While a TV had the picture the
phone's own player sat paused at the moment it handed over, so it never
noticed the episode ending: the TV's session stopped and the phone
restarted the same episode with its sound still going out over AirPlay —
picture on the phone, music-note screen on the TV.

- **The TV is asked what happened.** The native player now reports the
  end of the episode, and where it ended, instead of silently running
  out.
- **The next episode goes to the same player.** It is swapped in rather
  than rebuilt, so iOS never drops external playback: no music-note
  screen, no doubled audio, picture and sound both stay on the TV.
- **Autoplay keeps going.** With autoplay on the countdown runs and the
  next episode loads onto the TV; with it off the Up-next card waits on
  the phone exactly as it does locally. Continue Watching and the
  AniList progress push both record the finish.
- **Stopping AirPlay lands where the TV was.** Turning the TV off, or a
  lost route, resumes the phone at the TV's position instead of at the
  start of the episode.

## What 0.2.63 changed

The "feel built, not rendered" pass. Two references: YouTube Plus
(YTLite), whose most-loved feature is simply the phone answering your
finger, and animetsu, whose pages react to a press before they move.

- **Haptics everywhere.** A light tap when a poster opens, a tab changes
  or the player folds away; a firmer knock when a seek lands or
  hold-to-2x engages; one heavy buzz on failure. Nothing fires during a
  drag — the buzz comes when the seek lands, not on every frame.
- **Posters press back.** A card dips to 96 % under the finger and
  springs back. It is a transform, so the grid never shifts and no
  layout code changed.
- **One switch.** Settings → Player settings → Haptic feedback (on by
  default). Turning it on ticks once so it proves itself, and the value
  travels with backup/restore.

## What 0.2.62 changed

Everything here is about one thing: the app should open and fill in like
YouTube, not like a website on a bad connection.

- **Artwork is never downloaded twice.** Every cover, banner, still and
  avatar is kept on the phone after it is seen once, so Home, Search,
  Collection and Detail paint from the device. Before this, a cold launch
  re-fetched every poster on screen — dozens of round trips before a page
  looked finished.
- **The first frame comes before the housekeeping.** Notifications,
  download cleanup and progress sync used to run *before* `runApp`, so
  the splash sat there while they worked. They now run after the UI is on
  screen; a failure in any of them is caught instead of stalling launch.
- **AniList answers survive a restart.** The last good reply for each
  query is kept on disk. Younger than 10 minutes it is used with no
  network at all; older than that it is shown immediately and refreshed
  quietly behind the screen, so no row is ever empty waiting on the wire.
- **Shorter splash.** 300 ms hold once the app is ready (was 620 ms) and
  a 180 ms fade (was 260 ms).
- **Continue Watching starts sooner.** It waited up to 8 s for the season
  chain to resolve before playing; the wait is 1.5 s now and playback
  goes ahead without it.
- **Search answers in about a fifth of a second** (220 ms debounce, was
  400 ms).
- **Dead links are not retried on every rebuild.** An image URL that
  fails is remembered for a minute, so one broken cover costs one
  request, not one per frame.
- **The logo is bundled**, not a remote fetch that 404'd on every launch.

## Speed rules

Standing rules for every future update, so the app never drifts back to
feeling slow:

1. **Artwork comes off the disk.** Anything showing a picture goes
   through `FastImage` (→ `ImageDiskCache`), never a bare `Image.network`:
   a second look must cost no network at all.
2. **Nothing blocks the first frame.** `runApp` runs as soon as settings
   and services exist. Notifications, pruning, resume and sync happen
   after the UI is on screen.
3. **Server answers are cached twice.** In memory for the session and on
   disk for the next one — serve the disk copy, refresh behind the screen.
4. **Waits in front of the user get a cap.** If a screen is waiting on an
   optional chain of requests before it can draw or play, the wait stays
   short (≈1.5 s) and the screen moves on without it.
5. **Rebuilds stay cheap.** Keep tab state with `IndexedStack`, keep list
   children `const` where they can be, and never do disk or network work
   inside `build`.
6. **Every release is checked on a cold start.** If opening the app feels
   slower than the previous build, that is a bug to fix before shipping.

## What 0.2.61 changed

- **The video moves, the page doesn't.** The mini window now grows into
  the watch page's own 16:9 slot (never a stretched portrait rectangle),
  the page cross-fades in around it, and the window only disappears once
  that fade is done. Full screen and back is a shared-element flight: the
  same picture shrinks out of / back into the inline slot with the page
  fading behind it, so nothing cuts and nothing changes aspect ratio.
- **Settings, rebuilt.** A clean background instead of the blurred poster
  collage, its own header with a back arrow, larger section cards, one
  consistent row shape (value → chevron), and grouped order: Account,
  Watching, Appearance, Sources (debrid included), Downloads, Privacy,
  Backup. Appearance choices now sit on their own full-width line instead
  of being squeezed against the right edge.
- **AniList ⇄ MAL in one tap.** The profile card carries a two-pill switch
  that swaps the banner, the picture, the name and the buttons between the
  two accounts (MAL has no banner field, so its picture is blurred behind
  the card). The nav pill's avatar follows the same choice, and the choice
  is remembered.
- **No pill over Settings**, and no pill over the Continue-Watching boot
  screen either (both used to show the floating bar on top of them). The
  launch splash is a 0.6 s beat now, not a 1.4 s hold.
- **The gear sheet fits.** Every row is one line with its current value on
  the right, the sheet scrolls when the screen is short (it could not be
  reached below "Sleep timer" on a phone before), and the inline player's
  gear sits on the timeline's line instead of floating under the picture.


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
  cast, AirPlay, picture-in-picture, lock controls. One compact row each
  with the current value on the right, in a sheet that scrolls, so every
  control is reachable on a phone and on a tablet.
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
- **Mini player**: floating box you can drag, expand or close. Tapping it
  grows the picture into the watch page's slot and cross-fades the page in
  around it — the same second, no reload, no aspect-ratio jump. Only one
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
  list and progress sync. The profile card switches between the two with
  one tap (banner + picture + name + buttons).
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
on the player screens, Settings, the launch and Continue-Watching boot
screens, the lock screen and dialogs.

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

The watching part is settled: any show, any server, full-screen, on the TV,
in the corner of another screen, offline, and with your place kept on both
the phone and AniList. What is left is the comfort around it.

1. **Smart downloads.** Put the next two unwatched episodes of the shows
   you follow on the phone overnight, on Wi-Fi only, and delete each one
   after you watch it. Downloads become something that happens to you
   instead of something you plan.
2. **Skip intro, everywhere.** Auto-skip openings with AniSkip where it
   has data and with chapter marks where providers ship them, plus a
   single "auto-skip" switch that both players and AirPlay respect.
3. **Watch stats.** Episodes, hours and a streak, built from the history
   the app already keeps — a small "this month" card on Home, not a
   separate app.
4. **Subtitles you can actually tune.** Search for a subtitle in another
   language, then remember size, background and font per show — on the
   phone, in the full player, and on the TV.
5. **Hand-off both ways.** Coming back from the TV should put the phone on
   the exact second the TV stopped, with a "Play on TV" row in Continue
   Watching instead of hiding it behind the picker.

Stretch: a tvOS companion that uses the same LAN relay, so the phone hands
the episode to the TV and stops being the screen.
