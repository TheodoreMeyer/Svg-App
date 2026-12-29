import 'dart:async';
import 'dart:io' show SocketException;
import 'dart:typed_data';

import 'package:flutter/material.dart';
import 'package:flutter/gestures.dart' show kPressTimeout;
import 'package:flutter/services.dart' show PlatformException;
import 'package:flutter_test/flutter_test.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:simple_voice_app/src/ui/voice_widgets.dart';
import 'package:simple_voice_app/main.dart';
import 'package:simple_voice_app/src/audio/audio_bridge.dart';
import 'package:simple_voice_app/src/notification/call_notification_bridge.dart';
import 'package:simple_voice_app/src/protocol/connection_target.dart';
import 'package:simple_voice_app/src/ui/minecraft_widgets.dart'
    show StoneButton;
import 'package:simple_voice_app/src/protocol/packets.dart';
import 'package:simple_voice_app/src/protocol/simple_voice_client.dart';
import 'package:simple_voice_app/src/settings/credential_store.dart';

void main() {
  testWidgets(
    'Opus microphone waits for acknowledgement and sends encoded packets',
    (tester) async {
      final audio = _FakeAudioBridge()
        ..codecSupport = const AudioCodecSupport(encoder: true, decoder: true);
      final client = _FakeSimpleVoiceClient(
        controlPacket: {
          'type': 'status',
          'message': 'Connected as PlayerName.',
        },
      )..acknowledge = false;
      await _joinForCodecTest(tester, audio, client);
      audio.emit(Uint8List(1920));
      await tester.pump();
      expect(client.micPackets, isEmpty);
      client.packetHandler!({'type': 'capabilities_ack'});
      audio.emit(Uint8List(1920));
      await tester.pumpAndSettle();
      expect(client.micPackets.single, [0xf8, 0xff, 0xfe]);
      expect(client.lastServerVersion, '0.2.0');
      expect(client.capabilitiesSent, 1);
    },
  );

  for (final action in ['mute', 'ptt release', 'transfer', 'disconnect']) {
    testWidgets('pending Opus packet is discarded after $action', (
      tester,
    ) async {
      final encoded = Completer<Uint8List?>();
      final audio = _FakeAudioBridge()
        ..codecSupport = const AudioCodecSupport(encoder: true, decoder: true)
        ..encodeResult = () => encoded.future;
      final notification = _FakeCallNotificationBridge();
      final client = _FakeSimpleVoiceClient(
        controlPacket: {
          'type': 'status',
          'message': 'Connected as PlayerName.',
        },
      );
      await _joinForCodecTest(
        tester,
        audio,
        client,
        notification: notification,
      );
      TestGesture? gesture;
      if (action == 'ptt release') {
        await _tapVisible(tester, find.byKey(const Key('micModePtt')));
        final hold = find.byKey(const Key('inlinePtt'));
        await tester.ensureVisible(hold);
        gesture = await tester.startGesture(tester.getCenter(hold));
        await tester.pump(kPressTimeout + const Duration(milliseconds: 1));
      }
      audio.emit(Uint8List(1920));
      await tester.pump();
      switch (action) {
        case 'mute':
          notification.emit(const CallNotificationAction('mute'));
        case 'ptt release':
          await gesture!.up();
        case 'transfer':
          client.packetHandler!({
            'type': 'status',
            'message': 'Changing server',
          });
        case 'disconnect':
          notification.emit(const CallNotificationAction('hangUp'));
      }
      await tester.pumpAndSettle();
      encoded.complete(Uint8List.fromList([0xf8, 0xff, 0xfe]));
      await tester.pumpAndSettle();
      expect(client.micPackets, isEmpty);
    });
  }

  const codecFailedMessage =
      'Voice audio stopped working on this phone and the call ended. '
      'Tap Join to try again.';

  testWidgets('Opus encoder failure ends the call with a clear notice', (
    tester,
  ) async {
    final audio = _FakeAudioBridge()
      ..encodeResult = () async => throw PlatformException(code: 'codec_error');
    final client = _FakeSimpleVoiceClient(
      controlPacket: {'type': 'status', 'message': 'Connected as PlayerName.'},
    );
    await _joinForCodecTest(tester, audio, client);
    audio.emit(Uint8List(1920));
    await tester.pumpAndSettle();
    await _settle(tester);
    expect(client.disconnected, true);
    expect(client.capabilitiesSent, 1);
    expect(client.micPackets, isEmpty);
    expect(find.byKey(const Key('joinButton')), findsOneWidget);
    expect(find.text(codecFailedMessage), findsWidgets);
  });

  testWidgets('silent Opus encoder ends the call after 50 empty packets', (
    tester,
  ) async {
    final audio = _FakeAudioBridge()..encodeResult = () async => null;
    final client = _FakeSimpleVoiceClient(
      controlPacket: {'type': 'status', 'message': 'Connected as PlayerName.'},
    );
    await _joinForCodecTest(tester, audio, client);
    for (var i = 0; i < 49; i++) {
      audio.emit(Uint8List(1920));
      await tester.pump();
    }
    expect(client.disconnected, false);
    audio.emit(Uint8List(1920));
    await _settle(tester);
    expect(client.disconnected, true);
    expect(client.capabilitiesSent, 1);
    expect(find.text(codecFailedMessage), findsWidgets);
  });

  testWidgets('silent Opus decoder ends the call after 50 empty frames', (
    tester,
  ) async {
    final audio = _FakeAudioBridge()..silentDecoder = true;
    final client = _FakeSimpleVoiceClient(
      controlPacket: {'type': 'status', 'message': 'Connected as PlayerName.'},
    );
    await _joinForCodecTest(tester, audio, client);
    for (var i = 0; i < 49; i++) {
      client.audioHandler!(_opusFrame());
      await tester.pump();
    }
    expect(client.disconnected, false);
    client.audioHandler!(_opusFrame());
    await _settle(tester);
    expect(client.disconnected, true);
    expect(find.text(codecFailedMessage), findsWidgets);
  });

  testWidgets('dropped call reconnects with a new join and gives up after 5', (
    tester,
  ) async {
    final client = _FakeSimpleVoiceClient(
      controlPacket: {'type': 'status', 'message': 'Connected as PlayerName.'},
    );
    await _joinForCodecTest(tester, _FakeAudioBridge(), client);
    client.closeHandler!(1006, '');
    await tester.pump();
    expect(find.text('Connection lost. Reconnecting...'), findsOneWidget);
    await tester.pump(const Duration(seconds: 2));
    await tester.pumpAndSettle();
    expect(client.connects, 2);
    expect(client.capabilitiesSent, 2);

    client.controlPacket = null;
    client.closeHandler!(1006, '');
    for (final seconds in [2, 4, 8, 15]) {
      await tester.pump(Duration(seconds: seconds));
      await tester.pump();
      client.closeHandler!(1006, '');
    }
    await tester.pump(const Duration(seconds: 15));
    await tester.pump();
    expect(client.connects, 7);
    client.closeHandler!(1006, '');
    await tester.pump(const Duration(seconds: 30));
    expect(client.connects, 7);
    expect(find.byKey(const Key('joinButton')), findsOneWidget);
  });

  for (final scenario in ['fatal packet', 'closed 4004', 'never joined']) {
    testWidgets('no reconnect after $scenario', (tester) async {
      final client = _FakeSimpleVoiceClient(
        controlPacket: scenario == 'never joined'
            ? null
            : {'type': 'status', 'message': 'Connected as PlayerName.'},
      );
      await _joinForCodecTest(tester, _FakeAudioBridge(), client);
      if (scenario == 'fatal packet') {
        client.packetHandler!({
          'type': 'error',
          'fatal': true,
          'message': 'Access denied: nope',
        });
      }
      client.closeHandler!(
        scenario == 'closed 4004' ? 4004 : 1006,
        scenario == 'closed 4004' ? 'Opus microphone audio required' : '',
      );
      await tester.pump(const Duration(seconds: 30));
      expect(client.connects, 1);
    });
  }

  for (final online in [false, true]) {
    testWidgets('failed host lookup ${online ? 'with' : 'without'} internet', (
      tester,
    ) async {
      FlutterSecureStorage.setMockInitialValues({});
      final client = _FakeSimpleVoiceClient()
        ..connectError = const SocketException(
          "Failed host lookup: 'voice.example.com'",
        );
      await tester.pumpWidget(
        SimpleVoiceApp(
          audioBridge: _FakeAudioBridge(),
          clientFactory: (_) => client,
          internetProbe: () async => online,
          showOpeningSplash: false,
        ),
      );
      await tester.enterText(
        find.byKey(const Key('serverUrlField')),
        'http://192.168.1.64:24455',
      );
      await tester.enterText(
        find.byKey(const Key('usernameField')),
        'PlayerName',
      );
      await tester.enterText(find.byKey(const Key('passwordField')), 'secret');
      await _tapVisible(tester, find.byKey(const Key('joinButton')));
      await tester.pump();
      expect(
        find.text(
          online
              ? 'Could not connect to the server. Check the address and that SimpleVoice-Geyser is running.'
              : 'No internet connection. Check your Wi-Fi or mobile data and try again.',
        ),
        findsOneWidget,
      );
    });
  }

  group('join pre-flight', () {
    const olderPage =
        'const PROJECT_VERSION = "0.1.5"; const BUILD_ID = "abc";';
    const newerPage =
        'const PROJECT_VERSION = "0.3.0"; const BUILD_ID = "abc";';
    const patchPage =
        'const PROJECT_VERSION = "0.2.7-rc1"; const BUILD_ID = "6b6e13e";';
    Future<String?> fetcher(Uri uri, {String? authType, String? page}) async =>
        uri.path.endsWith('svg-web-config.json')
        ? (authType == null ? null : '{"authType":"$authType"}')
        : page;

    for (final scenario in {
      'older server': (
        (Uri u) => fetcher(u, page: olderPage),
        'This server runs an older SimpleVoice-Geyser version. Install Svg-App 1.1.0 to join it.',
      ),
      'newer server': (
        (Uri u) => fetcher(u, page: newerPage),
        'This server runs a newer SimpleVoice-Geyser version. Update Svg-App to join it.',
      ),
      'token-only server': (
        (Uri u) => fetcher(u, authType: 'token'),
        'This server only accepts login codes, which this version of the app does not support yet. Ask the server owner to allow password login, or use the web page.',
      ),
    }.entries) {
      testWidgets('${scenario.key} is refused before any login', (
        tester,
      ) async {
        final client = _FakeSimpleVoiceClient();
        await _joinForCodecTest(
          tester,
          _FakeAudioBridge(),
          client,
          pageFetcher: scenario.value.$1,
        );
        await tester.pumpAndSettle();
        expect(client.connects, 0);
        expect(find.text(scenario.value.$2), findsWidgets);
        expect(find.byKey(const Key('joinButton')), findsOneWidget);
      });
    }

    testWidgets('same release with another patch connects and echoes it', (
      tester,
    ) async {
      final client = _FakeSimpleVoiceClient();
      await _joinForCodecTest(
        tester,
        _FakeAudioBridge(),
        client,
        pageFetcher: (uri) => fetcher(uri, authType: 'both', page: patchPage),
      );
      await tester.pumpAndSettle();
      expect(client.connects, 1);
      expect(client.lastServerVersion, '0.2.7-rc1');
      expect(client.lastServerBuild, '6b6e13e');
    });

    testWidgets('a phone without Opus is refused before any login', (
      tester,
    ) async {
      final audio = _FakeAudioBridge()
        ..codecSupport = const AudioCodecSupport(encoder: true, decoder: false);
      final client = _FakeSimpleVoiceClient();
      await _joinForCodecTest(tester, audio, client);
      await tester.pumpAndSettle();
      expect(client.connects, 0);
      expect(
        find.text(
          'This phone cannot encode or decode Opus audio, which this server version needs.',
        ),
        findsWidgets,
      );
    });

    testWidgets('typing in a field clears the notice', (tester) async {
      final client = _FakeSimpleVoiceClient();
      await _joinForCodecTest(
        tester,
        _FakeAudioBridge(),
        client,
        pageFetcher: (uri) => fetcher(uri, page: olderPage),
      );
      await tester.pump(const Duration(seconds: 10));
      await tester.pumpAndSettle();
      expect(find.textContaining('older SimpleVoice-Geyser'), findsOneWidget);
      await tester.enterText(find.byKey(const Key('usernameField')), 'Other');
      await tester.pump();
      expect(find.textContaining('older SimpleVoice-Geyser'), findsNothing);
    });
  });

  group('waiting for the game', () {
    final waiting = {
      'type': 'status',
      'message': 'Waiting for you to join Minecraft...',
      'waitingForMinecraft': true,
      'joinTimeoutSeconds': 30,
    };

    testWidgets('a wait status keeps the join alive past the 8 s timer', (
      tester,
    ) async {
      final client = _FakeSimpleVoiceClient(controlPacket: waiting);
      await _joinForCodecTest(tester, _FakeAudioBridge(), client);
      await tester.pump();
      expect(find.text('Waiting for you to join the game...'), findsOneWidget);
      expect(find.text('30 s'), findsOneWidget);
      await tester.pump(const Duration(seconds: 12));
      expect(find.text('Waiting for you to join the game...'), findsOneWidget);
      expect(find.text('18 s'), findsOneWidget);
      expect(client.disconnected, false);
      client.packetHandler!({
        'type': 'status',
        'message': 'Connected as PlayerName.',
      });
      await tester.pumpAndSettle();
      expect(find.text('Waiting for you to join the game...'), findsNothing);
      expect(find.text('Connected'), findsOneWidget);
    });

    testWidgets('a wait that never ends is abandoned after the server limit', (
      tester,
    ) async {
      final client = _FakeSimpleVoiceClient(controlPacket: waiting);
      await _joinForCodecTest(tester, _FakeAudioBridge(), client);
      await tester.pump();
      await tester.pump(const Duration(seconds: 41));
      await _settle(tester);
      expect(client.disconnected, true);
      expect(find.byKey(const Key('joinButton')), findsOneWidget);
    });

    testWidgets('close 4002 explains the expired wait and does not retry', (
      tester,
    ) async {
      final client = _FakeSimpleVoiceClient(controlPacket: waiting);
      await _joinForCodecTest(tester, _FakeAudioBridge(), client);
      await tester.pump();
      client.closeHandler!(4002, 'join_wait_expired');
      await tester.pump();
      expect(
        find.text(
          'You did not join the Minecraft server in time. Join the game, then tap Join again.',
        ),
        findsWidgets,
      );
      await tester.pump(const Duration(seconds: 30));
      expect(client.connects, 1);
      expect(find.text('Waiting for you to join the game...'), findsNothing);
    });
  });

  group('login and errors', () {
    testWidgets('a rejected login stops without retrying', (tester) async {
      final client = _FakeSimpleVoiceClient(
        controlPacket: {
          'type': 'status',
          'message': 'Connected as PlayerName.',
        },
      );
      await _joinForCodecTest(tester, _FakeAudioBridge(), client);
      client.connectError = const AuthRejected(
        401,
        'Invalid username or password.',
      );
      client.closeHandler!(1006, '');
      await tester.pump(const Duration(seconds: 2));
      await tester.pump();
      expect(client.connects, 2);
      expect(
        find.text(
          'The server rejected the login. Check the username and password.',
        ),
        findsWidgets,
      );
      await tester.pump(const Duration(seconds: 60));
      expect(client.connects, 2);
    });

    testWidgets('a network error keeps retrying', (tester) async {
      final client = _FakeSimpleVoiceClient(
        controlPacket: {
          'type': 'status',
          'message': 'Connected as PlayerName.',
        },
      );
      await _joinForCodecTest(tester, _FakeAudioBridge(), client);
      client.connectError = const SocketException('Connection reset');
      client.closeHandler!(1006, '');
      await tester.pump(const Duration(seconds: 2));
      await tester.pump(const Duration(seconds: 4));
      await tester.pump();
      expect(client.connects, greaterThan(2));
    });

    testWidgets('a non-fatal server error keeps the call going', (
      tester,
    ) async {
      final client = _FakeSimpleVoiceClient(
        controlPacket: {
          'type': 'status',
          'message': 'Connected as PlayerName.',
        },
      );
      await _joinForCodecTest(tester, _FakeAudioBridge(), client);
      client.packetHandler!({
        'type': 'error',
        'message': 'Unknown packet type.',
      });
      await tester.pumpAndSettle();
      expect(client.disconnected, false);
      expect(find.text('Connected'), findsOneWidget);
      client.closeHandler!(1006, '');
      await tester.pump(const Duration(seconds: 2));
      await tester.pump();
      expect(client.connects, 2);
    });
  });

  group('new elements fit at 200% text', () {
    for (final locale in ['en', 'pl', 'it', 'es']) {
      for (final size in [const Size(320, 640), const Size(640, 320)]) {
        testWidgets('$locale join notice and wait line at $size', (
          tester,
        ) async {
          tester.view.physicalSize = size;
          tester.view.devicePixelRatio = 1;
          tester.binding.platformDispatcher.textScaleFactorTestValue = 2;
          addTearDown(tester.view.resetPhysicalSize);
          addTearDown(tester.view.resetDevicePixelRatio);
          addTearDown(
            tester.binding.platformDispatcher.clearTextScaleFactorTestValue,
          );
          final client = _FakeSimpleVoiceClient(
            controlPacket: {
              'type': 'status',
              'message': 'Waiting for you to join Minecraft...',
              'waitingForMinecraft': true,
              'joinTimeoutSeconds': 60,
            },
          );
          await _joinForCodecTest(
            tester,
            _FakeAudioBridge(),
            client,
            locale: locale,
          );
          await tester.pump();
          expect(tester.takeException(), isNull);
          await tester.ensureVisible(find.byType(LinearProgressIndicator));
          await tester.pump();
          expect(tester.takeException(), isNull);
          client.closeHandler!(4002, 'join_wait_expired');
          await tester.pump();
          await tester.pump(const Duration(seconds: 10));
          await tester.ensureVisible(find.byKey(const Key('joinButton')));
          await tester.pumpAndSettle();
          expect(tester.takeException(), isNull);
        });

        testWidgets('$locale speaking list with seven names at $size', (
          tester,
        ) async {
          tester.view.physicalSize = size;
          tester.view.devicePixelRatio = 1;
          tester.binding.platformDispatcher.textScaleFactorTestValue = 2;
          addTearDown(tester.view.resetPhysicalSize);
          addTearDown(tester.view.resetDevicePixelRatio);
          addTearDown(
            tester.binding.platformDispatcher.clearTextScaleFactorTestValue,
          );
          final client = _FakeSimpleVoiceClient(
            controlPacket: {
              'type': 'status',
              'message': 'Connected as PlayerName.',
            },
          );
          await _joinForCodecTest(
            tester,
            _FakeAudioBridge(),
            client,
            locale: locale,
          );
          await tester.pumpAndSettle();
          final ids = [
            for (var i = 1; i <= 7; i++)
              '123e4567-e89b-12d3-a456-42661417400$i',
          ];
          client.packetHandler!({
            'type': 'voice_players',
            'players': [
              for (var i = 0; i < 7; i++)
                {'uuid': ids[i], 'name': 'LongPlayerName${i + 1}'},
            ],
          });
          // The call keeps at most four frames in flight, so feed them one by one.
          for (final id in ids) {
            client.audioHandler!(_senderFrame(id));
            await _deliver(tester);
          }
          for (
            var i = 0;
            i < 8 && find.text('LongPlayerName6').evaluate().isEmpty;
            i++
          ) {
            await tester.drag(
              find.byType(Scrollable).first,
              const Offset(0, -150),
            );
            await tester.pump();
          }
          expect(find.text('LongPlayerName6'), findsOneWidget);
          expect(find.text('LongPlayerName7'), findsNothing);
          expect(tester.takeException(), isNull);
        });
      }
    }
  });

  group('who is talking', () {
    const uuid = '123e4567-e89b-12d3-a456-426614174000';
    Uint8List frame({
      bool empty = false,
      int flags = 0,
      double pan = 0,
      double gain = 0,
    }) => _senderFrame(uuid, empty: empty, flags: flags, pan: pan, gain: gain);

    Future<_FakeSimpleVoiceClient> join(WidgetTester tester) async {
      final client = _FakeSimpleVoiceClient(
        controlPacket: {
          'type': 'status',
          'message': 'Connected as PlayerName.',
        },
      );
      await _joinForCodecTest(tester, _FakeAudioBridge(), client);
      await tester.pumpAndSettle();
      client.packetHandler!({
        'type': 'voice_players',
        'players': [
          {'uuid': uuid.toUpperCase(), 'name': 'Steve'},
        ],
      });
      await tester.pump();
      return client;
    }

    testWidgets('a quiet player is a chip, a talking player is a card', (
      tester,
    ) async {
      final client = await join(tester);
      expect(find.text('Nobody is talking'), findsOneWidget);
      expect(find.text('Steve'), findsOneWidget);
      expect(find.byType(SpeakerCard), findsNothing);
      client.audioHandler!(frame());
      await _deliver(tester);
      expect(find.byType(SpeakerCard), findsOneWidget);
      expect(find.byType(RosterChip), findsNothing);
      expect(find.text('Steve'), findsOneWidget);
      expect(find.text('Nobody is talking'), findsNothing);
      client.audioHandler!(frame(empty: true));
      await _deliver(tester);
      expect(find.byType(SpeakerCard), findsNothing);
      expect(find.byType(RosterChip), findsOneWidget);
      expect(find.text('Nobody is talking'), findsOneWidget);
    });

    testWidgets('skin ids follow roster and group updates', (tester) async {
      final client = await join(tester);
      client.packetHandler!({
        'type': 'voice_players',
        'selfSkin': 'aaaaaaaaaaaaaaaa',
        'players': [
          {'uuid': uuid, 'name': 'Steve', 'skin': 'bbbbbbbbbbbbbbbb'},
        ],
      });
      await tester.pump();
      expect(
        tester.widget<RosterChip>(find.byType(RosterChip)).skin,
        'bbbbbbbbbbbbbbbb',
      );
      client.audioHandler!(frame());
      await _deliver(tester);
      expect(
        tester.widget<SpeakerCard>(find.byType(SpeakerCard)).skin,
        'bbbbbbbbbbbbbbbb',
      );
      client.packetHandler!({
        'type': 'groups',
        'current': 'Friends',
        'members': [
          {'uuid': uuid, 'name': 'Steve', 'skin': 'cccccccccccccccc'},
        ],
      });
      await tester.pump();
      expect(
        tester.widget<SpeakerCard>(find.byType(SpeakerCard)).skin,
        'cccccccccccccccc',
      );
      client.packetHandler!({
        'type': 'voice_players',
        'players': [
          {'uuid': uuid, 'name': 'Steve'},
        ],
      });
      client.packetHandler!({'type': 'groups', 'current': null});
      await tester.pump();
      expect(tester.widget<SpeakerCard>(find.byType(SpeakerCard)).skin, isNull);
    });

    testWidgets('a speaker who stops sending drops off the list', (
      tester,
    ) async {
      final client = await join(tester);
      client.audioHandler!(frame());
      await _deliver(tester);
      expect(find.byType(SpeakerCard), findsOneWidget);
      await tester.runAsync(
        () => Future<void>.delayed(const Duration(milliseconds: 800)),
      );
      await tester.pump(const Duration(milliseconds: 300));
      expect(find.byType(SpeakerCard), findsNothing);
    });

    testWidgets('positional frames show direction and distance', (
      tester,
    ) async {
      final client = await join(tester);
      client.audioHandler!(frame(flags: 0x06, pan: -1, gain: 1));
      await _deliver(tester);
      final semantics = tester.ensureSemantics();
      expect(
        find.bySemanticsLabel('Steve, close, on your left'),
        findsOneWidget,
      );
      expect(find.text('close'), findsOneWidget);
      expect(find.text('Group'), findsNothing);
      semantics.dispose();
    });

    testWidgets('in a group, static frames carry a Group tag', (tester) async {
      final client = await join(tester);
      client.packetHandler!({
        'type': 'groups',
        'groups': [
          {'name': 'Redstone Crew', 'type': 'NORMAL', 'hasPassword': true},
        ],
        'current': 'Redstone Crew',
        'members': [
          {'uuid': uuid, 'name': 'Steve', 'self': false},
          {
            'uuid': 'aaaaaaaa-0000-0000-0000-000000000001',
            'name': 'Me',
            'self': true,
          },
        ],
        'currentType': 'NORMAL',
        'currentHasPassword': true,
      });
      await tester.pump();
      expect(find.text('Redstone Crew'), findsOneWidget);
      expect(find.text('Closed group'), findsOneWidget);
      expect(find.byIcon(Icons.lock), findsOneWidget);
      expect(find.text('In this group (2)'), findsOneWidget);
      expect(
        find.text('Players outside the group cannot hear you.'),
        findsOneWidget,
      );
      client.audioHandler!(frame(flags: 0x01));
      await _deliver(tester);
      expect(find.text('Group'), findsOneWidget);
      client.packetHandler!({
        'type': 'groups',
        'groups': [],
        'current': null,
        'members': [],
        'currentType': null,
        'currentHasPassword': false,
      });
      await tester.pump();
      expect(find.text('Open channel'), findsOneWidget);
      expect(find.text('Group'), findsNothing);
    });

    testWidgets('your own voice shows a You card', (tester) async {
      final audio = _FakeAudioBridge()
        ..codecSupport = const AudioCodecSupport(encoder: true, decoder: true);
      final client = _FakeSimpleVoiceClient(
        controlPacket: {
          'type': 'status',
          'message': 'Connected as PlayerName.',
        },
      );
      await _joinForCodecTest(tester, audio, client);
      await tester.pumpAndSettle();
      client.packetHandler!({
        'type': 'voice_players',
        'selfSkin': 'aaaaaaaaaaaaaaaa',
        'players': [],
      });
      await tester.pump();
      expect(find.byType(SpeakerCard), findsNothing);
      audio.emit(Uint8List(1920));
      await tester.pump();
      expect(find.byType(SpeakerCard), findsNothing);
      final loud = Uint8List(1920);
      ByteData.sublistView(loud).setInt16(0, 12000, Endian.little);
      audio.emit(loud);
      await _deliver(tester);
      expect(find.byType(SpeakerCard), findsOneWidget);
      expect(
        tester.widget<SpeakerCard>(find.byType(SpeakerCard)).skin,
        'aaaaaaaaaaaaaaaa',
      );
      expect(find.text('You are heard'), findsWidgets);
    });

    testWidgets('an unlisted sender shows as an unknown player', (
      tester,
    ) async {
      final client = await join(tester);
      client.packetHandler!({'type': 'voice_players', 'players': []});
      client.audioHandler!(frame());
      await _deliver(tester);
      expect(find.text('Unknown player'), findsOneWidget);
    });
  });

  testWidgets('blocked client type shows a clear message', (tester) async {
    final client = _FakeSimpleVoiceClient(
      controlPacket: {'type': 'status', 'message': 'Connected as PlayerName.'},
    );
    await _joinForCodecTest(tester, _FakeAudioBridge(), client);
    client.closeHandler!(4005, 'unsupported_client_type');
    await tester.pump();
    expect(
      find.text('This server does not allow the Svg-App client.'),
      findsOneWidget,
    );
    expect(client.connects, 1);
  });

  testWidgets('received svg-v2 frames reach the open diagnostics sheet', (
    tester,
  ) async {
    final audio = _FakeAudioBridge()
      ..codecSupport = const AudioCodecSupport(encoder: true, decoder: true);
    final client = _FakeSimpleVoiceClient(
      controlPacket: {'type': 'status', 'message': 'Connected as PlayerName.'},
    );
    await _joinForCodecTest(tester, audio, client);
    await tester.tap(find.byKey(const Key('diagnosticsButton')));
    await tester.pumpAndSettle();
    expect(find.textContaining('svg-v2 frames: 0'), findsOneWidget);
    for (var i = 0; i < 3; i++) {
      client.audioHandler!(_opusFrame());
      await tester.pump();
    }
    await tester.pump(const Duration(seconds: 1));
    expect(find.textContaining('svg-v2 frames: 3'), findsOneWidget);
    expect(audio.playedPackets, 3);
  });

  testWidgets('join screen shows server and credential controls', (
    tester,
  ) async {
    await tester.pumpWidget(const SimpleVoiceApp(showOpeningSplash: false));

    expect(find.text('Svg-App'), findsOneWidget);
    expect(find.text('SimpleVoice-Geyser'), findsOneWidget);
    expect(find.byKey(const Key('serverUrlField')), findsOneWidget);
    expect(find.byKey(const Key('usernameField')), findsOneWidget);
    expect(find.byKey(const Key('passwordField')), findsOneWidget);
    expect(find.byKey(const Key('passwordVisibilityButton')), findsOneWidget);
    expect(find.byKey(const Key('joinButton')), findsOneWidget);
    await tester.ensureVisible(find.byKey(const Key('testAudioButton')));
    await tester.pump();
    expect(find.byKey(const Key('joinSpeakerToggleButton')), findsOneWidget);
    expect(find.text('idle'), findsNothing);
  });

  testWidgets('password eye toggles password visibility', (tester) async {
    await tester.pumpWidget(const SimpleVoiceApp(showOpeningSplash: false));

    var passwordField = tester.widget<TextField>(
      find.byKey(const Key('passwordField')),
    );
    expect(passwordField.obscureText, isTrue);
    expect(find.byTooltip('Show password'), findsOneWidget);

    await tester.tap(find.byKey(const Key('passwordVisibilityButton')));
    await tester.pumpAndSettle();

    passwordField = tester.widget<TextField>(
      find.byKey(const Key('passwordField')),
    );
    expect(passwordField.obscureText, isFalse);
    expect(find.byTooltip('Hide password'), findsOneWidget);
  });

  testWidgets('joined shell switches between voice and chat tabs', (
    tester,
  ) async {
    await tester.pumpWidget(
      SimpleVoiceApp(
        initiallyConnected: true,
        audioBridge: _FakeAudioBridge(),
        showOpeningSplash: false,
      ),
    );

    expect(find.text('Voice'), findsWidgets);
    expect(find.text('Microphone'), findsOneWidget);

    await tester.tap(find.text('Chat'));
    await tester.pumpAndSettle();

    expect(find.byKey(const Key('chatInput')), findsOneWidget);
  });

  testWidgets('ptt overlay changes state while pressed', (tester) async {
    await tester.pumpWidget(
      SimpleVoiceApp(
        initiallyConnected: true,
        audioBridge: _FakeAudioBridge(),
        showOpeningSplash: false,
      ),
    );

    expect(
      tester
          .widget<MicModeSwitch>(find.byKey(const Key('openMicSwitch')))
          .openMic,
      isTrue,
    );

    await tester.tap(find.byKey(const Key('openPttButton')));
    await tester.pumpAndSettle();

    expect(
      tester
          .widget<MicModeSwitch>(find.byKey(const Key('openMicSwitch')))
          .openMic,
      isFalse,
    );
    expect(find.text('Your mic is off'), findsOneWidget);

    final gesture = await tester.startGesture(
      tester.getCenter(find.byKey(const Key('pttHoldZone'))),
    );
    await tester.pump();
    expect(find.text('You are talking'), findsOneWidget);

    await gesture.up();
    await tester.pump();
    expect(find.text('Your mic is off'), findsOneWidget);

    await tester.tap(find.text('Back'));
    await tester.pumpAndSettle();
    expect(
      tester
          .widget<MicModeSwitch>(find.byKey(const Key('openMicSwitch')))
          .openMic,
      isTrue,
    );
  });

  testWidgets('ptt overlay restores push to talk mode after closing', (
    tester,
  ) async {
    await tester.pumpWidget(
      SimpleVoiceApp(
        initiallyConnected: true,
        audioBridge: _FakeAudioBridge(),
        showOpeningSplash: false,
      ),
    );

    await tester.tap(find.byKey(const Key('micModePtt')));
    await tester.pumpAndSettle();
    expect(
      tester
          .widget<MicModeSwitch>(find.byKey(const Key('openMicSwitch')))
          .openMic,
      isFalse,
    );

    await tester.tap(find.byKey(const Key('openPttButton')));
    await tester.pumpAndSettle();
    expect(find.text('Your mic is off'), findsOneWidget);

    await tester.tap(find.text('Back'));
    await tester.pumpAndSettle();
    expect(
      tester
          .widget<MicModeSwitch>(find.byKey(const Key('openMicSwitch')))
          .openMic,
      isFalse,
    );
  });

  testWidgets('diagnostics hides secrets', (tester) async {
    final audio = _FakeAudioBridge(
      audioDebugInfo: 'Audio Devtools\nNative audio mode: normal',
    );
    await tester.pumpWidget(
      SimpleVoiceApp(
        initiallyConnected: true,
        audioBridge: audio,
        showOpeningSplash: false,
      ),
    );

    await tester.tap(find.byKey(const Key('diagnosticsButton')));
    await tester.pumpAndSettle();

    expect(find.textContaining('password'), findsNothing);
    expect(find.textContaining('WebSocket'), findsOneWidget);
    expect(find.textContaining('voice.example.com'), findsNothing);
    expect(find.textContaining('Audio Devtools'), findsOneWidget);
    expect(find.textContaining('Native audio mode: normal'), findsOneWidget);
    expect(find.textContaining('Build'), findsNothing);
  });

  testWidgets('open diagnostics keep re-reading the playback route', (
    tester,
  ) async {
    final audio = _FakeAudioBridge(audioDebugInfo: 'Audio Devtools');
    await tester.pumpWidget(
      SimpleVoiceApp(
        initiallyConnected: true,
        audioBridge: audio,
        showOpeningSplash: false,
      ),
    );

    await tester.tap(find.byKey(const Key('diagnosticsButton')));
    await tester.pumpAndSettle();
    final opened = audio.debugInfoReads;
    await tester.pump(const Duration(seconds: 3));

    expect(audio.debugInfoReads, greaterThanOrEqualTo(opened + 3));
  });

  testWidgets('invalid server url shows user-facing connection error', (
    tester,
  ) async {
    await tester.pumpWidget(const SimpleVoiceApp(showOpeningSplash: false));

    await tester.enterText(
      find.byKey(const Key('serverUrlField')),
      'ftp://host',
    );
    await tester.enterText(
      find.byKey(const Key('usernameField')),
      'PlayerName',
    );
    await tester.enterText(find.byKey(const Key('passwordField')), 'secret');
    final joinButton = find.byKey(const Key('joinButton'));
    await tester.ensureVisible(joinButton);
    await tester.pump();
    await tester.tap(joinButton);
    await tester.pump();

    expect(find.text('Use an http or https server address.'), findsOneWidget);
  });

  testWidgets('minecraft port warning appears below server field and clears', (
    tester,
  ) async {
    await tester.pumpWidget(const SimpleVoiceApp(showOpeningSplash: false));

    await tester.enterText(
      find.byKey(const Key('serverUrlField')),
      '192.168.1.64:25565',
    );
    await tester.pump();

    expect(find.byKey(const Key('minecraftPortWarning')), findsOneWidget);
    expect(
      find.text(
        'That looks like the minecraft server port. Use the '
        'SimpleVoice-Geyser port instead.',
      ),
      findsOneWidget,
    );

    await tester.enterText(
      find.byKey(const Key('serverUrlField')),
      '192.168.1.64:8080',
    );
    await tester.pump();

    expect(find.byKey(const Key('minecraftPortWarning')), findsNothing);
  });

  testWidgets('minecraft port join is blocked without snackbar', (
    tester,
  ) async {
    await tester.pumpWidget(const SimpleVoiceApp(showOpeningSplash: false));

    await tester.enterText(
      find.byKey(const Key('serverUrlField')),
      '192.168.1.64:25565',
    );
    final joinButton = find.byKey(const Key('joinButton'));
    await tester.ensureVisible(joinButton);
    await tester.pump();
    await tester.tap(joinButton);
    await tester.pump();

    expect(find.byKey(const Key('minecraftPortWarning')), findsOneWidget);
    expect(
      find.text('Enter the server, username, and password to join.'),
      findsNothing,
    );
  });

  testWidgets('empty join fields show inline validation errors', (
    tester,
  ) async {
    await tester.pumpWidget(const SimpleVoiceApp(showOpeningSplash: false));

    final joinButton = find.byKey(const Key('joinButton'));
    await tester.ensureVisible(joinButton);
    await tester.pump();
    await tester.tap(joinButton);
    await tester.pump();

    expect(find.text('Please provide a valid server address'), findsOneWidget);
    expect(find.text('Please enter a valid username'), findsOneWidget);
    expect(find.text('Please enter your password'), findsOneWidget);
    expect(
      find.text('Enter the server, username, and password to join.'),
      findsNothing,
    );
    expect(find.text('fatalError'), findsNothing);
  });

  testWidgets('empty join field validates on blur and clears while typing', (
    tester,
  ) async {
    await tester.pumpWidget(const SimpleVoiceApp(showOpeningSplash: false));

    await tester.tap(find.byKey(const Key('serverUrlField')));
    await tester.pump();
    await tester.tap(find.byKey(const Key('usernameField')));
    await tester.pump();

    expect(find.text('Please provide a valid server address'), findsOneWidget);

    await tester.enterText(
      find.byKey(const Key('serverUrlField')),
      'voice.example.com',
    );
    await tester.pump();

    expect(find.text('Please provide a valid server address'), findsNothing);
  });

  testWidgets('connected status opens joined shell and sends capabilities', (
    tester,
  ) async {
    final audio = _FakeAudioBridge();
    final notification = _FakeCallNotificationBridge();
    final client = _FakeSimpleVoiceClient(
      controlPacket: {
        'type': ' STATUS ',
        'message': 'Connected as PlayerName.',
      },
    );
    await tester.pumpWidget(
      SimpleVoiceApp(
        audioBridge: audio,
        notificationBridge: notification,
        clientFactory: (_) => client,
        showOpeningSplash: false,
      ),
    );

    await tester.enterText(
      find.byKey(const Key('serverUrlField')),
      'http://192.168.1.64:24455',
    );
    await tester.enterText(
      find.byKey(const Key('usernameField')),
      'PlayerName',
    );
    await tester.enterText(find.byKey(const Key('passwordField')), 'secret');
    await _tapVisible(tester, find.byKey(const Key('joinButton')));

    expect(find.text('Open channel'), findsOneWidget);
    expect(find.text('Connecting'), findsNothing);
    expect(client.capabilitiesSent, 1);
    expect(notification.permissionRequests, 1);
    expect(notification.starts, hasLength(1));
    expect(notification.starts.last['server'], 'http://192.168.1.64:24455');

    audio.emit(Uint8List(1920));
    await tester.pump();

    expect(client.micPackets, hasLength(1));
  });

  testWidgets('notification actions control call state and chat', (
    tester,
  ) async {
    final audio = _FakeAudioBridge();
    final notification = _FakeCallNotificationBridge();
    final client = _FakeSimpleVoiceClient(
      controlPacket: {'type': 'status', 'message': 'Connected as PlayerName.'},
    );
    await tester.pumpWidget(
      SimpleVoiceApp(
        audioBridge: audio,
        notificationBridge: notification,
        clientFactory: (_) => client,
        showOpeningSplash: false,
      ),
    );

    await tester.enterText(
      find.byKey(const Key('serverUrlField')),
      'http://192.168.1.64:24455',
    );
    await tester.enterText(
      find.byKey(const Key('usernameField')),
      'PlayerName',
    );
    await tester.enterText(find.byKey(const Key('passwordField')), 'secret');
    await _tapVisible(tester, find.byKey(const Key('joinButton')));

    notification.emit(const CallNotificationAction('mute'));
    await tester.pumpAndSettle();
    expect(audio.state.micRunning, isFalse);
    expect(notification.updates.last['muted'], isTrue);

    notification.emit(const CallNotificationAction('speaker'));
    await tester.pumpAndSettle();
    expect(audio.speakerphoneCalls, contains(true));
    expect(notification.updates.last['speaker'], isTrue);

    notification.emit(
      const CallNotificationAction('reply', message: ' hello '),
    );
    await tester.pumpAndSettle();
    expect(client.chatMessages, ['hello']);
    expect(notification.updates.last['transientStatus'], 'Message sent');

    notification.emit(const CallNotificationAction('reply', message: '   '));
    await tester.pumpAndSettle();
    expect(client.chatMessages, ['hello']);

    notification.emit(const CallNotificationAction('hangUp'));
    await _pumpUntil(
      tester,
      () => client.disconnected && notification.stops > 0,
    );
    expect(client.disconnected, isTrue);
    expect(notification.stops, greaterThan(0));
  });

  testWidgets('notification unmute sends while app mode is push to talk', (
    tester,
  ) async {
    final audio = _FakeAudioBridge();
    final notification = _FakeCallNotificationBridge();
    final client = _FakeSimpleVoiceClient(
      controlPacket: {'type': 'status', 'message': 'Connected as PlayerName.'},
    );
    await tester.pumpWidget(
      SimpleVoiceApp(
        audioBridge: audio,
        notificationBridge: notification,
        clientFactory: (_) => client,
        showOpeningSplash: false,
      ),
    );

    await tester.enterText(
      find.byKey(const Key('serverUrlField')),
      'http://192.168.1.64:24455',
    );
    await tester.enterText(
      find.byKey(const Key('usernameField')),
      'PlayerName',
    );
    await tester.enterText(find.byKey(const Key('passwordField')), 'secret');
    await _tapVisible(tester, find.byKey(const Key('joinButton')));

    await tester.tap(find.byKey(const Key('micModePtt')));
    await tester.pumpAndSettle();

    audio.emit(Uint8List(1920));
    await tester.pump();
    expect(client.micPackets, isEmpty);

    notification.emit(const CallNotificationAction('unmute'));
    await tester.pumpAndSettle();
    audio.emit(Uint8List(1920));
    await tester.pump();
    expect(client.micPackets, hasLength(1));

    notification.emit(const CallNotificationAction('mute'));
    await tester.pumpAndSettle();
    audio.emit(Uint8List(1920));
    await tester.pump();
    expect(client.micPackets, hasLength(1));
  });

  testWidgets('ptt overlay sends while held from muted state', (tester) async {
    final audio = _FakeAudioBridge();
    final notification = _FakeCallNotificationBridge();
    final client = _FakeSimpleVoiceClient(
      controlPacket: {'type': 'status', 'message': 'Connected as PlayerName.'},
    );
    await tester.pumpWidget(
      SimpleVoiceApp(
        audioBridge: audio,
        notificationBridge: notification,
        clientFactory: (_) => client,
        showOpeningSplash: false,
      ),
    );

    await tester.enterText(
      find.byKey(const Key('serverUrlField')),
      'http://192.168.1.64:24455',
    );
    await tester.enterText(
      find.byKey(const Key('usernameField')),
      'PlayerName',
    );
    await tester.enterText(find.byKey(const Key('passwordField')), 'secret');
    await _tapVisible(tester, find.byKey(const Key('joinButton')));

    await tester.tap(find.byKey(const Key('micToggleButton')));
    await tester.pumpAndSettle();
    expect(find.byIcon(Icons.mic_off), findsOneWidget);
    expect(audio.state.micRunning, isFalse);

    await tester.tap(find.byKey(const Key('openPttButton')));
    await tester.pumpAndSettle();
    final gesture = await tester.startGesture(
      tester.getCenter(find.byKey(const Key('pttHoldZone'))),
    );
    await tester.pump();

    audio.emit(Uint8List(1920));
    await tester.pump();
    expect(client.micPackets, hasLength(1));

    await gesture.up();
    await tester.pump();
    audio.emit(Uint8List(1920));
    await tester.pump();
    expect(client.micPackets, hasLength(1));

    await tester.tap(find.text('Back'));
    await tester.pumpAndSettle();
    expect(find.byIcon(Icons.mic_off), findsOneWidget);
    expect(audio.state.micRunning, isFalse);
  });

  testWidgets('join confirmation timeout returns to join screen', (
    tester,
  ) async {
    final client = _FakeSimpleVoiceClient();
    await tester.pumpWidget(
      SimpleVoiceApp(
        audioBridge: _FakeAudioBridge(),
        clientFactory: (_) => client,
        showOpeningSplash: false,
      ),
    );

    await tester.enterText(
      find.byKey(const Key('serverUrlField')),
      'http://192.168.1.64:24455',
    );
    await tester.enterText(
      find.byKey(const Key('usernameField')),
      'PlayerName',
    );
    await tester.enterText(find.byKey(const Key('passwordField')), 'secret');
    final joinButton = find.byKey(const Key('joinButton'));
    await tester.ensureVisible(joinButton);
    await tester.pump();
    await tester.tap(joinButton);
    await tester.pump();

    expect(find.text('Connecting'), findsOneWidget);

    await tester.pump(const Duration(seconds: 9));

    expect(find.text('Join'), findsOneWidget);
    expect(client.disconnected, isTrue);
    expect(
      find.text(
        'Connected to the server, but the app did not receive the login '
        'confirmation. Please try again.',
      ),
      findsOneWidget,
    );
  });

  testWidgets('server auth error clears connecting state', (tester) async {
    final client = _FakeSimpleVoiceClient(
      controlPacket: {
        'type': 'ERROR',
        'fatal': true,
        'message': 'Authentication failed: bad password.',
      },
    );
    await tester.pumpWidget(
      SimpleVoiceApp(
        audioBridge: _FakeAudioBridge(),
        clientFactory: (_) => client,
        showOpeningSplash: false,
      ),
    );

    await tester.enterText(
      find.byKey(const Key('serverUrlField')),
      'http://192.168.1.64:24455',
    );
    await tester.enterText(
      find.byKey(const Key('usernameField')),
      'PlayerName',
    );
    await tester.enterText(find.byKey(const Key('passwordField')), 'wrong');
    final joinButton = find.byKey(const Key('joinButton'));
    await tester.ensureVisible(joinButton);
    await tester.pump();
    await tester.tap(joinButton);
    await tester.pump();

    expect(find.text('Join'), findsOneWidget);
    expect(find.text('Connecting'), findsNothing);
    expect(
      find.text(
        'The server rejected the login. Check the username and password.',
      ),
      findsOneWidget,
    );
  });

  testWidgets(
    'final compatibility rejection is localized and unknown server text is preserved',
    (tester) async {
      FlutterSecureStorage.setMockInitialValues({'preferred_language': 'es'});
      final client = _FakeSimpleVoiceClient();
      await tester.pumpWidget(
        SimpleVoiceApp(
          audioBridge: _FakeAudioBridge(),
          clientFactory: (_) => client,
          showOpeningSplash: false,
        ),
      );
      await tester.pumpAndSettle();
      await tester.enterText(
        find.byKey(const Key('serverUrlField')),
        'http://192.168.1.64:24455',
      );
      await tester.enterText(
        find.byKey(const Key('usernameField')),
        'PlayerName',
      );
      await tester.enterText(find.byKey(const Key('passwordField')), 'secret');
      await _tapVisible(tester, find.byKey(const Key('joinButton')));
      client.packetHandler!({
        'type': 'error',
        'fatal': true,
        'message':
            'This client targets an incompatible server release. Update required.',
      });
      await tester.pump();
      expect(find.textContaining('Actualiza la app.'), findsOneWidget);
      client.packetHandler!({
        'type': 'error',
        'fatal': true,
        'message': 'Unknown proxy authentication configuration error',
      });
      await tester.pumpAndSettle();
      expect(
        find.text('Unknown proxy authentication configuration error'),
        findsOneWidget,
      );
      FlutterSecureStorage.setMockInitialValues({});
    },
  );

  testWidgets('speaker icon updates audio route from voice tab', (
    tester,
  ) async {
    final audio = _FakeAudioBridge();
    await tester.pumpWidget(
      SimpleVoiceApp(
        initiallyConnected: true,
        audioBridge: audio,
        showOpeningSplash: false,
      ),
    );

    final speakerButton = find.byKey(const Key('voiceSpeakerToggleButton'));
    expect(speakerButton, findsOneWidget);
    expect(find.text('Phone earpiece'), findsOneWidget);
    expect(tester.widget<IconButton>(speakerButton).isSelected, isFalse);

    await tester.tap(speakerButton);
    await tester.pumpAndSettle();

    expect(audio.speakerphoneCalls, [true]);
    expect(find.text('Phone earpiece'), findsNothing);
    expect(find.byIcon(Icons.volume_up), findsWidgets);
    expect(tester.widget<IconButton>(speakerButton).isSelected, isTrue);

    await tester.tap(find.byTooltip('Leave'));
    await _pumpUntil(tester, () => audio.state.speakerphoneEnabled == false);

    expect(audio.state.speakerphoneEnabled, isFalse);
    expect(audio.state.audioRoute, 'normal');
  });

  testWidgets('speaker icon is available with test audio', (tester) async {
    final audio = _FakeAudioBridge();
    await tester.pumpWidget(
      SimpleVoiceApp(audioBridge: audio, showOpeningSplash: false),
    );

    final speakerButton = find.byKey(const Key('joinSpeakerToggleButton'));
    await tester.ensureVisible(find.byKey(const Key('testAudioButton')));
    await tester.pump();
    expect(speakerButton, findsOneWidget);

    await _tapVisible(tester, speakerButton);

    expect(audio.speakerphoneCalls, [true]);
    expect(tester.widget<IconButton>(speakerButton).isSelected, isTrue);
  });

  testWidgets('test audio starts local mic monitor and stops cleanly', (
    tester,
  ) async {
    final audio = _FakeAudioBridge();
    await tester.pumpWidget(
      SimpleVoiceApp(audioBridge: audio, showOpeningSplash: false),
    );

    await _tapVisible(tester, find.byKey(const Key('testAudioButton')));

    expect(find.text('Stop audio test'), findsOneWidget);
    expect(audio.state.micRunning, isTrue);
    expect(audio.state.playbackRunning, isTrue);

    audio.emit(Uint8List(1920));
    await _pumpUntilFound(
      tester,
      find.text('Audio test is playing your microphone back.'),
    );

    expect(
      find.text('Audio test is playing your microphone back.'),
      findsOneWidget,
    );
    expect(audio.playedPackets, 1);

    await _tapVisible(tester, find.byKey(const Key('testAudioButton')));

    expect(find.text('Test audio'), findsOneWidget);
    expect(audio.state.micRunning, isFalse);
    expect(audio.state.playbackRunning, isFalse);
  });

  testWidgets('denied mic permission shows human audio message', (
    tester,
  ) async {
    final audio = _FakeAudioBridge(permissionGranted: false);
    await tester.pumpWidget(
      SimpleVoiceApp(audioBridge: audio, showOpeningSplash: false),
    );

    await _tapVisible(tester, find.byKey(const Key('testAudioButton')));

    await _pumpUntilFound(
      tester,
      find.textContaining('Microphone permission was denied'),
    );
    expect(find.text('degraded'), findsNothing);
    expect(
      find.textContaining('Microphone permission was denied'),
      findsWidgets,
    );
    expect(audio.state.micPermissionGranted, isFalse);
  });

  testWidgets(
    'transfer retains draft and controls without restarting the call',
    (tester) async {
      final audio = _FakeAudioBridge();
      final notification = _FakeCallNotificationBridge();
      final client = _FakeSimpleVoiceClient(
        controlPacket: {
          'type': 'status',
          'message': 'Connected as PlayerName.',
        },
      );
      await tester.pumpWidget(
        SimpleVoiceApp(
          audioBridge: audio,
          notificationBridge: notification,
          clientFactory: (_) => client,
          showOpeningSplash: false,
        ),
      );
      await tester.enterText(
        find.byKey(const Key('serverUrlField')),
        'http://192.168.1.64:24455',
      );
      await tester.enterText(
        find.byKey(const Key('usernameField')),
        'PlayerName',
      );
      await tester.enterText(find.byKey(const Key('passwordField')), 'secret');
      await _tapVisible(tester, find.byKey(const Key('joinButton')));
      await tester.tap(find.text('Chat'));
      await tester.pumpAndSettle();
      await tester.enterText(find.byKey(const Key('chatInput')), 'draft');
      client.packetHandler!({'type': 'status', 'message': 'Changing server'});
      await tester.pumpAndSettle();
      audio.emit(Uint8List(1920));
      notification.emit(
        const CallNotificationAction('reply', message: 'blocked'),
      );
      await tester.pumpAndSettle();
      expect(client.micPackets, isEmpty);
      expect(client.chatMessages, isEmpty);
      expect(
        tester
            .widget<TextField>(find.byKey(const Key('chatInput')))
            .controller!
            .text,
        'draft',
      );
      client.packetHandler!({
        'type': 'status',
        'message': 'Connected as PlayerName.',
      });
      client.packetHandler!({'type': 'capabilities_ack'});
      client.packetHandler!({
        'type': 'status',
        'message': 'Connected as PlayerName.',
      });
      await tester.pumpAndSettle();
      audio.emit(Uint8List(1920));
      await tester.pump();
      expect(client.micPackets.length, 1);
      expect(client.capabilitiesSent, 1);
      expect(notification.starts.length, 1);
      expect(audio.micStarts, 1);
      expect(audio.playbackStarts, 1);
    },
  );

  testWidgets('authentication deadline resets for a fallback attempt', (
    tester,
  ) async {
    final client = _FakeSimpleVoiceClient();
    await tester.pumpWidget(
      SimpleVoiceApp(
        audioBridge: _FakeAudioBridge(),
        clientFactory: (_) => client,
        showOpeningSplash: false,
      ),
    );
    await tester.enterText(
      find.byKey(const Key('serverUrlField')),
      'http://192.168.1.64:24455',
    );
    await tester.enterText(
      find.byKey(const Key('usernameField')),
      'PlayerName',
    );
    await tester.enterText(find.byKey(const Key('passwordField')), 'secret');
    await _tapVisible(tester, find.byKey(const Key('joinButton')));
    await tester.pump(const Duration(seconds: 7));
    client.attemptHandler!();
    await tester.pump(const Duration(seconds: 7));
    expect(client.disconnected, false);
    await tester.pump(const Duration(seconds: 2));
    expect(client.disconnected, true);
    client.packetHandler!({
      'type': 'status',
      'message': 'Connected as PlayerName.',
    });
    await tester.pump();
    expect(find.byKey(const Key('joinButton')), findsOneWidget);
  });

  testWidgets(
    'held PTT requires a fresh press after transfer and cancels in background',
    (tester) async {
      final audio = _FakeAudioBridge();
      final client = _FakeSimpleVoiceClient(
        controlPacket: {
          'type': 'status',
          'message': 'Connected as PlayerName.',
        },
      );
      await tester.pumpWidget(
        SimpleVoiceApp(
          audioBridge: audio,
          notificationBridge: _FakeCallNotificationBridge(),
          clientFactory: (_) => client,
          showOpeningSplash: false,
        ),
      );
      await tester.enterText(
        find.byKey(const Key('serverUrlField')),
        'http://192.168.1.64:24455',
      );
      await tester.enterText(
        find.byKey(const Key('usernameField')),
        'PlayerName',
      );
      await tester.enterText(find.byKey(const Key('passwordField')), 'secret');
      await _tapVisible(tester, find.byKey(const Key('joinButton')));
      await _tapVisible(tester, find.byKey(const Key('openPttButton')));
      final zone = find.byKey(const Key('pttHoldZone'));
      var gesture = await tester.startGesture(tester.getCenter(zone));
      await tester.pump();
      audio.emit(Uint8List(1920));
      await tester.pump();
      expect(client.micPackets.length, 1);
      client.packetHandler!({'type': 'status', 'message': 'Changing server'});
      await tester.pump();
      client.packetHandler!({
        'type': 'status',
        'message': 'Connected as PlayerName.',
      });
      client.packetHandler!({'type': 'capabilities_ack'});
      await tester.pump();
      audio.emit(Uint8List(1920));
      await tester.pump();
      expect(client.micPackets.length, 1);
      await gesture.up();
      gesture = await tester.startGesture(tester.getCenter(zone));
      await tester.pump();
      audio.emit(Uint8List(1920));
      await tester.pump();
      expect(client.micPackets.length, 2);
      tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.inactive);
      await tester.pump();
      tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
      await tester.pump();
      audio.emit(Uint8List(1920));
      await tester.pump();
      expect(client.micPackets.length, 2);
      await gesture.cancel();
      await tester.tap(find.text('Back'));
      await tester.pumpAndSettle();
      await tester.tap(find.byKey(const Key('micModePtt')));
      await tester.pumpAndSettle();
      await tester.ensureVisible(find.byKey(const Key('inlinePtt')));
      final inline = await tester.startGesture(
        tester.getCenter(find.byKey(const Key('inlinePtt'))),
      );
      await tester.pump(kPressTimeout);
      audio.emit(Uint8List(1920));
      await tester.pump();
      expect(client.micPackets.length, 3);
      await inline.cancel();
      audio.emit(Uint8List(1920));
      await tester.pump();
      expect(client.micPackets.length, 3);
    },
  );

  testWidgets('system locale, English fallback, and persisted override', (
    tester,
  ) async {
    FlutterSecureStorage.setMockInitialValues({});
    tester.binding.platformDispatcher.localesTestValue = [
      const Locale('pl', 'PL'),
    ];
    addTearDown(tester.binding.platformDispatcher.clearLocalesTestValue);
    await tester.pumpWidget(
      SimpleVoiceApp(key: const Key('first'), showOpeningSplash: false),
    );
    await tester.pumpAndSettle();
    expect(find.text('Nazwa użytkownika'), findsOneWidget);
    await tester.tap(find.byKey(const Key('languageButton')));
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const Key('locale_es')));
    await tester.pumpAndSettle();
    expect(find.text('Contraseña'), findsOneWidget);
    expect(await CredentialStore().loadLanguage(), 'es');
    await tester.pumpWidget(
      SimpleVoiceApp(key: const Key('second'), showOpeningSplash: false),
    );
    await tester.pumpAndSettle();
    expect(find.text('Contraseña'), findsOneWidget);
    await tester.tap(find.byKey(const Key('languageButton')));
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const Key('locale_system')));
    await tester.pumpAndSettle();
    expect(await CredentialStore().loadLanguage(), isNull);
    expect(find.text('Nazwa użytkownika'), findsOneWidget);
    tester.binding.platformDispatcher.localesTestValue = [
      const Locale('fr', 'FR'),
    ];
    await tester.pumpAndSettle();
    expect(find.text('Username'), findsOneWidget);
  });

  testWidgets(
    'live language changes preserve the call, draft, mute and route',
    (tester) async {
      FlutterSecureStorage.setMockInitialValues({});
      final audio = _FakeAudioBridge();
      final notification = _FakeCallNotificationBridge();
      final client = _FakeSimpleVoiceClient(
        controlPacket: {
          'type': 'status',
          'message': 'Connected as PlayerName.',
        },
      );
      await tester.pumpWidget(
        SimpleVoiceApp(
          audioBridge: audio,
          notificationBridge: notification,
          clientFactory: (_) => client,
          showOpeningSplash: false,
        ),
      );
      await tester.pumpAndSettle();
      await tester.enterText(
        find.byKey(const Key('serverUrlField')),
        'http://192.168.1.64:24455',
      );
      await tester.enterText(
        find.byKey(const Key('usernameField')),
        'PlayerName',
      );
      await tester.enterText(find.byKey(const Key('passwordField')), 'secret');
      await _tapVisible(tester, find.byKey(const Key('joinButton')));
      notification.emit(const CallNotificationAction('mute'));
      notification.emit(const CallNotificationAction('speaker'));
      await tester.pumpAndSettle();
      await tester.tap(find.byKey(const Key('micModePtt')));
      await tester.pumpAndSettle();
      await tester.tap(find.text('Chat'));
      await tester.pumpAndSettle();
      await tester.enterText(
        find.byKey(const Key('chatInput')),
        'original player text',
      );
      for (final locale in ['pl', 'it', 'es']) {
        await tester.tap(find.byKey(const Key('languageButton')));
        await tester.pumpAndSettle();
        await tester.tap(find.byKey(Key('locale_$locale')));
        await tester.pumpAndSettle();
        expect(client.capabilitiesSent, 1);
        expect(notification.starts.length, 1);
        expect(
          tester
              .widget<TextField>(find.byKey(const Key('chatInput')))
              .controller!
              .text,
          'original player text',
        );
        expect(notification.updates.last['muted'], true);
        expect(notification.updates.last['speaker'], true);
      }
      final labels = notification.updates.last['labels'] as Map<String, String>;
      expect(labels['mute'], 'Silenciar');
      expect(labels['hangUp'], 'Colgar');
      expect(labels['title'], contains('Conectado a'));
      notification.emit(const CallNotificationAction('reply', message: 'hola'));
      await tester.pumpAndSettle();
      expect(client.chatMessages, ['hola']);
      expect(notification.updates.last['transientStatus'], 'Mensaje enviado');
      expect(audio.micStarts, 1);
    },
  );

  testWidgets('opening splash appears before join screen', (tester) async {
    await tester.pumpWidget(const SimpleVoiceApp());

    expect(find.text('Svg-App'), findsOneWidget);
    expect(find.byKey(const Key('serverUrlField')), findsNothing);

    await tester.pump(const Duration(milliseconds: 2100));

    expect(find.byKey(const Key('serverUrlField')), findsOneWidget);
  });
}

