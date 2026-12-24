import 'package:flutter_test/flutter_test.dart';
import 'package:quark/services/read_aloud_engine.dart';

void main() {
  group('ReadAloudVoiceSelection.parsePlatformVoices', () {
    test('filters out Android cloud voices where network_required is true', () {
      final voices = ReadAloudVoiceSelection.parsePlatformVoices([
        {
          'name': 'en-us-x-sfg-network',
          'locale': 'en-US',
          'network_required': 'true',
          'quality': '400',
        },
        {
          'name': 'en-us-x-sfg-cloud',
          'locale': 'en-US',
          'network_required': true,
          'quality': '500',
        },
        {
          'name': 'en-us-x-sfg-local',
          'locale': 'en-US',
          'network_required': 'false',
          'quality': '400',
        },
        {
          'name': 'en-gb-x-rjs-local',
          'locale': 'en-GB',
          'network_required': false,
          'quality': '300',
        },
      ], isAndroid: true);

      expect(voices.map((v) => v.name).toList(), [
        'en-us-x-sfg-local',
        'en-gb-x-rjs-local',
      ]);
      expect(voices.first.isEnhanced, isTrue);
    });

    test('keeps all iOS voices and ranks Enhanced/Premium voices first', () {
      final voices = ReadAloudVoiceSelection.parsePlatformVoices([
        {
          'name': 'Samantha',
          'locale': 'en-US',
          'identifier': 'com.apple.voice.compact.en-US.Samantha',
        },
        {
          'name': 'Samantha',
          'locale': 'en-US',
          'identifier': 'com.apple.voice.enhanced.en-US.Samantha',
        },
        {
          'name': 'Daniel',
          'locale': 'en-GB',
          'identifier': 'com.apple.voice.compact.en-GB.Daniel',
        },
      ], isAndroid: false);

      expect(voices.first.displayName, 'Samantha (Enhanced)');
      expect(voices.first.isEnhanced, isTrue);
    });
  });

  group('ReadAloudVoiceSelection.selectBestVoice', () {
    const voices = [
      ReadAloudVoice(id: 'fr-1', name: 'Thomas', locale: 'fr-FR', quality: 300),
      ReadAloudVoice(
        id: 'en-us-compact',
        name: 'Samantha',
        locale: 'en-US',
        quality: 300,
      ),
      ReadAloudVoice(
        id: 'en-us-enhanced',
        name: 'Samantha',
        locale: 'en-US',
        isEnhanced: true,
        quality: 400,
      ),
      ReadAloudVoice(
        id: 'en-gb',
        name: 'Daniel',
        locale: 'en-GB',
        quality: 300,
      ),
    ];

    test('matches exact book locale before primary language fallback', () {
      final british = ReadAloudVoiceSelection.selectBestVoice(
        voices,
        bookLanguage: 'en-GB',
        deviceLocale: 'en-US',
      );
      expect(british?.id, 'en-gb');

      final genericEnglish = ReadAloudVoiceSelection.selectBestVoice(
        voices,
        bookLanguage: 'en',
        deviceLocale: 'fr-FR',
      );
      expect(genericEnglish?.id, 'en-us-enhanced');
    });

    test('honors saved preferred voice id when still installed', () {
      final chosen = ReadAloudVoiceSelection.selectBestVoice(
        voices,
        bookLanguage: 'en-US',
        deviceLocale: 'en-US',
        preferredVoiceId: 'en-gb',
      );
      expect(chosen?.id, 'en-gb');
    });

    test('falls back to device locale when book language is empty', () {
      final chosen = ReadAloudVoiceSelection.selectBestVoice(
        voices,
        bookLanguage: '',
        deviceLocale: 'fr-FR',
      );
      expect(chosen?.id, 'fr-1');
    });
  });

  group('ReadAloudVoiceSelection.fallbackWordLengthAt', () {
    test(
      'measures word length up to whitespace and trims trailing punctuation',
      () {
        const text = 'Call me Ishmael, quickly!';
        expect(ReadAloudVoiceSelection.fallbackWordLengthAt(text, 0), 4);
        expect(ReadAloudVoiceSelection.fallbackWordLengthAt(text, 8), 7);
        expect(ReadAloudVoiceSelection.fallbackWordLengthAt(text, 17), 7);
      },
    );
  });
}
