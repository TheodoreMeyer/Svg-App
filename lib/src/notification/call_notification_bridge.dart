import 'dart:async';

import 'package:flutter/services.dart';

class CallNotificationAction {
  const CallNotificationAction(this.type, {this.message = ''});

  final String type;
  final String message;
}

abstract interface class CallNotificationBridge {
  Stream<CallNotificationAction> get actions;

  Future<bool> requestPermission();

  Future<void> start({
    required String server,
    required String status,
    required bool muted,
    required bool speaker,
    String transientStatus = '',
    Map<String, String> labels = const {},
  });

  Future<void> update({
    required String server,
    required String status,
    required bool muted,
    required bool speaker,
    String transientStatus = '',
    Map<String, String> labels = const {},
  });

  Future<void> stop();
}

class NativeCallNotificationBridge implements CallNotificationBridge {
  NativeCallNotificationBridge({
    MethodChannel? methodChannel,
    EventChannel? eventChannel,
  }) : _methodChannel =
           methodChannel ??
           const MethodChannel('simple_voice_app/notification'),
       _eventChannel =
           eventChannel ??
           const EventChannel('simple_voice_app/notification_actions');

  final MethodChannel _methodChannel;
  final EventChannel _eventChannel;
  Stream<CallNotificationAction>? _actions;

  @override
  Stream<CallNotificationAction> get actions {
    return _actions ??= _eventChannel.receiveBroadcastStream().map((event) {
      if (event is Map) {
        final data = Map<Object?, Object?>.from(event);
        return CallNotificationAction(
          data['type']?.toString() ?? '',
          message: data['message']?.toString() ?? '',
        );
      }
      return CallNotificationAction(event?.toString() ?? '');
    });
  }

  @override
  Future<bool> requestPermission() async =>
      await _invoke('requestPermission') == true;

  @override
  Future<void> start({
    required String server,
    required String status,
    required bool muted,
    required bool speaker,
    String transientStatus = '',
    Map<String, String> labels = const {},
  }) => _invoke(
    'start',
    _payload(
      server: server,
      status: status,
      muted: muted,
      speaker: speaker,
      transientStatus: transientStatus,
      labels: labels,
    ),
  );

  @override
  Future<void> update({
    required String server,
    required String status,
    required bool muted,
    required bool speaker,
    String transientStatus = '',
    Map<String, String> labels = const {},
  }) => _invoke(
    'update',
    _payload(
      server: server,
      status: status,
      muted: muted,
      speaker: speaker,
      transientStatus: transientStatus,
      labels: labels,
    ),
  );

  @override
  Future<void> stop() => _invoke('stop');

  Future<Object?> _invoke(String method, [Object? arguments]) async {
    try {
      return await _methodChannel.invokeMethod<Object?>(method, arguments);
    } on MissingPluginException {
      return null;
    }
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