Uint8List _senderFrame(
  String uuid, {
  bool empty = false,
  int flags = 0,
  double pan = 0,
  double gain = 0,
}) {
  final id = [
    for (var i = 0; i < 32; i += 2)
      int.parse(uuid.replaceAll('-', '').substring(i, i + 2), radix: 16),
  ];
  final payload = empty ? <int>[] : [0xf8, 0xff, 0xfe];
  final bytes = Uint8List(36 + payload.length);
  final data = ByteData.sublistView(bytes);
  data.setUint8(0, 0x53);
  data.setUint8(1, 0x56);
  data.setUint8(2, 2);
  data.setUint8(3, 0x08 | flags);
  data.setInt16(8, (pan * 32767).round(), Endian.little);
  data.setInt16(10, (gain * 32767).round(), Endian.little);
  data.setUint16(12, 48000, Endian.little);
  data.setUint8(14, 1);
  data.setUint8(15, 1);
  data.setUint32(16, payload.length, Endian.little);
  bytes.setAll(20, id);
  bytes.setAll(36, payload);
  return bytes;
}

Uint8List _opusFrame() {
  final bytes = Uint8List(23);
  final data = ByteData.sublistView(bytes);
  data.setUint8(0, 0x53);
  data.setUint8(1, 0x56);
  data.setUint8(2, 2);
  data.setUint16(12, 48000, Endian.little);
  data.setUint8(14, 1);
  data.setUint8(15, 1);
  data.setUint32(16, 3, Endian.little);
  bytes.setAll(20, [0xf8, 0xff, 0xfe]);
  return bytes;
}

