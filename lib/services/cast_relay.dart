import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:math';

import 'package:flutter/foundation.dart';

/// Local on-phone Cast relay (0.2.21).
///
/// WHY IT EXISTS — phone-proven 2026-11-24, curl-verified on the real
/// Solo Leveling EP2 AniKoto URL: the megaplay CDN (nexabloom.top
/// master + midnightvoyage.site segments) requires
/// `Referer: https://megaplay.buzz/` on EVERY fetch — plain fetch
/// → HTTP 403 Cloudflare, Referer → 200. The TV's default receiver
/// (CC1AD845) fetches the stream URL directly and CANNOT send a
/// Referer, so Miruro/AniKoto could never play on the TV (fast-fail
/// for AniKoto, stuck-loading for Miruro). The phone plays the same
/// links fine because it sends the Referer.
///
/// WHAT IT DOES: while casting, the phone runs a tiny HTTP server on
/// its Wi-Fi LAN IP. It fetches the HLS from the CDN WITH the
/// Referer and re-serves playlists + segments to the TV, with the
/// URIs inside every playlist rewritten to point back at the relay.
/// The TV is told to load the relay URL instead of the CDN URL, so
/// the TV never talks to the CDN directly and never 403s.
///
/// HONEST LIMITS (the user was told these — do not hide them):
/// - The phone must stay on the same Wi-Fi with the app in the
///   FOREGROUND while relaying. iOS may suspend the server when the
///   app backgrounds — the TV will stall (not crash) until the app
///   returns; the existing load-verdict / idle-error handling ends
///   the cast cleanly if the stall persists.
/// - Subtitles: the AirPlay hand-off publishes the caption track on
///   screen as a WebVTT rendition inside the master playlist (0.2.65);
///   the Chromecast path still does not send captions.
/// - This does not fix a source whose CDN blocks the PHONE too —
///   the relay can only forward what the phone itself can fetch.
/// - The relay binds an ephemeral port on the LAN and serves only
///   while a cast is active; it stops on cast end / dispose. The
///   path carries a random token so another device on the network
///   cannot trivially grab the stream; the token is per-cast and
///   never logged.
///
/// Only HLS from known Referer-gated hosts is relayed (see
/// [needsCastRelay]) — everything else casts directly as before, so
/// a relay failure can never break a source that used to work.

/// The Referer the megaplay CDN gates on (curl-proven 2026-11-24:
/// this exact header turns the 403 into a 200 on the master,
/// variant and segment fetches).
const String kCastRelayReferer = 'https://megaplay.buzz/';

/// Host suffixes whose HLS must go through the relay — the hosts
/// the Miruro/AniKoto chain serves from, plus the chain's own
/// domains. Proven from the resolver code (`miruro_resolver.dart`:
/// justanime core API → megaplay embed → nexabloom CDN) and the
/// 0.2.20 curl evidence (master on fetch.nexabloom.top, segments
/// on n953x.midnightvoyage.site). (0.2.25: the megavid hosts
/// AnimeKai used are gone with AnimeKai — no remaining source
/// serves from megavid.) A host matches when it equals a suffix
/// or is a subdomain of one.
const List<String> kCastRelayGatedHostSuffixes = <String>[
  'nexabloom.top',
  'midnightvoyage.site',
  'megaplay.buzz',
  'justanime.to',
];

/// Whether [url]'s host is Referer-gated and must be relayed to
/// the TV. Only http(s) counts; anything else is not relayed.
/// Pure — unit-tested.
bool needsCastRelay(String url) {
  final Uri? uri = Uri.tryParse(url);
  if (uri == null) return false;
  if (uri.scheme != 'http' && uri.scheme != 'https') return false;
  final String host = uri.host.toLowerCase();
  if (host.isEmpty) return false;
  for (final String suffix in kCastRelayGatedHostSuffixes) {
    if (host == suffix || host.endsWith('.$suffix')) return true;
  }
  return false;
}

/// The Referer to send upstream for [url]. The whole gated set
/// shares the one proven megaplay referer — the CDN checks it on
/// every host in the chain. Pure — unit-tested.
String castRelayRefererForUrl(String url) {
  return kCastRelayReferer;
}

/// True when [playlistBody] is a master playlist — it lists
/// variant playlists via `#EXT-X-STREAM-INF` — rather than a media
/// playlist, which lists segments. Pure — unit-tested.
bool castRelayIsMasterPlaylist(String playlistBody) =>
    playlistBody.contains('#EXT-X-STREAM-INF');

/// One caption track offered to the TV (0.2.65).
///
/// The app's own player (mpv) shows the subtitle file it loaded in a
/// Flutter overlay — that overlay can never appear on a TV, which is
/// why captions went missing the moment an episode was handed over.
/// HLS, though, has a place for them: a master playlist can list a
/// WebVTT subtitle rendition, and the television then renders the
/// captions itself. That is what this carries.
class RelaySubtitle {
  const RelaySubtitle({
    required this.label,
    required this.language,
    required this.webVtt,
  });

  /// Shown in the TV's own caption menu, e.g. "English".
  final String label;

  /// ISO language code, e.g. "en".
  final String language;

  /// The cues as WebVTT text.
  final String webVtt;
}

/// Convert a subtitle file to WebVTT, or null when it cannot be
/// converted. WebVTT passes through; SubRip (.srt) is converted;
/// anything else (ASS/SSA, encrypted tracks, markup that is not
/// timed) returns null — the TV then simply plays without captions,
/// exactly as before. Pure — unit-tested.
String? castRelayToWebVtt(String body) {
  final String normalized = body.replaceAll('\r\n', '\n').replaceAll('\r', '\n');
  if (normalized.trim().isEmpty) return null;
  // 0.2.66: ASS/SSA is converted too — several sources ship `.ass`, and
  // refusing it meant those episodes reached the TV with no captions.
  if (normalized.contains('[Script Info]') ||
      normalized.contains('[V4+ Styles]') ||
      normalized.contains('Dialogue:')) {
    return castRelayAssToWebVtt(normalized);
  }
  final bool isWebVtt = normalized.trimLeft().toUpperCase().startsWith('WEBVTT');
  if (isWebVtt) {
    if (!normalized.contains('-->')) return null;
    return normalized.trimLeft().startsWith('WEBVTT')
        ? normalized.trimLeft()
        : 'WEBVTT\n\n${normalized.trimLeft()}';
  }
  // SubRip: cue numbers on their own line, then `00:00:01,000 --> ...`.
  final List<String> out = <String>[];
  bool sawTiming = false;
  for (final String rawLine in normalized.split('\n')) {
    final String line = rawLine.trimRight();
    if (RegExp(r'^\d+$').hasMatch(line.trim())) continue;
    if (line.contains('-->')) {
      sawTiming = true;
      out.add(line.replaceAll(',', '.'));
      continue;
    }
    out.add(line);
  }
  if (!sawTiming) return null;
  return 'WEBVTT\n\n${out.join('\n')}';
}

