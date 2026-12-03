import 'dart:convert';
import 'dart:typed_data';

import 'package:enough_convert/enough_convert.dart';
import 'package:finamp/models/jellyfin_models.dart';

enum _DetectedLyricEncoding {
  none,
  utf8FromLatin1,
  doubleUtf8FromLatin1,
  gbkFromLatin1,
  big5FromLatin1,
  utf16LeFromLatin1,
  utf16BeFromLatin1,
}

/// Repairs common mojibake / garbled character encodings in lyrics returned by
/// Jellyfin or cached offline, such as:
/// - UTF-8 bytes mis-decoded as ISO-8859-1 / Windows-1252 (single or double)
/// - GBK / GB2312 / Big5 bytes mis-decoded as ISO-8859-1 / Windows-1252
/// - UTF-16 LE/BE bytes stored as Latin-1
/// - UTF-8 BOM, stray NUL bytes, and common HTML character entities
class LyricsEncodingHelper {
  static const GbkCodec _gbkCodec = GbkCodec(allowInvalid: false);
  static const Big5Codec _big5Codec = Big5Codec(allowInvalid: false);

  /// Maps Windows-1252 characters in 0x80..0x9F back to their original single-byte values.
  static const Map<int, int> _windows1252ReverseMap = {
    0x20AC: 0x80,
    0x201A: 0x82,
    0x0192: 0x83,
    0x201E: 0x84,
    0x2026: 0x85,
    0x2020: 0x86,
    0x2021: 0x87,
    0x02C6: 0x88,
    0x2030: 0x89,
    0x0160: 0x8A,
    0x2039: 0x8B,
    0x0152: 0x8C,
    0x017D: 0x8E,
    0x2018: 0x91,
    0x2019: 0x92,
    0x201C: 0x93,
    0x201D: 0x94,
    0x2022: 0x95,
    0x2013: 0x96,
    0x2014: 0x97,
    0x02DC: 0x98,
    0x2122: 0x99,
    0x0161: 0x9A,
    0x203A: 0x9B,
    0x0153: 0x9C,
    0x017E: 0x9E,
    0x0178: 0x9F,
  };

  /// Sanitizes a [LyricDto] in place (returning a cleaned copy) using both
  /// song-wide encoding consensus across all lyric lines and per-line fallback.
  static LyricDto sanitizeLyricDto(LyricDto dto) {
    final lines = dto.lyrics;
    final cleanedMetadata = _sanitizeMetadata(dto.metadata);
    if (lines == null || lines.isEmpty) {
      return LyricDto(metadata: cleanedMetadata, lyrics: lines);
    }

    final rawTexts = lines.map((line) => _preClean(line.text)).toList();
    final songEncoding = _detectSongEncoding(rawTexts);

    final cleanedLines = List<LyricLine>.generate(lines.length, (i) {
      final original = lines[i];
      final preCleaned = rawTexts[i];
      if (preCleaned == null) {
        return original;
      }

      String fixed = _applyEncoding(preCleaned, songEncoding) ?? preCleaned;
      // If song-level detection found nothing (or mixed encodings exist in one file),
      // still check if this individual line has recoverable mojibake.
      if (fixed == preCleaned) {
        final lineEncoding = _detectSongEncoding([preCleaned]);
        if (lineEncoding != _DetectedLyricEncoding.none) {
          fixed = _applyEncoding(preCleaned, lineEncoding) ?? preCleaned;
        }
      }

      fixed = _postClean(fixed);

      List<LyricLineCue>? cues = original.cues;
      if (cues != null && fixed.length != (original.text?.length ?? 0)) {
        // Character offsets from a mojibake string no longer align after decoding.
        cues = null;
      }

      return LyricLine(text: fixed, start: original.start, cues: cues);
    });

    return LyricDto(metadata: cleanedMetadata, lyrics: cleanedLines);
  }

  /// Repairs a single lyric line or text snippet.
  static String fixText(String text) {
    final pre = _preClean(text) ?? text;
    final detected = _detectSongEncoding([pre]);
    final decoded = _applyEncoding(pre, detected) ?? pre;
    return _postClean(decoded);
  }

