// ignore: unnecessary_import
import 'dart:typed_data';

/// Minimum GIF frame delay, in hundredths of a second (10 = 100ms).
///
/// This preserves the policy of the original fix for
/// https://github.com/flutter/flutter/issues/29130: frames that declare a
/// delay below 100ms are raised to 100ms, matching how browsers clamp
/// unrealistically fast GIF frame delays.
const int minGifFrameDelayHundredths = 10;

const int _extensionIntroducer = 0x21;
const int _graphicControlLabel = 0xF9;
const int _imageSeparator = 0x2C;
const int _trailer = 0x3B;

/// Whether [data] starts with a GIF87a/GIF89a signature.
///
/// This is only a cheap pre-check; [fixGifFrameDelays] fully validates the
/// block structure before changing anything.
bool hasGifSignature(Uint8List data) {
  return data.length >= 6 &&
      data[0] == 0x47 && // G
      data[1] == 0x49 && // I
      data[2] == 0x46 && // F
      data[3] == 0x38 && // 8
      (data[4] == 0x37 || data[4] == 0x39) && // 7 or 9
      data[5] == 0x61; // a
}

/// Raises GIF frame delays below [minDelayHundredths] to that minimum.
///
/// The GIF block structure is walked properly (header, logical screen
/// descriptor, global/local color tables, extensions and image data
/// sub-blocks), and only the delay field of Graphic Control Extension
/// blocks is ever modified. Marker-like bytes inside image data or other
/// extensions are left alone.
///
/// [data] is never mutated. If [data] is not a well-formed GIF, is
/// truncated, or needs no change, [data] itself is returned unchanged.
Uint8List fixGifFrameDelays(
  Uint8List data, {
  int minDelayHundredths = minGifFrameDelayHundredths,
}) {
  // Header (6 bytes) + logical screen descriptor (7 bytes).
  if (!hasGifSignature(data) || data.length < 13) {
    return data;
  }

  int offset = 13;
  final int packedFields = data[10];
  if (packedFields & 0x80 != 0) {
    // Global color table: 3 * 2^(N+1) bytes.
    offset += 3 * (1 << ((packedFields & 0x07) + 1));
    if (offset > data.length) {
      return data;
    }
  }

  // Offsets of delay fields that need raising. Collected first and only
  // applied to a copy once the whole stream has been validated, so a
  // truncated or malformed GIF is returned exactly as given.
  final List<int> delayOffsets = <int>[];
  bool sawImage = false;

  while (offset < data.length) {
    final int blockType = data[offset];
    if (blockType == _trailer) {
      if (!sawImage || delayOffsets.isEmpty) {
        return data;
      }
      final Uint8List result = Uint8List.fromList(data);
      for (final int delayOffset in delayOffsets) {
        result[delayOffset] = minDelayHundredths & 0xFF;
        result[delayOffset + 1] = (minDelayHundredths >> 8) & 0xFF;
      }
      return result;
    } else if (blockType == _extensionIntroducer) {
      if (offset + 2 > data.length) {
        return data;
      }
      final int label = data[offset + 1];
      if (label == _graphicControlLabel) {
        // 0x21 0xF9 0x04 <packed> <delay lo> <delay hi> <trans index> 0x00
        if (offset + 8 > data.length ||
            data[offset + 2] != 4 ||
            data[offset + 7] != 0) {
          return data;
        }
        final int delay = data[offset + 4] | (data[offset + 5] << 8);
        if (delay < minDelayHundredths) {
          delayOffsets.add(offset + 4);
        }
        offset += 8;
      } else {
        final int? next = _skipSubBlocks(data, offset + 2);
        if (next == null) {
          return data;
        }
        offset = next;
      }
    } else if (blockType == _imageSeparator) {
      // Image descriptor: separator + 9 bytes, then optional local color
      // table, LZW minimum code size byte, and data sub-blocks.
      if (offset + 10 > data.length) {
        return data;
      }
      final int imagePackedFields = data[offset + 9];
      int next = offset + 10;
      if (imagePackedFields & 0x80 != 0) {
        next += 3 * (1 << ((imagePackedFields & 0x07) + 1));
      }
      if (next >= data.length) {
        return data;
      }
      next += 1; // LZW minimum code size.
      final int? afterData = _skipSubBlocks(data, next);
      if (afterData == null) {
        return data;
      }
      sawImage = true;
      offset = afterData;
    } else {
      return data;
    }
  }

  // Ran out of bytes before the trailer: truncated input.
  return data;
}

/// Skips a chain of data sub-blocks starting at [offset].
///
/// Returns the offset just past the terminating zero-size block, or null if
/// the chain runs past the end of [data].
int? _skipSubBlocks(Uint8List data, int offset) {
  int current = offset;
  while (true) {
    if (current >= data.length) {
      return null;
    }
    final int blockSize = data[current];
    current += 1;
    if (blockSize == 0) {
      return current;
    }
    current += blockSize;
    if (current > data.length) {
      return null;
    }
  }
}
