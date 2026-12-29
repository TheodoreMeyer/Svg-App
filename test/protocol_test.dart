import 'dart:async';
import 'dart:convert';
import 'dart:io' show WebSocketException;
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:simple_voice_app/src/protocol/connection_policy.dart';
import 'package:simple_voice_app/src/protocol/connection_target.dart';
import 'package:simple_voice_app/src/protocol/packets.dart';
import 'package:simple_voice_app/src/protocol/simple_voice_client.dart';
import 'package:simple_voice_app/src/protocol/svg_v2_frame.dart';

void main() {
  group('connection target', () {
    test('derives websocket url from http root server url', () {
      final uri = websocketUriForServer('http://voice.example.com:8080');

      expect(uri.toString(), 'ws://voice.example.com:8080/ws');
    });

    test('derives secure websocket url from https server url', () {
      final uri = websocketUriForServer('https://voice.example.com');

      expect(uri.toString(), 'wss://voice.example.com/ws');
    });

    test('preserves subpath when deriving websocket url', () {
      final uri = websocketUriForServer('http://example.com/voice/');

      expect(uri.toString(), 'ws://example.com/voice/ws');
    });

    test('defaults missing scheme to secure websocket', () {
      final uri = websocketUriForServer('voice.example.com:8080');

      expect(uri.toString(), 'wss://voice.example.com:8080/ws');
    });

    test('uses explicit http for trusted local websocket tests', () {
      final uri = websocketUriForServer('http://192.168.1.64:8080');

      expect(uri.toString(), 'ws://192.168.1.64:8080/ws');
    });

    test('rejects minecraft server port', () {
      expect(
        () => websocketUriForServer('192.168.1.64:25565'),
        throwsA(isA<FormatException>()),
      );
      expect(hasMinecraftServerPort('192.168.1.64:25565'), true);
      expect(hasMinecraftServerPort('192.168.1.64:8080'), false);
    });

    test('uses discovery websocket for host-only input', () async {
      Uri? requestedDiscovery;
      final uri = await websocketUriForServerWithDiscovery(
        'voice.example.com',
        fetchDiscovery: (uri) async {
          requestedDiscovery = uri;
          return '{"version":1,"androidProtocol":1,'
              '"websocket":"wss://voice.example.com:8443/ws"}';
        },
      );

      expect(
        requestedDiscovery.toString(),
        'https://voice.example.com/.well-known/simplevoice-geyser.json',
      );
      expect(uri.toString(), 'wss://voice.example.com:8443/ws');
    });

    test('falls back to direct websocket when discovery is missing', () async {
      final uri = await websocketUriForServerWithDiscovery(
        'voice.example.com',
        fetchDiscovery: (_) async => null,
      );

      expect(uri.toString(), 'wss://voice.example.com/ws');
    });

    test('skips discovery for explicit local address', () async {
      var triedDiscovery = false;
      final uri = await websocketUriForServerWithDiscovery(
        'http://192.168.1.64:8080',
        fetchDiscovery: (_) async {
          triedDiscovery = true;
          return null;
        },
      );

      expect(triedDiscovery, false);
      expect(uri.toString(), 'ws://192.168.1.64:8080/ws');
    });

    test('skips discovery for explicit custom port', () async {
      var triedDiscovery = false;
      final uri = await websocketUriForServerWithDiscovery(
        'voice.example.com:8443',
        fetchDiscovery: (_) async {
          triedDiscovery = true;
          return null;
        },
      );

      expect(triedDiscovery, false);
      expect(uri.toString(), 'wss://voice.example.com:8443/ws');
    });

    test('rejects invalid discovery json', () async {
      await expectLater(
        websocketUriForServerWithDiscovery(
          'voice.example.com',
          fetchDiscovery: (_) async => '{"websocket":"https://bad.example"}',
        ),
        throwsA(isA<FormatException>()),
      );
    });

    test('rejects invalid server urls', () {
      expect(() => websocketUriForServer(''), throwsA(isA<FormatException>()));
      expect(
        () => websocketUriForServer('ftp://example.com'),
        throwsA(isA<FormatException>()),
      );
    });
  });

  group('packets', () {
    test('builds the /auth body with the discovered version and build', () {
      final body = authBody(
        username: ' PlayerName ',
        password: 'secret',
        serverVersion: '0.2.0-SNAPSHOT',
        serverBuild: 'abc123',
      );

      expect(body, {
        'username': 'PlayerName',
        'password': 'secret',
        'clientType': {
          'type': 'Svg-App',
          'serverVersion': '0.2.0-SNAPSHOT',
          'serverBuild': 'abc123',
        },
      });
      expect(body.containsKey('type'), false);
    });

    test('builds the Opus-only capabilities packet', () {
      final packet = capabilitiesPacket(
        serverVersion: '0.2.0',
        serverBuild: 'abc123',
      );
      final audio = packet['audio'] as Map<String, Object?>;

      expect(packet['type'], 'capabilities');
      expect(packet['serverVersion'], '0.2.0');
      expect(packet['serverBuild'], 'abc123');
      expect(audio['opusMic'], true);
      expect(audio['supportsOpusDecoder'], true);
      expect(audio['supportsSenderUuid'], true);
      expect(audio.containsKey('protocols'), false);
      expect(audio.containsKey('micFormats'), false);
    });

    test('reads the full PROJECT_VERSION and BUILD_ID values', () {
      const page =
          '<script>window.PROJECT_VERSION = "0.2.0-SNAPSHOT";\n'
          "window.BUILD_ID = '6b6e13e';</script>";

      expect(parseProjectVersion(page), '0.2.0-SNAPSHOT');
      expect(parseBuildId(page), '6b6e13e');
      expect(parseProjectVersion('<html/>'), isNull);
    });

    test('gates the server version by major and minor', () {
      for (final version in [null, '0.2.0', '0.2.9', '0.2.0-SNAPSHOT', 'x']) {
        expect(versionGate(version), VersionGate.connect, reason: '$version');
      }
      for (final version in ['0.1.5', '0.1.0', '0.1.9#abc']) {
        expect(versionGate(version), VersionGate.older, reason: version);
      }
      for (final version in ['0.3.0', '1.0.0', '0.10.0']) {
        expect(versionGate(version), VersionGate.newer, reason: version);
      }
    });

    test('normalizes control packet types and detects connected status', () {
      final packet = {
        'type': ' STATUS ',
        'message': 'Connected as PlayerName.',
      };

      expect(controlPacketType(packet), 'status');
      expect(controlPacketMessage(packet), 'Connected as PlayerName.');
      expect(isConnectedStatusPacket(packet), true);
      expect(isConnectedStatusPacket({'type': 'chat', 'message': 'hi'}), false);
    });

    test('only the fatal flag makes an error fatal', () {
      expect(isFatalServerError({'type': 'error', 'fatal': true}), true);
      expect(
        isFatalServerError({
          'type': 'error',
          'message': 'Access Denied: Please remove the Simple Voice Chat mod.',
          'fatal': false,
        }),
        false,
      );
      expect(
        isFatalServerError({'type': 'status', 'message': 'timeout'}),
        false,
      );
    });

    test('reads wait statuses by flag, not by text', () {
      final waiting = {
        'type': 'status',
        'message': 'Waiting for voice chat... (60s)',
        'waitingForMinecraft': true,
        'joinTimeoutSeconds': 60,
      };

      expect(isWaitingStatusPacket(waiting), true);
      expect(waitSeconds(waiting), 60);
      expect(
        isWaitingStatusPacket({'type': 'status', 'message': 'Waiting'}),
        false,
      );
      expect(waitSeconds({'joinTimeoutSeconds': 0}), isNull);
    });

    test('reads the voice player roster and ignores malformed entries', () {
      final players = voicePlayersFromPacket({
        'type': 'voice_players',
        'players': [
          {
            'uuid': 'AAAAAAAA-0000-0000-0000-000000000001',
            'name': 'Steve',
            'skin': '1234567890abcdef',
          },
          {'uuid': 'x'},
          'junk',
        ],
      });
      expect(players.keys.single, 'aaaaaaaa-0000-0000-0000-000000000001');
      expect(players.values.single.name, 'Steve');
      expect(players.values.single.skin, '1234567890abcdef');
      expect(voicePlayersFromPacket({'type': 'voice_players'}), isEmpty);
      expect(skinId('1234567890abcdef'), '1234567890abcdef');
      for (final invalid in [
        null,
        '',
        'ABCDEF0123456789',
        'abcdef',
        'https://example.com/texture/1234567890abcdef',
        'a' * 129,
      ]) {
        expect(skinId(invalid), isNull);
      }
    });

    test('trims and rejects empty chat messages', () {
      expect(normalizeChatMessage('  hello  '), 'hello');
      expect(normalizeChatMessage('   '), isNull);
    });
  });

  group('simple voice client', () {
    test(
      'logs in over /auth, then opens the websocket with the ticket',
      () async {
        final h = _Harness();
        final client = h.client();

        await h.connect(client);

        expect(
          h.authUris.single.toString(),
          'http://voice.example.com/svg/auth',
        );
        expect(h.authBodies.single['username'], 'PlayerName');
        expect(h.protocols.single, ['svg', 'ticket-1']);
        expect(h.socket.sent, isEmpty);
      },
    );

    test('forwards the login rejection and opens no websocket', () async {
      final h = _Harness(authError: const AuthRejected(401, 'Access Denied.'));

      await expectLater(
        h.connect(h.client()),
        throwsA(isA<AuthRejected>().having((e) => e.status, 'status', 401)),
      );
      expect(h.protocols, isEmpty);
    });

    test('retries a rejected upgrade once with a fresh ticket', () async {
      final h = _Harness(upgradeFailures: 1);
      var attempts = 0;

      await h.connect(h.client(), onJoinAttempt: () => attempts++);

      expect(h.protocols, [
        ['svg', 'ticket-1'],
        ['svg', 'ticket-2'],
      ]);
      expect(attempts, 2);
    });

    test('shows the error after a second rejected upgrade', () async {
      final h = _Harness(upgradeFailures: 2);

      await expectLater(
        h.connect(h.client()),
        throwsA(isA<WebSocketException>()),
      );
      expect(h.authBodies.length, 2);
    });

    test('does not retry other connection failures', () async {
      final h = _Harness(upgradeFailures: 1, failureText: 'Connection refused');

      await expectLater(
        h.connect(h.client()),
        throwsA(isA<WebSocketException>()),
      );
      expect(h.authBodies.length, 1);
    });

    test('forwards a close without retrying', () async {
      final h = _Harness();
      final closed = <String>[];
      await h.connect(
        h.client(),
        onClosed: (code, reason) => closed.add('$code $reason'),
      );

      await h.socket.finish(code: 4008, reason: 'update_required');

      expect(closed, ['4008 update_required']);
      expect(h.authBodies.length, 1);
    });

    test('cancelling during login never opens the websocket', () async {
      final pending = Completer<String>();
      final h = _Harness(authResult: pending.future);
      final client = h.client();
      final connecting = h.connect(client);
      await client.disconnect();
      pending.complete('late-ticket');
      await connecting;

      expect(h.protocols, isEmpty);
    });

    test('cancellation closes a late socket without sending', () async {
      final pending = Completer<VoiceWebSocket>();
      final h = _Harness(socketResult: pending.future);
      final client = h.client();
      final connecting = h.connect(client);
      await Future<void>.delayed(Duration.zero);
      await client.disconnect();
      pending.complete(h.socket);
      await connecting;

      expect(h.socket.sent, isEmpty);
      expect(h.socket.calls, isEmpty);
    });

    test('sends capabilities once, only after Connected as', () async {
      final h = _Harness();
      final client = h.client();
      await h.connect(client, version: '0.2.3', build: 'b1');

      client.sendCapabilities();
      expect(h.socket.sent, isEmpty);
      h.socket.emit(
        jsonEncode({'type': 'status', 'message': 'Connected as PlayerName.'}),
      );
      await Future<void>.delayed(Duration.zero);
      client.sendCapabilities();
      client.sendCapabilities();

      expect(h.socket.sent.length, 1);
      expect(
        jsonDecode(h.socket.sent.single as String),
        capabilitiesPacket(serverVersion: '0.2.3', serverBuild: 'b1'),
      );
    });

    test(
      'transfer gates transmission and does not resend capabilities',
      () async {
        final h = _Harness();
        final client = h.client();
        await h.connect(client);
        client.sendChat('before auth');
        client.sendMicPacket(Uint8List(10));
        expect(h.socket.sent, isEmpty);
        h.socket.emit(
          jsonEncode({'type': 'status', 'message': 'Connected as player.'}),
        );
        await Future<void>.delayed(Duration.zero);
        client.sendCapabilities();
        client.sendChat('first backend');
        expect(h.socket.sent.length, 2);
        h.socket.emit(
          jsonEncode({'type': 'status', 'message': 'Changing server'}),
        );
        await Future<void>.delayed(Duration.zero);
        client.sendChat('during transfer');
        client.sendMicPacket(Uint8List(10));
        expect(h.socket.sent.length, 2);
        h.socket.emit(
          jsonEncode({'type': 'status', 'message': 'Connected as player.'}),
        );
        await Future<void>.delayed(Duration.zero);
        client.sendCapabilities();
        client.sendChat('second backend');
        client.sendMicPacket(Uint8List(10));
        expect(h.socket.sent.length, 4);
        await client.disconnect();
      },
    );
  });

  group('server page discovery', () {
    test('reads version and build from the page next to /ws', () async {
      Uri? requested;
      final info = await discoverServerInfo(
        Uri.parse('wss://example.com:8443/svg/ws'),
        fetchPage: (uri) async {
          requested = uri;
          return '<script>window.PROJECT_VERSION = "0.2.0";'
              'window.BUILD_ID = "6b6e13e";</script>';
        },
      );

      expect(requested.toString(), 'https://example.com:8443/svg/');
      expect(info, (version: '0.2.0', build: '6b6e13e'));
    });

    test(
      'returns nothing when the page is missing, unparseable or throws',
      () async {
        final uri = Uri.parse('ws://example.com/ws');
        const none = (version: null, build: null);
        expect(
          await discoverServerInfo(uri, fetchPage: (_) async => null),
          none,
        );
        expect(
          await discoverServerInfo(uri, fetchPage: (_) async => '<html/>'),
          none,
        );
        expect(
          await discoverServerInfo(uri, fetchPage: (_) async => throw 'boom'),
          none,
        );
      },
    );

    test('builds auth and config urls from the websocket url', () {
      expect(
        httpUriFor(Uri.parse('wss://example.com/svg/ws'), 'auth').toString(),
        'https://example.com/svg/auth',
      );
      expect(
        httpUriFor(
          Uri.parse('ws://10.0.0.2:8080/ws'),
          'svg-web-config.json',
        ).toString(),
        'http://10.0.0.2:8080/svg-web-config.json',
      );
    });

    test(
      'reads authType from the web config and defaults to password',
      () async {
        final uri = Uri.parse('ws://example.com/ws');
        Future<String> read(String? body) =>
            fetchAuthType(uri, fetchConfig: (_) async => body);

        expect(await read('{"authType":"token"}'), 'token');
        expect(await read('{"authType":"both"}'), 'both');
        expect(await read('{"authType":"password"}'), 'password');
        expect(await read('{"authType":"other"}'), 'password');
        expect(await read('not json'), 'password');
        expect(await read(null), 'password');
        expect(
          await fetchAuthType(uri, fetchConfig: (_) async => throw 'boom'),
          'password',
        );
      },
    );

    test('recognizes lookup and unreachable failures but not a refusal', () {
      expect(
        isNetworkDownError("SocketException: Failed host lookup: 'a'"),
        true,
      );
      expect(
        isNetworkDownError(
          'SocketException: Connection failed (OS Error: Network is unreachable, errno = 101)',
        ),
        true,
      );
      expect(
        isNetworkDownError(
          'SocketException: Connection refused (OS Error: Connection refused, errno = 111)',
        ),
        false,
      );
    });
  });

  group('reconnect policy', () {
    test('allows generic close to reconnect while attempts remain', () {
      expect(shouldReconnect(closeCode: 1001, attempts: 0), true);
    });

    test(
      'blocks auth, wait expiry, fatal, shutdown and outdated reconnects',
      () {
        for (final code in [4001, 4002, 4003, 4004, 4005, 4006, 4007, 4008]) {
          expect(shouldReconnect(closeCode: code, attempts: 0), false);
        }
      },
    );

    test('stops after five attempts', () {
      expect(shouldReconnect(closeCode: 1001, attempts: 5), false);
    });
  });

  group('svg-v2 parser', () {
    test('parses an Opus frame', () {
      final payload = Uint8List.fromList([1, 2, 3, 4]);

      final frame = SvgV2Frame.parse(_frame(payload, sequence: 7));

      expect(frame.sequence, 7);
      expect(frame.payload, payload);
      expect(frame.senderUuid, isNull);
    });

    test('skips the sender uuid when the flag is set', () {
      final payload = Uint8List.fromList([9, 8, 7]);
      final uuid = List<int>.generate(16, (i) => i + 1);

      final frame = SvgV2Frame.parse(_frame(payload, flags: 0x08, uuid: uuid));

      expect(frame.payload, payload);
      expect(frame.senderUuid, '01020304-0506-0708-090a-0b0c0d0e0f10');
    });

    test('accepts an empty payload with a sender as an end-of-talk marker', () {
      final frame = SvgV2Frame.parse(
        _frame(Uint8List(0), flags: 0x08, uuid: List<int>.filled(16, 0xAB)),
      );

      expect(frame.payload, isEmpty);
      expect(frame.senderUuid, 'abababab-abab-abab-abab-abababababab');
    });

    test('rejects short frames and invalid payload length', () {
      expect(() => SvgV2Frame.parse(Uint8List(4)), throwsFormatException);

      final bad = _frame(Uint8List(2)).sublist(0, 21);
      expect(() => SvgV2Frame.parse(bad), throwsFormatException);
    });

    test('rejects a missing sender uuid when the flag promises one', () {
      expect(
        () => SvgV2Frame.parse(_frame(Uint8List(3), flags: 0x08)),
        throwsFormatException,
      );
    });

    test('rejects the removed PCM codec and unknown codecs', () {
      expect(
        () => SvgV2Frame.parse(_frame(Uint8List(4), codec: 2)),
        throwsFormatException,
      );
      expect(
        () => SvgV2Frame.parse(_frame(Uint8List(4), codec: 9)),
        throwsFormatException,
      );
    });
  });

  group('groups packet', () {
    test('reads the current group, its members and who is you', () {
      final group = currentGroupFromPacket({
        'type': 'groups',
        'groups': [
          {'name': 'Party', 'type': 'OPEN', 'hasPassword': true},
        ],
        'current': 'Party',
        'members': [
          {'uuid': 'ABC', 'name': 'Alex', 'self': true},
          {'uuid': 'def', 'name': 'Steve', 'self': false},
          {'name': 'no uuid'},
        ],
        'currentType': 'OPEN',
        'currentHasPassword': true,
      })!;
      expect(group.name, 'Party');
      expect(group.hasPassword, isTrue);
      expect(group.members.map((m) => (m.uuid, m.name, m.self)), [
        ('abc', 'Alex', true),
        ('def', 'Steve', false),
      ]);
    });

    test('no current group means the open channel', () {
      expect(
        currentGroupFromPacket({'type': 'groups', 'current': null}),
        isNull,
      );
    });
  });
}

