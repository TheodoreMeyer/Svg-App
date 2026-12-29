import 'dart:async';
import 'dart:io';
import 'dart:typed_data';
import 'dart:ui' as ui;

import 'package:flutter_test/flutter_test.dart';
import 'package:simple_voice_app/src/ui/skin_texture.dart';

class _Client implements HttpClient {
  _Client(this.response);
  final _Response response;
  Uri? requested;
  late _Request request;
  @override
  Duration? connectionTimeout;
  @override
  Future<HttpClientRequest> getUrl(Uri url) async {
    requested = url;
    return request = _Request(response);
  }

  @override
  void close({bool force = false}) {}
  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

class _Request implements HttpClientRequest {
  _Request(this.response);
  final _Response response;
  @override
  bool followRedirects = true;
  @override
  Future<HttpClientResponse> close() async => response;
  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

class _Response extends Stream<List<int>> implements HttpClientResponse {
  _Response(this.statusCode, this.bytes);
  @override
  final int statusCode;
  final Uint8List bytes;
  @override
  int get contentLength => bytes.length;
  @override
  StreamSubscription<List<int>> listen(
    void Function(List<int>)? onData, {
    Function? onError,
    void Function()? onDone,
    bool? cancelOnError,
  }) => Stream<List<int>>.value(bytes).listen(
    onData,
    onError: onError,
    onDone: onDone,
    cancelOnError: cancelOnError,
  );
  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

void main() {
  testWidgets('texture requests stay on the fixed host and reject redirects', (
    tester,
  ) async {
    final client = _Client(_Response(302, Uint8List(0)));
    await tester.runAsync(
      () => HttpOverrides.runZoned(() async {
        expect(await loadSkinTexture('not-a-valid-id'), isNull);
        expect(client.requested, isNull);
        expect(await loadSkinTexture('dddddddddddddddd'), isNull);
        expect(
          client.requested.toString(),
          'https://textures.minecraft.net/texture/dddddddddddddddd',
        );
        expect(client.request.followRedirects, isFalse);
      }, createHttpClient: (_) => client),
    );
  });

  testWidgets('one decoded texture is reused for the same id', (tester) async {
    await tester.runAsync(() async {
      final recorder = ui.PictureRecorder();
      ui.Canvas(
        recorder,
      ).drawRect(const ui.Rect.fromLTWH(0, 0, 64, 64), ui.Paint());
      final source = await recorder.endRecording().toImage(64, 64);
      final png = (await source.toByteData(
        format: ui.ImageByteFormat.png,
      ))!.buffer.asUint8List();
      final client = _Client(_Response(200, png));
      await HttpOverrides.runZoned(() async {
        final first = loadSkinTexture('eeeeeeeeeeeeeeee');
        expect(identical(first, loadSkinTexture('eeeeeeeeeeeeeeee')), isTrue);
        final image = await first;
        expect(image?.width, 64);
      }, createHttpClient: (_) => client);
      source.dispose();
    });
  });
}
