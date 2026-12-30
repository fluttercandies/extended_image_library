import 'dart:async';
import 'dart:typed_data';
import 'dart:ui' as ui;

import 'package:extended_image_library/extended_image_library.dart';
import 'package:flutter/painting.dart';
import 'package:flutter_test/flutter_test.dart';

Future<Uint8List> _png() async {
  final ui.PictureRecorder recorder = ui.PictureRecorder();
  final ui.Canvas canvas = ui.Canvas(recorder);
  canvas.drawColor(const ui.Color(0xff336699), ui.BlendMode.src);
  final ui.Picture picture = recorder.endRecording();
  final ui.Image image = await picture.toImage(300, 200);
  final ByteData? bytes = await image.toByteData(
    format: ui.ImageByteFormat.png,
  );
  image.dispose();
  picture.dispose();
  return bytes!.buffer.asUint8List(bytes.offsetInBytes, bytes.lengthInBytes);
}

Future<ui.Size> _decodedSize(ResizeImagePolicy policy) async {
  final Uint8List bytes = await _png();
  final ExtendedMemoryImageProvider memory = ExtendedMemoryImageProvider(bytes);
  final ExtendedResizeImage provider = ExtendedResizeImage(
    memory,
    width: 150,
    height: 150,
    maxBytes: null,
    policy: policy,
  );
  final ImageStream stream = provider.resolve(ImageConfiguration.empty);
  final Completer<ui.Size> result = Completer<ui.Size>();
  final ImageStreamListener listener = ImageStreamListener(
    (ImageInfo info, bool synchronousCall) {
      final ui.Size size = ui.Size(
        info.image.width.toDouble(),
        info.image.height.toDouble(),
      );
      info.dispose();
      if (!result.isCompleted) {
        result.complete(size);
      }
    },
    onError: (Object error, StackTrace? stackTrace) {
      if (!result.isCompleted) {
        result.completeError(error, stackTrace);
      }
    },
  );
  stream.addListener(listener);
  try {
    return await result.future.timeout(const Duration(seconds: 15));
  } finally {
    stream.removeListener(listener);
    await provider.evict();
  }
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  test('exact resize decodes a real PNG to the requested dimensions', () async {
    expect(
      await _decodedSize(ResizeImagePolicy.exact),
      const ui.Size(150, 150),
    );
  });

  test('fit resize decodes a real PNG preserving aspect ratio', () async {
    expect(await _decodedSize(ResizeImagePolicy.fit), const ui.Size(150, 100));
  });
}
