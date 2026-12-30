import 'dart:typed_data';

/// Frame delays at or below this threshold, in hundredths of a second
/// (1 = 10ms), are considered unrealistically fast.
///
/// This follows Chromium's frame-duration policy, which substitutes
/// 100ms only for durations of 10ms or less and preserves authored
/// 20-90ms frames:
/// https://chromium.googlesource.com/chromium/src/+/HEAD/third_party/blink/renderer/platform/graphics/deferred_image_decoder.cc#302
const int gifFrameDelayThresholdHundredths = 1;

/// Replacement delay, in hundredths of a second (10 = 100ms), applied to
/// frames whose authored delay is at or below
/// [gifFrameDelayThresholdHundredths].
const int gifFrameDelayReplacementHundredths = 10;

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

/// Replaces GIF frame delays at or below [thresholdHundredths] with
/// [replacementHundredths], preserving all longer authored delays.
///
/// The GIF block structure is walked properly (header, logical screen
/// descriptor, global/local color tables, extensions and image data
/// sub-blocks), and only the delay field of Graphic Control Extension
/// blocks is ever modified. Marker-like bytes inside image data or other
/// extensions are left alone.
///
/// Frames without a Graphic Control Extension have an authored delay of
/// zero, so a Graphic Control Extension carrying [replacementHundredths]
/// is inserted before such frames. A missing trailer is tolerated when
/// the stream ends exactly at a block boundary, matching decoders that
/// still play such files.
///
/// [data] is never mutated. If [data] is not a well-formed GIF, is
/// truncated inside a block, or needs no change, [data] itself is
/// returned unchanged.
Uint8List fixGifFrameDelays(
  Uint8List data, {
  int thresholdHundredths = gifFrameDelayThresholdHundredths,
  int replacementHundredths = gifFrameDelayReplacementHundredths,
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
  // Offsets of image descriptors whose frame has no preceding Graphic
  // Control Extension, and therefore an authored delay of zero.
  final List<int> insertOffsets = <int>[];
  bool sawImage = false;
  bool hasGraphicControl = false;

  Uint8List applyChanges() {
    if (!sawImage || (delayOffsets.isEmpty && insertOffsets.isEmpty)) {
      return data;
    }
    if (insertOffsets.isEmpty) {
      final Uint8List result = Uint8List.fromList(data);
      for (final int delayOffset in delayOffsets) {
        result[delayOffset] = replacementHundredths & 0xFF;
        result[delayOffset + 1] = (replacementHundredths >> 8) & 0xFF;
      }
      return result;
    }
    final BytesBuilder builder = BytesBuilder(copy: false);
    int cursor = 0;
    for (final int insertOffset in insertOffsets) {
      builder.add(Uint8List.sublistView(data, cursor, insertOffset));
      builder.add(<int>[
        _extensionIntroducer,
        _graphicControlLabel,
        4,
        0,
        replacementHundredths & 0xFF,
        (replacementHundredths >> 8) & 0xFF,
        0,
        0,
      ]);
      cursor = insertOffset;
    }
    builder.add(Uint8List.sublistView(data, cursor));
    final Uint8List result = builder.toBytes();
    // Delay offsets shift by one inserted block per insertion before them.
    for (final int delayOffset in delayOffsets) {
      int shift = 0;
      for (final int insertOffset in insertOffsets) {
        if (insertOffset <= delayOffset) {
          shift += 8;
        }
      }
      result[delayOffset + shift] = replacementHundredths & 0xFF;
      result[delayOffset + shift + 1] = (replacementHundredths >> 8) & 0xFF;
    }
    return result;
  }

  while (offset < data.length) {
    final int blockType = data[offset];
    if (blockType == _trailer) {
      return applyChanges();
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
        if (delay <= thresholdHundredths) {
          delayOffsets.add(offset + 4);
        }
        hasGraphicControl = true;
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
      if (!hasGraphicControl) {
        insertOffsets.add(offset);
      }
      hasGraphicControl = false;
      sawImage = true;
      offset = afterData;
    } else {
      return data;
    }
  }

  // Ran out of bytes before the trailer. The loop only reaches here at
  // a block boundary, so this is a missing-trailer file rather than a
  // truncation inside a block; decoders still play it, so apply.
  return applyChanges();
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