  static LyricMetadata? _sanitizeMetadata(LyricMetadata? metadata) {
    if (metadata == null) return null;
    return LyricMetadata(
      artist: metadata.artist != null ? fixText(metadata.artist!) : null,
      album: metadata.album != null ? fixText(metadata.album!) : null,
      title: metadata.title != null ? fixText(metadata.title!) : null,
      author: metadata.author != null ? fixText(metadata.author!) : null,
      length: metadata.length,
      by: metadata.by != null ? fixText(metadata.by!) : null,
      offset: metadata.offset,
      creator: metadata.creator != null ? fixText(metadata.creator!) : null,
      version: metadata.version,
      isSynced: metadata.isSynced,
    );
  }

  static String? _preClean(String? input) {
    if (input == null) return null;
    var s = input;
    if (s.startsWith('\uFEFF')) {
      s = s.substring(1);
    }
    s = s.replaceAll('\r\n', '\n').replaceAll('\r', '\n');
    return s;
  }

  static String _postClean(String input) {
    var s = input.replaceAll('\u0000', '').replaceAll('\uFEFF', '');
    if (s.contains('&')) {
      s = s
          .replaceAll('&amp;', '&')
          .replaceAll('&lt;', '<')
          .replaceAll('&gt;', '>')
          .replaceAll('&quot;', '"')
          .replaceAll('&#39;', "'")
          .replaceAll('&apos;', "'")
          .replaceAll('&nbsp;', ' ');
    }
    return s;
  }

  static _DetectedLyricEncoding _detectSongEncoding(List<String?> lines) {
    final nonEmpty = lines.whereType<String>().where((s) => s.trim().isNotEmpty).toList();
    if (nonEmpty.isEmpty) return _DetectedLyricEncoding.none;

    final combined = nonEmpty.join('\n');

    // Fast path: pure ASCII or already clean CJK with no mojibake markers.
    if (_isPureAscii(combined)) {
      return _DetectedLyricEncoding.none;
    }

    // Check UTF-16 byte stream disguised as Latin-1 (contains NUL bytes or UTF-16 BOM).
    final rawBytes = _toSingleBytes(combined);
    if (rawBytes != null && _looksLikeUtf16Bytes(rawBytes)) {
      final leText = _tryDecodeUtf16(rawBytes, bigEndian: false);
      final beText = _tryDecodeUtf16(rawBytes, bigEndian: true);
      final baseScore = _scoreText(combined);
      final leScore = leText != null ? _scoreText(leText) : -999999;
      final beScore = beText != null ? _scoreText(beText) : -999999;
      if (leScore > baseScore && leScore >= beScore) {
        return _DetectedLyricEncoding.utf16LeFromLatin1;
      }
      if (beScore > baseScore && beScore > leScore) {
        return _DetectedLyricEncoding.utf16BeFromLatin1;
      }
    }

    // If text already has real CJK / Hangul / Kana and no obvious mojibake indicators, leave untouched.
    if (_hasValidCjk(combined) && !_hasMojibakeIndicators(combined)) {
      return _DetectedLyricEncoding.none;
    }

    if (rawBytes == null) {
      return _DetectedLyricEncoding.none;
    }

    // Only attempt single-byte recovery when there are high bytes (>= 0x80).
    if (!rawBytes.any((b) => b >= 0x80)) {
      return _DetectedLyricEncoding.none;
    }

    final originalScore = _scoreText(combined);
    _DetectedLyricEncoding bestEncoding = _DetectedLyricEncoding.none;
    int bestScore = originalScore;

    // 1. Try single UTF-8 recovery
    final utf8Candidate = _tryDecodeUtf8(rawBytes);
    if (utf8Candidate != null) {
      final utf8Score = _scoreText(utf8Candidate);
      if (utf8Score > bestScore + 2) {
        bestScore = utf8Score;
        bestEncoding = _DetectedLyricEncoding.utf8FromLatin1;
      }

      // 2. Try double-encoded UTF-8 recovery
      final secondBytes = _toSingleBytes(utf8Candidate);
      if (secondBytes != null && secondBytes.any((b) => b >= 0x80)) {
        final doubleUtf8 = _tryDecodeUtf8(secondBytes);
        if (doubleUtf8 != null) {
          final doubleScore = _scoreText(doubleUtf8);
          if (doubleScore > originalScore + 2 && (_hasValidCjk(doubleUtf8) || doubleScore > bestScore + 2)) {
            return _DetectedLyricEncoding.doubleUtf8FromLatin1;
          }
        }
      }
    }

    // 3. Try GBK (GB2312 / GB18030 subset) recovery across all lines.
    // Genuine GBK/Big5 CJK text predominantly uses high-byte lead + high-byte trail pairs (>= 0x80),
    // whereas European accented words (e.g. "cafés") have isolated high bytes followed by ASCII [a-z].
    if (_hasDoubleHighBytePairs(rawBytes)) {
      final gbkCandidate = _tryDecodeGbk(rawBytes);
      if (gbkCandidate != null && _hasValidCjk(gbkCandidate)) {
        final gbkScore = _scoreText(gbkCandidate);
        if (gbkScore > bestScore + 2) {
          bestScore = gbkScore;
          bestEncoding = _DetectedLyricEncoding.gbkFromLatin1;
        }
      }

      // 4. Try Big5 recovery across all lines
      final big5Candidate = _tryDecodeBig5(rawBytes);
      if (big5Candidate != null && _hasValidCjk(big5Candidate)) {
        final big5Score = _scoreText(big5Candidate);
        if (big5Score > bestScore + 2) {
          bestScore = big5Score;
          bestEncoding = _DetectedLyricEncoding.big5FromLatin1;
        }
      }
    }

    return bestEncoding;
  }