/// Convert an Advanced SubStation Alpha (`.ass` / `.ssa`) script to
/// WebVTT, or null when it carries no timed dialogue (0.2.66).
///
/// Only the dialogue is kept: style overrides such as `{\an8}` are
/// dropped, `\N` becomes a line break, and the times are rewritten in
/// WebVTT form. Positions and fonts are lost — a caption the TV shows at
/// the right time beats an episode with none. Pure — unit-tested.
String? castRelayAssToWebVtt(String body) {
  final List<String> out = <String>[];
  for (final String raw in body.replaceAll('\r\n', '\n').split('\n')) {
    final String line = raw.trimRight();
    if (!line.startsWith('Dialogue:')) continue;
    // Dialogue: Layer,Start,End,Style,Name,MarginL,MarginR,MarginV,
    // Effect,Text — the text itself may contain commas.
    final List<String> parts = line.substring('Dialogue:'.length).split(',');
    if (parts.length < 10) continue;
    final String? start = _assTime(parts[1]);
    final String? end = _assTime(parts[2]);
    if (start == null || end == null) continue;
    String text = parts.sublist(9).join(',').trim();
    text = text.replaceAll(RegExp(r'\{[^}]*\}'), '');
    text = text.replaceAll(RegExp(r'\\[Nn]'), '\n');
    text = text.replaceAll(RegExp(r'\\h'), ' ');
    text = text.trim();
    if (text.isEmpty) continue;
    out.add('$start --> $end');
    out.add(text);
    out.add('');
  }
  if (out.isEmpty) return null;
  return 'WEBVTT\n\n${out.join('\n')}';
}

/// `0:00:01.23` (ASS, centiseconds) → `00:00:01.230` (WebVTT). Null when
/// the value is not a time. Pure — unit-tested.
String? _assTime(String raw) {
  final Match? m = RegExp(
    r'^\s*(\d+):(\d{1,2}):(\d{1,2})(?:[.:](\d{1,3}))?\s*$',
  ).firstMatch(raw);
  if (m == null) return null;
  String two(String value) => value.padLeft(2, '0');
  final String frac = (m.group(4) ?? '0').padRight(3, '0');
  return '${two(m.group(1)!)}:${two(m.group(2)!)}:${two(m.group(3)!)}'
      '.${frac.substring(0, 3)}';
}

/// 0.2.67 — the look of the captions on the TV: bold white words with
/// a thin dark edge and NO background box, like Crunchyroll.
///
/// The television's own caption settings put a black box behind every
/// line (the default "Background & Border" style), which is the black
/// bar the user reported. A WebVTT `STYLE` block travels WITH the caption
/// track, so the receiver styles the words the way this file asks
/// instead of the way its settings ask. An engine that does not support
/// `::cue` ignores the block and behaves exactly as before — this cannot
/// make captions worse. Pure — unit-tested.
const String kCastRelayCueStyle =
    'STYLE\n'
    '::cue {\n'
    '  background-color: transparent;\n'
    '  color: #FFFFFF;\n'
    '  font-weight: 700;\n'
    '  text-shadow: 0 0 4px #000, 2px 0 3px #000, -2px 0 3px #000, '
    '0 2px 3px #000, 0 -2px 3px #000;\n'
    '}\n';

/// The WebVTT file served to the TV: the cue look, the cues, and the HLS
/// timestamp map that says they start at the beginning of the episode.
/// [delayMs] shifts every cue (positive = captions appear later) by the
/// same Delay the phone's own player uses, so the two pictures agree.
/// Pure — unit-tested.
String castRelaySubtitleFile(String webVtt, {int delayMs = 0}) {
  String cues = webVtt.replaceAll('\r\n', '\n');
  if (cues.trimLeft().startsWith('WEBVTT')) {
    final int newline = cues.indexOf('\n');
    cues = newline < 0 ? '' : cues.substring(newline + 1);
  }
  cues = cues.replaceAll(RegExp(r'X-TIMESTAMP-MAP=[^\n]*\n?'), '');
  if (delayMs != 0) cues = castRelayShiftVtt(cues, delayMs);
  return 'WEBVTT\n'
      'X-TIMESTAMP-MAP=LOCAL:00:00:00.000,MPEGTS:0\n\n'
      '$kCastRelayCueStyle\n'
      '${cues.replaceFirst(RegExp(r'^\n+'), '')}';
}

/// Shift every cue of a WebVTT body by [delayMs] milliseconds (positive
/// = later, negative = earlier), dropping the cues that would start
/// before zero. Everything that is not a timing line — text, settings,
/// cue ids — passes through untouched. Pure — unit-tested.
String castRelayShiftVtt(String cues, int delayMs) {
  final StringBuffer out = StringBuffer();
  // True while the cue being read starts before zero: its timing line was
  // dropped, so its text must go too (a stray line with no timing would
  // make the whole file invalid).
  bool dropping = false;
  for (final String raw in cues.split('\n')) {
    final Match? m = RegExp(
      r'^(\S+)\s*-->\s*(\S+)(.*)$',
    ).firstMatch(raw);
    if (m == null) {
      if (dropping) {
        if (raw.trim().isEmpty) dropping = false;
        continue;
      }
      out.writeln(raw);
      continue;
    }
    dropping = false;
    final int? start = _vttMillis(m.group(1)!);
    final int? end = _vttMillis(m.group(2)!);
    if (start == null || end == null) {
      out.writeln(raw);
      continue;
    }
    final int newStart = start + delayMs;
    if (newStart < 0) {
      // The cue starts before the episode does — it has nothing to show.
      dropping = true;
      continue;
    }
    out.writeln(
      '${_vttTime(newStart)} --> ${_vttTime(end + delayMs)}${m.group(3)}',
    );
  }
  return out.toString();
}

/// `00:01:02.500` (or `01:02.500`) → milliseconds; null when not a time.
int? _vttMillis(String raw) {
  final Match? m = RegExp(
    r'^(?:(\d+):)?(\d{1,2}):(\d{1,2})[.,](\d{1,3})$',
  ).firstMatch(raw.trim());
  if (m == null) return null;
  final int hours = int.tryParse(m.group(1) ?? '0') ?? 0;
  final int minutes = int.parse(m.group(2)!);
  final int seconds = int.parse(m.group(3)!);
  final String frac = m.group(4)!.padRight(3, '0');
  return ((hours * 60 + minutes) * 60 + seconds) * 1000 +
      int.parse(frac.substring(0, 3));
}

/// Milliseconds → `00:01:02.500` (WebVTT form).
String _vttTime(int ms) {
  final int total = ms < 0 ? 0 : ms;
  String two(int value) => value.toString().padLeft(2, '0');
  final int hours = total ~/ 3600000;
  final int minutes = (total % 3600000) ~/ 60000;
  final int seconds = (total % 60000) ~/ 1000;
  final int millis = total % 1000;
  return '${two(hours)}:${two(minutes)}:${two(seconds)}'
      '.${millis.toString().padLeft(3, '0')}';
}

