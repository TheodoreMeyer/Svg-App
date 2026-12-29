import 'dart:io';
import 'dart:typed_data';
import 'dart:ui' as ui;

import '../protocol/packets.dart';

class _TextureEntry {
  late final Future<ui.Image?> image;
  DateTime? retryAfter;
}

final _textures = <String, _TextureEntry>{};

Future<ui.Image?> loadSkinTexture(String id) {
  if (skinId(id) == null) return Future.value(null);
  final cached = _textures[id];
  if (cached != null &&
      (cached.retryAfter == null ||
          DateTime.now().isBefore(cached.retryAfter!))) {
    return cached.image;
  }
  if (_textures.length >= 128) _textures.remove(_textures.keys.first);
  final entry = _TextureEntry();
  entry.image = _download(id).then((image) {
    if (image == null) {
      entry.retryAfter = DateTime.now().add(const Duration(seconds: 30));
    }
    return image;
  });
  _textures[id] = entry;
  return entry.image;
}

Future<ui.Image?> _download(String id) async {
  final client = HttpClient()..connectionTimeout = const Duration(seconds: 8);
  try {
    final request = await client
        .getUrl(Uri.https('textures.minecraft.net', '/texture/$id'))
        .timeout(const Duration(seconds: 8));
    request.followRedirects = false;
    final response = await request.close().timeout(const Duration(seconds: 8));
    if (response.statusCode != HttpStatus.ok ||
        response.contentLength > 1024 * 1024) {
      return null;
    }
    final bytes = BytesBuilder(copy: false);
    await for (final chunk in response.timeout(const Duration(seconds: 8))) {
      bytes.add(chunk);
      if (bytes.length > 1024 * 1024) return null;
    }
    final buffer = await ui.ImmutableBuffer.fromUint8List(bytes.takeBytes());
    try {
      final descriptor = await ui.ImageDescriptor.encoded(buffer);
      try {
        if (descriptor.width < 64 ||
            descriptor.width > 1024 ||
            descriptor.width % 64 != 0 ||
            (descriptor.height != descriptor.width &&
                descriptor.height * 2 != descriptor.width)) {
          return null;
        }
        final codec = await descriptor.instantiateCodec();
        try {
          return (await codec.getNextFrame()).image;
        } finally {
          codec.dispose();
        }
      } finally {
        descriptor.dispose();
      }
    } finally {
      buffer.dispose();
    }
  } catch (_) {
    return null;
  } finally {
    client.close(force: true);
  }
}
