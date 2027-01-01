import 'dart:typed_data';

import '../diagnostics.dart';
import '../protocol/svg_v2_frame.dart';
import 'audio_bridge.dart';
import 'pcm.dart';

/// Pan and gain are null for static (group) audio; a positional frame without the flags means pan 0 and gain 1. Level includes the distance fade.
class SpeakerActivity {
  const SpeakerActivity({required this.level, this.pan, this.gain});

  final double level;
  final double? pan;
  final double? gain;
}

class IncomingAudioHandler {
  IncomingAudioHandler(this._bridge, {this.onSpeaker});

  final AudioBridge _bridge;
  final void Function(String uuid, SpeakerActivity? activity)? onSpeaker;
  int emptyOpusDecodes = 0;

  Future<DiagnosticsSnapshot> handle(
    Uint8List bytes,
    DiagnosticsSnapshot diagnostics, {
    bool Function()? isCurrent,
  }) async {
    try {
      final frame = SvgV2Frame.parse(bytes);
      final sender = frame.senderUuid;
      // Simple Voice Chat ends a talk burst with an empty packet, which the plugin forwards as-is.
      if (frame.payload.isEmpty) {
        if (sender != null) onSpeaker?.call(sender, null);
        return diagnostics.copyWith(
          receivedSvgV2Frames: diagnostics.receivedSvgV2Frames + 1,
        );
      }
      final pcm = await _bridge.decodeOpus(
        frame.payload,
        channels: frame.channels,
      );
      if (isCurrent != null && !isCurrent()) return diagnostics;
      if (pcm.isEmpty) {
        emptyOpusDecodes++;
        return diagnostics;
      }
      emptyOpusDecodes = 0;
      if (sender != null) {
        final gain = frame.isStatic
            ? null
            : (frame.hasDistance ? frame.gain : 1.0);
        final pan = frame.isStatic ? null : (frame.hasPan ? frame.pan : 0.0);
        onSpeaker?.call(
          sender,
          SpeakerActivity(
            level: pcmLevel(pcm) * (gain ?? 1.0),
            pan: pan,
            gain: gain,
          ),
        );
      }
      final spatial = spatialPcm16(
        pcm,
        channels: frame.channels,
        pan: frame.pan,
        gain: frame.gain,
      );
      await _bridge.playPcm16(spatial, channels: 2);
      return diagnostics.copyWith(
        decoderStatus: 'Native Opus ready',
        receivedSvgV2Frames: diagnostics.receivedSvgV2Frames + 1,
        lastReceivedPcmChannels: 2,
        lastReceivedPcmPeak: _pcmPeak(spatial),
      );
    } on FormatException {
      return diagnostics.copyWith(
        malformedFrames: diagnostics.malformedFrames + 1,
      );
    }
  }
}

double pcmLevel(Uint8List bytes) => _pcmPeak(bytes) / 32768;

int _pcmPeak(Uint8List bytes) {
  var peak = 0;
  final data = ByteData.sublistView(bytes);
  for (var offset = 0; offset + 1 < bytes.lengthInBytes; offset += 2) {
    final sample = data.getInt16(offset, Endian.little);
    final magnitude = sample == -32768 ? 32768 : sample.abs();
    if (magnitude > peak) peak = magnitude;
  }
  return peak;
}