/// The subtitle playlist the TV loads — one WebVTT segment covering
/// the episode. Pure — unit-tested.
String castRelaySubtitlePlaylist({required int durationSeconds}) {
  final int total = durationSeconds.clamp(60, 6 * 60 * 60);
  return '#EXTM3U\n'
      '#EXT-X-VERSION:3\n'
      '#EXT-X-PLAYLIST-TYPE:VOD\n'
      '#EXT-X-TARGETDURATION:$total\n'
      '#EXT-X-MEDIA-SEQUENCE:0\n'
      '#EXTINF:$total.000,\n'
      'subs.vtt\n'
      '#EXT-X-ENDLIST\n';
}

/// Add [subtitle] to a rewritten master playlist as an HLS subtitle
/// rendition, and point every variant at it. Returns the playlist
/// unchanged when it lists no variants (a media playlist has nowhere
/// to declare captions) or already declares them. Pure — unit-tested.
String castRelayWithSubtitleRendition(String master, RelaySubtitle subtitle) {
  if (!master.contains('#EXT-X-STREAM-INF')) return master;
  if (master.contains('TYPE=SUBTITLES')) return master;
  final String media = castRelaySubtitleMediaLine(subtitle);
  final List<String> lines = master.replaceAll('\r\n', '\n').split('\n');
  final bool hasVersion = master.contains('#EXT-X-VERSION');
  final StringBuffer out = StringBuffer();
  bool inserted = false;
  for (final String raw in lines) {
    final String line = raw.trimRight();
    if (line.startsWith('#EXT-X-STREAM-INF') && !line.contains('SUBTITLES=')) {
      out.writeln('$line,SUBTITLES="subs"');
      continue;
    }
    out.writeln(line);
    if (!inserted && line.startsWith('#EXTM3U')) {
      if (!hasVersion) out.writeln('#EXT-X-VERSION:4');
      out.writeln(media);
      inserted = true;
    }
  }
  final String body = out.toString();
  if (inserted) return body;
  return '#EXTM3U\n#EXT-X-VERSION:4\n$media\n$body';
}

/// The `#EXT-X-MEDIA` line that declares [subtitle] as a caption
/// rendition of the master playlist the relay serves. Pure — unit-tested.
String castRelaySubtitleMediaLine(RelaySubtitle subtitle) {
  final String name = subtitle.label.replaceAll('"', '').trim();
  final String language = subtitle.language.replaceAll('"', '').trim();
  return '#EXT-X-MEDIA:TYPE=SUBTITLES,GROUP-ID="subs",'
      'NAME="${name.isEmpty ? 'English' : name}",'
      'DEFAULT=YES,AUTOSELECT=YES,FORCED=NO,'
      '${language.isEmpty ? '' : 'LANGUAGE="$language",'}'
      'URI="subs.m3u8"';
}

/// 0.2.10 — DUB ON THE TV.
///
/// A dual-audio stream lists its languages as `#EXT-X-MEDIA:TYPE=AUDIO`
/// renditions in the master playlist, and iOS plays the one marked
/// `DEFAULT=YES`. Several sources mark the Japanese track as the default
/// even in a dub release, so the TV played Japanese while the phone's
/// own player had the English track. This flips the default to the
/// rendition that matches the audio the phone is playing. A master with
/// no audio renditions — or no matching one — is served unchanged.
/// Pure — unit-tested.
String castRelayPreferAudioLang(String master, String language) {
  final String wanted = audioLanguageCode(language);
  if (wanted.isEmpty || !master.contains('TYPE=AUDIO')) return master;
  final List<String> lines = master.replaceAll('\r\n', '\n').split('\n');
  bool anyMatch = false;
  for (final String line in lines) {
    if (_isAudioRendition(line) && _audioRenditionMatches(line, wanted)) {
      anyMatch = true;
      break;
    }
  }
  if (!anyMatch) return master;
  for (int i = 0; i < lines.length; i++) {
    final String line = lines[i];
    if (!_isAudioRendition(line)) continue;
    final bool wantedLine = _audioRenditionMatches(line, wanted);
    String next = _setAttribute(line, 'DEFAULT', wantedLine ? 'YES' : 'NO');
    next = _setAttribute(next, 'AUTOSELECT', wantedLine ? 'YES' : 'NO');
    lines[i] = next;
  }
  return lines.join('\n');
}

/// True for an `#EXT-X-MEDIA` line that describes an AUDIO rendition.
bool _isAudioRendition(String line) =>
    line.startsWith('#EXT-X-MEDIA:') && line.contains('TYPE=AUDIO');

/// True when the audio rendition on [line] is the one for [language]
/// (an ISO 639-1 code such as `en`), by its `LANGUAGE` or its `NAME`.
bool _audioRenditionMatches(String line, String language) {
  final Match? lang = RegExp('LANGUAGE="([^"]*)"').firstMatch(line);
  if (lang != null && audioLanguageCode(lang.group(1)!) == language) {
    return true;
  }
  final Match? name = RegExp('NAME="([^"]*)"').firstMatch(line);
  if (name != null) {
    for (final String word in name.group(1)!.toLowerCase().split(
      RegExp('[^a-z]+'),
    )) {
      if (word.isNotEmpty && audioLanguageCode(word) == language) return true;
    }
  }
  return false;
}

/// `English`, `eng` or `en-GB` → `en`. Empty when the value names no
/// language this app knows. Pure — unit-tested.
String audioLanguageCode(String raw) {
  const Map<String, String> aliases = <String, String>{
    'eng': 'en',
    'english': 'en',
    'jpn': 'ja',
    'japanese': 'ja',
    'jp': 'ja',
    'fra': 'fr',
    'fre': 'fr',
    'french': 'fr',
    'spa': 'es',
    'spanish': 'es',
    'por': 'pt',
    'portuguese': 'pt',
    'deu': 'de',
    'ger': 'de',
    'german': 'de',
  };
  final String value = raw.trim().toLowerCase();
  if (value.isEmpty) return '';
  final String short = value.split(RegExp('[-_]')).first;
  final String? mapped = aliases[short] ?? aliases[value];
  if (mapped != null) return mapped;
  return short.length == 2 ? short : '';
}

/// Set one `NAME=value` attribute of a playlist tag line, adding it when
/// the line does not carry it yet. Pure — unit-tested.
String _setAttribute(String line, String name, String value) {
  final RegExp pattern = RegExp('(^|,)$name=[^,]*');
  if (pattern.hasMatch(line)) {
    return line.replaceFirstMapped(
      pattern,
      (Match m) => '${m.group(1)}$name=$value',
    );
  }
  return '$line,$name=$value';
}