// Stream cancellation completes on the real event loop, so a hang-up needs it.
// Speaker timers keep scheduling frames while someone talks, so pumpAndSettle would run until they expire.
Future<void> _deliver(WidgetTester tester) async {
  await tester.runAsync(
    () => Future<void>.delayed(const Duration(milliseconds: 50)),
  );
  await tester.pump();
}

Future<void> _settle(WidgetTester tester) async {
  await tester.runAsync(
    () => Future<void>.delayed(const Duration(milliseconds: 50)),
  );
  await tester.pumpAndSettle();
}

Future<void> _joinForCodecTest(
  WidgetTester tester,
  _FakeAudioBridge audio,
  _FakeSimpleVoiceClient client, {
  _FakeCallNotificationBridge? notification,
  DiscoveryFetcher? pageFetcher,
  String? locale,
}) async {
  FlutterSecureStorage.setMockInitialValues({'preferred_language': ?locale});
  addTearDown(() => FlutterSecureStorage.setMockInitialValues({}));
  await tester.pumpWidget(
    SimpleVoiceApp(
      audioBridge: audio,
      clientFactory: (_) => client,
      pageFetcher: pageFetcher,
      notificationBridge: notification ?? _FakeCallNotificationBridge(),
      showOpeningSplash: false,
    ),
  );
  await tester.enterText(
    find.byKey(const Key('serverUrlField')),
    'http://192.168.1.64:24455',
  );
  await tester.enterText(find.byKey(const Key('usernameField')), 'PlayerName');
  await tester.enterText(
    find.byKey(const Key('passwordField')),
    'test-password',
  );
  if (locale == null) {
    await _tapVisible(tester, find.byKey(const Key('joinButton')));
  } else {
    // Large-text layouts can park the button under the header, so press it directly.
    tester
        .widget<StoneButton>(find.byKey(const Key('joinButton')))
        .onPressed!();
    await tester.pump();
  }
}

