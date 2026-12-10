import 'package:flutter_test/flutter_test.dart';
import 'package:anibee/services/cast_relay.dart';

/// 0.2.65 — captions on the TV.
///
/// mpv draws subtitles into a Flutter overlay, so a TV playing the
/// episode itself showed none. The relay publishes the caption track on
/// screen as a WebVTT rendition inside the HLS master playlist it serves.
/// These are the pure pieces: the conversion, the master-playlist edit,
/// the caption playlist and the caption file.
void main() {
  const String srt = '1\n'
      '00:00:01,000 --> 00:00:03,500\n'
      'Hello there\n'
      '\n'
      '2\n'
      '00:00:04,000 --> 00:00:06,000\n'
      'Second line\n';

  group('castRelayToWebVtt', () {
    test('converts SubRip to WebVTT and drops the cue numbers', () {
      final String? vtt = castRelayToWebVtt(srt);
      expect(vtt, isNotNull);
      expect(vtt!, startsWith('WEBVTT'));
      expect(vtt, contains('00:00:01.000 --> 00:00:03.500'));
      expect(vtt, contains('Hello there'));
      expect(vtt, contains('00:00:04.000 --> 00:00:06.000'));
      // A bare cue number left in WebVTT would be shown on the TV.
      expect(vtt, isNot(matches(RegExp(r'\n1\n'))));
      expect(vtt, isNot(contains(',500')));
    });

    test('passes WebVTT through unchanged in substance', () {
      const String webvtt = 'WEBVTT\n\n00:00:01.000 --> 00:00:02.000\nHi\n';
      final String? vtt = castRelayToWebVtt(webvtt);
      expect(vtt, isNotNull);
      expect(vtt!, startsWith('WEBVTT'));
      expect(vtt, contains('00:00:01.000 --> 00:00:02.000'));
      expect(vtt, contains('Hi'));
    });

    test('converts ASS dialogue and drops its style overrides', () {
      final String? vtt = castRelayToWebVtt(
        '[Script Info]\nTitle: x\n\n[V4+ Styles]\nFormat: Name\n\n'
        '[Events]\n'
        'Format: Layer,Start,End,Style,Name,MarginL,MarginR,MarginV,Effect,Text\n'
        'Dialogue: 0,0:00:01.00,0:00:02.50,Default,,0,0,0,,{\\an8}Hi\\Nthere\n',
      );
      expect(vtt, isNotNull);
      expect(vtt!, contains('00:00:01.000 --> 00:00:02.500'));
      expect(vtt, contains('Hi\nthere'));
      expect(vtt, isNot(contains('\\an8')));
    });

    test('refuses what WebVTT cannot express, so the TV just plays', () {
      expect(
        castRelayToWebVtt('[Script Info]\nTitle: x\n\n[Events]\n'),
        isNull,
      );
      expect(castRelayToWebVtt(''), isNull);
      expect(castRelayToWebVtt('not a subtitle file at all'), isNull);
    });
  });

  group('castRelayWithSubtitleRendition', () {
    const String master = '#EXTM3U\n'
        '#EXT-X-VERSION:3\n'
        '#EXT-X-STREAM-INF:BANDWIDTH=800000,RESOLUTION=640x360\n'
        'low/index.m3u8\n'
        '#EXT-X-STREAM-INF:BANDWIDTH=2400000,RESOLUTION=1280x720\n'
        'high/index.m3u8\n';

    const RelaySubtitle subtitle = RelaySubtitle(
      label: 'English',
      language: 'en',
      webVtt: 'WEBVTT\n\n00:00:01.000 --> 00:00:02.000\nHi\n',
    );

    test('adds a subtitles group and points every variant at it', () {
      final String out = castRelayWithSubtitleRendition(master, subtitle);
      expect(
        out,
        contains(
          '#EXT-X-MEDIA:TYPE=SUBTITLES,GROUP-ID="subs",NAME="English"',
        ),
      );
      expect(out, contains('URI="subs.m3u8"'));
      expect(out, contains('LANGUAGE="en"'));
      expect(out, contains('DEFAULT=YES'));
      expect(
        RegExp('SUBTITLES="subs"').allMatches(out).length,
        2,
        reason: 'both variants must point at the caption track',
      );
      // The variant URIs themselves are untouched.
      expect(out, contains('\nlow/index.m3u8'));
      expect(out, contains('\nhigh/index.m3u8'));
    });

    test('leaves a media playlist alone (nowhere to declare captions)', () {
      const String media = '#EXTM3U\n'
          '#EXTINF:4.0,\n'
          'seg0.ts\n'
          '#EXT-X-ENDLIST\n';
      expect(castRelayWithSubtitleRendition(media, subtitle), media);
    });

    test('never adds the group twice', () {
      final String once = castRelayWithSubtitleRendition(master, subtitle);
      final String twice = castRelayWithSubtitleRendition(once, subtitle);
      expect(twice, once);
    });

    // 0.2.66: the resolvers hand over the best VARIANT, not the master,
    // so the relay used to serve a media playlist at master.m3u8 — with
    // nowhere to declare captions and the TV showed none at all.
    test('wraps a media-playlist source in a master with captions', () {
      final String wrapped = castRelayMediaMasterWithSubtitle(subtitle);
      expect(wrapped, startsWith('#EXTM3U'));
      expect(wrapped, contains('TYPE=SUBTITLES'));
      expect(wrapped, contains('URI="subs.m3u8"'));
      expect(wrapped, contains('#EXT-X-STREAM-INF:BANDWIDTH='));
      expect(wrapped, contains('SUBTITLES="subs"'));
      expect(wrapped, contains('\nv.m3u8'));
      // No segment lines: the variant playlist itself is not inline.
      expect(wrapped, isNot(contains('.ts')));
    });

    test('the caption media line is the same one the master edit adds', () {
      final String line = castRelaySubtitleMediaLine(subtitle);
      expect(line, startsWith('#EXT-X-MEDIA:TYPE=SUBTITLES'));
      expect(
        castRelayWithSubtitleRendition(master, subtitle),
        contains(line),
      );
    });
  });

  group('caption files', () {
    test('the playlist is a one-segment VOD track with the episode length',
        () {
      final String playlist =
          castRelaySubtitlePlaylist(durationSeconds: 1440);
      expect(playlist, startsWith('#EXTM3U'));
      expect(playlist, contains('#EXT-X-PLAYLIST-TYPE:VOD'));
      expect(playlist, contains('#EXT-X-TARGETDURATION:1440'));
      expect(playlist, contains('#EXTINF:1440.000,'));
      expect(playlist, contains('subs.vtt'));
      expect(playlist, contains('#EXT-X-ENDLIST'));
    });

    test('an unknown duration still yields a usable playlist', () {
      final String playlist = castRelaySubtitlePlaylist(durationSeconds: 0);
      expect(playlist, contains('#EXTINF:60.000,'));
    });

    test('the WebVTT file carries the HLS timestamp map', () {
      final String file = castRelaySubtitleFile(
        'WEBVTT\n\n00:00:01.000 --> 00:00:02.000\nHi\n',
      );
      expect(file, startsWith('WEBVTT\nX-TIMESTAMP-MAP=LOCAL:00:00:00.000,MPEGTS:0'));
      expect(file, contains('00:00:01.000 --> 00:00:02.000'));
      expect('WEBVTT'.allMatches(file).length, 1);
    });

    test('an existing timestamp map is replaced, not duplicated', () {
      final String file = castRelaySubtitleFile(
        'WEBVTT\nX-TIMESTAMP-MAP=LOCAL:00:00:00.000,MPEGTS:900000\n\n'
        '00:00:01.000 --> 00:00:02.000\nHi\n',
      );
      expect('X-TIMESTAMP-MAP'.allMatches(file).length, 1);
      expect(file, contains('MPEGTS:0'));
    });
  });

  // 0.2.67 — the look of the words on the TV.
  group('caption look', () {
    test('the file asks for bold words and no background box', () {
      final String file = castRelaySubtitleFile(
        'WEBVTT\n\n00:00:01.000 --> 00:00:02.000\nHi\n',
      );
      expect(file, contains('STYLE\n::cue {'));
      expect(file, contains('background-color: transparent'));
      expect(file, contains('font-weight: 700'));
      // The style block comes before the first cue, never after it.
      expect(
        file.indexOf('STYLE'),
        lessThan(file.indexOf('00:00:01.000')),
      );
    });
  });

  // 0.2.67 — the Delay setting moves the TV's words too.
  group('caption delay', () {
    const String cues = 'WEBVTT\n\n00:00:10.000 --> 00:00:12.000\nHi\n';

    test('zero keeps the cue times', () {
      final String file = castRelaySubtitleFile(cues);
      expect(file, contains('00:00:10.000 --> 00:00:12.000'));
    });

    test('a positive delay pushes the cues later', () {
      final String file = castRelaySubtitleFile(cues, delayMs: 500);
      expect(file, contains('00:00:10.500 --> 00:00:12.500'));
    });

    test('a negative delay pulls the cues earlier', () {
      final String file = castRelaySubtitleFile(cues, delayMs: -1500);
      expect(file, contains('00:00:08.500 --> 00:00:10.500'));
    });

    test('a cue pushed before zero is dropped with its text', () {
      final String shifted =
          castRelayShiftVtt('00:00:00.500 --> 00:00:02.000\nEarly\n\n'
              '00:00:09.000 --> 00:00:11.000\nLater\n', -1000);
      expect(shifted, isNot(contains('Early')));
      expect(shifted, isNot(contains('00:00:00.500')));
      expect(shifted, contains('00:00:08.000 --> 00:00:10.000'));
      expect(shifted, contains('Later'));
    });

    test('the relay passes the delay through to the caption file', () {
      final CastRelay relay = CastRelay(loopback: true, prefetch: false);
      relay.setSubtitles(
        const <RelaySubtitle>[
          RelaySubtitle(label: 'English', language: 'en', webVtt: cues),
        ],
        delayMs: 250,
      );
      expect(relay.subtitleDelayForTest, 250);
    });
  });
}