/// A one-variant master playlist for a source that is ITSELF a media
/// playlist (0.2.66).
///
/// The resolvers hand over the best VARIANT, not the master (see
/// `ResolvedStream.url`), and a media playlist has nowhere to declare a
/// caption track — so the relay used to serve one and the television
/// saw no captions at all, however carefully they were prepared. This
/// wraps that media playlist in a master that has exactly one variant
/// (`v.m3u8`, served by the relay) and the caption rendition. Pure —
/// unit-tested.
String castRelayMediaMasterWithSubtitle(RelaySubtitle subtitle) {
  return '#EXTM3U\n'
      '#EXT-X-VERSION:4\n'
      '${castRelaySubtitleMediaLine(subtitle)}\n'
      '#EXT-X-STREAM-INF:BANDWIDTH=5000000,SUBTITLES="subs"\n'
      'v.m3u8\n';
}

/// First variant URI of a master playlist, resolved against [base].
/// Null when the body lists no variant. Pure — unit-tested.
Uri? castRelayFirstVariantUri(String playlistBody, Uri base) {
  final List<String> lines = playlistBody.split('\n');
  for (int i = 0; i < lines.length; i++) {
    final String line = lines[i].trim();
    if (line.startsWith('#EXT-X-STREAM-INF') && i + 1 < lines.length) {
      final String next = lines[i + 1].trim();
      if (next.isNotEmpty && !next.startsWith('#')) {
        return base.resolve(next);
      }
    }
  }
  return null;
}

/// First [count] media-segment URIs of a media playlist, resolved
/// against [base] (bare non-`#` lines, in order). Pure —
/// unit-tested.
List<Uri> castRelayFirstMediaSegmentUris(
  String playlistBody,
  Uri base, {
  int count = 3,
}) {
  final List<Uri> out = <Uri>[];
  for (final String raw in playlistBody.split('\n')) {
    if (out.length >= count) break;
    final String line = raw.trim();
    if (line.isEmpty || line.startsWith('#')) continue;
    out.add(base.resolve(line));
  }
  return out;
}

/// One candidate LAN address: the interface it came from + the
/// IPv4 address. `NetworkInterface.list` itself cannot be faked in
/// tests, so selection over these pairs is the pure, tested part.
typedef LanIpCandidate = ({String interfaceName, String address});

/// Pick the phone's LAN address from [candidates]: the Wi-Fi
/// interface (`en0` on iOS) first when it has a private IPv4
/// address — a VPN utun (10.x) or cellular pdp_ip0 must never
/// outrank Wi-Fi (0.2.22: the old score-only order let a 10.x
/// utun beat a 172.16.x en0, so the relay URL pointed at an
/// address the TV cannot reach). Then the existing range score
/// order. Pure — unit-tested.
({String interfaceName, String address})? selectLanIp(
  List<LanIpCandidate> candidates,
) {
  final List<LanIpCandidate> wifi = candidates
      .where(
        (LanIpCandidate c) =>
            c.interfaceName == 'en0' && _isPrivateIpv4(c.address),
      )
      .toList();
  if (wifi.isNotEmpty) {
    wifi.sort(
      (LanIpCandidate a, LanIpCandidate b) =>
          lanIpScore(a.address).compareTo(lanIpScore(b.address)),
    );
    return wifi.first;
  }
  final List<LanIpCandidate> rest = List<LanIpCandidate>.of(candidates)
    ..sort(
      (LanIpCandidate a, LanIpCandidate b) =>
          lanIpScore(a.address).compareTo(lanIpScore(b.address)),
    );
  return rest.isEmpty ? null : rest.first;
}

/// True for a private LAN IPv4 address (192.168/16, 10/8,
/// 172.16/12) — the ranges a home Wi-Fi hands out.
bool _isPrivateIpv4(String ip) => lanIpScore(ip) <= 2;

/// Score for picking the phone's LAN address: the TV is on the
/// same Wi-Fi, so prefer private LAN ranges (192.168/16, then
/// 10/8, then 172.16/12); anything else usable, link-local last.
/// Pure — unit-tested.
int lanIpScore(String ip) {
  if (ip.startsWith('192.168.')) return 0;
  if (ip.startsWith('10.')) return 1;
  final List<String> parts = ip.split('.');
  if (parts.length == 4) {
    final int? second = int.tryParse(parts[1]);
    if (parts[0] == '172' && second != null && second >= 16 && second <= 31) {
      return 2;
    }
  }
  if (ip.startsWith('169.254.')) return 4;
  return 3;
}

/// The phone's best LAN IPv4 address (the one the TV can reach),
/// or null when there is none (cellular-only, no Wi-Fi). Uses
/// `dart:io` only — no extra dependency for one call.
Future<String?> findLanIp() async {
  final LanIpCandidate? picked = await findLanIpDetailed();
  return picked?.address;
}

/// [findLanIp] plus the interface the address came from — the
/// relay records both for its diagnostics (0.2.22).
Future<LanIpCandidate?> findLanIpDetailed() async {
  try {
    final List<NetworkInterface> interfaces =
        await NetworkInterface.list(
      includeLoopback: false,
      type: InternetAddressType.IPv4,
    );
    final List<LanIpCandidate> candidates = <LanIpCandidate>[];
    for (final NetworkInterface interface in interfaces) {
      for (final InternetAddress address in interface.addresses) {
        if (address.type == InternetAddressType.IPv4) {
          candidates.add(
            (interfaceName: interface.name, address: address.address),
          );
        }
      }
    }
    return selectLanIp(candidates);
  } catch (e) {
    debugPrint('Anibee Cast relay: LAN IP lookup failed: $e');
    return null;
  }
}

/// Rewrite every URI inside an HLS playlist so the TV fetches it
/// from the relay instead of the CDN. [playlistBase] is the
/// absolute URL the playlist was fetched from (relative URIs
/// resolve against it). [relayPrefix] is the relay's per-target
/// prefix, e.g. `http://192.168.1.5:51234/r/<token>/u` — each URI
/// becomes `$relayPrefix/<base64url of the absolute target URL>`.
/// Media URIs (bare lines), `#EXT-X-KEY` / `#EXT-X-MAP` /
/// `#EXT-X-MEDIA` URI attributes are all rewritten; everything
/// else (tags, durations, comments) passes through unchanged.
/// Query params and tokens survive — they are inside the encoded
/// target URL. Pure — unit-tested.
String rewriteHlsPlaylist(
  String playlist,
  Uri playlistBase,
  String relayPrefix,
) {
  final StringBuffer out = StringBuffer();
  final List<String> lines = playlist.split('\n');
  for (int i = 0; i < lines.length; i++) {
    String line = lines[i];
    final bool last = i == lines.length - 1;
    // Playlists are CRLF in the wild — strip the CR, keep the LF.
    if (line.endsWith('\r')) line = line.substring(0, line.length - 1);
    if (line.startsWith('#')) {
      out.write(_rewriteUriAttributes(line, playlistBase, relayPrefix));
    } else if (line.trim().isNotEmpty) {
      final Uri resolved = playlistBase.resolve(line.trim());
      out.write('$relayPrefix/${_encodeTarget(resolved.toString())}');
    } else {
      out.write(line);
    }
    if (!last) out.write('\n');
  }
  return out.toString();
}