class _FakeSimpleVoiceClient extends SimpleVoiceClient {
  _FakeSimpleVoiceClient({this.controlPacket})
    : super(Uri.parse('ws://voice.example.com/ws'));

  Map<String, Object?>? controlPacket;
  Object? connectError;
  void Function(Map<String, Object?>)? packetHandler;
  void Function(Uint8List)? audioHandler;
  void Function(int?, String)? closeHandler;
  void Function()? attemptHandler;
  bool acknowledge = true;
  String? lastServerVersion;
  String? lastServerBuild;
  var connects = 0;
  var capabilitiesSent = 0;
  var disconnected = false;
  final micPackets = <Uint8List>[];
  final chatMessages = <String>[];

  @override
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
    connects++;
    lastServerVersion = serverVersion;
    lastServerBuild = serverBuild;
    if (connectError != null) throw connectError!;
    packetHandler = onControlPacket;
    audioHandler = onAudioFrame;
    closeHandler = onClosed;
    attemptHandler = onJoinAttempt;
    onJoinAttempt?.call();
    final packet = controlPacket;
    if (packet != null) {
      onControlPacket(packet);
    }
  }

  @override
  void sendCapabilities() {
    capabilitiesSent++;
    if (acknowledge) packetHandler?.call({'type': 'capabilities_ack'});
  }

  @override
  void sendMicPacket(Uint8List packet) {
    micPackets.add(packet);
  }

  @override
  void sendChat(String message) {
    chatMessages.add(message);
  }

  @override
  Future<void> disconnect() async {
    disconnected = true;
  }
}