  static bool _hasDoubleHighBytePairs(List<int> bytes) {
    for (int i = 0; i + 1 < bytes.length; i++) {
      if (bytes[i] >= 0x81 && bytes[i + 1] >= 0x80) {
        return true;
      }
    }
    return false;
  }

  static String? _applyEncoding(String text, _DetectedLyricEncoding encoding) {
    if (encoding == _DetectedLyricEncoding.none) return text;
    final bytes = _toSingleBytes(text);
    if (bytes == null) return null;

    switch (encoding) {
      case _DetectedLyricEncoding.none:
        return text;
      case _DetectedLyricEncoding.utf8FromLatin1:
        return _tryDecodeUtf8(bytes);
      case _DetectedLyricEncoding.doubleUtf8FromLatin1:
        final first = _tryDecodeUtf8(bytes);
        if (first == null) return null;
        final secondBytes = _toSingleBytes(first);
        if (secondBytes == null) return null;
        return _tryDecodeUtf8(secondBytes);
      case _DetectedLyricEncoding.gbkFromLatin1:
        return _tryDecodeGbk(bytes);
      case _DetectedLyricEncoding.big5FromLatin1:
        return _tryDecodeBig5(bytes);
      case _DetectedLyricEncoding.utf16LeFromLatin1:
        return _tryDecodeUtf16(bytes, bigEndian: false);
      case _DetectedLyricEncoding.utf16BeFromLatin1:
        return _tryDecodeUtf16(bytes, bigEndian: true);
    }
  }

  /// Converts a string that was decoded as ISO-8859-1 or Windows-1252 back to raw bytes.
  /// Returns null if any character cannot map to a single byte 0x00..0xFF.
  static Uint8List? _toSingleBytes(String input) {
    final out = <int>[];
    for (final unit in input.runes) {
      if (unit <= 0xFF) {
        out.add(unit);
      } else {
        final mapped = _windows1252ReverseMap[unit];
        if (mapped != null) {
          out.add(mapped);
        } else {
          return null;
        }
      }
    }
    return Uint8List.fromList(out);
  }

  static String? _tryDecodeUtf8(List<int> bytes) {
    try {
      return utf8.decode(bytes, allowMalformed: false);
    } catch (_) {
      return null;
    }
  }

  static String? _tryDecodeGbk(List<int> bytes) {
    try {
      return _gbkCodec.decode(bytes);
    } catch (_) {
      return null;
    }
  }

  static String? _tryDecodeBig5(List<int> bytes) {
    try {
      return _big5Codec.decode(bytes);
    } catch (_) {
      return null;
    }
  }