/// Rewrite `URI="..."` attributes inside one playlist tag line.
String _rewriteUriAttributes(
  String line,
  Uri playlistBase,
  String relayPrefix,
) {
  return line.replaceAllMapped(
    RegExp('URI="([^"]*)"'),
    (Match m) {
      final Uri resolved = playlistBase.resolve(m.group(1)!);
      return 'URI="$relayPrefix/${_encodeTarget(resolved.toString())}"';
    },
  );
}

/// base64url (no padding — the token stays URL-path-safe: no `/`,
/// `+` or `=`) of an absolute target URL.
String _encodeTarget(String url) =>
    base64Url.encode(utf8.encode(url)).replaceAll('=', '');

/// Inverse of [_encodeTarget]; null when the token is not valid
/// base64url (a forged/typo'd relay path).
String? _decodeTarget(String token) {
  try {
    final String padded = token + ('=' * ((4 - token.length % 4) % 4));
    return utf8.decode(base64Url.decode(padded));
  } catch (_) {
    return null;
  }
}

/// What the relay observed, for the Cast diagnostics (0.2.22).
/// The player reads this after a failed load and shows one short
/// line from it — the failure is diagnosed from these
/// observations, never guessed. The record describes the LAST
/// session and survives `stop()` (a stopped relay keeps its
/// record until the next `start()`); a fresh `start()` resets the
/// per-session fields.
class CastRelayDiagnostics {
  const CastRelayDiagnostics({
    required this.running,
    required this.relayUrl,
    required this.lanIp,
    required this.lanInterface,
    required this.requestCount,
    required this.lastUpstreamStatus,
    required this.lastUpstreamError,
    required this.startFailureReason,
  });

  /// True while the server is up.
  final bool running;

  /// The relay master URL handed to the TV, null when not running.
  final String? relayUrl;

  /// The LAN IP the relay URL points at (last session).
  final String? lanIp;

  /// The interface the LAN IP came from — `en0` (Wi-Fi), `utun*`
  /// (VPN), `pdp_ip0` (cellular), `test` for a lanIpOverride.
  final String? lanInterface;

  /// Requests that reached the server (any path, any token) — a
  /// count above zero proves the TV can reach the phone.
  final int requestCount;

  /// Status of the most recent upstream (CDN) fetch, null when
  /// nothing was fetched yet.
  final int? lastUpstreamStatus;

  /// Short reason the most recent upstream fetch failed, null
  /// when the last fetch succeeded (or nothing was fetched).
  final String? lastUpstreamError;

  /// Why the last `start()` failed, null when it started fine.
  final String? startFailureReason;
}

/// One relay session: an [HttpServer] bound to an ephemeral port on
/// the LAN, serving one source HLS (master + variants + segments +
/// keys) with the Referer the CDN gates on.
///
/// Lifecycle: [start] (returns the relay master URL the TV should
/// load, or null when the relay cannot start — no LAN IP, bind
/// failure); [stop] (closes the server, never throws). A running
/// relay started for the same source URL returns its existing URL;
/// a different source stops the old session first.
class CastRelay {
  /// [lanIpOverride] is a test seam only (127.0.0.1 in tests) — the
  /// player passes nothing and the real LAN IP is detected.
  /// [lanIpLookup] is a test seam only (a null result forces the
  /// no-LAN-IP failure); production uses [findLanIpDetailed].
  ///
  /// [loopback] (0.2.53) serves the same rewritten HLS to the phone
  /// itself instead of to a TV: the AirPlay hand-off (see
  /// `lib/services/airplay_service.dart`) points AVFoundation at
  /// `http://127.0.0.1:<port>` because that player cannot send the
  /// CDN's Referer / User-Agent itself, while the relay can. A
  /// loopback relay never touches the LAN and needs no LAN IP.
  /// [prefetch] warms the first segments for the TV; the AirPlay
  /// relay does not need it (AVFoundation pulls what it plays).
  CastRelay({
    this.lanIpOverride,
    Future<LanIpCandidate?> Function()? lanIpLookup,
    this.loopback = false,
    this.prefetch = true,
  }) : _lanIpLookup = lanIpLookup ?? findLanIpDetailed;

  final String? lanIpOverride;
  final Future<LanIpCandidate?> Function() _lanIpLookup;

  /// Serve the phone itself on 127.0.0.1 instead of a TV on the LAN.
  final bool loopback;

  /// Warm the first media segments at [start].
  final bool prefetch;

  HttpServer? _server;
  HttpClient? _client;
  String? _sourceUrl;
  String _referer = kCastRelayReferer;
  Map<String, String> _extraHeaders = const <String, String>{};
  String _token = '';

  /// Captions to offer the TV (0.2.65) — set by the AirPlay hand-off
  /// before a session starts. Empty means "no captions", which is what
  /// a stream without subtitles gets.
  List<RelaySubtitle> _subtitles = const <RelaySubtitle>[];
  int _subtitleDurationSeconds = 1440;

  /// The LAN IP the (last) session binds its URL to, and the
  /// interface it came from. Kept after `stop()` — they are part
  /// of the diagnostics record (see [snapshot]).
  String? _lanIp;
  String? _lanInterface;

  /// Diagnostics for the current/last session (0.2.22).
  int _requestCount = 0;
  int? _lastUpstreamStatus;
  String? _lastUpstreamError;
  String? _startFailureReason;

  /// Warm segment cache (0.2.23): the first media segments of the
  /// current cast, fetched proactively at start so the TV's first
  /// segment requests are served instantly instead of waiting on a
  /// fresh CDN round-trip each. Per-cast — cleared on stop / new
  /// start. Keyed by the absolute target URL string.
  final Map<String, List<int>> _segmentCache = <String, List<int>>{};

  /// The in-flight prefetch, if any — a test seam only, so tests
  /// can wait for the warm cache before asserting on it. Never
  /// awaited by production code: the prefetch must not block the
  /// master response or the relay start.
  Future<void>? _prefetchFuture;

  /// The prefetch future for tests (null when no prefetch ran).
  Future<void>? get prefetchFutureForTest => _prefetchFuture;

  /// Cached segment bytes for tests (count of warmed segments).
  int get cachedSegmentCountForTest => _segmentCache.length;

  /// 0.2.65: offer [subtitles] to the television. The AirPlay hand-off
  /// calls this with the caption track the phone is showing (or with an
  /// empty list) BEFORE it starts a session, so the playlist it serves
  /// already carries them. [durationSeconds] sizes the caption playlist.
  void setSubtitles(
    List<RelaySubtitle> subtitles, {
    int durationSeconds = 1440,
    int delayMs = 0,
  }) {
    _subtitles = subtitles;
    _subtitleDurationSeconds = durationSeconds > 0 ? durationSeconds : 1440;
    _subtitleDelayMs = delayMs;
  }

