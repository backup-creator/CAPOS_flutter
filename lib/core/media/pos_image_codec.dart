import 'dart:math' as math;
import 'dart:typed_data';

import 'package:image/image.dart' as img;

enum PosImageKind { productThumbnail, branding }

class PosImageCodec {
  static const productMaxBytes = 32 * 1024;
  static const brandingMaxBytes = 64 * 1024;
  static const productMaxDimension = 128;
  static const brandingMaxDimension = 256;

  static Uint8List normalize(Uint8List bytes, PosImageKind kind) {
    if (bytes.isEmpty) throw const FormatException('Image file is empty.');
    final decoded = img.decodeImage(bytes);
    if (decoded == null) {
      throw const FormatException(
        'The selected file is not a supported image.',
      );
    }

    final maxDimension = kind == PosImageKind.productThumbnail
        ? productMaxDimension
        : brandingMaxDimension;
    final maxBytes = kind == PosImageKind.productThumbnail
        ? productMaxBytes
        : brandingMaxBytes;
    var width = decoded.width;
    var height = decoded.height;
    final scale = math.min(1.0, maxDimension / math.max(width, height));
    width = math.max(1, (width * scale).round()).toInt();
    height = math.max(1, (height * scale).round()).toInt();
    var image = img.copyResize(
      img.bakeOrientation(decoded),
      width: width,
      height: height,
      interpolation: img.Interpolation.average,
    );

    for (var attempt = 0; attempt < 20; attempt++) {
      final encoded = kind == PosImageKind.productThumbnail
          ? img.encodeJpg(
              image,
              quality: math.max(35, 88 - attempt * 4).toInt(),
            )
          : img.encodePng(image, level: 9);
      if (encoded.length <= maxBytes) return Uint8List.fromList(encoded);
      if (image.width == 1 && image.height == 1) break;
      width = math.max(1, (image.width * 0.8).round()).toInt();
      height = math.max(1, (image.height * 0.8).round()).toInt();
      image = img.copyResize(
        image,
        width: width,
        height: height,
        interpolation: img.Interpolation.average,
      );
    }
    throw StateError('Image could not be reduced below $maxBytes bytes.');
  }
}
