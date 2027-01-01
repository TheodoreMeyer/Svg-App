import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'connection_target.dart';
import 'packets.dart';

typedef VoiceWebSocketConnector =
    Future<VoiceWebSocket> Function(Uri uri, List<String> protocols);
typedef AuthRequester =
    Future<String> Function(Uri uri, Map<String, Object?> body);

abstract interface class VoiceWebSocket {
  int? get closeCode;
  String? get closeReason;

  void add(Object data);

  StreamSubscription<dynamic> listen(
    void Function(dynamic event) onData, {
    void Function()? onDone,
  });

  Future<void> close();
}

class AuthRejected implements Exception {
  const AuthRejected(this.status, this.message);

  final int status;
  final String message;

  @override
  String toString() => message;
}

class SimpleVoiceClient {
  SimpleVoiceClient(
    this.websocketUri, {
    VoiceWebSocketConnector? connector,
    AuthRequester? authRequester,
  }) : _connector = connector ?? _connectWebSocket,
       _authRequester = authRequester ?? _postAuth;

  final Uri websocketUri;
  final VoiceWebSocketConnector _connector;
  final AuthRequester _authRequester;
  VoiceWebSocket? _socket;
  StreamSubscription<dynamic>? _subscription;
  bool _manualClose = false;
  bool _authenticated = false;
  bool _transferring = false;
  bool _capabilitiesSent = false;
  int _generation = 0;
  String _serverVersion = targetServerVersion;
  String _serverBuild = defaultServerBuild;

  Future<void> connect({
    required String username,
    required String password,
    required void Function(Map<String, Object?> packet) onControlPacket,
    required void Function(Uint8List bytes) onAudioFrame,
    required void Function(int? code, String reason) onClosed,
    void Function()? onJoinAttempt,
    String serverVersion = targetServerVersion,
    String serverBuild = defaultServerBuild,
  }) async {
    final generation = ++_generation;
    _serverVersion = serverVersion;
    _serverBuild = serverBuild;
    _manualClose = false;
    _authenticated = false;
    _transferring = false;
    _capabilitiesSent = false;
    final body = authBody(
      username: username,
      password: password,
      serverVersion: serverVersion,
      serverBuild: serverBuild,
    );
    final socket = await _openSocket(body, generation, onJoinAttempt);
    if (socket == null) return;
    _socket = socket;
    _subscription = socket.listen(
      (event) {
        if (generation != _generation || !identical(_socket, socket)) return;
        if (event is String) {
          final decoded = jsonDecode(event);
          if (decoded is Map) {
            final packet = Map<String, Object?>.from(decoded);
            if (isConnectedStatusPacket(packet)) {
              _authenticated = true;
              _transferring = false;
            } else if (_authenticated && isTransferStatusPacket(packet)) {
              _transferring = true;
            }
            onControlPacket(packet);
          }
        } else if (event is List<int>) {
          onAudioFrame(Uint8List.fromList(event));
        }
      },
      onDone: () {
        if (generation != _generation || !identical(_socket, socket)) return;
        _socket = null;
        _authenticated = false;
        onClosed(socket.closeCode, socket.closeReason ?? '');
      },
    );
  }

  // A ticket is single use: a rejected upgrade (HTTP 403) gets one fresh login, then the error surfaces.
  Future<VoiceWebSocket?> _openSocket(
    Map<String, Object?> body,
    int generation,
    void Function()? onJoinAttempt,
  ) async {
    for (var attempt = 0; ; attempt++) {
      if (generation != _generation || _manualClose) return null;
      onJoinAttempt?.call();
      final ticket = await _authRequester(
        httpUriFor(websocketUri, 'auth'),
        body,
      );
      if (generation != _generation || _manualClose) return null;
      try {
        final socket = await _connector(websocketUri, [
          websocketSubprotocol,
          ticket,
        ]);
        if (generation == _generation && !_manualClose) return socket;
        await socket.close();
        return null;
      } on WebSocketException catch (error) {
        final rejected = error.message.toLowerCase().contains('not upgraded');
        if (!rejected || attempt > 0) rethrow;
      }
    }
  }

  void sendChat(String message) {
    if (!_authenticated || _transferring || _manualClose) return;
    _socket?.add(jsonEncode(chatPacket(message)));
  }

  void sendCapabilities() {
    if (!_authenticated ||
        _transferring ||
        _capabilitiesSent ||
        _socket == null) {
      return;
    }
    _capabilitiesSent = true;
    _socket?.add(
      jsonEncode(
        capabilitiesPacket(
          serverVersion: _serverVersion,
          serverBuild: _serverBuild,
        ),
      ),
    );
  }

  void sendMicPacket(Uint8List packet) {
    if (!_authenticated || _transferring || _manualClose) return;
    _socket?.add(packet);
  }

  Future<void> disconnect() async {
    _manualClose = true;
    ++_generation;
    _authenticated = false;
    final socket = _socket;
    _socket = null;
    await _subscription?.cancel();
    _subscription = null;
    await socket?.close();
  }
}

Future<VoiceWebSocket> _connectWebSocket(
  Uri uri,
  List<String> protocols,
) async {
  final socket = await WebSocket.connect(
    uri.toString(),
    protocols: protocols,
    compression: CompressionOptions.compressionOff,
  );
  return _IoVoiceWebSocket(socket);
}

Future<String> _postAuth(Uri uri, Map<String, Object?> body) async {
  final client = HttpClient();
  try {
    final request = await client.postUrl(uri);
    request.headers.contentType = ContentType.json;
    request.add(utf8.encode(jsonEncode(body)));
    final response = await request.close();
    final text = await utf8.decodeStream(response);
    Object? decoded;
    try {
      decoded = jsonDecode(text);
    } on FormatException {
      decoded = null;
    }
    final json = decoded is Map ? decoded : const {};
    final ticket = json['ticket'];
    if (response.statusCode == HttpStatus.ok &&
        json['ok'] == true &&
        ticket is String &&
        ticket.isNotEmpty) {
      return ticket;
    }
    if (const {400, 401, 413}.contains(response.statusCode)) {
      throw AuthRejected(
        response.statusCode,
        json['message']?.toString() ?? '',
      );
    }
    throw HttpException('Login failed with HTTP ${response.statusCode}.');
  } finally {
    client.close(force: true);
  }
}

class _IoVoiceWebSocket implements VoiceWebSocket {
  _IoVoiceWebSocket(this._socket);

  final WebSocket _socket;

  @override
  int? get closeCode => _socket.closeCode;

  @override
  String? get closeReason => _socket.closeReason;

  @override
  void add(Object data) => _socket.add(data);

  @override
  StreamSubscription<dynamic> listen(
    void Function(dynamic event) onData, {
    void Function()? onDone,
  }) {
    return _socket.listen(onData, onDone: onDone);
  }

  @override
  Future<void> close() => _socket.close();
}