class _Harness {
  _Harness({
    this.authError,
    this.authResult,
    this.socketResult,
    this.upgradeFailures = 0,
    this.failureText = 'Connection to x was not upgraded to websocket',
  });

  final Object? authError;
  final Future<String>? authResult;
  final Future<VoiceWebSocket>? socketResult;
  final int upgradeFailures;
  final String failureText;
  final socket = _FakeVoiceWebSocket();
  final authUris = <Uri>[];
  final authBodies = <Map<String, Object?>>[];
  final protocols = <List<String>>[];
  var _failures = 0;

  SimpleVoiceClient client() => SimpleVoiceClient(
    Uri.parse('ws://voice.example.com/svg/ws'),
    authRequester: (uri, body) {
      authUris.add(uri);
      authBodies.add(body);
      if (authError != null) return Future.error(authError!);
      return authResult ?? Future.value('ticket-${authBodies.length}');
    },
    connector: (uri, offered) async {
      protocols.add(offered);
      if (_failures < upgradeFailures) {
        _failures++;
        throw WebSocketException(failureText);
      }
      return socketResult ?? socket;
    },
  );

  Future<void> connect(
    SimpleVoiceClient client, {
    void Function()? onJoinAttempt,
    void Function(int? code, String reason)? onClosed,
    String version = '0.2.0',
    String build = 'svg-app',
  }) => client.connect(
    username: 'PlayerName',
    password: 'secret',
    serverVersion: version,
    serverBuild: build,
    onJoinAttempt: onJoinAttempt,
    onControlPacket: (_) {},
    onAudioFrame: (_) {},
    onClosed: onClosed ?? (_, _) {},
  );
}

