import 'dart:typed_data';

import 'package:extended_image_library/src/gif_frame_delay.dart';
import 'package:flutter_test/flutter_test.dart';

/// Builds a minimal GIF with one Graphic Control Extension + 1x1 image
/// per entry in [delays] (hundredths of a second).
Uint8List buildGif(
  List<int> delays, {
  bool globalColorTable = false,
  List<int> imageData = const <int>[0x44, 0x01],
  List<int>? comment,
}) {
  final int packedFields = globalColorTable ? 0x80 : 0x00;
  final List<int> bytes = <int>[
    // Header
    0x47, 0x49, 0x46, 0x38, 0x39, 0x61, // GIF89a
    // Logical screen descriptor: 1x1, packed fields, bg, aspect.
    0x01, 0x00, 0x01, 0x00, packedFields, 0x00, 0x00,
  ];
  if (globalColorTable) {
    // 2 colors * 3 bytes.
    bytes.addAll(<int>[0x00, 0x00, 0x00, 0xFF, 0xFF, 0xFF]);
  }
  if (comment != null) {
    bytes.addAll(<int>[0x21, 0xFE, comment.length, ...comment, 0x00]);
  }
  for (final int delay in delays) {
    bytes.addAll(<int>[
      // Graphic Control Extension.
      0x21, 0xF9, 0x04, 0x00, delay & 0xFF, (delay >> 8) & 0xFF, 0x00, 0x00,
      // Image descriptor: left, top, width, height, packed fields.
      0x2C, 0x00, 0x00, 0x00, 0x00, 0x01, 0x00, 0x01, 0x00, 0x00,
      // LZW minimum code size, one data sub-block, block terminator.
      0x02, imageData.length, ...imageData, 0x00,
    ]);
  }
  bytes.add(0x3B); // Trailer.
  return Uint8List.fromList(bytes);
}

/// Reads back the frame delays of a GIF built by [buildGif] (no color
/// tables), by locating Graphic Control Extension blocks at their known
/// stride.
List<int> readDelays(Uint8List gif, int frameCount) {
  const int headerSize = 13;
  const int frameSize = 8 + 10 + 1 + 1 + 2 + 1;
  return <int>[
    for (int i = 0; i < frameCount; i++)
      gif[headerSize + i * frameSize + 4] |
          (gif[headerSize + i * frameSize + 5] << 8),
  ];
}

void main() {
  group('fixGifFrameDelays', () {
    test('non-GIF input is returned unchanged, marker bytes included', () {
      final Uint8List pngLike = Uint8List.fromList(<int>[
        0x89, 0x50, 0x4E, 0x47, 0x0D, 0x0A, 0x1A, 0x0A,
        // Bytes that look like a Graphic Control Extension with delay 0.
        0x21, 0xF9, 0x04, 0x00, 0x00, 0x00, 0x00, 0x00,
      ]);
      final Uint8List result = fixGifFrameDelays(pngLike);
      expect(identical(result, pngLike), isTrue);
      expect(result, equals(pngLike));
    });

    test('multiple frame delays below the minimum are raised', () {
      final Uint8List gif = buildGif(<int>[0, 2, 9, 10, 50]);
      final Uint8List result = fixGifFrameDelays(gif);
      expect(readDelays(result, 5), <int>[10, 10, 10, 10, 50]);
    });

    test('original buffer is not mutated', () {
      final Uint8List gif = buildGif(<int>[0, 2]);
      final Uint8List copy = Uint8List.fromList(gif);
      fixGifFrameDelays(gif);
      expect(gif, equals(copy));
    });

    test('truncated input is returned unchanged', () {
      final Uint8List gif = buildGif(<int>[0, 2]);
      // Cut inside the second frame's image data.
      final Uint8List truncated = Uint8List.sublistView(gif, 0, gif.length - 4);
      final Uint8List result = fixGifFrameDelays(truncated);
      expect(identical(result, truncated), isTrue);
      // Cut inside a Graphic Control Extension.
      final Uint8List truncatedGce = Uint8List.sublistView(gif, 0, 18);
      expect(identical(fixGifFrameDelays(truncatedGce), truncatedGce), isTrue);
      // Missing trailer.
      final Uint8List noTrailer = Uint8List.sublistView(gif, 0, gif.length - 1);
      expect(identical(fixGifFrameDelays(noTrailer), noTrailer), isTrue);
    });

    test('default policy keeps delays at or above 100ms as authored', () {
      final Uint8List gif = buildGif(<int>[10, 11, 100]);
      final Uint8List result = fixGifFrameDelays(gif);
      expect(identical(result, gif), isTrue);
      expect(readDelays(result, 3), <int>[10, 11, 100]);
    });

    test('marker-like bytes in image data and comments are not modified', () {
      // Image data and a comment extension both contain 21 F9 04 ... 00 00,
      // which the old byte scan would have rewritten.
      final Uint8List gif = buildGif(
        <int>[50],
        imageData: <int>[0x21, 0xF9, 0x04, 0x00, 0x00, 0x00, 0x00, 0x00],
        comment: <int>[0x21, 0xF9, 0x04, 0x00, 0x00, 0x00, 0x00, 0x00],
      );
      final Uint8List result = fixGifFrameDelays(gif);
      expect(identical(result, gif), isTrue);
      expect(result, equals(gif));
    });

    test('walks global color table before frames', () {
      final Uint8List gif = buildGif(<int>[1], globalColorTable: true);
      final Uint8List result = fixGifFrameDelays(gif);
      // Header + LSD + 6-byte GCT, delay field at +4 within the GCE.
      expect(result[13 + 6 + 4], 10);
      expect(result[13 + 6 + 5], 0);
    });

    test('custom minimum delay is honored', () {
      final Uint8List gif = buildGif(<int>[2, 20]);
      final Uint8List result = fixGifFrameDelays(gif, minDelayHundredths: 5);
      expect(readDelays(result, 2), <int>[5, 20]);
    });
  });
}
