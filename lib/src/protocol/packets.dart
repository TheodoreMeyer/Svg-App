const String svgAppClientType = 'Svg-App';
const String targetServerVersion = '0.2.0';
const String defaultServerBuild = 'svg-app';
const String websocketSubprotocol = 'svg';

final _projectVersion = RegExp(r'''PROJECT_VERSION\s*=\s*["']([^"']+)["']''');
final _buildId = RegExp(r'''BUILD_ID\s*=\s*["']([^"']+)["']''');

String? parseProjectVersion(String html) =>
    _projectVersion.firstMatch(html)?.group(1)?.trim();

String? parseBuildId(String html) =>
    _buildId.firstMatch(html)?.group(1)?.trim();

enum VersionGate { connect, older, newer }

// The server drops everything from the first '#' or '-' before comparing releases.
List<int>? _majorMinor(String version) {
  final parts = version.split(RegExp('[#-]')).first.split('.');
  if (parts.length < 2) return null;
  final major = int.tryParse(parts[0]);
  final minor = int.tryParse(parts[1]);
  return major == null || minor == null ? null : [major, minor];
}

VersionGate versionGate(String? discovered) {
  final found = discovered == null ? null : _majorMinor(discovered);
  final built = _majorMinor(targetServerVersion)!;
  if (found == null) return VersionGate.connect;
  final order = found[0] != built[0]
      ? found[0].compareTo(built[0])
      : found[1].compareTo(built[1]);
  return order < 0
      ? VersionGate.older
      : order > 0
      ? VersionGate.newer
      : VersionGate.connect;
}

Map<String, Object?> authBody({
  required String username,
  required String password,
  required String serverVersion,
  required String serverBuild,
}) {
  return {
    'username': username.trim(),
    'password': password,
    'clientType': {
      'type': svgAppClientType,
      'serverVersion': serverVersion,
      'serverBuild': serverBuild,
    },
  };
}

Map<String, Object?> capabilitiesPacket({
  required String serverVersion,
  required String serverBuild,
}) {
  return {
    'type': 'capabilities',
    'serverVersion': serverVersion,
    'serverBuild': serverBuild,
    'audio': {
      'opusMic': true,
      'supportsOpusDecoder': true,
      'supportsSenderUuid': true,
      'secureContext': true,
    },
  };
}

String controlPacketType(Map<String, Object?> packet) {
  return packet['type']?.toString().trim().toLowerCase() ?? 'info';
}

String controlPacketMessage(Map<String, Object?> packet) {
  return packet['message']?.toString() ?? packet.toString();
}

bool isFatalServerError(Map<String, Object?> packet) => packet['fatal'] == true;

bool isWaitingStatusPacket(Map<String, Object?> packet) =>
    packet['waitingForMinecraft'] == true;

int? waitSeconds(Map<String, Object?> packet) {
  final seconds = packet['joinTimeoutSeconds'];
  return seconds is int && seconds > 0 ? seconds : null;
}

bool isConnectedStatusPacket(Map<String, Object?> packet) {
  return controlPacketType(packet) == 'status' &&
      controlPacketMessage(packet).toLowerCase().contains('connected as');
}

bool isTransferStatusPacket(Map<String, Object?> packet) {
  return controlPacketType(packet) == 'status' &&
      controlPacketMessage(packet).trim() == 'Changing server';
}

String? skinId(Object? value) =>
    value is String && RegExp(r'^[0-9a-f]{16,128}$').hasMatch(value)
    ? value
    : null;

class VoicePlayer {
  const VoicePlayer(this.name, this.skin);

  final String name;
  final String? skin;
}

Map<String, VoicePlayer> voicePlayersFromPacket(Map<String, Object?> packet) {
  final players = packet['players'];
  if (players is! List) return const {};
  return {
    for (final player in players)
      if (player is Map && player['uuid'] is String && player['name'] is String)
        (player['uuid'] as String).toLowerCase(): VoicePlayer(
          player['name'] as String,
          skinId(player['skin']),
        ),
  };
}

class GroupMember {
  const GroupMember(this.uuid, this.name, {this.self = false, this.skin});

  final String uuid;
  final String name;
  final bool self;
  final String? skin;
}

class CurrentGroup {
  const CurrentGroup(this.name, this.members, {this.hasPassword = false});

  final String name;
  final bool hasPassword;
  final List<GroupMember> members;
}

CurrentGroup? currentGroupFromPacket(Map<String, Object?> packet) {
  final name = packet['current'];
  if (name is! String || name.isEmpty) return null;
  final members = packet['members'];
  return CurrentGroup(name, [
    if (members is List)
      for (final member in members)
        if (member is Map &&
            member['uuid'] is String &&
            member['name'] is String)
          GroupMember(
            (member['uuid'] as String).toLowerCase(),
            member['name'] as String,
            self: member['self'] == true,
            skin: skinId(member['skin']),
          ),
  ], hasPassword: packet['currentHasPassword'] == true);
}

Map<String, Object?> chatPacket(String message) {
  final normalized = normalizeChatMessage(message);
  if (normalized == null) {
    throw const FormatException('Chat message cannot be empty.');
  }
  return {'type': 'chat', 'message': normalized};
}

String? normalizeChatMessage(String message) {
  final trimmed = message.trim();
  return trimmed.isEmpty ? null : trimmed;
}
