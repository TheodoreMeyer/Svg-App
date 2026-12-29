import 'dart:async';
import 'dart:io' show HttpException;
import 'dart:math' as math;
import 'dart:typed_data';

import 'package:flutter/material.dart';
import 'package:flutter/foundation.dart'
    show LicenseRegistry, LicenseEntryWithLineBreaks;
import 'package:flutter/services.dart'
    show rootBundle, SystemUiOverlayStyle, PlatformException;

import 'l10n/generated/app_localizations.dart';

import 'src/audio/audio_bridge.dart';
import 'src/audio/audio_gate.dart';
import 'src/audio/incoming_audio_handler.dart';
import 'src/diagnostics.dart';
import 'src/notification/call_notification_bridge.dart';
import 'src/protocol/connection_policy.dart';
import 'src/protocol/connection_target.dart';
import 'src/protocol/packets.dart';
import 'src/protocol/simple_voice_client.dart';
import 'src/settings/credential_store.dart';
import 'src/ui/minecraft_widgets.dart';
import 'src/ui/voice_widgets.dart';

void main() {
  LicenseRegistry.addLicense(() async* {
    yield LicenseEntryWithLineBreaks([
      'Press Start 2P',
    ], await rootBundle.loadString('assets/fonts/OFL.txt'));
    yield LicenseEntryWithLineBreaks([
      'SimpleVoice-Geyser assets and wording',
    ], await rootBundle.loadString('assets/SimpleVoice-Geyser-LICENSE.txt'));
  });
  runApp(const SimpleVoiceApp());
}

typedef SimpleVoiceClientFactory = SimpleVoiceClient Function(Uri uri);

const _joinConfirmationTimeout = Duration(seconds: 8);
const _joinConfirmationTimeoutMessage =
    'Connected to the server, but the app did not receive the login '
    'confirmation. Please try again.';
const _micDiagnosticsBatchSize = 25;
const _silentCodecFrames = 50;
const _speakerHold = Duration(milliseconds: 600);
const _maxSpeakersShown = 6;
const _voiceThreshold = 0.03;

enum _JoinField { server, username, password }

class _Speaker {
  _Speaker(this.at);

  int at;
  double level = 0;
  double? pan;
  double? gain;
}

class SimpleVoiceApp extends StatefulWidget {
  const SimpleVoiceApp({
    super.key,
    this.initiallyConnected = false,
    this.audioBridge,
    this.notificationBridge,
    this.clientFactory,
    this.internetProbe = internetReachable,
    this.pageFetcher,
    this.showOpeningSplash = true,
    this.credentialStore,
  });

  final bool initiallyConnected;
  final AudioBridge? audioBridge;
  final CallNotificationBridge? notificationBridge;
  final SimpleVoiceClientFactory? clientFactory;
  final Future<bool> Function() internetProbe;
  final DiscoveryFetcher? pageFetcher;
  final bool showOpeningSplash;
  final CredentialStore? credentialStore;

  @override
  State<SimpleVoiceApp> createState() => _SimpleVoiceAppState();
}

class _SimpleVoiceAppState extends State<SimpleVoiceApp> {
  late final _store = widget.credentialStore ?? CredentialStore();
  String? _language;
  bool _languageSelected = false;

  @override
  void initState() {
    super.initState();
    _loadLanguage();
  }

  Future<void> _loadLanguage() async {
    try {
      final language = await _store.loadLanguage();
      if (!mounted || _languageSelected) return;
      if (AppLocalizations.supportedLocales.any(
        (locale) => locale.languageCode == language,
      )) {
        setState(() => _language = language);
      }
    } catch (_) {}
  }

  Future<void> _changeLanguage(String? language) async {
    _languageSelected = true;
    setState(() => _language = language);
    try {
      await _store.saveLanguage(language);
    } catch (_) {}
  }

  @override
  Widget build(BuildContext context) {
    return MaterialApp(
      title: 'Svg-App',
      debugShowCheckedModeBanner: false,
      builder: (context, child) => AnnotatedRegion<SystemUiOverlayStyle>(
        value: SystemUiOverlayStyle.light.copyWith(
          statusBarColor: Colors.transparent,
          systemNavigationBarColor: Colors.transparent,
        ),
        child: child!,
      ),
      locale: _language == null ? null : Locale(_language!),
      localizationsDelegates: AppLocalizations.localizationsDelegates,
      supportedLocales: AppLocalizations.supportedLocales,
      localeResolutionCallback: (locale, supported) => supported.firstWhere(
        (candidate) => candidate.languageCode == locale?.languageCode,
        orElse: () => const Locale('en'),
      ),
      theme: minecraftTheme(),
      home: _OpeningGate(
        showOpeningSplash:
            widget.showOpeningSplash && !widget.initiallyConnected,
        child: _HomeScreen(
          initiallyConnected: widget.initiallyConnected,
          audioBridge: widget.audioBridge,
          notificationBridge: widget.notificationBridge,
          clientFactory: widget.clientFactory,
          internetProbe: widget.internetProbe,
          pageFetcher: widget.pageFetcher,
          store: _store,
          language: _language,
          onLanguageChanged: _changeLanguage,
        ),
      ),
    );
  }
}

class _OpeningGate extends StatefulWidget {
  const _OpeningGate({required this.showOpeningSplash, required this.child});

  final bool showOpeningSplash;
  final Widget child;

  @override
  State<_OpeningGate> createState() => _OpeningGateState();
}

class _OpeningGateState extends State<_OpeningGate> {
  late bool _showSplash = widget.showOpeningSplash;

  @override
  Widget build(BuildContext context) {
    if (!_showSplash) return widget.child;
    return _OpeningSplash(
      onFinished: () {
        if (!mounted) return;
        setState(() => _showSplash = false);
      },
    );
  }
}

class _OpeningSplash extends StatefulWidget {
  const _OpeningSplash({required this.onFinished});

  final VoidCallback onFinished;

  @override
  State<_OpeningSplash> createState() => _OpeningSplashState();
}

class _OpeningSplashState extends State<_OpeningSplash>
    with SingleTickerProviderStateMixin {
  late final AnimationController _controller;
  late final Animation<double> _iconOpacity;
  late final Animation<Offset> _iconOffset;
  Timer? _startTimer;
  Timer? _finishTimer;

  @override
  void initState() {
    super.initState();
    _controller = AnimationController(
      vsync: this,
      duration: const Duration(milliseconds: 1200),
    );
    _iconOpacity = CurvedAnimation(
      parent: _controller,
      curve: const Interval(0, 0.35, curve: Curves.easeOut),
    );
    _iconOffset = Tween<Offset>(
      begin: const Offset(0, 0.55),
      end: Offset.zero,
    ).animate(CurvedAnimation(parent: _controller, curve: Curves.easeOutCubic));
    _startTimer = Timer(
      const Duration(milliseconds: 200),
      () => _controller.forward(),
    );
    _finishTimer = Timer(const Duration(milliseconds: 2000), widget.onFinished);
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    if (MediaQuery.disableAnimationsOf(context)) {
      _startTimer?.cancel();
      _controller.value = 1;
    }
  }

  @override
  void dispose() {
    _startTimer?.cancel();
    _finishTimer?.cancel();
    _controller.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      backgroundColor: const Color(0xFF30251C),
      body: SafeArea(
        child: Stack(
          children: [
            Align(
              alignment: const Alignment(0, -0.52),
              child: Text(
                'Svg-App',
                textAlign: TextAlign.center,
                style: Theme.of(context).textTheme.headlineSmall?.copyWith(
                  color: Colors.white,
                  fontWeight: FontWeight.w700,
                ),
              ),
            ),
            Align(
              alignment: const Alignment(0, 0.1),
              child: FadeTransition(
                opacity: _iconOpacity,
                child: SlideTransition(
                  position: _iconOffset,
                  child: Image.asset(
                    'assets/images/icon.png',
                    width: 104,
                    height: 104,
                  ),
                ),
              ),
            ),
          ],
        ),
      ),
    );
  }
}

class _HomeScreen extends StatefulWidget {
  const _HomeScreen({
    required this.initiallyConnected,
    this.audioBridge,
    this.notificationBridge,
    this.clientFactory,
    required this.internetProbe,
    this.pageFetcher,
    required this.store,
    required this.language,
    required this.onLanguageChanged,
  });

  final bool initiallyConnected;
  final AudioBridge? audioBridge;
  final CallNotificationBridge? notificationBridge;
  final SimpleVoiceClientFactory? clientFactory;
  final Future<bool> Function() internetProbe;
  final DiscoveryFetcher? pageFetcher;
  final CredentialStore store;
  final String? language;
  final ValueChanged<String?> onLanguageChanged;

  @override
  State<_HomeScreen> createState() => _HomeScreenState();
}