  /// 0.2.67: the Delay the phone's own captions use, applied to the
  /// track the TV shows as well (0 = no shift).
  int _subtitleDelayMs = 0;

  /// 0.2.10: the language of the audio the phone is playing (`en` for a
  /// dub). A stream that carries several audio renditions has its
  /// DEFAULT flag moved to this one, so the TV plays the dub too.
  String? _audioLanguage;

  /// The audio language currently published — a test seam.
  String? get audioLanguageForTest => _audioLanguage;

  /// 0.2.10: tell the relay which audio the phone is playing, so a
  /// dual-audio master playlist offers that one to the TV as the
  /// default. Null / empty leaves every playlist untouched.
  void setAudioLanguage(String? language) {
    final String code = language == null ? '' : audioLanguageCode(language);
    _audioLanguage = code.isEmpty ? null : code;
  }

  /// The caption delay currently applied — a test seam.
  int get subtitleDelayForTest => _subtitleDelayMs;

  /// The captions currently offered — a test seam.
  List<RelaySubtitle> get subtitlesForTest => _subtitles;

  /// True while the server is up.
  bool get isRunning => _server != null;

  /// The LAN IP the relay URL points at (last session).
  String? get lanIp => _lanIp;

  /// The interface the LAN IP came from (last session).
  String? get lanInterface => _lanInterface;

  /// Requests that reached the server this session.
  int get requestCount => _requestCount;

  /// Status of the most recent upstream fetch, null when nothing
  /// was fetched yet.
  int? get lastUpstreamStatus => _lastUpstreamStatus;

  /// Short reason the most recent upstream fetch failed.
  String? get lastUpstreamError => _lastUpstreamError;

  /// Why the last `start()` failed, null when it started fine.
  String? get startFailureReason => _startFailureReason;

  /// The relay's observed state, for the Cast diagnostics.
  CastRelayDiagnostics snapshot() => CastRelayDiagnostics(
        running: isRunning,
        relayUrl: relayUrl,
        lanIp: _lanIp,
        lanInterface: _lanInterface,
        requestCount: _requestCount,
        lastUpstreamStatus: _lastUpstreamStatus,
        lastUpstreamError: _lastUpstreamError,
        startFailureReason: _startFailureReason,
      );

  /// The relay master-playlist URL to hand to the TV, or null when
  /// the relay is not running.
  String? get relayUrl {
    final HttpServer? server = _server;
    if (server == null) return null;
    return '${_relayBase(server)}/master.m3u8';
  }

  String _relayBase(HttpServer server) {
    final int port = server.port;
    final String host = lanIpOverride ?? _lanIp ?? '127.0.0.1';
    return 'http://$host:$port/r/$_token';
  }

  /// Start serving [sourceUrl] (the CDN master playlist URL). The
  /// TV loads the returned URL. Returns null when the relay cannot
  /// start — no LAN IP, bind failure — and the caller falls back to
  /// the direct URL (the existing load-verdict path reports the
  /// failure; never a crash). A failed start records the reason
  /// ([startFailureReason]) for the Cast diagnostics; a new session
  /// resets the per-session observations.
  Future<String?> start({
    required String sourceUrl,
    String referer = kCastRelayReferer,
    Map<String, String> extraHeaders = const <String, String>{},
  }) async {
    if (_server != null && _sourceUrl == sourceUrl) return relayUrl;
    await stop();
    _requestCount = 0;
    _lastUpstreamStatus = null;
    _lastUpstreamError = null;
    _startFailureReason = null;
    final String? lanIp;
    final String? lanInterface;
    if (loopback) {
      lanIp = '127.0.0.1';
      lanInterface = 'loopback';
    } else if (lanIpOverride != null) {
      lanIp = lanIpOverride;
      lanInterface = 'test';
    } else {
      final LanIpCandidate? picked = await _lanIpLookup();
      lanIp = picked?.address;
      lanInterface = picked?.interfaceName;
    }
    if (lanIp == null) {
      _startFailureReason = 'no Wi-Fi (no LAN IP)';
      debugPrint('Anibee Cast relay: no LAN IP — cannot start');
      return null;
    }
    final HttpClient client = HttpClient()
      ..connectionTimeout = const Duration(seconds: 10);
    HttpServer server;
    try {
      server = await HttpServer.bind(
        loopback ? InternetAddress.loopbackIPv4 : InternetAddress.anyIPv4,
        0,
      );
    } catch (e) {
      _startFailureReason = 'could not bind local server';
      debugPrint('Anibee Cast relay: bind failed: $e');
      client.close(force: true);
      return null;
    }
    _lanIp = lanIp;
    _lanInterface = lanInterface;
    _client = client;
    _server = server;
    _sourceUrl = sourceUrl;
    _referer = referer;
    _extraHeaders = extraHeaders;
    _token = _newToken();
    _segmentCache.clear();
    unawaited(
      server.forEach(_handle).catchError((Object e) {
        debugPrint('Anibee Cast relay: server loop ended: $e');
      }),
    );
    // 0.2.23: warm the first segments in the background — the TV
    // reaches `playing` sooner (see _prefetchSegments). Never
    // awaited here: a slow CDN must not delay the relay URL.
    _prefetchFuture = prefetch ? _prefetchSegments() : null;
    return relayUrl;
  }

  /// Stop serving. Safe to call when not running; never throws.
  /// The diagnostics record is KEPT (see [snapshot]) — the player
  /// reads it after a failed load — only the server, client,
  /// source and token are cleared.
  Future<void> stop() async {
    final HttpServer? server = _server;
    final HttpClient? client = _client;
    _server = null;
    _client = null;
    _sourceUrl = null;
    _token = '';
    _segmentCache.clear();
    _prefetchFuture = null;
    if (server != null) {
      try {
        await server.close(force: true);
      } catch (e) {
        debugPrint('Anibee Cast relay: close failed: $e');
      }
    }
    client?.close(force: true);
  }

  String _newToken() {
    final Random random = Random.secure();
    final List<int> bytes =
        List<int>.generate(12, (_) => random.nextInt(256));
    return base64Url.encode(bytes).replaceAll('=', '');
  }

