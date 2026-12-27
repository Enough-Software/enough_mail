import 'dart:convert' as convert;
import 'dart:typed_data';

import 'package:enough_convert/enough_convert.dart';

import '../mail_conventions.dart';
import '../private/util/ascii_runes.dart';
import 'base64_mail_codec.dart';
import 'korean_mail_encoding.dart';
import 'quoted_printable_mail_codec.dart';

/// The used header encoding mechanism
enum HeaderEncoding {
  /// Q encoding similar to QuotedPrintable
  Q,

  /// Base64 encoding
  B,

  /// No encoding
  none,
}

/// Encodes and decodes base-64 and quoted printable encoded texts
///
/// Compare https://tools.ietf.org/html/rfc2045#page-19
/// and https://tools.ietf.org/html/rfc2045#page-23 for details
abstract class MailCodec {
  /// Creates a new mail codec
  const MailCodec();

  /// No transfer encoding
  static const String contentTransferEncodingNone = 'none';

  // The three groups are the charset, transfer encoding and encoded text.
  // Charset and encoding are tokens (RFC 2047 section 2): a literal '=?' in
  // the text must not swallow the encoded word that follows it.
  static final _headerEncodingExpression = RegExp(
    r'=\?([^?=\s]+)\?([^?=\s]+)\?(.*?)\?=',
  );
  static final _wordSeparator = RegExp(r'^[ \t]*(?:\r\n[ \t]+)*$');

  /// UTF8 encoding
  static const encodingUtf8 = convert.Utf8Codec(allowMalformed: true);

  /// ISO-8859-1 encoding
  static const encodingLatin1 = convert.Latin1Codec(allowInvalid: true);