class _FakeCallNotificationBridge implements CallNotificationBridge {
  final _controller = StreamController<CallNotificationAction>.broadcast(
    sync: true,
  );
  final starts = <Map<String, Object?>>[];
  final updates = <Map<String, Object?>>[];
  var stops = 0;
  var permissionRequests = 0;

  void emit(CallNotificationAction action) => _controller.add(action);

  @override
  Stream<CallNotificationAction> get actions => _controller.stream;

  @override
  Future<bool> requestPermission() async {
    permissionRequests++;
    return true;
  }

  @override
  Future<void> start({
    required String server,
    required String status,
    required bool muted,
    required bool speaker,
    String transientStatus = '',
    Map<String, String> labels = const {},
  }) async {
    starts.add(
      _payload(
        server: server,
        status: status,
        muted: muted,
        speaker: speaker,
        transientStatus: transientStatus,
        labels: labels,
      ),
    );
  }

  @override
  Future<void> update({
    required String server,
    required String status,
    required bool muted,
    required bool speaker,
    String transientStatus = '',
    Map<String, String> labels = const {},
  }) async {
    updates.add(
      _payload(
        server: server,
        status: status,
        muted: muted,
        speaker: speaker,
        transientStatus: transientStatus,
        labels: labels,
      ),
    );
  }