  /// Warm the first 3 media segments into [_segmentCache] (0.2.23).
  /// Best-effort only: any failure — master fetch, variant fetch,
  /// a segment fetch, or the relay stopping mid-prefetch — is
  /// swallowed; the TV then fetches that segment normally through
  /// `_serveTarget`. The prefetch uses the NON-recording fetch
  /// ([_fetchUpstreamRaw]) so the Cast diagnostics keep describing
  /// what the TV itself caused, never the warm-up.
  Future<void> _prefetchSegments() async {
    try {
      final String? source = _sourceUrl;
      if (source == null) return;
      final Uri masterUri = Uri.parse(source);
      final HttpClientResponse masterRes =
          await _fetchUpstreamRaw(masterUri);
      if (masterRes.statusCode != HttpStatus.ok) {
        await masterRes.drain<void>();
        return;
      }
      final String masterBody =
          await masterRes.transform(utf8.decoder).join();
      List<Uri> segmentUris;
      if (castRelayIsMasterPlaylist(masterBody)) {
        final Uri? variant = castRelayFirstVariantUri(masterBody, masterUri);
        if (variant == null) return;
        final HttpClientResponse variantRes =
            await _fetchUpstreamRaw(variant);
        if (variantRes.statusCode != HttpStatus.ok) {
          await variantRes.drain<void>();
          return;
        }
        final String variantBody =
            await variantRes.transform(utf8.decoder).join();
        segmentUris = castRelayFirstMediaSegmentUris(variantBody, variant);
      } else {
        segmentUris =
            castRelayFirstMediaSegmentUris(masterBody, masterUri);
      }
      for (final Uri seg in segmentUris) {
        if (_server == null) return;
        try {
          final HttpClientResponse segRes = await _fetchUpstreamRaw(seg);
          if (segRes.statusCode != HttpStatus.ok) {
            await segRes.drain<void>();
            continue;
          }
          final List<int> bytes = await segRes.fold<List<int>>(
            <int>[],
            (List<int> acc, List<int> chunk) => acc..addAll(chunk),
          );
          _segmentCache[seg.toString()] = bytes;
        } catch (_) {
          // One bad segment must not kill the others.
          continue;
        }
      }
    } catch (_) {
      // Prefetch is best-effort — never crash the relay.
      debugPrint('Anibee Cast relay: prefetch failed (best-effort)');
    }
  }

  Future<void> _handle(HttpRequest request) async {
    // Every request that reaches the server counts (0.2.22) — even
    // a wrong-token / wrong-method one proves the TV can reach the
    // phone. The count is the evidence for "TV never reached the
    // phone" vs "relay reached, upstream failed".
    _requestCount++;
    final HttpResponse response = request.response;
    // CORS on EVERY relay response — the TV's player fetches
    // playlists/segments cross-origin.
    response.headers.set('Access-Control-Allow-Origin', '*');
    try {
      if (request.method != 'GET') {
        response.statusCode = HttpStatus.methodNotAllowed;
        await response.close();
        return;
      }
      final List<String> segments = request.uri.pathSegments;
      // /r/<token>/master.m3u8  or  /r/<token>/u/<b64-target>
      if (segments.length < 3 ||
          segments[0] != 'r' ||
          segments[1] != _token) {
        response.statusCode = HttpStatus.notFound;
        await response.close();
        return;
      }
      if (segments.length == 3 && segments[2] == 'master.m3u8') {
        await _servePlaylist(
          request,
          Uri.parse(_sourceUrl!),
          playlistBase: Uri.parse(_sourceUrl!),
          wrapMediaAsMaster: true,
        );
        return;
      }
      // 0.2.66: the variant behind the master the relay synthesizes for
      // a source that is itself a media playlist.
      if (segments.length == 3 && segments[2] == 'v.m3u8') {
        await _servePlaylist(
          request,
          Uri.parse(_sourceUrl!),
          playlistBase: Uri.parse(_sourceUrl!),
        );
        return;
      }
      // 0.2.65: the caption rendition the master playlist points at.
      if (segments.length == 3 && segments[2] == 'subs.m3u8') {
        await _serveSubtitles(request, playlist: true);
        return;
      }
      if (segments.length == 3 && segments[2] == 'subs.vtt') {
        await _serveSubtitles(request, playlist: false);
        return;
      }
      if (segments.length == 3 && segments[2] == 'u') {
        response.statusCode = HttpStatus.notFound;
        await response.close();
        return;
      }
      if (segments.length == 4 && segments[2] == 'u') {
        final String? target = _decodeTarget(segments[3]);
        if (target == null) {
          response.statusCode = HttpStatus.badRequest;
          await response.close();
          return;
        }
        await _serveTarget(request, Uri.parse(target));
        return;
      }
      response.statusCode = HttpStatus.notFound;
      await response.close();
    } catch (e) {
      // A handler failure must never leave the request hanging —
      // the TV treats a stalled fetch as a dead stream.
      debugPrint('Anibee Cast relay: request failed: $e');
      try {
        response.statusCode = HttpStatus.badGateway;
        await response.close();
      } catch (_) {
        // Response already gone — nothing left to do.
      }
    }
  }

  /// Fetch the playlist at [target] upstream (with the Referer),
  /// rewrite its URIs to the relay, and serve it as HLS.
  Future<void> _servePlaylist(
    HttpRequest request,
    Uri target, {
    required Uri playlistBase,
    bool wrapMediaAsMaster = false,
  }) async {
    final HttpResponse response = request.response;
    final HttpClientResponse upstream = await _fetchUpstream(target);
    if (upstream.statusCode != HttpStatus.ok) {
      // Forward the CDN's answer (403 included) — the TV's verdict
      // handling reports it; the relay never invents a playlist.
      response.statusCode = upstream.statusCode;
      await upstream.drain<void>();
      await response.close();
      return;
    }
    final String body = await upstream.transform(utf8.decoder).join();
    final HttpServer? server = _server;
    if (server == null) {
      response.statusCode = HttpStatus.serviceUnavailable;
      await response.close();
      return;
    }
    String rewritten = rewriteHlsPlaylist(
      body,
      playlistBase,
      '${_relayBase(server)}/u',
    );
    // 0.2.65: after the rewrite (so the caption URIs stay inside this
    // relay's own path), add the caption rendition the TV will show.
    // 0.2.66: a source that is a media playlist has nowhere to put the
    // rendition, so that playlist is wrapped in a one-variant master —
    // without it the TV never received any captions.
    if (_subtitles.isNotEmpty) {
      if (castRelayIsMasterPlaylist(rewritten)) {
        rewritten = castRelayWithSubtitleRendition(
          rewritten,
          _subtitles.first,
        );
      } else if (wrapMediaAsMaster) {
        rewritten = castRelayMediaMasterWithSubtitle(_subtitles.first);
      }
    }
    // 0.2.10: the dub the phone is playing becomes the TV's default
    // audio, instead of whatever the source marked as default.
    final String? audio = _audioLanguage;
    if (audio != null && castRelayIsMasterPlaylist(rewritten)) {
      rewritten = castRelayPreferAudioLang(rewritten, audio);
    }
    final List<int> bytes = utf8.encode(rewritten);
    response.statusCode = HttpStatus.ok;
    response.headers.contentType =
        ContentType('application', 'vnd.apple.mpegurl');
    response.headers.set('Cache-Control', 'no-store');
    response.contentLength = bytes.length;
    response.add(bytes);
    await response.close();
  }

