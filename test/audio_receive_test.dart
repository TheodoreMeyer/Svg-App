import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:simple_voice_app/src/audio/audio_bridge.dart';
import 'package:simple_voice_app/src/audio/incoming_audio_handler.dart';
import 'package:simple_voice_app/src/diagnostics.dart';

const _uuid = '01020304-0506-0708-090a-0b0c0d0e0f10';

void main() {
  test('native Opus is decoded and spatialized before playback', () async {
    final bridge = _FakeAudioBridge();
    final bytes = _svgV2(channels: 1, payload: [0xf8, 0xff, 0xfe]);
    ByteData.sublistView(bytes).setInt16(8, -32767, Endian.little);
    final result = await IncomingAudioHandler(
      bridge,
    ).handle(bytes, const DiagnosticsSnapshot());
    expect(bridge.played.single.channels, 2);
    expect(bridge.played.single.bytes, [0x10, 0x27, 0, 0]);
    expect(result.decoderStatus, 'Native Opus ready');
    expect(result.receivedSvgV2Frames, 1);
  });

  test('decoded audio from a cancelled session is not played', () async {
    final bridge = _FakeAudioBridge();
    final speakers = <String>[];
    await IncomingAudioHandler(
      bridge,
      onSpeaker: (uuid, activity) => speakers.add('$uuid ${activity != null}'),
    ).handle(
      _svgV2(channels: 1, payload: [0xf8, 0xff, 0xfe], uuid: _uuidBytes),
      const DiagnosticsSnapshot(),
      isCurrent: () => false,
    );
    expect(bridge.played, isEmpty);
    expect(speakers, isEmpty);
  });

  test(
    'invalid sample rate, channels and trailing payload are rejected',
    () async {
      for (final kind in ['rate', 'channels', 'trailing']) {
        var bytes = _svgV2(channels: 1, payload: [0xf8, 0xff, 0xfe]);
        if (kind == 'rate') {
          ByteData.sublistView(bytes).setUint16(12, 24000, Endian.little);
        }
        if (kind == 'channels') bytes[14] = 3;
        if (kind == 'trailing') bytes = Uint8List.fromList([...bytes, 0]);
        final bridge = _FakeAudioBridge();
        final result = await IncomingAudioHandler(
          bridge,
        ).handle(bytes, const DiagnosticsSnapshot());
        expect(result.malformedFrames, 1);
        expect(bridge.played, isEmpty);
      }
    },
  );

  test('raw PCM and PCM-codec frames are malformed and never played', () async {
    for (final bytes in [
      Uint8List.fromList([1, 0, 2, 0, 3, 0, 4, 0]),
      _svgV2(channels: 1, codec: 2, payload: [1, 0, 2, 0]),
    ]) {
      final bridge = _FakeAudioBridge();
      final result = await IncomingAudioHandler(
        bridge,
      ).handle(bytes, const DiagnosticsSnapshot());
      expect(result.malformedFrames, 1);
      expect(bridge.played, isEmpty);
    }
  });

  test('frames with a sender uuid play and report the speaker', () async {
    final bridge = _FakeAudioBridge();
    final speakers = <String>[];
    final result =
        await IncomingAudioHandler(
          bridge,
          onSpeaker: (uuid, activity) =>
              speakers.add('$uuid ${activity != null}'),
        ).handle(
          _svgV2(channels: 1, payload: [1, 2, 3], uuid: _uuidBytes),
          const DiagnosticsSnapshot(),
        );

    expect(bridge.played, hasLength(1));
    expect(result.malformedFrames, 0);
    expect(speakers, ['$_uuid true']);
  });

  test('frames without a sender uuid play and report nobody', () async {
    final bridge = _FakeAudioBridge();
    final speakers = <String>[];
    await IncomingAudioHandler(
      bridge,
      onSpeaker: (uuid, activity) => speakers.add(uuid),
    ).handle(
      _svgV2(channels: 1, payload: [1, 2, 3]),
      const DiagnosticsSnapshot(),
    );

    expect(bridge.played, hasLength(1));
    expect(speakers, isEmpty);
  });

  test(
    'speaker activity carries level, and pan and gain only when applied',
    () async {
      final activity = <SpeakerActivity>[];
      final handler = IncomingAudioHandler(
        _FakeAudioBridge(),
        onSpeaker: (_, a) => activity.add(a!),
      );
      final positional = _svgV2(
        channels: 1,
        payload: [1, 2, 3],
        uuid: _uuidBytes,
        extraFlags: 0x06,
      );
      ByteData.sublistView(positional).setInt16(8, -32767, Endian.little);
      await handler.handle(positional, const DiagnosticsSnapshot());
      await handler.handle(
        _svgV2(
          channels: 1,
          payload: [1, 2, 3],
          uuid: _uuidBytes,
          extraFlags: 0x01,
        ),
        const DiagnosticsSnapshot(),
      );
      await handler.handle(
        _svgV2(channels: 1, payload: [1, 2, 3], uuid: _uuidBytes),
        const DiagnosticsSnapshot(),
      );
      final far = _svgV2(
        channels: 1,
        payload: [1, 2, 3],
        uuid: _uuidBytes,
        extraFlags: 0x02,
      );
      ByteData.sublistView(far).setInt16(10, 16384, Endian.little);
      await handler.handle(far, const DiagnosticsSnapshot());

      expect(activity[0].level, closeTo(10000 / 32768, 1e-9));
      expect(activity[0].pan, -1);
      expect(activity[0].gain, 1);
      expect(activity[1].pan, isNull);
      expect(activity[1].gain, isNull);
      expect(activity[2].pan, 0);
      expect(activity[2].gain, 1);
      expect(activity[3].gain, closeTo(0.5, 1e-3));
      expect(activity[3].level, closeTo(10000 / 32768 * 0.5, 1e-3));
    },
  );

  test('empty end-of-speech frames are counted, not decoded', () async {
    final bridge = _FakeAudioBridge();
    final speakers = <String>[];
    final handler = IncomingAudioHandler(
      bridge,
      onSpeaker: (uuid, activity) => speakers.add('$uuid ${activity != null}'),
    );
    final diagnostic = await handler.handle(
      _svgV2(channels: 1, payload: [], uuid: _uuidBytes),
      const DiagnosticsSnapshot(),
    );

    expect(bridge.played, isEmpty);
    expect(diagnostic.malformedFrames, 0);
    expect(diagnostic.receivedSvgV2Frames, 1);
    expect(handler.emptyOpusDecodes, 0);
    expect(speakers, ['$_uuid false']);
  });

  test(
    'malformed svg-v2 frames increment diagnostics and are ignored',
    () async {
      final bridge = _FakeAudioBridge();
      final handler = IncomingAudioHandler(bridge);
      final diagnostic = await handler.handle(
        Uint8List.fromList([0x53, 0x56, 2]),
        const DiagnosticsSnapshot(),
      );

      expect(bridge.played, isEmpty);
      expect(diagnostic.malformedFrames, 1);
    },
  );
}