  @override
  Future<void> stop() async {
    stops++;
  }

  Map<String, Object?> _payload({
    required String server,
    required String status,
    required bool muted,
    required bool speaker,
    required String transientStatus,
    required Map<String, String> labels,
  }) {
    return {
      'server': server,
      'status': status,
      'muted': muted,
      'speaker': speaker,
      'transientStatus': transientStatus,
      'labels': labels,
    };
  }
}

Future<void> _tapVisible(WidgetTester tester, Finder finder) async {
  await tester.ensureVisible(finder);
  await tester.pump();
  await tester.tap(finder);
  await tester.pumpAndSettle();
}

Future<void> _pumpUntilFound(WidgetTester tester, Finder finder) async {
  for (var i = 0; i < 10; i++) {
    await tester.pump(const Duration(milliseconds: 10));
    if (finder.evaluate().isNotEmpty) return;
  }
}

Future<void> _pumpUntil(WidgetTester tester, bool Function() condition) async {
  for (var i = 0; i < 50; i++) {
    await tester.pump(const Duration(milliseconds: 10));
    if (condition()) return;
  }
}

class _FakeAudioBridge implements AudioBridge {
  AudioCodecSupport codecSupport = const AudioCodecSupport(
    encoder: true,
    decoder: true,
  );
  Future<Uint8List?> Function()? encodeResult;
  bool silentDecoder = false;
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
  }) async => silentDecoder ? Uint8List(0) : Uint8List.fromList([0x10, 0x27]);
  @override
  Future<void> resetCodecs() async {}

  _FakeAudioBridge({this.permissionGranted = true, String audioDebugInfo = ''})
    : _state = AudioBridgeState(audioDebugInfo: audioDebugInfo);

  final bool permissionGranted;
  final _controller = StreamController<Uint8List>.broadcast();
  AudioBridgeState _state;
  var playedPackets = 0;
  var micStarts = 0;
  var playbackStarts = 0;
  final speakerphoneCalls = <bool>[];

  void emit(Uint8List packet) => _controller.add(packet);

  @override
  Stream<Uint8List> get micPackets => _controller.stream;

  @override
  AudioBridgeState get state => _state;

  @override
  Future<void> playPcm16(Uint8List bytes, {required int channels}) async {
    playedPackets++;
  }

  @override
  Future<String> refreshAudioRoute() async => _state.audioRoute;

  var debugInfoReads = 0;

  @override
  Future<String> refreshAudioDebugInfo() async {
    debugInfoReads++;
    return _state.audioDebugInfo;
  }

  @override
  Future<bool> requestMicPermission() async {
    _state = _state.copyWith(
      micPermissionGranted: permissionGranted,
      lastError: permissionGranted ? '' : 'Microphone permission denied.',
    );
    return permissionGranted;
  }

  @override
  Future<void> resetAudio() async {
    _state = const AudioBridgeState();
    if (!_controller.isClosed) unawaited(_controller.close());
  }

  @override
  Future<bool> setSpeakerphone(bool enabled) async {
    speakerphoneCalls.add(enabled);
    _state = _state.copyWith(
      speakerphoneEnabled: enabled,
      audioRoute: enabled ? 'speaker' : 'normal',
    );
    return true;
  }

  @override
  Future<bool> startMic() async {
    micStarts++;
    _state = _state.copyWith(micRunning: permissionGranted);
    return permissionGranted;
  }

  @override
  Future<bool> startPlayback() async {
    playbackStarts++;
    _state = _state.copyWith(playbackRunning: true);
    return true;
  }

  @override
  Future<void> stopMic() async {
    _state = _state.copyWith(micRunning: false);
  }

  @override
  Future<void> stopPlayback() async {
    _state = _state.copyWith(playbackRunning: false);
  }
}