  /// Serve the caption playlist / WebVTT file (0.2.65). Both come from
  /// memory — no upstream fetch, because the captions are the app's own
  /// subtitle file, converted to WebVTT on the way in.
  Future<void> _serveSubtitles(
    HttpRequest request, {
    required bool playlist,
  }) async {
    final HttpResponse response = request.response;
    if (_subtitles.isEmpty) {
      response.statusCode = HttpStatus.notFound;
      await response.close();
      return;
    }
    final String body = playlist
        ? castRelaySubtitlePlaylist(durationSeconds: _subtitleDurationSeconds)
        : castRelaySubtitleFile(
            _subtitles.first.webVtt,
            delayMs: _subtitleDelayMs,
          );
    final List<int> bytes = utf8.encode(body);
    response.statusCode = HttpStatus.ok;
    response.headers.contentType = playlist
        ? ContentType('application', 'vnd.apple.mpegurl')
        : ContentType('text', 'vtt');
    response.headers.set('Cache-Control', 'no-store');
    response.contentLength = bytes.length;
    response.add(bytes);
    await response.close();
  }

  /// Fetch [target] upstream (with the Referer, Range forwarded)
  /// and stream it back. A playlist response is rewritten and
  /// served as HLS; anything else (segments, keys, init maps) is
  /// passed through byte-for-byte. A full (non-Range) segment
  /// request hits the warm cache first (0.2.23) when the prefetch
  /// already fetched it — Range requests always go upstream so a
  /// seek gets an exact 206 slice.
  Future<void> _serveTarget(HttpRequest request, Uri target) async {
    final HttpResponse response = request.response;
    final String? range = request.headers.value('range');
    if (range == null) {
      final List<int>? cached = _segmentCache[target.toString()];
      if (cached != null) {
        response.statusCode = HttpStatus.ok;
        response.headers.contentType = ContentType('video', 'mp2t');
        response.headers.set('Cache-Control', 'no-store');
        response.contentLength = cached.length;
        response.add(cached);
        await response.close();
        return;
      }
    }
    final HttpClientResponse upstream =
        await _fetchUpstream(target, range: range);
    final String upstreamType =
        upstream.headers.contentType?.mimeType ?? '';
    final bool isPlaylist =
        upstreamType.contains('mpegurl') ||
        target.path.toLowerCase().endsWith('.m3u8');
    if (isPlaylist && upstream.statusCode == HttpStatus.ok) {
      final String body = await upstream.transform(utf8.decoder).join();
      final HttpServer? server = _server;
      if (server == null) {
        response.statusCode = HttpStatus.serviceUnavailable;
        await response.close();
        return;
      }
      final String rewritten = rewriteHlsPlaylist(
        body,
        target,
        '${_relayBase(server)}/u',
      );
      final List<int> bytes = utf8.encode(rewritten);
      response.statusCode = HttpStatus.ok;
      response.headers.contentType =
          ContentType('application', 'vnd.apple.mpegurl');
      response.headers.set('Cache-Control', 'no-store');
      response.contentLength = bytes.length;
      response.add(bytes);
      await response.close();
      return;
    }
    // Segment / key / init bytes — stream them through untouched.
    response.statusCode = upstream.statusCode;
    _copyResponseHeaders(upstream, response);
    // Segments hide on a second host with a disguised extension
    // (.jpg) and an image/* content type — the bytes are MPEG-TS.
    // The TV's HLS player keys off the playlist, not the header,
    // but serve the honest type anyway.
    if ((response.headers.contentType?.mimeType ?? '')
        .startsWith('image/')) {
      response.headers.contentType = ContentType('video', 'mp2t');
    }
    await response.addStream(upstream);
    await response.close();
  }

  /// Copy upstream headers to the relay response, minus hop-by-hop
  /// ones (the relay terminates the connection itself) and minus
  /// content-length (set by the streaming path / playlist path).
  void _copyResponseHeaders(
    HttpClientResponse upstream,
    HttpResponse response,
  ) {
    const Set<String> hopByHop = <String>{
      'connection',
      'keep-alive',
      'transfer-encoding',
      'trailer',
      'upgrade',
      'proxy-authenticate',
      'proxy-authorization',
      'te',
    };
    upstream.headers.forEach((String name, List<String> values) {
      final String lower = name.toLowerCase();
      if (hopByHop.contains(lower)) return;
      // 0.2.60: NEVER forward a length or an encoding. Dart's
      // HttpClient decompresses gzip for us, so an upstream
      // `Content-Length` describes bytes we no longer send and an
      // upstream `Content-Encoding: gzip` labels them wrongly — the
      // TV read a truncated/garbled segment and froze a few seconds
      // into the episode. The body is streamed chunked instead.
      if (lower == 'content-length' || lower == 'content-encoding') {
        return;
      }
      for (final String value in values) {
        response.headers.add(name, value);
      }
    });
  }

  /// One upstream GET with the Referer the CDN gates on. Range is
  /// forwarded when the TV asks for one (seeks / resumes). Records
  /// the outcome for the diagnostics (0.2.22): the status of the
  /// most recent fetch, or a short error reason when the fetch
  /// itself fails (type only, never the URL).
  Future<HttpClientResponse> _fetchUpstream(
    Uri target, {
    String? range,
  }) async {
    try {
      final HttpClientResponse res =
          await _fetchUpstreamRaw(target, range: range);
      _lastUpstreamStatus = res.statusCode;
      _lastUpstreamError = null;
      return res;
    } catch (e) {
      _lastUpstreamStatus = null;
      _lastUpstreamError = e is TimeoutException
          ? 'timeout'
          : e is SocketException
          ? 'connection failed'
          : 'fetch failed';
      rethrow;
    }
  }

  /// The raw upstream GET (Referer + optional Range) WITHOUT
  /// touching the diagnostics — the prefetch (0.2.23) uses this so
  /// the diagnostic record keeps describing what the TV itself
  /// caused. Throws on a transport failure, like [_fetchUpstream].
  Future<HttpClientResponse> _fetchUpstreamRaw(
    Uri target, {
    String? range,
  }) async {
    final HttpClient client = _client!;
    final HttpClientRequest req = await client.getUrl(target);
    req.headers.set('Referer', _referer);
    // 0.2.60: ask for the bytes as they are. Compressed segments are
    // what made the relay's lengths disagree with the bytes it sent.
    req.headers.set(HttpHeaders.acceptEncodingHeader, 'identity');
    // 0.2.53: the full header set the source asks for (User-Agent
    // included) — the AirPlay hand-off passes the stream's own
    // headers here. Empty for Cast, which only ever needed Referer.
    _extraHeaders.forEach((String name, String value) {
      req.headers.set(name, value);
    });
    if (range != null) req.headers.set('range', range);
    return req.close();
  }
}