final _uuidBytes = List<int>.generate(16, (i) => i + 1);

Uint8List _svgV2({
  required int channels,
  required List<int> payload,
  int codec = 1,
  List<int>? uuid,
  int extraFlags = 0,
}) {
  final start = 20 + (uuid?.length ?? 0);
  final bytes = Uint8List(start + payload.length);
  final data = ByteData.sublistView(bytes);
  data.setUint8(0, 0x53);
  data.setUint8(1, 0x56);
  data.setUint8(2, 2);
  data.setUint8(3, (uuid == null ? 0 : 0x08) | extraFlags);
  data.setUint32(4, 1, Endian.little);
  data.setInt16(8, 0, Endian.little);
  data.setUint16(10, 32767, Endian.little);
  data.setUint16(12, 48000, Endian.little);
  data.setUint8(14, channels);
  data.setUint8(15, codec);
  data.setUint32(16, payload.length, Endian.little);
  if (uuid != null) bytes.setAll(20, uuid);
  bytes.setAll(start, payload);
  return bytes;
}

class _FakeAudioBridge implements AudioBridge {
  AudioCodecSupport codecSupport = const AudioCodecSupport();
  Future<Uint8List?> Function()? encodeResult;
  @override
  Future<AudioCodecSupport> prepareCodecs() async => codecSupport;
  @override
  Future<Uint8List?> encodeOpus(
    Uint8List pcm, {
    required int generation,
    required int timestampUs,
  }) async => encodeResult == null
      ? Uint8List.fromList([0xf8, 0xff, 0xfe])
      : await encodeResult!();
  @override
  Future<Uint8List> decodeOpus(
    Uint8List packet, {
    required int channels,
  }) async => Uint8List.fromList([0x10, 0x27]);
  @override
  Future<void> resetCodecs() async {}

  final played = <_PlayedPcm>[];

  @override
  AudioBridgeState get state => const AudioBridgeState();

  @override
  Stream<Uint8List> get micPackets => const Stream.empty();

  @override
  Future<void> playPcm16(Uint8List bytes, {required int channels}) async {
    played.add(_PlayedPcm(bytes, channels));
  }

  @override
  Future<String> refreshAudioRoute() async => 'normal';

  @override
  Future<String> refreshAudioDebugInfo() async => '';

  @override
  Future<bool> requestMicPermission() async => true;

  @override
  Future<void> resetAudio() async {}

  @override
  Future<bool> setSpeakerphone(bool enabled) async => true;

  @override
  Future<bool> startMic() async => true;

  @override
  Future<bool> startPlayback() async => true;

  @override
  Future<void> stopMic() async {}

  @override
  Future<void> stopPlayback() async {}
}

class _PlayedPcm {
  const _PlayedPcm(this.bytes, this.channels);

  final Uint8List bytes;
  final int channels;
}
