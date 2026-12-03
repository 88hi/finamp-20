import 'dart:convert';
import 'dart:typed_data';

import 'package:enough_convert/enough_convert.dart';
import 'package:finamp/models/jellyfin_models.dart';
import 'package:finamp/services/lyrics_encoding_helper.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  group('LyricsEncodingHelper', () {
    test('leaves valid UTF-8 CJK and English lyrics untouched', () {
      const sample = '周杰伦 - 晴天 (Sunny Day)';
      expect(LyricsEncodingHelper.fixText(sample), equals(sample));
    });

    test('leaves valid accented European text untouched', () {
      const sample = 'Les cafés d’été — naïve façade';
      expect(LyricsEncodingHelper.fixText(sample), equals(sample));
    });

    test('repairs UTF-8 mis-decoded as Latin-1', () {
      const original = '周杰伦 - 七里香\n窗外的麻雀 在电线杆上多嘴';
      final garbled = latin1.decode(utf8.encode(original));
      expect(garbled, isNot(equals(original)));
      expect(LyricsEncodingHelper.fixText(garbled), equals(original));
    });

    test('repairs double-encoded UTF-8', () {
      const original = '夜曲 - 十一月的萧邦';
      final once = latin1.decode(utf8.encode(original));
      final twice = latin1.decode(utf8.encode(once));
      expect(LyricsEncodingHelper.fixText(twice), equals(original));
    });

    test('repairs GBK bytes mis-decoded as Latin-1 across lyric lines', () {
      final lines = ['红豆 - 王菲', '还没好好的感受 雪花绽放的气候', '我们一起颤抖 会更明白什么是温柔'];
      const gbk = GbkCodec();
      final garbledDto = LyricDto(
        lyrics: lines.map((line) => LyricLine(text: latin1.decode(gbk.encode(line)))).toList(),
      );

      final fixedDto = LyricsEncodingHelper.sanitizeLyricDto(garbledDto);
      expect(fixedDto.lyrics?.map((e) => e.text).toList(), equals(lines));
    });

    test('repairs Big5 bytes mis-decoded as Latin-1 across lyric lines', () {
      final lines = ['繁體中文歌詞測試', '夜空中最亮的星 能否聽清', '那仰望的人 心底的孤獨和嘆息'];
      const big5 = Big5Codec();
      final garbledDto = LyricDto(
        lyrics: lines.map((line) => LyricLine(text: latin1.decode(big5.encode(line)))).toList(),
      );

      final fixedDto = LyricsEncodingHelper.sanitizeLyricDto(garbledDto);
      expect(fixedDto.lyrics?.map((e) => e.text).toList(), equals(lines));
    });

    test('repairs UTF-16 LE and BE with BOM stored as Latin-1', () {
      const original = '稻香 - 周杰伦';
      final units = original.codeUnits;

      final leBytes = BytesBuilder()..add([0xFF, 0xFE]);
      for (final u in units) {
        leBytes.addByte(u & 0xFF);
        leBytes.addByte((u >> 8) & 0xFF);
      }
      final leGarbled = latin1.decode(leBytes.toBytes());
      expect(LyricsEncodingHelper.fixText(leGarbled), equals(original));

      final beBytes = BytesBuilder()..add([0xFE, 0xFF]);
      for (final u in units) {
        beBytes.addByte((u >> 8) & 0xFF);
        beBytes.addByte(u & 0xFF);
      }
      final beGarbled = latin1.decode(beBytes.toBytes());
      expect(LyricsEncodingHelper.fixText(beGarbled), equals(original));
    });

    test('strips BOM, NUL bytes, and decodes common HTML entities', () {
      const raw = '\uFEFFRock &amp; &quot;Roll&quot; &#39;Live&#39;\u0000';
      expect(LyricsEncodingHelper.fixText(raw), equals('Rock & "Roll" \'Live\''));
    });

    test('clears misaligned cues when text length changes and preserves aligned cues', () {
      const original = '七里香';
      final garbled = latin1.decode(utf8.encode(original));
      final dto = LyricDto(
        lyrics: [
          LyricLine(text: garbled, start: 1000, cues: [LyricLineCue(position: 0, endPosition: 3, start: 1000)]),
          LyricLine(text: 'Clean line', start: 2000, cues: [LyricLineCue(position: 0, endPosition: 5, start: 2000)]),
        ],
      );

      final cleaned = LyricsEncodingHelper.sanitizeLyricDto(dto);
      expect(cleaned.lyrics![0].text, equals(original));
      expect(cleaned.lyrics![0].cues, isNull);
      expect(cleaned.lyrics![1].text, equals('Clean line'));
      expect(cleaned.lyrics![1].cues, isNotNull);
    });
  });
}