  /// ASCII encoding
  static const encodingAscii = convert.AsciiCodec(allowInvalid: true);
  static final _charsetCodecsByName = <String, convert.Encoding Function()>{
    'utf-8': () => encodingUtf8,
    'utf8': () => encodingUtf8,
    'latin-1': () => encodingLatin1,
    'iso-8859-1': () => encodingLatin1,
    'iso8859-1': () => encodingLatin1,
    'iso-8859-2': () => const Latin2Codec(allowInvalid: true),
    'iso8859-2': () => const Latin2Codec(allowInvalid: true),
    'iso-8859-3': () => const Latin3Codec(allowInvalid: true),
    'iso8859-3': () => const Latin3Codec(allowInvalid: true),
    'iso-8859-4': () => const Latin4Codec(allowInvalid: true),
    'iso8859-4': () => const Latin4Codec(allowInvalid: true),
    'iso-8859-5': () => const Latin5Codec(allowInvalid: true),
    'iso8859-5': () => const Latin5Codec(allowInvalid: true),
    'iso-8859-6': () => const Latin6Codec(allowInvalid: true),
    'iso8859-6': () => const Latin6Codec(allowInvalid: true),
    'iso-8859-7': () => const Latin7Codec(allowInvalid: true),
    'iso8859-7': () => const Latin7Codec(allowInvalid: true),
    'iso-8859-8': () => const Latin8Codec(allowInvalid: true),
    'iso8859-8': () => const Latin8Codec(allowInvalid: true),
    // the -i (logical) and -e (explicit) variants only differ in how the
    // text direction is meant, the characters are the same as iso-8859-8
    'iso-8859-8-i': () => const Latin8Codec(allowInvalid: true),
    'iso-8859-8-e': () => const Latin8Codec(allowInvalid: true),
    'iso-8859-9': () => const Latin9Codec(allowInvalid: true),
    'iso8859-9': () => const Latin9Codec(allowInvalid: true),
    'iso-8859-10': () => const Latin10Codec(allowInvalid: true),
    'iso8859-10': () => const Latin10Codec(allowInvalid: true),
    'iso-8859-11': () => const Latin11Codec(allowInvalid: true),
    'iso8859-11': () => const Latin11Codec(allowInvalid: true),
    // iso-8859-12 does not exist...
    'iso-8859-13': () => const Latin13Codec(allowInvalid: true),
    'iso8859-13': () => const Latin13Codec(allowInvalid: true),
    'iso-8859-14': () => const Latin14Codec(allowInvalid: true),
    'iso8859-14': () => const Latin14Codec(allowInvalid: true),
    'iso-8859-15': () => const Latin15Codec(allowInvalid: true),
    'iso8859-15': () => const Latin15Codec(allowInvalid: true),
    'iso-8859-16': () => const Latin16Codec(allowInvalid: true),
    'iso8859-16': () => const Latin16Codec(allowInvalid: true),
    'windows-1250': () => const Windows1250Codec(allowInvalid: true),
    'cp1250': () => const Windows1250Codec(allowInvalid: true),
    'cp-1250': () => const Windows1250Codec(allowInvalid: true),
    'windows-1251': () => const Windows1251Codec(allowInvalid: true),
    'cp1251': () => const Windows1251Codec(allowInvalid: true),
    'windows-1252': () => const Windows1252Codec(allowInvalid: true),
    'cp1252': () => const Windows1252Codec(allowInvalid: true),
    'cp-1252': () => const Windows1252Codec(allowInvalid: true),
    'windows-1253': () => const Windows1253Codec(allowInvalid: true),
    'cp1253': () => const Windows1253Codec(allowInvalid: true),
    'cp-1253': () => const Windows1253Codec(allowInvalid: true),
    'windows-1254': () => const Windows1254Codec(allowInvalid: true),
    'cp1254': () => const Windows1254Codec(allowInvalid: true),
    'cp-1254': () => const Windows1254Codec(allowInvalid: true),
    'windows-1255': () => const Windows1255Codec(allowInvalid: true),
    'cp1255': () => const Windows1255Codec(allowInvalid: true),
    'cp-1255': () => const Windows1255Codec(allowInvalid: true),
    'windows-1256': () => const Windows1256Codec(allowInvalid: true),
    'cp1256': () => const Windows1256Codec(allowInvalid: true),
    'cp-1256': () => const Windows1256Codec(allowInvalid: true),
    'gbk': () => const GbkCodec(allowInvalid: true),
    'gb2312': () => const GbkCodec(allowInvalid: true),
    'gb-2312': () => const GbkCodec(allowInvalid: true),
    'cp-936': () => const GbkCodec(allowInvalid: true),
    'windows-936': () => const GbkCodec(allowInvalid: true),
    'gb18030': () => const GbkCodec(allowInvalid: true),
    'chinese': () => const GbkCodec(allowInvalid: true),
    'csgb2312': () => const GbkCodec(allowInvalid: true),
    'csgb231280': () => const GbkCodec(allowInvalid: true),
    'csiso58gb231280': () => const GbkCodec(allowInvalid: true),
    'iso-ir-58': () => const GbkCodec(allowInvalid: true),
    'x-mac-chinesesimp': () => const GbkCodec(allowInvalid: true),
    'big5': () => const Big5Codec(allowInvalid: true),
    'big-5': () => const Big5Codec(allowInvalid: true),
    'euc-kr': KoreanMailEncoding.new,
    'euckr': KoreanMailEncoding.new,
    'ks_c_5601-1987': KoreanMailEncoding.new,
    'ksc5601': KoreanMailEncoding.new,
    'cp949': KoreanMailEncoding.new,
    'windows-949': KoreanMailEncoding.new,
    'koi8': () => const Koi8rCodec(allowInvalid: true),
    'koi8-r': () => const Koi8rCodec(allowInvalid: true),
    'koi8-u': () => const Koi8uCodec(allowInvalid: true),
    'us-ascii': () => encodingAscii,
    'ascii': () => encodingAscii,
  };
  static final _textDecodersByName =
      <
        String,
        String Function(
          String text,
          convert.Encoding encoding, {
          required bool isHeader,
        })
      >{
        'q': quotedPrintable.decodeText,
        'quoted-printable': quotedPrintable.decodeText,
        'b': base64.decodeText,
        'base64': base64.decodeText,
        'base-64': base64.decodeText,
        '7bit': decodeOnlyCodec,
        '8bit': decodeOnlyCodec,
        contentTransferEncodingNone: decodeOnlyCodec,
      };

  // Every encoding _textDecodersByName knows must appear here too. A missing
  // entry is not a decode failure the caller can see: decodeBinary falls
  // back to the undecoded source and only prints, so an attachment in that
  // encoding is silently written out corrupt.
  static final _binaryDecodersByName = <String, Uint8List Function(String)>{
    'b': base64.decodeData,
    'base64': base64.decodeData,
    'base-64': base64.decodeData,
    'q': quotedPrintable.decodeData,
    'quoted-printable': quotedPrintable.decodeData,
    'binary': decodeBinaryTextData,
    '7bit': decode8BitTextData,
    '8bit': decode8BitTextData,
    contentTransferEncodingNone: decode8BitTextData,
  };

  /// bas64 mail codec
  static const base64 = Base64MailCodec();

  /// quoted printable mail codec
  static const quotedPrintable = QuotedPrintableMailCodec();

  /// Encodes the specified text in the chosen codec's format.
  ///
  /// [text] specifies the text to be encoded.
  /// [codec] the optional codec, which defaults to utf8.
  /// Set [wrap] to false in case you do not want to wrap lines.
  String encodeText(
    String text, {
    convert.Codec codec = encodingUtf8,
    bool wrap = true,
  });