class _HomeScreenState extends State<_HomeScreen> {
  late bool _connected = widget.initiallyConnected;
  bool _muted = false;
  bool _openMic = true;
  bool _pttActive = false;
  bool _transferring = false;
  bool _pttOverlayOpen = false;
  int _connectionGeneration = 0;
  int _micGeneration = 0;
  int _audioGeneration = 0;
  bool _micReady = false;
  bool _encodingMic = false;
  int _pendingAudioFrames = 0;
  Future<void> _audioQueue = Future.value();
  final _audioClock = Stopwatch()..start();
  Timer? _negotiationTimer;
  Timer? _reconnectTimer;
  Timer? _diagnosticsRefresh;
  Timer? _waitTimer;
  Timer? _speakerTimer;
  bool _waiting = false;
  int? _waitTotal;
  int _waitRemaining = 0;
  String? _joinNotice;
  Map<String, VoicePlayer> _voicePlayers = {};
  String? _selfSkin;
  final Map<String, _Speaker> _speaking = {};
  final _talkTick = ValueNotifier<int>(0);
  CurrentGroup? _group;
  String? _selfUuid;
  int? _selfAt;
  double _selfLevel = 0;
  int _reconnectAttempts = 0;
  bool _reconnecting = false;
  bool _fatalSeen = false;
  int _emptyEncodes = 0;
  final _pttAvailable = ValueNotifier<bool>(true);
  bool _notificationOpenMicOverride = false;
  bool _localAudioTest = false;
  bool _localAudioActive = false;
  bool _rememberPassword = false;
  bool _passwordVisible = false;
  bool _busy = false;
  bool _showMinecraftPortWarning = false;
  final _fieldErrors = <_JoinField>{};
  final _fieldShakes = {for (final field in _JoinField.values) field: 0};
  int _tab = 0;
  int _minecraftPortWarningShake = 0;
  int _micPacketsSentTotal = 0;
  int _micPacketsSinceDiagnosticsUpdate = 0;
  Timer? _joinConfirmationTimer;
  Timer? _notificationTransientTimer;
  SimpleVoiceClient? _client;
  StreamSubscription<Uint8List>? _micSubscription;
  StreamSubscription<CallNotificationAction>? _notificationSubscription;
  late final AudioBridge _audio = widget.audioBridge ?? NativeAudioBridge();
  late final IncomingAudioHandler _incomingAudio = IncomingAudioHandler(
    _audio,
    onSpeaker: _updateSpeaker,
  );
  late final CallNotificationBridge _notification =
      widget.notificationBridge ?? NativeCallNotificationBridge();
  final _serverController = TextEditingController();
  final _usernameController = TextEditingController();
  final _passwordController = TextEditingController();
  final _chatController = TextEditingController();
  final _serverFocusNode = FocusNode();
  final _usernameFocusNode = FocusNode();
  final _passwordFocusNode = FocusNode();
  CredentialStore get _store => widget.store;
  AppLocalizations get _l => AppLocalizations.of(context);
  Locale? _lastLocale;
  final List<String> _timeline = [];
  late DiagnosticsSnapshot _diagnostics;

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    final locale = Localizations.localeOf(context);
    if (_lastLocale != locale) {
      _lastLocale = locale;
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (mounted && _connected) unawaited(_updateCallNotification());
      });
    }
  }

  void _showLanguages() {
    showModalBottomSheet<void>(
      context: context,
      showDragHandle: true,
      builder: (context) => SafeArea(
        child: SingleChildScrollView(
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              Text(_l.language, style: Theme.of(context).textTheme.titleLarge),
              for (final entry in <String, String>{
                'system': _l.systemLanguage,
                'en': 'English',
                'pl': 'Polski',
                'it': 'Italiano',
                'es': 'Español',
              }.entries)
                ListTile(
                  key: Key('locale_${entry.key}'),
                  title: Text(entry.value),
                  selected: (widget.language ?? 'system') == entry.key,
                  trailing: (widget.language ?? 'system') == entry.key
                      ? const Icon(Icons.check)
                      : null,
                  onTap: () {
                    widget.onLanguageChanged(
                      entry.key == 'system' ? null : entry.key,
                    );
                    Navigator.of(context).pop();
                  },
                ),
            ],
          ),
        ),
      ),
    );
  }

  Widget _languageButton() => IconButton(
    key: const Key('languageButton'),
    tooltip: _l.language,
    onPressed: _showLanguages,
    icon: const Icon(Icons.language),
  );

  @override
  void initState() {
    super.initState();
    _diagnostics = DiagnosticsSnapshot(
      state: widget.initiallyConnected
          ? AppConnectionState.connected
          : AppConnectionState.idle,
    );
    _notificationSubscription = _notification.actions.listen(
      _handleNotificationAction,
      onError: (_) {},
    );
    _serverFocusNode.addListener(() => _validateFieldOnBlur(_JoinField.server));
    _usernameFocusNode.addListener(
      () => _validateFieldOnBlur(_JoinField.username),
    );
    _passwordFocusNode.addListener(
      () => _validateFieldOnBlur(_JoinField.password),
    );
    _loadSavedCredentials();
  }

  @override
  void dispose() {
    ++_connectionGeneration;
    ++_audioGeneration;
    ++_micGeneration;
    _negotiationTimer?.cancel();
    _reconnectTimer?.cancel();
    _diagnosticsRefresh?.cancel();
    _waitTimer?.cancel();
    _speakerTimer?.cancel();
    _pttAvailable.dispose();
    _talkTick.dispose();
    _joinConfirmationTimer?.cancel();
    _notificationTransientTimer?.cancel();
    _serverController.dispose();
    _usernameController.dispose();
    _passwordController.dispose();
    _chatController.dispose();
    _serverFocusNode.dispose();
    _usernameFocusNode.dispose();
    _passwordFocusNode.dispose();
    unawaited(_micSubscription?.cancel());
    unawaited(_notificationSubscription?.cancel());
    unawaited(_notification.stop());
    unawaited(_audio.resetAudio());
    unawaited(_client?.disconnect());
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    return _connected ? _joinedShell() : _joinScreen();
  }

  Future<void> _loadSavedCredentials() async {
    try {
      final saved = await _store.load();
      if (!mounted) return;
      setState(() {
        _serverController.text = saved.serverUrl;
        _usernameController.text = saved.username;
        _passwordController.text = saved.password;
        _rememberPassword = saved.password.isNotEmpty;
        _showMinecraftPortWarning = hasMinecraftServerPort(saved.serverUrl);
      });
    } catch (_) {}
  }

  void _updateServerPortWarning(String value) {
    _clearRequiredFieldError(_JoinField.server);
    final shouldShow = hasMinecraftServerPort(value);
    if (shouldShow == _showMinecraftPortWarning) return;
    setState(() {
      _showMinecraftPortWarning = shouldShow;
      if (shouldShow) _minecraftPortWarningShake++;
    });
  }

  void _validateFieldOnBlur(_JoinField field) {
    if (_focusNodeFor(field).hasFocus) return;
    if (!_fieldIsEmpty(field)) return;
    setState(() => _markRequiredFieldError(field));
  }

  void _clearRequiredFieldError(_JoinField field) {
    if (_joinNotice != null) setState(() => _joinNotice = null);
    if (!_fieldErrors.contains(field) || _fieldIsEmpty(field)) return;
    setState(() => _fieldErrors.remove(field));
  }

  bool _validateRequiredJoinFields() {
    final missing = <_JoinField>[
      if (_fieldIsEmpty(_JoinField.server)) _JoinField.server,
      if (_fieldIsEmpty(_JoinField.username)) _JoinField.username,
      if (_fieldIsEmpty(_JoinField.password)) _JoinField.password,
    ];
    if (missing.isEmpty) return true;

    setState(() => missing.forEach(_markRequiredFieldError));
    _focusNodeFor(missing.first).requestFocus();
    return false;
  }

  bool _fieldIsEmpty(_JoinField field) {
    return switch (field) {
      _JoinField.server => _serverController.text.trim().isEmpty,
      _JoinField.username => _usernameController.text.trim().isEmpty,
      _JoinField.password => _passwordController.text.isEmpty,
    };
  }

  FocusNode _focusNodeFor(_JoinField field) {
    return switch (field) {
      _JoinField.server => _serverFocusNode,
      _JoinField.username => _usernameFocusNode,
      _JoinField.password => _passwordFocusNode,
    };
  }

  void _markRequiredFieldError(_JoinField field) {
    _fieldErrors.add(field);
    _fieldShakes[field] = _fieldShakes[field]! + 1;
  }

  Widget _shakingField({
    required String shakeKey,
    required int shake,
    required Widget child,
  }) {
    if (MediaQuery.disableAnimationsOf(context)) return child;
    return TweenAnimationBuilder<double>(
      key: ValueKey('$shakeKey:$shake'),
      tween: Tween(begin: 1, end: 0),
      duration: const Duration(milliseconds: 180),
      builder: (context, value, child) {
        final offset = math.sin(value * math.pi * 4) * 4;
        return Transform.translate(offset: Offset(offset, 0), child: child);
      },
      child: child,
    );
  }

  Widget _joinScreen() {
    return Scaffold(
      body: DirtBackground(
        child: SafeArea(
          child: SingleChildScrollView(
            padding: const EdgeInsets.all(16),
            child: Center(
              child: ConstrainedBox(
                constraints: const BoxConstraints(maxWidth: 480),
                child: BeveledPanel(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.stretch,
                    children: [
                      Row(
                        children: [
                          Image.asset(
                            'assets/images/icon.png',
                            width: 40,
                            height: 40,
                          ),
                          const SizedBox(width: 12),
                          const Expanded(
                            child: Text(
                              'Svg-App',
                              style: TextStyle(
                                fontFamily: 'PressStart2P',
                                fontSize: 16,
                                height: 1.5,
                              ),
                            ),
                          ),
                          _languageButton(),
                        ],
                      ),
                      const Text(
                        'SimpleVoice-Geyser',
                        style: TextStyle(
                          fontSize: 12,
                          color: Color(0xFF454545),
                        ),
                      ),
                      const SizedBox(height: 16),
                      Text(
                        _l.joinTitle,
                        style: pixelHeading,
                        textAlign: TextAlign.center,
                      ),
                      const SizedBox(height: 20),
                      _shakingField(
                        shakeKey: 'serverField',
                        shake: _fieldShakes[_JoinField.server]!,
                        child: TextField(
                          style: const TextStyle(color: Colors.white),
                          enabled: !_busy,
                          key: Key('serverUrlField'),
                          controller: _serverController,
                          focusNode: _serverFocusNode,
                          onChanged: _updateServerPortWarning,
                          decoration: InputDecoration(
                            labelText: _l.server,
                            hintText: 'voice.example.com',
                            errorText: _fieldErrors.contains(_JoinField.server)
                                ? _l.serverRequired
                                : null,
                          ),
                          keyboardType: TextInputType.url,
                        ),
                      ),
                      if (_showMinecraftPortWarning) ...[
                        const SizedBox(height: 6),
                        _shakingField(
                          shakeKey: 'minecraftPortWarningShake',
                          shake: _minecraftPortWarningShake,
                          child: Text(
                            _l.portWarning,
                            key: Key('minecraftPortWarning'),
                            style: const TextStyle(
                              color: Color(0xFFB3261E),
                              fontSize: 13,
                              height: 1.25,
                            ),
                          ),
                        ),
                      ],
                      const SizedBox(height: 12),
                      _shakingField(
                        shakeKey: 'usernameField',
                        shake: _fieldShakes[_JoinField.username]!,
                        child: TextField(
                          style: const TextStyle(color: Colors.white),
                          enabled: !_busy,
                          key: Key('usernameField'),
                          controller: _usernameController,
                          focusNode: _usernameFocusNode,
                          onChanged: (_) =>
                              _clearRequiredFieldError(_JoinField.username),
                          decoration: InputDecoration(
                            labelText: _l.username,
                            errorText:
                                _fieldErrors.contains(_JoinField.username)
                                ? _l.usernameRequired
                                : null,
                          ),
                        ),
                      ),
                      const SizedBox(height: 12),
                      _shakingField(
                        shakeKey: 'passwordField',
                        shake: _fieldShakes[_JoinField.password]!,
                        child: TextField(
                          style: const TextStyle(color: Colors.white),
                          enabled: !_busy,
                          key: Key('passwordField'),
                          controller: _passwordController,
                          focusNode: _passwordFocusNode,
                          onChanged: (_) =>
                              _clearRequiredFieldError(_JoinField.password),
                          decoration: InputDecoration(
                            labelText: _l.password,
                            errorText:
                                _fieldErrors.contains(_JoinField.password)
                                ? _l.passwordRequired
                                : null,
                            suffixIcon: IconButton(
                              key: const Key('passwordVisibilityButton'),
                              tooltip: _passwordVisible
                                  ? _l.hidePassword
                                  : _l.showPassword,
                              onPressed: () {
                                setState(
                                  () => _passwordVisible = !_passwordVisible,
                                );
                              },
                              icon: Icon(
                                _passwordVisible
                                    ? Icons.visibility
                                    : Icons.visibility_off,
                              ),
                            ),
                          ),
                          obscureText: !_passwordVisible,
                        ),
                      ),
                      const SizedBox(height: 8),
                      CheckboxListTile(
                        value: _rememberPassword,
                        onChanged: (value) {
                          setState(() => _rememberPassword = value ?? false);
                        },
                        contentPadding: EdgeInsets.zero,
                        controlAffinity: ListTileControlAffinity.leading,
                        title: Text(_l.rememberPassword),
                      ),

                      StoneButton(
                        key: const Key('joinButton'),
                        label: _busy ? _l.connecting : _l.join,
                        primary: true,
                        onPressed: _busy ? null : _connect,
                      ),
                      if (_waiting) _waitLine(),
                      if (_busy &&
                          _diagnostics.state == AppConnectionState.connecting)
                        TextButton(
                          onPressed: _disconnect,
                          child: Text(_l.cancel),
                        ),
                      if (_joinNotice != null) _joinNoticeView(),
                      const SizedBox(height: 12),
                      Row(
                        children: [
                          Expanded(
                            child: StoneButton(
                              key: const Key('testAudioButton'),
                              label: _localAudioTest
                                  ? _l.stopAudioTest
                                  : _l.testAudio,
                              icon: _localAudioTest
                                  ? Icons.stop
                                  : Icons.hearing,
                              onPressed: _busy ? null : _toggleLocalAudioTest,
                            ),
                          ),
                          const SizedBox(width: 12),
                          SizedBox(
                            width: 80,
                            child: _speakerToggleButton(
                              key: const Key('joinSpeakerToggleButton'),
                            ),
                          ),
                        ],
                      ),
                      if (_localAudioTest) ...[
                        const SizedBox(height: 12),
                        _StatusLine(text: _localAudioStatusText()),
                      ],
                    ],
                  ),
                ),
              ),
            ),
          ),
        ),
      ),
    );
  }

  Widget _joinedShell() {
    final media = MediaQuery.of(context);
    final inlineDock =
        media.textScaler.scale(16) >= 24 || media.size.height < 560;
    return Scaffold(
      bottomNavigationBar: inlineDock || media.viewInsets.bottom > 0
          ? null
          : _dockBar(),
      appBar: AppBar(
        title: const Text('Svg-App', style: pixelHeading),
        actions: [
          _languageButton(),
          IconButton(
            key: const Key('diagnosticsButton'),
            tooltip: _l.diagnostics,
            onPressed: () => unawaited(_showDiagnostics()),
            icon: const Icon(Icons.article_outlined),
          ),
          IconButton(
            tooltip: _l.leave,
            onPressed: _disconnect,
            icon: const Icon(Icons.logout),
          ),
        ],
      ),
      body: DirtBackground(
        child: SafeArea(
          child: SingleChildScrollView(
            padding: const EdgeInsets.all(12),
            child: Center(
              child: ConstrainedBox(
                constraints: const BoxConstraints(maxWidth: 760),
                child: BeveledPanel(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.stretch,
                    children: [
                      Text(
                        _l.connectedAs(_displayUsername()),
                        style: pixelHeading.copyWith(
                          color: const Color(0xFF286016),
                        ),
                      ),
                      const SizedBox(height: 8),
                      Text(
                        _callNotificationServer(),
                        style: const TextStyle(fontSize: 13),
                        softWrap: true,
                      ),
                      const SizedBox(height: 12),
                      Semantics(
                        liveRegion: true,
                        child: _StatusLine(text: _connectionStatusText()),
                      ),
                      if (_transferring) ...[
                        const SizedBox(height: 8),
                        Text(_l.transferHint),
                      ],
                      const SizedBox(height: 12),
                      _playingOnRow(),
                      const SizedBox(height: 16),
                      Row(
                        children: [
                          Expanded(
                            child: StoneButton(
                              label: _l.voice,
                              primary: _tab == 0,
                              onPressed: () => setState(() => _tab = 0),
                            ),
                          ),
                          const SizedBox(width: 8),
                          Expanded(
                            child: StoneButton(
                              label: _l.chat,
                              primary: _tab == 1,
                              onPressed: () => setState(() => _tab = 1),
                            ),
                          ),
                        ],
                      ),
                      const Divider(height: 24, color: Color(0xFF898989)),
                      _tab == 0 ? _voiceTab() : _chatTab(),
                      if (inlineDock) ...[
                        const Divider(height: 24, color: Color(0xFF898989)),
                        _dock(),
                      ],
                    ],
                  ),
                ),
              ),
            ),
          ),
        ),
      ),
    );
  }

  Widget _playingOnRow() {
    final route = _audioRouteText();
    return Semantics(
      container: true,
      excludeSemantics: true,
      label: '${_l.playingOn} $route',
      child: Wrap(
        alignment: WrapAlignment.spaceBetween,
        crossAxisAlignment: WrapCrossAlignment.center,
        runSpacing: 6,
        children: [
          Text(_l.playingOn),
          Container(
            padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 6),
            decoration: const BoxDecoration(
              color: Color(0xFF666666),
              border: Border(
                top: BorderSide(color: Color(0xFFAAAAAA), width: 2),
                left: BorderSide(color: Color(0xFFAAAAAA), width: 2),
                right: BorderSide(color: Color(0xFF333333), width: 2),
                bottom: BorderSide(color: Color(0xFF333333), width: 2),
              ),
            ),
            child: Row(
              mainAxisSize: MainAxisSize.min,
              children: [
                Icon(
                  _diagnostics.audioRoute == 'speaker'
                      ? Icons.volume_up
                      : Icons.phone_in_talk,
                  size: 18,
                  color: Colors.white,
                ),
                const SizedBox(width: 6),
                Flexible(
                  child: Text(
                    route,
                    style: const TextStyle(color: Colors.white),
                  ),
                ),
              ],
            ),
          ),
        ],
      ),
    );
  }

  Widget _dockBar() => Material(
    color: const Color(0xFFC6C6C6),
    child: DecoratedBox(
      decoration: const BoxDecoration(
        border: Border(top: BorderSide(color: Color(0xFFF4F4F4), width: 4)),
      ),
      child: SafeArea(
        top: false,
        child: Padding(
          padding: const EdgeInsets.fromLTRB(12, 10, 12, 4),
          child: Center(
            heightFactor: 1,
            child: ConstrainedBox(
              constraints: const BoxConstraints(maxWidth: 760),
              child: _dock(),
            ),
          ),
        ),
      ),
    ),
  );

  Widget _dock() {
    final Widget main;
    if (_effectiveOpenMic && !_muted) {
      main = Semantics(
        container: true,
        excludeSemantics: true,
        label: _l.openMicOn,
        child: Container(
          width: double.infinity,
          constraints: const BoxConstraints(minHeight: 64),
          alignment: Alignment.center,
          padding: const EdgeInsets.all(16),
          decoration: BoxDecoration(
            color: const Color(0xFF4C4879),
            border: Border.all(color: const Color(0xFF232323), width: 3),
          ),
          child: Text(
            _l.openMicOn,
            textAlign: TextAlign.center,
            style: pixelHeading.copyWith(color: Colors.white),
          ),
        ),
      );
    } else {
      main = HoldToTalk(
        key: const Key('inlinePtt'),
        available: _pttAvailable,
        enabled: !_muted && _diagnostics.micRunning,
        label: _muted ? _l.micMuted : _l.holdToTalk,
        talkingLabel: _l.talking,
        hint: _l.pttAccessibleHint,
        onTalkingChanged: _setPttActive,
      );
    }
    final mic = SizedBox(width: 80, child: _micToggleButton());
    final speaker = SizedBox(
      width: 80,
      child: _speakerToggleButton(key: const Key('voiceSpeakerToggleButton')),
    );
    return Column(
      mainAxisSize: MainAxisSize.min,
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        LayoutBuilder(
          builder: (context, constraints) => constraints.maxWidth < 330
              ? Column(
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: [
                    main,
                    const SizedBox(height: 8),
                    Row(
                      mainAxisAlignment: MainAxisAlignment.spaceBetween,
                      children: [mic, speaker],
                    ),
                  ],
                )
              : Row(
                  children: [
                    mic,
                    const SizedBox(width: 8),
                    Expanded(child: main),
                    const SizedBox(width: 8),
                    speaker,
                  ],
                ),
        ),
        const SizedBox(height: 8),
        Row(
          children: [
            Expanded(
              child: MicModeSwitch(
                key: const Key('openMicSwitch'),
                openMic: _openMic,
                onChanged: (value) {
                  if (value == _openMic) return;
                  ++_micGeneration;
                  setState(() {
                    _openMic = value;
                    _pttActive = false;
                    _notificationOpenMicOverride = false;
                  });
                  unawaited(_updateCallNotification());
                },
              ),
            ),
            IconButton(
              key: const Key('openPttButton'),
              tooltip: _l.fullscreenPtt,
              icon: const Icon(Icons.fullscreen),
              onPressed: _transferring ? null : _showPtt,
            ),
          ],
        ),
      ],
    );
  }

  Widget _micToggleButton() => Column(
    mainAxisSize: MainAxisSize.min,
    children: [
      IconButton.filledTonal(
        key: const Key('micToggleButton'),
        tooltip: _muted ? _l.unmute : _l.mute,
        icon: Icon(_muted ? Icons.mic_off : Icons.mic),
        style: IconButton.styleFrom(
          backgroundColor: _muted
              ? const Color(0xFF666666)
              : const Color(0xFF326F20),
          foregroundColor: Colors.white,
          shape: const RoundedRectangleBorder(),
        ),
        onPressed: () => _setMicEnabled(_muted),
      ),
      const SizedBox(height: 4),
      Text(_l.microphone, textAlign: TextAlign.center),
    ],
  );

  Widget _voiceTab() => ValueListenableBuilder<int>(
    valueListenable: _talkTick,
    builder: (context, _, _) => _voiceBody(),
  );

  Widget _voiceBody() {
    final group = _group;
    final selfTalking = _selfAt != null;
    final selfId = _selfUuid ?? _displayUsername();
    final talking = _speaking.entries.toList();
    final players = group == null
        ? [
            for (final player in _voicePlayers.entries)
              if (!_speaking.containsKey(player.key))
                (player.key, player.value.name, player.value.skin),
          ]
        : [
            for (final member in group.members)
              if (!_speaking.containsKey(member.uuid) &&
                  !(member.self && selfTalking))
                (
                  member.uuid,
                  member.self ? _l.youLabel : member.name,
                  member.skin ?? _voicePlayers[member.uuid]?.skin,
                ),
          ];
    final total = group?.members.length ?? _voicePlayers.length;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        _channelHeader(group),
        const SizedBox(height: 16),
        Text(
          _l.speakingNow,
          style: const TextStyle(fontSize: 16, fontWeight: FontWeight.w700),
        ),
        const SizedBox(height: 8),
        if (!selfTalking && talking.isEmpty)
          Container(
            width: double.infinity,
            padding: const EdgeInsets.all(12),
            decoration: BoxDecoration(
              border: Border.all(color: const Color(0xFF898989), width: 2),
            ),
            child: Row(
              children: [
                const ExcludeSemantics(child: Icon(Icons.headphones)),
                const SizedBox(width: 12),
                Expanded(child: Text(_l.nobodyTalking)),
              ],
            ),
          ),
        if (selfTalking)
          Padding(
            padding: const EdgeInsets.only(bottom: 8),
            child: SpeakerCard(
              uuid: selfId,
              name: _displayUsername(),
              level: _selfLevel,
              self: true,
              skin:
                  _selfSkin ??
                  group?.members
                      .where((member) => member.self)
                      .firstOrNull
                      ?.skin,
            ),
          ),
        for (final entry in talking.take(_maxSpeakersShown))
          Padding(
            padding: const EdgeInsets.only(bottom: 8),
            child: SpeakerCard(
              uuid: entry.key,
              name:
                  _voicePlayers[entry.key]?.name ??
                  group?.members
                      .where((member) => member.uuid == entry.key)
                      .firstOrNull
                      ?.name ??
                  _l.unknownPlayer,
              skin:
                  group?.members
                      .where((member) => member.uuid == entry.key)
                      .firstOrNull
                      ?.skin ??
                  _voicePlayers[entry.key]?.skin,
              level: entry.value.level,
              pan: entry.value.pan,
              gain: entry.value.gain,
              group:
                  group != null &&
                  entry.value.pan == null &&
                  entry.value.gain == null,
            ),
          ),
        if (talking.length > _maxSpeakersShown)
          Text(_l.andMore(talking.length - _maxSpeakersShown)),
        if (group != null) ...[
          const SizedBox(height: 4),
          Text(_l.groupPrivateHint),
        ],
        const SizedBox(height: 16),
        Text(
          group == null ? _l.playersInVoice(total) : _l.membersInGroup(total),
          style: const TextStyle(fontSize: 16, fontWeight: FontWeight.w700),
        ),
        const SizedBox(height: 8),
        Wrap(
          spacing: 8,
          runSpacing: 8,
          children: [
            for (final (uuid, name, skin) in players)
              RosterChip(uuid: uuid, name: name, skin: skin),
          ],
        ),
        if (_diagnostics.audioError.isNotEmpty) ...[
          const SizedBox(height: 12),
          Text(
            _humanReadableAudioError(_diagnostics.audioError),
            style: const TextStyle(color: Color(0xFF9B211C)),
          ),
        ],
      ],
    );
  }

  Widget _channelHeader(CurrentGroup? group) => Row(
    children: [
      ExcludeSemantics(
        child: Icon(
          group == null
              ? Icons.public
              : group.hasPassword
              ? Icons.lock
              : Icons.groups,
          size: 28,
        ),
      ),
      const SizedBox(width: 12),
      Expanded(
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text(
              group?.name ?? _l.openChannel,
              style: const TextStyle(fontSize: 18, fontWeight: FontWeight.w700),
            ),
            Text(
              group == null
                  ? _l.openChannelHint
                  : group.hasPassword
                  ? _l.closedGroup
                  : _l.groupLabel,
            ),
          ],
        ),
      ),
    ],
  );

  Widget _waitLine() => Padding(
    padding: const EdgeInsets.only(top: 12),
    child: Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Row(
          children: [
            Expanded(
              child: Semantics(
                liveRegion: true,
                container: true,
                child: Text(_l.waitingForGame),
              ),
            ),
            if (_waitTotal != null)
              ExcludeSemantics(
                child: Text(
                  '$_waitRemaining s',
                  style: const TextStyle(
                    fontFeatures: [FontFeature.tabularFigures()],
                  ),
                ),
              ),
          ],
        ),
        const SizedBox(height: 6),
        ExcludeSemantics(
          child: LinearProgressIndicator(
            minHeight: 8,
            value: _waitTotal == null ? null : _waitRemaining / _waitTotal!,
          ),
        ),
      ],
    ),
  );

  Widget _joinNoticeView() {
    final color = Theme.of(context).colorScheme.error;
    return Padding(
      padding: const EdgeInsets.only(top: 12),
      child: Semantics(
        liveRegion: true,
        container: true,
        child: Row(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            ExcludeSemantics(child: Icon(Icons.error_outline, color: color)),
            const SizedBox(width: 8),
            Expanded(
              child: Text(_joinNotice!, style: TextStyle(color: color)),
            ),
          ],
        ),
      ),
    );
  }

  Widget _chatTab() => Column(
    children: [
      Container(
        width: double.infinity,
        height: math.max(
          120,
          math.min(280, MediaQuery.sizeOf(context).height * 0.3),
        ),
        padding: const EdgeInsets.all(12),
        decoration: BoxDecoration(
          color: const Color(0xFF252525),
          border: Border.all(color: const Color(0xFF777777), width: 2),
        ),
        child: SingleChildScrollView(
          reverse: true,
          child: SelectableText(
            _timeline.isEmpty ? _l.serverChat : _timeline.join('\n'),
            style: const TextStyle(
              color: Color(0xFFF0F0F0),
              fontSize: 16,
              height: 1.5,
            ),
          ),
        ),
      ),
      const SizedBox(height: 12),
      Row(
        crossAxisAlignment: CrossAxisAlignment.end,
        children: [
          Expanded(
            child: TextField(
              style: const TextStyle(color: Colors.white),
              key: const Key('chatInput'),
              controller: _chatController,
              minLines: 1,
              maxLines: 4,
              decoration: InputDecoration(hintText: _l.writeMessage),
              textInputAction: TextInputAction.send,
              onSubmitted: (_) => _sendChat(),
            ),
          ),
          const SizedBox(width: 8),
          StoneButton(
            label: _l.send,
            onPressed: _transferring ? null : _sendChat,
          ),
        ],
      ),
    ],
  );

  void _setPttActive(bool talking) {
    ++_micGeneration;
    setState(
      () => _pttActive = talking && !_transferring && _connected && !_muted,
    );
  }

  void _showPtt() {
    ++_micGeneration;
    if (!_connected || _transferring) return;
    final previousOpenMic = _openMic;
    final previousMuted = _muted;
    setState(() {
      _openMic = false;
      _muted = false;
      _notificationOpenMicOverride = false;
      _pttActive = false;
    });
    _pttOverlayOpen = true;
    unawaited(_setMicEnabled(true));
    unawaited(_updateCallNotification());
    showDialog<void>(
      context: context,
      barrierDismissible: true,
      builder: (context) => _PushToTalkOverlay(
        available: _pttAvailable,
        onTalkingChanged: (talking) {
          if (!mounted) return;
          _setPttActive(talking);
        },
      ),
    ).whenComplete(() {
      _pttOverlayOpen = false;
      if (!mounted || !_connected) return;
      setState(() {
        _openMic = previousOpenMic;
        _notificationOpenMicOverride = false;
        _pttActive = false;
      });
      unawaited(_setMicEnabled(!previousMuted));
    });
  }

  Future<void> _showDiagnostics() async {
    _flushMicPacketDiagnostics();
    await _audio.refreshAudioDebugInfo();
    if (!mounted) return;
    setState(() => _diagnostics = _withAudioState(_diagnostics));
    final tick = ValueNotifier<int>(0);
    _diagnosticsRefresh?.cancel();
    _diagnosticsRefresh = Timer.periodic(const Duration(seconds: 1), (_) {
      _flushMicPacketDiagnostics();
      unawaited(_audio.refreshAudioDebugInfo());
      tick.value++;
    });
    showModalBottomSheet<void>(
      context: context,
      showDragHandle: true,
      isScrollControlled: true,
      builder: (context) => SafeArea(
        child: ConstrainedBox(
          constraints: BoxConstraints(
            maxHeight: MediaQuery.sizeOf(context).height * 0.85,
          ),
          child: SingleChildScrollView(
            padding: const EdgeInsets.all(20),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(_l.diagnostics, style: pixelHeading),
                const SizedBox(height: 12),
                Text(_l.diagnosticsHint),
                const SizedBox(height: 16),
                ListenableBuilder(
                  listenable: tick,
                  builder: (_, _) => SelectableText(
                    _withAudioState(_diagnostics).redactedText(),
                  ),
                ),
              ],
            ),
          ),
        ),
      ),
    ).whenComplete(() {
      _diagnosticsRefresh?.cancel();
      tick.dispose();
    });
  }

  Future<void> _connect({bool automatic = false}) async {
    _reconnectTimer?.cancel();
    if (!automatic) {
      _reconnecting = false;
      _reconnectAttempts = 0;
    }
    _fatalSeen = false;
    final generation = ++_connectionGeneration;
    final server = _serverController.text.trim();
    final username = _usernameController.text.trim();
    final password = _passwordController.text;
    var websocketText = '';
    if (!_validateRequiredJoinFields()) return;
    if (hasMinecraftServerPort(server)) {
      setState(() {
        _showMinecraftPortWarning = true;
        _minecraftPortWarningShake++;
      });
      return;
    }

    _clearWait();
    setState(() {
      _joinNotice = null;
      _busy = true;
      _diagnostics = DiagnosticsSnapshot(
        serverUrl: server,
        state: AppConnectionState.connecting,
      );
    });

    try {
      final websocketUri = await websocketUriForServerWithDiscovery(server);
      if (!mounted || generation != _connectionGeneration) return;
      websocketText = websocketUri.toString();
      unawaited(
        _saveCredentials(
          serverUrl: server,
          username: username,
          password: password,
        ),
      );

      final codecSupport = await _audio.prepareCodecs();
      if (!mounted || generation != _connectionGeneration) return;
      if (!codecSupport.encoder || !codecSupport.decoder) {
        _blockJoin(_l.opusMicUnavailable, server, websocketText);
        return;
      }
      final authType = await fetchAuthType(
        websocketUri,
        fetchConfig: widget.pageFetcher,
      );
      if (!mounted || generation != _connectionGeneration) return;
      if (authType == 'token') {
        _blockJoin(_l.tokenOnlyServer, server, websocketText);
        return;
      }
      final info = await discoverServerInfo(
        websocketUri,
        fetchPage: widget.pageFetcher,
      );
      if (!mounted || generation != _connectionGeneration) return;
      switch (versionGate(info.version)) {
        case VersionGate.older:
          _blockJoin(_l.olderServer, server, websocketText);
          return;
        case VersionGate.newer:
          _blockJoin(_l.newerServer, server, websocketText);
          return;
        case VersionGate.connect:
          break;
      }
      _incomingAudio.emptyOpusDecodes = 0;
      _emptyEncodes = 0;
      _micReady = false;
      _clearSpeakers();
      _voicePlayers = {};
      _selfSkin = null;
      _group = null;
      ++_micGeneration;
      ++_audioGeneration;
      final client = (widget.clientFactory ?? SimpleVoiceClient.new)(
        websocketUri,
      );
      _client = client;
      setState(() {
        _micPacketsSentTotal = 0;
        _micPacketsSinceDiagnosticsUpdate = 0;
        _diagnostics = DiagnosticsSnapshot(
          serverUrl: server,
          websocketUrl: websocketText,
          state: AppConnectionState.connecting,
          decoderStatus: 'Native Opus ready',
        );
      });
      await client.connect(
        username: username,
        password: password,
        serverVersion: info.version ?? targetServerVersion,
        serverBuild: info.build ?? defaultServerBuild,
        onJoinAttempt: () {
          if (mounted && generation == _connectionGeneration) {
            _startJoinConfirmationTimer();
          }
        },
        onControlPacket: (packet) {
          if (generation == _connectionGeneration) _handleControlPacket(packet);
        },
        onAudioFrame: (bytes) {
          if (generation == _connectionGeneration) {
            unawaited(_handleAudioFrame(bytes));
          }
        },
        onClosed: (code, reason) {
          if (generation == _connectionGeneration) _handleClosed(code, reason);
        },
      );
    } catch (error) {
      if (!mounted || generation != _connectionGeneration) return;
      _joinConfirmationTimer?.cancel();
      _clearWait();
      final rejected = error is AuthRejected;
      final message = rejected
          ? _humanReadableAuthError(error)
          : isNetworkDownError(error) && !await widget.internetProbe()
          ? _l.noInternet
          : _humanReadableConnectionError(error);
      if (!mounted || generation != _connectionGeneration) return;
      final retry =
          !rejected &&
          _reconnecting &&
          shouldReconnect(closeCode: null, attempts: _reconnectAttempts);
      setState(() {
        _busy = false;
        _connected = false;
        _diagnostics = DiagnosticsSnapshot(
          serverUrl: server,
          websocketUrl: websocketText,
          state: retry
              ? AppConnectionState.disconnected
              : AppConnectionState.fatalError,
          lastCloseReason: message,
        );
      });
      if (retry) {
        _scheduleReconnect();
      } else {
        _reconnecting = false;
        _showToast(message);
      }
    }
  }

  void _blockJoin(String message, String server, String websocketUrl) {
    _reconnecting = false;
    setState(() {
      _busy = false;
      _diagnostics = DiagnosticsSnapshot(
        serverUrl: server,
        websocketUrl: websocketUrl,
        state: AppConnectionState.fatalError,
        lastCloseReason: message,
      );
    });
    _announceBlock(message);
  }

  void _announceBlock(String message) {
    if (!mounted) return;
    setState(() => _joinNotice = message);
    _showToast(message);
  }

  void _startWait(int? seconds) {
    if (_waiting) return;
    _waiting = true;
    _waitTotal = seconds;
    _waitRemaining = seconds ?? 0;
    _startJoinConfirmationTimer(Duration(seconds: (seconds ?? 60) + 10));
    if (seconds == null) return;
    _waitTimer = Timer.periodic(const Duration(seconds: 1), (_) {
      if (!mounted || !_waiting) return;
      setState(() => _waitRemaining = math.max(0, _waitRemaining - 1));
    });
  }

  void _clearWait() {
    _waitTimer?.cancel();
    _waiting = false;
  }

  void _updateSpeaker(String uuid, SpeakerActivity? activity) {
    if (!mounted) return;
    if (activity == null) {
      _speaking.remove(uuid);
    } else {
      final speaker = _speaking[uuid] ??= _Speaker(0);
      speaker.at = _audioClock.elapsedMicroseconds;
      speaker.level = math.max(activity.level, speaker.level * 0.85);
      speaker.pan = activity.pan;
      speaker.gain = activity.gain;
      _startTalkTimer();
    }
    _talkTick.value++;
  }

  void _noteOwnVoice(Uint8List pcm) {
    final level = pcmLevel(pcm);
    _selfLevel = math.max(level, _selfLevel * 0.85);
    if (level < _voiceThreshold) return;
    final started = _selfAt == null;
    _selfAt = _audioClock.elapsedMicroseconds;
    _startTalkTimer();
    if (started && mounted) _talkTick.value++;
  }

  void _clearSpeakers() {
    _speaking.clear();
    _selfAt = null;
    _selfLevel = 0;
    if (mounted) _talkTick.value++;
  }

  void _startTalkTimer() {
    final slow = WidgetsBinding
        .instance
        .platformDispatcher
        .accessibilityFeatures
        .disableAnimations;
    _speakerTimer ??= Timer.periodic(Duration(milliseconds: slow ? 250 : 100), (
      _,
    ) {
      final now = _audioClock.elapsedMicroseconds;
      final hold = _speakerHold.inMicroseconds;
      _speaking.removeWhere((_, speaker) => now - speaker.at > hold);
      if (_selfAt != null && now - _selfAt! > hold) _selfAt = null;
      if (_speaking.isEmpty && _selfAt == null) {
        _speakerTimer?.cancel();
        _speakerTimer = null;
        _selfLevel = 0;
      }
      if (mounted) _talkTick.value++;
    });
  }

  void _handleControlPacket(Map<String, Object?> packet) {
    if (!mounted) return;
    final type = controlPacketType(packet);
    final message = controlPacketMessage(packet);
    var becameConnected = false;
    var resumedTransfer = false;
    final fatal = isFatalServerError(packet);
    if (fatal) _fatalSeen = true;
    setState(() {
      if (type == 'chat' ||
          type == 'info' ||
          (type == 'status' &&
              !isConnectedStatusPacket(packet) &&
              !isTransferStatusPacket(packet))) {
        _timeline.add(message);
      }
      if (isWaitingStatusPacket(packet) && !_connected) {
        _startWait(waitSeconds(packet));
      } else if (isConnectedStatusPacket(packet)) {
        _joinConfirmationTimer?.cancel();
        _clearWait();
        _busy = false;
        becameConnected = !_connected;
        if (becameConnected) {
          _reconnecting = false;
          _reconnectAttempts = 0;
          _localAudioTest = false;
          _localAudioActive = false;
        }
        final uuid = packet['uuid'];
        if (uuid is String) _selfUuid = uuid.toLowerCase();
        final wasTransferring = _transferring;
        resumedTransfer = wasTransferring;
        _connected = true;
        _transferring = false;
        _pttAvailable.value = !_muted && _diagnostics.micRunning;
        if (becameConnected || wasTransferring) {
          _diagnostics = _diagnostics.copyWith(
            state:
                !becameConnected &&
                    (!_diagnostics.micPermissionGranted ||
                        !_diagnostics.playbackRunning ||
                        _diagnostics.audioError.isNotEmpty)
                ? AppConnectionState.degraded
                : AppConnectionState.connected,
          );
        }
      } else if (_connected && isTransferStatusPacket(packet)) {
        ++_micGeneration;
        ++_audioGeneration;
        _micReady = false;
        _negotiationTimer?.cancel();
        unawaited(_audio.resetCodecs());
        _clearSpeakers();
        _voicePlayers = {};
        _selfSkin = null;
        _group = null;
        _transferring = true;
        _pttActive = false;
        _pttAvailable.value = false;
        _diagnostics = _diagnostics.copyWith(
          state: AppConnectionState.transferring,
        );
      } else if (type == 'error' && fatal) {
        _joinConfirmationTimer?.cancel();
        _clearWait();
        _busy = false;
        _diagnostics = _diagnostics.copyWith(
          state: AppConnectionState.fatalError,
          lastCloseReason: message,
        );
      } else if (type == 'capabilities_ack') {
        _negotiationTimer?.cancel();
        _micReady = true;
        ++_micGeneration;
      } else if (type == 'voice_players') {
        _voicePlayers = voicePlayersFromPacket(packet);
        _selfSkin = skinId(packet['selfSkin']);
      } else if (type == 'groups') {
        _group = currentGroupFromPacket(packet);
      } else if (type == 'chat') {
        _diagnostics = _diagnostics.copyWith(
          chatReceived: _diagnostics.chatReceived + 1,
        );
      }
    });
    if (type == 'error') _showToast(_humanReadableServerError(message));
    if (becameConnected) {
      _sendCapabilities();
      unawaited(_startConnectedAudio());
    } else if (_connected) {
      if (resumedTransfer && !_micReady) _startAudioNegotiationTimer();
      unawaited(_updateCallNotification());
    }
  }

  void _sendCapabilities() {
    _emptyEncodes = 0;
    _micReady = false;
    ++_micGeneration;
    _startAudioNegotiationTimer();
    _client?.sendCapabilities();
  }

  Future<void> _failCodec() async {
    await _disconnect();
    _announceBlock(_l.audioCodecFailed);
  }

  void _scheduleReconnect() {
    const delays = [2, 4, 8, 15, 15];
    _reconnecting = true;
    final delay = Duration(seconds: delays[_reconnectAttempts]);
    _reconnectAttempts++;
    _showToast(_l.reconnecting);
    _reconnectTimer?.cancel();
    _reconnectTimer = Timer(delay, () {
      if (mounted) unawaited(_connect(automatic: true));
    });
  }

  void _startAudioNegotiationTimer() {
    _negotiationTimer?.cancel();
    _negotiationTimer = Timer(const Duration(seconds: 8), () {
      if (!mounted || !_connected || _transferring || _micReady) return;
      _showToast(_l.audioNegotiationTimeout);
    });
  }

  Future<void> _handleAudioFrame(List<int> bytes) async {
    if (!mounted || !_connected || _transferring || _pendingAudioFrames >= 4) {
      return;
    }
    final generation = _audioGeneration;
    final received = _audioClock.elapsedMicroseconds;
    final previous = _audioQueue;
    final completed = Completer<void>();
    _audioQueue = completed.future;
    bool current() =>
        mounted &&
        _connected &&
        !_transferring &&
        generation == _audioGeneration;
    _pendingAudioFrames++;
    try {
      await previous;
      if (!current() || _audioClock.elapsedMicroseconds - received > 150000) {
        return;
      }
      final next = await _incomingAudio.handle(
        Uint8List.fromList(bytes),
        _diagnostics,
        isCurrent: current,
      );
      if (!current()) return;
      setState(() => _diagnostics = _withAudioState(next));
      if (_incomingAudio.emptyOpusDecodes >= _silentCodecFrames) {
        _incomingAudio.emptyOpusDecodes = 0;
        unawaited(_failCodec());
      }
    } on PlatformException {
      if (!current()) return;
      unawaited(_failCodec());
    } finally {
      _pendingAudioFrames--;
      completed.complete();
    }
  }

  void _handleClosed(int? code, String reason) {
    if (!mounted) return;
    final retry =
        (_connected || _reconnecting) &&
        !_fatalSeen &&
        shouldReconnect(closeCode: code, attempts: _reconnectAttempts);
    _resetCallState();
    unawaited(_notification.stop());
    unawaited(_stopRuntimeAudio());
    setState(() {
      _busy = false;
      _connected = false;
      _pttActive = false;
      _diagnostics = _diagnostics.copyWith(
        state: AppConnectionState.disconnected,
        lastCloseCode: code,
        lastCloseReason: reason,
      );
    });
    if (retry) {
      _scheduleReconnect();
      return;
    }
    final exhausted =
        _reconnecting && _reconnectAttempts >= maxReconnectAttempts;
    _reconnecting = false;
    final trimmed = reason.trim();
    if (code == joinWaitExpiredCloseCode) {
      _announceBlock(_l.joinWaitExpired);
      return;
    }
    final message = updateRequiredCloseReasons.contains(trimmed)
        ? _l.updateRequired
        : trimmed == unsupportedClientTypeReason
        ? _l.clientTypeBlocked
        : exhausted
        ? _l.connectionLost
        : trimmed.isEmpty
        ? ''
        : _l.serverDisconnected(trimmed);
    if (message.isNotEmpty) _showToast(message);
  }

  void _showToast(String message) {
    if (!mounted) return;
    ScaffoldMessenger.of(context)
      ..hideCurrentSnackBar()
      ..showSnackBar(
        SnackBar(content: Text(message), duration: const Duration(seconds: 5)),
      );
  }

  Future<void> _handleNotificationAction(CallNotificationAction action) async {
    switch (action.type) {
      case 'mute':
        await _setMicEnabled(false);
        return;
      case 'unmute':
        await _setMicEnabled(true, notificationOpenMicOverride: true);
        return;
      case 'speaker':
        await _setSpeakerphone(true);
        return;
      case 'earpiece':
        await _setSpeakerphone(false);
        return;
      case 'hangUp':
        await _disconnect();
        return;
      case 'reply':
        final sent = _sendChatMessage(action.message);
        if (sent) {
          await _updateCallNotification(transientStatus: _l.messageSent);
        }
        return;
      default:
        return;
    }
  }

  void _startJoinConfirmationTimer([
    Duration timeout = _joinConfirmationTimeout,
  ]) {
    _joinConfirmationTimer?.cancel();
    _joinConfirmationTimer = Timer(timeout, () {
      if (!mounted || !_busy || _connected) return;
      ++_connectionGeneration;
      _clearWait();
      unawaited(_client?.disconnect());
      setState(() {
        _busy = false;
        _connected = false;
        _diagnostics = _diagnostics.copyWith(
          state: AppConnectionState.fatalError,
          lastCloseReason: _joinConfirmationTimeoutMessage,
        );
      });
      _showToast(_l.joinTimeout);
    });
  }

  Future<void> _saveCredentials({
    required String serverUrl,
    required String username,
    required String password,
  }) async {
    try {
      await _store.save(
        serverUrl: serverUrl,
        username: username,
        password: password,
        rememberPassword: _rememberPassword,
      );
    } catch (_) {}
  }

  String _humanReadableConnectionError(Object error) {
    if (error is FormatException) {
      switch (error.message) {
        case 'Server URL is required.':
          return _l.serverRequired;
        case 'Server URL must use http or https.':
          return _l.addressScheme;
        case 'Enter a valid server URL.':
          return _l.invalidAddress;
        case minecraftServerPortWarning:
          return _l.portWarning;
        case invalidDiscoveryMessage:
          return _l.invalidDiscovery;
      }
      return error.message.isEmpty ? _l.invalidAddress : error.message;
    }
    if (error is HttpException) return _l.connectionError;
    final text = error.toString();
    final lower = text.toLowerCase();
    if (lower.contains('connection closed before full header')) {
      return _l.earlyClose;
    }
    if (lower.contains('handshake') ||
        lower.contains('certificate') ||
        lower.contains('tls') ||
        lower.contains('ssl')) {
      return _l.secureConnectionError;
    }
    if (lower.contains('connection refused') ||
        lower.contains('failed host lookup') ||
        lower.contains('network is unreachable') ||
        lower.contains('websocket')) {
      return _l.connectionError;
    }
    return text;
  }

  String _humanReadableAuthError(AuthRejected error) {
    final lower = error.message.toLowerCase();
    if (lower.contains('invalid username or password') ||
        lower.contains('username required')) {
      return _l.loginRejected;
    }
    if (error.status == 400) return _l.updateRequired;
    return error.message.isEmpty ? _l.connectionError : error.message;
  }

  String _humanReadableServerError(String message) {
    if (updateRequiredMessages.contains(message)) return _l.updateRequired;
    if (message == unsupportedClientTypeMessage) return _l.clientTypeBlocked;
    final lower = message.toLowerCase();
    if (const {
      'authentication failed: bad password.',
      'invalid username or password.',
      'invalid password.',
      'authentication failed.',
    }.contains(lower)) {
      return _l.loginRejected;
    }
    return message;
  }

  void _sendChat() {
    final sent = _sendChatMessage(_chatController.text);
    if (!sent) return;
    _chatController.clear();
  }

  bool _sendChatMessage(String rawMessage) {
    final message = rawMessage.trim();
    if (message.isEmpty) return false;
    if (!_connected || _transferring) return false;
    _client?.sendChat(message);
    setState(() {
      _diagnostics = _diagnostics.copyWith(chatSent: _diagnostics.chatSent + 1);
    });
    return true;
  }

  void _resetCallState() {
    ++_audioGeneration;
    ++_micGeneration;
    _micReady = false;
    _negotiationTimer?.cancel();
    ++_connectionGeneration;
    if (_pttOverlayOpen) Navigator.of(context).pop();
    _transferring = false;
    _pttAvailable.value = false;
    _joinConfirmationTimer?.cancel();
    _clearWait();
    _clearSpeakers();
    _voicePlayers = {};
    _selfSkin = null;
    _group = null;
    _selfUuid = null;
    _notificationTransientTimer?.cancel();
  }

  Future<void> _disconnect() async {
    _reconnectTimer?.cancel();
    _reconnecting = false;
    _resetCallState();
    _connected = false;
    _busy = false;
    _flushMicPacketDiagnostics();
    await _client?.disconnect();
    unawaited(_notification.stop());
    await _stopRuntimeAudio();
    if (!mounted) return;
    setState(() {
      _connected = false;
      _busy = false;
      _client = null;
      _pttActive = false;
      _notificationOpenMicOverride = false;
      _localAudioTest = false;
      _localAudioActive = false;
      _diagnostics = _withAudioState(
        _diagnostics,
      ).copyWith(state: AppConnectionState.disconnected);
    });
  }

  Future<void> _startConnectedAudio() async {
    final generation = _connectionGeneration;
    await _subscribeMicPackets();
    if (!mounted || generation != _connectionGeneration || !_connected) return;
    final playbackStarted = await _audio.startPlayback();
    if (!mounted || generation != _connectionGeneration || !_connected) return;
    final micAllowed = await _audio.requestMicPermission();
    if (!mounted || generation != _connectionGeneration || !_connected) return;
    var micStarted = false;
    if (micAllowed && !_muted) {
      micStarted = await _audio.startMic();
    }
    if (!mounted || generation != _connectionGeneration || !_connected) return;
    _pttAvailable.value = !_muted && !_transferring && micStarted;
    setState(() {
      _diagnostics = _withAudioState(_diagnostics).copyWith(
        state: _transferring
            ? AppConnectionState.transferring
            : playbackStarted && micAllowed && (_muted || micStarted)
            ? AppConnectionState.connected
            : AppConnectionState.degraded,
        playbackRunning: playbackStarted,
        micPermissionGranted: micAllowed,
        micRunning: micStarted,
        audioError: _audio.state.lastError,
      );
    });
    _showAudioStartError(micAllowed, micStarted, playbackStarted);
    await _startCallNotification();
  }

  void _showAudioStartError(
    bool micAllowed,
    bool micStarted,
    bool playbackStarted,
  ) {
    if (!micAllowed) {
      _showToast(_l.micDenied);
    } else if ((!micStarted || !playbackStarted) &&
        _audio.state.lastError.isNotEmpty) {
      _showToast(_humanReadableAudioError(_audio.state.lastError));
    }
  }

  Future<void> _subscribeMicPackets() async {
    if (_micSubscription != null) return;
    _micSubscription = _audio.micPackets.listen(
      _handleMicPacket,
      onError: (Object error) {
        if (!mounted) return;
        final message = _humanReadableAudioError(error.toString());
        setState(() {
          _diagnostics = _diagnostics.copyWith(
            state: AppConnectionState.degraded,
            audioError: message,
          );
        });
        _showToast(message);
      },
    );
  }

  void _handleMicPacket(Uint8List packet) {
    if (_localAudioTest) {
      unawaited(_audio.playPcm16(packet, channels: 1));
      if (mounted && !_localAudioActive) {
        setState(() => _localAudioActive = true);
      }
    }

    final gate = AudioGate(
      connected: _connected && !_transferring,
      muted: _muted,
      openMic: _effectiveOpenMic,
      pttActive: _pttActive,
    );
    if (!gate.shouldSend(packet) || !_micReady) return;
    _noteOwnVoice(packet);
    unawaited(_sendOpusMic(packet));
  }

  Future<void> _sendOpusMic(Uint8List pcm) async {
    if (_encodingMic) return;
    _encodingMic = true;
    final generation = _micGeneration;
    final captured = _audioClock.elapsedMicroseconds;
    try {
      final packet = await _audio.encodeOpus(
        pcm,
        generation: generation,
        timestampUs: captured,
      );
      if (!mounted ||
          generation != _micGeneration ||
          !_connected ||
          _transferring ||
          !_micReady ||
          _muted ||
          !(_effectiveOpenMic || _pttActive) ||
          _audioClock.elapsedMicroseconds - captured > 150000) {
        return;
      }
      if (packet == null || packet.isEmpty || packet.lengthInBytes > 1275) {
        if (++_emptyEncodes >= _silentCodecFrames) unawaited(_failCodec());
        return;
      }
      _emptyEncodes = 0;
      _client?.sendMicPacket(packet);
      _recordMicPacketSent();
    } on PlatformException {
      if (!mounted ||
          generation != _micGeneration ||
          !_connected ||
          _transferring) {
        return;
      }
      unawaited(_failCodec());
    } finally {
      _encodingMic = false;
    }
  }

  void _recordMicPacketSent() {
    _micPacketsSentTotal++;
    _micPacketsSinceDiagnosticsUpdate++;
    if (!mounted ||
        _micPacketsSinceDiagnosticsUpdate < _micDiagnosticsBatchSize) {
      return;
    }
    _micPacketsSinceDiagnosticsUpdate = 0;
    setState(() {
      _diagnostics = _withAudioState(
        _diagnostics,
      ).copyWith(micPacketsSent: _micPacketsSentTotal);
    });
  }

  void _flushMicPacketDiagnostics() {
    if (!mounted ||
        _micPacketsSinceDiagnosticsUpdate == 0 ||
        _diagnostics.micPacketsSent == _micPacketsSentTotal) {
      return;
    }
    _micPacketsSinceDiagnosticsUpdate = 0;
    setState(() {
      _diagnostics = _withAudioState(
        _diagnostics,
      ).copyWith(micPacketsSent: _micPacketsSentTotal);
    });
  }

  Future<void> _setMicEnabled(
    bool enabled, {
    bool notificationOpenMicOverride = false,
  }) async {
    final generation = _connectionGeneration;
    if (!mounted) return;
    ++_micGeneration;
    setState(() {
      _muted = !enabled;
      _notificationOpenMicOverride = enabled
          ? notificationOpenMicOverride
          : false;
      if (_muted) _pttActive = false;
    });
    _pttAvailable.value = enabled && _connected && !_transferring;
    if (!enabled) {
      await _audio.stopMic();
    } else if (_connected || _localAudioTest) {
      await _subscribeMicPackets();
      final allowed = await _audio.requestMicPermission();
      if (!mounted || generation != _connectionGeneration) return;
      if (allowed) await _audio.startMic();
      if (!allowed) {
        _showToast(_l.micDenied);
      } else if (_audio.state.lastError.isNotEmpty) {
        _showToast(_humanReadableAudioError(_audio.state.lastError));
      }
    }
    if (!mounted) return;
    _pttAvailable.value =
        !_muted && _connected && !_transferring && _audio.state.micRunning;
    setState(() => _diagnostics = _withAudioState(_diagnostics));
    await _updateCallNotification();
  }

  Future<void> _setSpeakerphone(bool enabled) async {
    final applied = await _audio.setSpeakerphone(enabled);
    if (!mounted) return;
    final message = applied ? _audio.state.lastError : _l.routeError;
    setState(() {
      _diagnostics = _withAudioState(_diagnostics).copyWith(
        speakerphoneEnabled: applied && enabled,
        audioError: applied ? '' : message,
      );
    });
    if (!applied) _showToast(message);
    await _updateCallNotification();
  }

  Future<void> _toggleLocalAudioTest() async {
    if (_localAudioTest) {
      await _stopLocalAudioTest();
      return;
    }
    setState(() {
      _busy = true;
      _localAudioTest = true;
      _localAudioActive = false;
    });
    await _subscribeMicPackets();
    final playbackStarted = await _audio.startPlayback();
    final micAllowed = await _audio.requestMicPermission();
    final micStarted = micAllowed ? await _audio.startMic() : false;
    if (!mounted) return;
    setState(() {
      _busy = false;
      _diagnostics = _withAudioState(_diagnostics).copyWith(
        state: micAllowed && micStarted
            ? _diagnostics.state
            : AppConnectionState.degraded,
        playbackRunning: playbackStarted,
        micPermissionGranted: micAllowed,
        micRunning: micStarted,
        audioError: _audio.state.lastError,
      );
    });
    _showAudioStartError(micAllowed, micStarted, playbackStarted);
  }

  Future<void> _stopLocalAudioTest() async {
    setState(() {
      _localAudioTest = false;
      _localAudioActive = false;
    });
    if (!_connected) {
      await _audio.resetAudio();
    }
    if (!mounted) return;
    setState(() => _diagnostics = _withAudioState(_diagnostics));
  }

  Future<void> _stopRuntimeAudio() async {
    _flushMicPacketDiagnostics();
    _notificationTransientTimer?.cancel();
    await _micSubscription?.cancel();
    _micSubscription = null;
    await _audio.resetAudio();
  }

  Future<void> _startCallNotification() async {
    if (!_connected) return;
    await _notification.requestPermission();
    if (!mounted || !_connected) return;
    await _notification.start(
      server: _callNotificationServer(),
      status: _transferring ? _l.changingServer : _micStatusText(),
      labels: _notificationLabels(),
      muted: _muted,
      speaker: _diagnostics.speakerphoneEnabled,
    );
  }

  Future<void> _updateCallNotification({String transientStatus = ''}) async {
    if (!_connected) return;
    _notificationTransientTimer?.cancel();
    await _notification.update(
      server: _callNotificationServer(),
      status: _transferring ? _l.changingServer : _micStatusText(),
      labels: _notificationLabels(),
      muted: _muted,
      speaker: _diagnostics.speakerphoneEnabled,
      transientStatus: transientStatus,
    );
    if (transientStatus.isNotEmpty) {
      _notificationTransientTimer = Timer(const Duration(seconds: 2), () {
        if (!mounted || !_connected) return;
        unawaited(_updateCallNotification());
      });
    }
  }

  Map<String, String> _notificationLabels() => {
    'title': _callNotificationServer().isEmpty
        ? _l.notificationVoiceTitle
        : _l.notificationTitle(_callNotificationServer()),
    'voiceActive': _l.voiceActive,
    'mute': _l.mute,
    'unmute': _l.unmute,
    'earpiece': _l.earpiece,
    'speaker': _l.speaker,
    'chat': _l.chat,
    'replyHint': _l.writeMessage,
    'hangUp': _l.hangUp,
    'channel': _l.notificationChannel,
    'channelDescription': _l.notificationChannelDescription,
  };

  String _callNotificationServer() {
    final server = _diagnostics.serverUrl.trim();
    if (server.isNotEmpty) return server;
    return _serverController.text.trim();
  }

  DiagnosticsSnapshot _withAudioState(DiagnosticsSnapshot diagnostics) {
    final audioState = _audio.state;
    return diagnostics.copyWith(
      micPermissionGranted: audioState.micPermissionGranted,
      micRunning: audioState.micRunning,
      playbackRunning: audioState.playbackRunning,
      speakerphoneEnabled: audioState.speakerphoneEnabled,
      audioRoute: audioState.audioRoute,
      audioDebugInfo: audioState.audioDebugInfo,
      audioError: audioState.lastError,
    );
  }

  String _micStatusText() {
    if (_muted) return _l.micMuted;
    if (!_diagnostics.micPermissionGranted) {
      return _l.micPermissionNeeded;
    }
    if (_diagnostics.micRunning) {
      return _effectiveOpenMic ? _l.openMicOn : _l.pttReady;
    }
    return _l.micNotCapturing;
  }

  bool get _effectiveOpenMic => _openMic || _notificationOpenMicOverride;

  String _displayUsername() {
    final username = _usernameController.text.trim();
    return username.isEmpty ? _l.user : username;
  }

  String _localAudioStatusText() {
    if (_diagnostics.audioError.isNotEmpty) {
      return _humanReadableAudioError(_diagnostics.audioError);
    }
    if (_diagnostics.state == AppConnectionState.degraded &&
        !_diagnostics.micPermissionGranted) {
      return _l.micDenied;
    }
    return _localAudioActive ? _l.audioTestActive : _l.waitingMic;
  }

  String _connectionStatusText() {
    if (_transferring) return _l.changingServer;
    switch (_diagnostics.state) {
      case AppConnectionState.idle:
        return _l.ready;
      case AppConnectionState.connecting:
        return _l.connectingStatus;
      case AppConnectionState.transferring:
        return _l.changingServer;
      case AppConnectionState.authenticated:
        return _l.signedIn;
      case AppConnectionState.connected:
        return _l.connected;
      case AppConnectionState.degraded:
        return _l.audioAttention;
      case AppConnectionState.fatalError:
        return _l.couldNotConnect;
      case AppConnectionState.disconnected:
        return _l.disconnected;
    }
  }

  String _audioRouteText() {
    switch (_diagnostics.audioRoute) {
      case 'speaker':
        return _l.speaker;
      case 'normal':
        return _l.earpiece;
      default:
        return _l.routeUnavailable;
    }
  }

  String _humanReadableAudioError(String message) {
    final lower = message.toLowerCase();
    if (lower.contains('permission') && lower.contains('denied')) {
      return _l.micDenied;
    }
    if (lower.contains('microphone capture failed')) {
      return _l.micStartError;
    }
    if (lower.contains('microphone read failed')) {
      return _l.micReadError;
    }
    if (lower.contains('pcm playback failed')) {
      return _l.playbackError;
    }
    if (lower.contains('audio route')) {
      return _l.routeError;
    }
    return message;
  }

  Widget _speakerToggleButton({required Key key}) {
    final selected = _diagnostics.speakerphoneEnabled;
    return Column(
      mainAxisSize: MainAxisSize.min,
      children: [
        IconButton.filledTonal(
          key: key,
          tooltip: selected ? _l.useEarpiece : _l.useSpeaker,
          isSelected: selected,
          selectedIcon: const Icon(Icons.volume_up),
          icon: const Icon(Icons.volume_up_outlined),
          style: IconButton.styleFrom(
            backgroundColor: selected
                ? const Color(0xFF326F20)
                : const Color(0xFF666666),
            foregroundColor: Colors.white,
            shape: RoundedRectangleBorder(borderRadius: BorderRadius.zero),
          ),
          onPressed: () => _setSpeakerphone(!selected),
        ),
        const SizedBox(height: 4),
        Text(_l.speaker),
      ],
    );
  }
}