Uint8List _frame(
  Uint8List payload, {
  int sequence = 1,
  int flags = 0,
  int codec = 1,
  List<int>? uuid,
}) {
  return (BytesBuilder()
        ..add([0x53, 0x56, 2, flags])
        ..add(_u32(sequence))
        ..add(_i16(0))
        ..add(_u16(32767))
        ..add(_u16(48000))
        ..add([1, codec])
        ..add(_u32(payload.length))
        ..add(uuid ?? const [])
        ..add(payload))
      .toBytes();
}

class _FakeVoiceWebSocket implements VoiceWebSocket {
  final _events = StreamController<dynamic>();
  final calls = <String>[];
  final sent = <Object>[];

  @override
  int? closeCode;

  @override
  String? closeReason;

  @override
  void add(Object data) {
    calls.add('add');
    sent.add(data);
  }

  @override
  StreamSubscription<dynamic> listen(
    void Function(dynamic event) onData, {
    void Function()? onDone,
  }) {
    calls.add('listen');
    return _events.stream.listen(onData, onDone: onDone);
  }

  @override
  Future<void> close() async {
    if (_events.hasListener) {
      await _events.close();
    } else {
      unawaited(_events.close());
    }
  }

  void emit(Object event) {
    _events.add(event);
  }

  Future<void> finish({int? code, String? reason}) async {
    closeCode = code;
    closeReason = reason;
    await _events.close();
  }
}

List<int> _u16(int value) {
  final data = ByteData(2)..setUint16(0, value, Endian.little);
  return data.buffer.asUint8List();
}

List<int> _i16(int value) {
  final data = ByteData(2)..setInt16(0, value, Endian.little);
  return data.buffer.asUint8List();
}

List<int> _u32(int value) {
  final data = ByteData(4)..setUint32(0, value, Endian.little);
  return data.buffer.asUint8List();
}