  /// Encodes the header text in the chosen codec's only if required.
  ///
  /// [text] specifies the text to be encoded.
  /// Set the optional [fromStart] to true in case the encoding should
  /// start at the beginning of the text and not in the middle.
  String encodeHeader(String text, {bool fromStart = false});

  /// Encodes the given [part] text.
  Uint8List decodeData(String part);

  /// Decodes the given [part] text with the given [codec].
  ///
  /// [isHeader] is set to the `true` when this text originates from a header
  String decodeText(
    String part,
    convert.Encoding codec, {
    bool isHeader = false,
  });

  /// Decodes the given header [input] value.
  static String? decodeHeader(final String? input) {
    if (input == null || input.isEmpty) {
      return input;
    }
    final buffer = StringBuffer();
    _decodeHeaderImpl(input.replaceAll('\r\n ', ''), buffer);

    return buffer.toString();
  }

  /// Extracts the lower case charset from the charset field of an encoded
  /// word, dropping the optional language that RFC 2231 section 5 appends
  /// after an asterisk, as in `us-ascii*en`.
  static String _charsetName(String charsetField) {
    final languageStart = charsetField.indexOf('*');

    return (languageStart == -1
            ? charsetField
            : charsetField.substring(0, languageStart))
        .toLowerCase();
  }

  static void _decodeHeaderImpl(final String input, StringBuffer buffer) {
    final words = _headerEncodingExpression.allMatches(input).iterator;
    var hasWord = words.moveNext();
    var offset = 0;
    while (hasWord) {
      final match = words.current;
      final characterEncodingName = _charsetName(match[1]!);
      final decoderName = match[2]!.toLowerCase();

      final codec = _charsetCodecsByName[characterEncodingName]?.call();
      if (codec == null) {
        print('Error: no encoding found for [$characterEncodingName].');
        buffer.write(input.substring(offset));

        return;
      }
      final decoder = _textDecodersByName[decoderName];
      if (decoder == null) {
        print('Error: no decoder found for [$decoderName].');
        buffer.write(input.substring(offset));

        return;
      }

      // RFC 2047 section 6.2: ignore whitespace only between encoded words.
      final gap = input.substring(offset, match.start);
      if (offset == 0 || !_wordSeparator.hasMatch(gap)) {
        buffer.write(gap);
      }

      // Some senders split a multibyte character across words. Only join
      // matching encodings, and never append data after Base64 padding.
      final part = StringBuffer();
      do {
        final word = words.current;
        final text = word[3]!;
        part.write(text);
        offset = word.end;
        hasWord = words.moveNext();
        final canJoin =
            decoderName == 'q' || (decoderName == 'b' && !text.endsWith('='));
        if (!canJoin) {
          break;
        }
      } while (hasWord &&
          _charsetName(words.current[1]!) == characterEncodingName &&
          words.current[2]!.toLowerCase() == decoderName &&
          _wordSeparator.hasMatch(
            input.substring(offset, words.current.start),
          ));

      String decoded;
      try {
        decoded = decoder(part.toString(), codec, isHeader: true);
      } catch (e) {
        // keep an undecodable encoded word as is instead of failing the
        // whole header, the input comes from untrusted senders
        final sequence = input.substring(match.start, offset);
        print('unable to decode encoded word [$sequence]: $e');
        decoded = sequence;
      }
      buffer.write(decoded);
    }
    buffer.write(input.substring(offset));
  }

  /// Detects the encoding used in the given header [value].
  static HeaderEncoding detectHeaderEncoding(String value) {
    final match = _headerEncodingExpression.firstMatch(value);
    if (match == null || match[3]!.isEmpty) {
      return HeaderEncoding.none;
    }
    final group = match.group(0);

    return group?.contains('?B?') ?? group?.contains('?b?') ?? false
        ? HeaderEncoding.B
        : HeaderEncoding.Q;
  }

  /// Decodes the given binary [text]
  static Uint8List decodeBinary(
    final String text,
    final String? transferEncoding,
  ) {
    final tEncoding = transferEncoding ?? contentTransferEncodingNone;
    final decoder = _binaryDecodersByName[tEncoding.toLowerCase()];
    if (decoder == null) {
      print('Error: no binary decoder found for [$tEncoding].');

      return Uint8List.fromList(text.codeUnits);
    }

    return decoder(text);
  }

