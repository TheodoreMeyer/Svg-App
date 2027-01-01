import 'dart:typed_data';

const _staticFlag = 0x01;
const _distanceFlag = 0x02;
const _panFlag = 0x04;
const _senderFlag = 0x08;
const _headerLength = 20;
const _senderLength = 16;

class SvgV2Frame {
  const SvgV2Frame({
    required this.flags,
    required this.sequence,
    required this.pan,
    required this.gain,
    required this.sampleRate,
    required this.channels,
    required this.payload,
    this.senderUuid,
  });

  factory SvgV2Frame.parse(Uint8List bytes) {
    if (bytes.lengthInBytes < _headerLength) {
      throw const FormatException('svg-v2 frame is shorter than 20 bytes.');
    }
    if (bytes[0] != 0x53 || bytes[1] != 0x56 || bytes[2] != 2) {
      throw const FormatException('Not an svg-v2 frame.');
    }

    final data = ByteData.sublistView(bytes);
    final flags = data.getUint8(3);
    final payloadStart =
        _headerLength + (flags & _senderFlag != 0 ? _senderLength : 0);
    final payloadLength = data.getUint32(16, Endian.little);
    final payloadEnd = payloadStart + payloadLength;
    if (payloadEnd != bytes.lengthInBytes) {
      throw const FormatException('svg-v2 payload length exceeds frame size.');
    }

    final channels = data.getUint8(14);
    if (data.getUint8(15) != 1) {
      throw const FormatException('Unknown svg-v2 codec.');
    }
    if (data.getUint16(12, Endian.little) != 48000 ||
        (channels != 1 && channels != 2) ||
        payloadLength > 1275) {
      throw const FormatException('Unsupported svg-v2 audio format.');
    }

    return SvgV2Frame(
      flags: flags,
      sequence: data.getUint32(4, Endian.little),
      pan: (data.getInt16(8, Endian.little) / 32767.0).clamp(-1.0, 1.0),
      gain: (data.getInt16(10, Endian.little) / 32767.0).clamp(0.0, 1.0),
      sampleRate: data.getUint16(12, Endian.little),
      channels: channels,
      payload: Uint8List.sublistView(bytes, payloadStart, payloadEnd),
      senderUuid: flags & _senderFlag == 0
          ? null
          : _uuidString(bytes.sublist(_headerLength, payloadStart)),
    );
  }

  final int flags;
  final int sequence;
  final double pan;
  final double gain;
  final int sampleRate;
  final int channels;
  final Uint8List payload;
  final String? senderUuid;

  bool get isStatic => flags & _staticFlag != 0;
  bool get hasPan => flags & _panFlag != 0;
  bool get hasDistance => flags & _distanceFlag != 0;
}

String _uuidString(List<int> bytes) {
  final hex = [
    for (final b in bytes) b.toRadixString(16).padLeft(2, '0'),
  ].join();
  return '${hex.substring(0, 8)}-${hex.substring(8, 12)}-'
      '${hex.substring(12, 16)}-${hex.substring(16, 20)}-${hex.substring(20)}';
}
