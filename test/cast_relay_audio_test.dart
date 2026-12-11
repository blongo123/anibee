import 'package:anibee/services/airplay_service.dart';
import 'package:anibee/services/cast_relay.dart';
import 'package:flutter_test/flutter_test.dart';

/// 0.2.10 — the dub did not play on the TV.
///
/// A dual-audio HLS stream lists both languages as `#EXT-X-MEDIA`
/// renditions, and the receiver plays the one marked `DEFAULT=YES`. The
/// relay moves that flag to the audio the phone is playing; the hand-off
/// also tells the native player which audio track to select. These are
/// the pure parts of both.
void main() {
  group('castRelayPreferAudioLang', () {
    const String dual = '#EXTM3U\n'
        '#EXT-X-VERSION:4\n'
        '#EXT-X-MEDIA:TYPE=AUDIO,GROUP-ID="aud",NAME="Japanese",'
        'LANGUAGE="ja",DEFAULT=YES,AUTOSELECT=YES,URI="a-ja.m3u8"\n'
        '#EXT-X-MEDIA:TYPE=AUDIO,GROUP-ID="aud",NAME="English",'
        'LANGUAGE="en",DEFAULT=NO,AUTOSELECT=NO,URI="a-en.m3u8"\n'
        '#EXT-X-STREAM-INF:BANDWIDTH=5000000,AUDIO="aud"\n'
        'v.m3u8\n';

    test('the dubbed rendition becomes the default', () {
      final String out = castRelayPreferAudioLang(dual, 'en');
      final List<String> lines = out.split('\n');
      final String ja = lines.firstWhere((String l) => l.contains('ja.m3u8'));
      final String en = lines.firstWhere((String l) => l.contains('en.m3u8'));
      expect(en, contains('DEFAULT=YES'));
      expect(en, contains('AUTOSELECT=YES'));
      expect(ja, contains('DEFAULT=NO'));
      expect(ja, contains('AUTOSELECT=NO'));
      // The variant line is untouched.
      expect(out, contains('AUDIO="aud"'));
      expect(out, contains('BANDWIDTH=5000000'));
    });

    test('the sub rendition becomes the default', () {
      final String out = castRelayPreferAudioLang(dual, 'ja');
      final List<String> lines = out.split('\n');
      final String ja = lines.firstWhere((String l) => l.contains('ja.m3u8'));
      final String en = lines.firstWhere((String l) => l.contains('en.m3u8'));
      expect(ja, contains('DEFAULT=YES'));
      expect(en, contains('DEFAULT=NO'));
    });

    test('a NAME without a LANGUAGE still matches', () {
      const String named = '#EXTM3U\n'
          '#EXT-X-MEDIA:TYPE=AUDIO,GROUP-ID="aud",NAME="Japanese",'
          'DEFAULT=YES,URI="a.m3u8"\n'
          '#EXT-X-MEDIA:TYPE=AUDIO,GROUP-ID="aud",NAME="English Stereo",'
          'DEFAULT=NO,URI="b.m3u8"\n'
          '#EXT-X-STREAM-INF:BANDWIDTH=1,AUDIO="aud"\n'
          'v.m3u8\n';
      final String out = castRelayPreferAudioLang(named, 'en');
      expect(
        out.split('\n').firstWhere((String l) => l.contains('b.m3u8')),
        contains('DEFAULT=YES'),
      );
      expect(
        out.split('\n').firstWhere((String l) => l.contains('a.m3u8')),
        contains('DEFAULT=NO'),
      );
    });

    test('a playlist without audio renditions is unchanged', () {
      const String single = '#EXTM3U\n'
          '#EXT-X-STREAM-INF:BANDWIDTH=800000\n'
          'v.m3u8\n';
      expect(castRelayPreferAudioLang(single, 'en'), single);
    });

    test('no matching rendition leaves the playlist alone', () {
      expect(castRelayPreferAudioLang(dual, 'fr'), dual);
      expect(castRelayPreferAudioLang(dual, ''), dual);
    });
  });

  group('audioLanguageCode', () {
    test('names, ISO 639-2 and regions map to one code', () {
      expect(audioLanguageCode('English'), 'en');
      expect(audioLanguageCode('eng'), 'en');
      expect(audioLanguageCode('en-GB'), 'en');
      expect(audioLanguageCode('Japanese'), 'ja');
      expect(audioLanguageCode('jpn'), 'ja');
      expect(audioLanguageCode('fre'), 'fr');
      expect(audioLanguageCode(''), '');
      expect(audioLanguageCode('xx'), 'xx');
    });
  });

  group('airPlayAudioForTv', () {
    test('the phone\'s audio track decides', () {
      expect(
        airPlayAudioForTv(
          trackLanguage: 'eng',
          trackTitle: 'English',
          subDub: 'Sub',
        ).language,
        'en',
      );
      expect(
        airPlayAudioForTv(
          trackLanguage: null,
          trackTitle: 'English 5.1',
          subDub: 'Sub',
        ).language,
        'en',
      );
    });

    test('the SUB / DUB choice is the fallback', () {
      expect(
        airPlayAudioForTv(
          trackLanguage: null,
          trackTitle: null,
          subDub: 'Dub',
        ).language,
        'en',
      );
      expect(
        airPlayAudioForTv(
          trackLanguage: 'und',
          trackTitle: null,
          subDub: 'Sub',
        ).language,
        'ja',
      );
    });

    test('the label is kept for the TV\'s own audio menu', () {
      expect(
        airPlayAudioForTv(
          trackLanguage: 'en',
          trackTitle: 'English dub',
          subDub: 'Dub',
        ).label,
        'English dub',
      );
    });
  });

  group('CastRelay.setAudioLanguage', () {
    test('keeps the code, ignores empty values', () {
      final CastRelay relay = CastRelay(lanIpOverride: '192.168.1.5');
      relay.setAudioLanguage('English');
      expect(relay.audioLanguageForTest, 'en');
      relay.setAudioLanguage('');
      expect(relay.audioLanguageForTest, isNull);
      relay.setAudioLanguage('ja');
      expect(relay.audioLanguageForTest, 'ja');
    });
  });
}