  /// Decodes the given [data]
  static String decodeAsText(
    final Uint8List data,
    final String? transferEncoding,
    final String? charset,
  ) {
    if (transferEncoding == null && charset == null) {
      // this could be a) UTF-8 or b) UTF-16 most likely:
      final utf8Decoded = encodingUtf8.decode(data, allowMalformed: true);
      if (utf8Decoded.contains('�')) {
        final comparison = String.fromCharCodes(data);
        if (!comparison.contains('�')) {
          return comparison;
        }
      }

      return utf8Decoded;
    }
    // there is actually just one interesting case:
    // when the transfer encoding is 8bit, the text needs to be decoded with
    // the specified charset.
    // Note that some mail senders also declare 7bit message encoding even when
    // UTF8 or other 8bit encodings are used.
    // In other cases the text is ASCII and the 'normal' decodeAnyText method
    // can be used.
    final transferEncodingLC = transferEncoding?.toLowerCase() ?? '8bit';
    if (transferEncodingLC == '8bit' ||
        transferEncodingLC == '7bit' ||
        transferEncodingLC == 'binary') {
      final cs = charset ?? 'utf8';
      final codec = _charsetCodecsByName[cs.toLowerCase()]?.call();
      if (codec == null) {
        print('Error: no encoding found for charset [$cs].');

        return encodingUtf8.decode(data, allowMalformed: true);
      }
      final decodedText = codec.decode(data);

      return decodedText;
    }
    final text = String.fromCharCodes(data);

    return decodeAnyText(text, transferEncoding, charset);
  }

  /// Decodes the given [text]
  static String decodeAnyText(
    final String text,
    final String? transferEncoding,
    final String? charset,
  ) {
    final transferEnc = transferEncoding ?? contentTransferEncodingNone;
    final decoder = _textDecodersByName[transferEnc.toLowerCase()];
    if (decoder == null) {
      print(
        'Error: no decoder found for '
        'content-transfer-encoding [$transferEnc].',
      );

      return text;
    }
    final cs = charset ?? 'utf8';
    final codec = _charsetCodecsByName[cs.toLowerCase()]?.call();
    if (codec == null) {
      print('Error: no encoding found for charset [$cs].');

      return text;
    }

    return decoder(text, codec, isHeader: false);
  }

  /// Decodes binary from the given text [part], with its line breaks.
  ///
  /// The text is encoded as UTF-8, the charset every MIME parser of this
  /// package decodes its input with.
  static Uint8List decodeBinaryTextData(String part) =>
      encodingUtf8.encode(part);

  /// Decodes the data from the given 8bit text [part], with its line breaks.
  static Uint8List decode8BitTextData(final String part) =>
      decodeBinaryTextData(part);

  /// Is a noop
  static String decodeOnlyCodec(
    String part,
    convert.Encoding codec, {
    bool isHeader = false,
  }) => part;

  /// Wraps the text so that it stays within email's 76 characters
  /// per line convention.
  ///
  /// [text] the text that should be wrapped.
  /// Set [wrapAtWordBoundary] to true in case the text should be wrapped
  /// at word boundaries / spaces.
  static String wrapText(String text, {bool wrapAtWordBoundary = false}) {
    if (text.length <= MailConventions.textLineMaxLength) {
      return text;
    }
    final buffer = StringBuffer();
    final runes = text.runes.toList(growable: false);
    int? lastRune;
    int? lastSpaceIndex;
    var currentLineLength = 0;
    var currentLineStartIndex = 0;
    for (var runeIndex = 0; runeIndex < runes.length; runeIndex++) {
      final rune = runes[runeIndex];
      if (rune == AsciiRunes.runeLineFeed &&
          lastRune == AsciiRunes.runeCarriageReturn) {
        buffer.write(
          String.fromCharCodes(
            runes.sublist(currentLineStartIndex, runeIndex + 1),
          ),
        );
        currentLineLength = 0;
        currentLineStartIndex = runeIndex + 1;
        lastSpaceIndex = null;
      } else {
        if (wrapAtWordBoundary &&
            (rune == AsciiRunes.runeSpace || rune == AsciiRunes.runeTab)) {
          lastSpaceIndex = runeIndex;
        }
        currentLineLength++;
        if (currentLineLength >= MailConventions.textLineMaxLength) {
          // edge case: this could be in the middle of a \r\n sequence:
          if (rune == AsciiRunes.runeCarriageReturn &&
              runeIndex < runes.length - 1 &&
              runes[runeIndex + 1] == AsciiRunes.runeLineFeed) {
            lastRune = rune;
            continue; // the break will be handled in the next loop iteration
          }
          var endIndex = (wrapAtWordBoundary && lastSpaceIndex != null)
              ? lastSpaceIndex
              : runeIndex;
          if (endIndex < runes.length - 1) {
            endIndex++;
          }
          buffer
            ..write(
              String.fromCharCodes(
                runes.sublist(currentLineStartIndex, endIndex),
              ),
            )
            ..write('\r\n');
          currentLineLength = 0;
          currentLineStartIndex = endIndex;
          lastSpaceIndex = null;
        }
      }
      lastRune = rune;
    }

    if (currentLineStartIndex < runes.length) {
      buffer.write(String.fromCharCodes(runes.sublist(currentLineStartIndex)));
    }

    return buffer.toString();
  }
}