  static bool _looksLikeUtf16Bytes(List<int> bytes) {
    if (bytes.length < 2) return false;
    if ((bytes[0] == 0xFF && bytes[1] == 0xFE) || (bytes[0] == 0xFE && bytes[1] == 0xFF)) {
      return true;
    }
    int zeroCount = 0;
    for (final b in bytes) {
      if (b == 0) zeroCount++;
    }
    return zeroCount > 0 && bytes.length.isEven && zeroCount >= bytes.length ~/ 4;
  }

  static String? _tryDecodeUtf16(List<int> bytes, {required bool bigEndian}) {
    int offset = 0;
    bool be = bigEndian;
    if (bytes.length >= 2) {
      if (bytes[0] == 0xFF && bytes[1] == 0xFE) {
        be = false;
        offset = 2;
      } else if (bytes[0] == 0xFE && bytes[1] == 0xFF) {
        be = true;
        offset = 2;
      }
    }
    final remaining = bytes.length - offset;
    if (remaining <= 0 || remaining.isOdd) return null;

    final codeUnits = Uint16List(remaining ~/ 2);
    for (int i = 0; i < codeUnits.length; i++) {
      final b0 = bytes[offset + i * 2];
      final b1 = bytes[offset + i * 2 + 1];
      codeUnits[i] = be ? ((b0 << 8) | b1) : ((b1 << 8) | b0);
    }
    try {
      return String.fromCharCodes(codeUnits);
    } catch (_) {
      return null;
    }
  }

  static bool _isPureAscii(String s) {
    for (final unit in s.codeUnits) {
      if (unit > 0x7F) return false;
    }
    return true;
  }

  static bool _hasValidCjk(String s) {
    for (final r in s.runes) {
      if (_isCjkIdeograph(r) || _isKana(r) || _isHangul(r)) {
        return true;
      }
    }
    return false;
  }

  static bool _hasMojibakeIndicators(String s) {
    for (final r in s.runes) {
      if ((r >= 0x0080 && r <= 0x009F) || r == 0xFFFD) return true;
      if (r >= 0x00C0 && r <= 0x00FF) return true;
    }
    return false;
  }

  static bool _isCjkIdeograph(int r) => (r >= 0x4E00 && r <= 0x9FFF) || (r >= 0x3400 && r <= 0x4DBF);
  static bool _isKana(int r) => (r >= 0x3040 && r <= 0x30FF);
  static bool _isHangul(int r) => (r >= 0xAC00 && r <= 0xD7AF);
  static bool _isCjkPunctuation(int r) => (r >= 0x3000 && r <= 0x303F) || (r >= 0xFF00 && r <= 0xFFEF);

  /// Scores decoded text quality to distinguish genuine CJK/UTF-8 text from mojibake.
  static int _scoreText(String s) {
    int score = 0;
    int latinHighCount = 0;
    int cjkCount = 0;

    for (final r in s.runes) {
      if (r == 0xFFFD || r == 0x0000) {
        score -= 40;
      } else if (r >= 0x0080 && r <= 0x009F) {
        // C1 control characters are almost never valid in lyric text
        score -= 25;
      } else if (r >= 0xE000 && r <= 0xF8FF) {
        // Private Use Area (often produced by decoding wrong double-byte charset)
        score -= 15;
      } else if (_isCjkIdeograph(r)) {
        cjkCount++;
        score += 5;
      } else if (_isKana(r) || _isHangul(r)) {
        cjkCount++;
        score += 5;
      } else if (_isCjkPunctuation(r)) {
        score += 3;
      } else if (r >= 0x00A0 && r <= 0x00FF) {
        latinHighCount++;
        score -= 3;
      } else if (_windows1252ReverseMap.containsKey(r)) {
        // Characters like € ‚ ƒ „ … † ‡ ˆ ‰ Š ‹ Œ Ž ‘ ’ “ ” • – — ˜ ™ š › œ ž Ÿ
        // can appear legitimately (e.g. smart quotes), so penalize lightly unless clustered
        score -= 1;
      } else if (r >= 0x0020 && r <= 0x007E || r == 0x000A || r == 0x0009) {
        score += 1;
      }
    }

    // Bonus when a line contains multiple CJK characters cleanly
    if (cjkCount >= 2 && latinHighCount == 0) {
      score += cjkCount * 2;
    }
    return score;
  }
}