class _StatusLine extends StatelessWidget {
  const _StatusLine({required this.text});

  final String text;

  @override
  Widget build(BuildContext context) {
    return Container(
      width: double.infinity,
      padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 10),
      decoration: const BoxDecoration(
        color: Color(0xFFD4D4D4),
        border: Border(bottom: BorderSide(color: Color(0xFF929292))),
      ),
      child: Text(text),
    );
  }
}

class _PushToTalkOverlay extends StatelessWidget {
  const _PushToTalkOverlay({
    required this.onTalkingChanged,
    required this.available,
  });
  final ValueChanged<bool> onTalkingChanged;
  final ValueNotifier<bool> available;

  @override
  Widget build(BuildContext context) {
    final l = AppLocalizations.of(context);
    return Dialog.fullscreen(
      child: DirtBackground(
        child: SafeArea(
          child: Column(
            children: [
              Align(
                alignment: Alignment.centerLeft,
                child: TextButton.icon(
                  style: TextButton.styleFrom(foregroundColor: Colors.white),
                  onPressed: () => Navigator.of(context).pop(),
                  icon: const Icon(Icons.arrow_back),
                  label: Text(l.back),
                ),
              ),
              Padding(
                padding: const EdgeInsets.fromLTRB(16, 0, 16, 12),
                child: Text(
                  l.holdToTalk,
                  textAlign: TextAlign.center,
                  style: pixelHeading.copyWith(color: Colors.white),
                ),
              ),
              Expanded(
                child: Padding(
                  padding: const EdgeInsets.fromLTRB(16, 0, 16, 16),
                  child: BeveledPanel(
                    child: HoldToTalk(
                      key: const Key('pttHoldZone'),
                      available: available,
                      enabled: true,
                      label: l.micOff,
                      talkingLabel: l.talking,
                      hint: l.pttAccessibleHint,
                      onTalkingChanged: onTalkingChanged,
                    ),
                  ),
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }
}
