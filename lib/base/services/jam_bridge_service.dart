import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:http/http.dart' as http;
import 'package:sylvakru/base/app.dart';
import 'package:sylvakru/base/audio_handler.dart';
import 'package:sylvakru/base/my_audio_metadata.dart';
import 'package:sylvakru/base/services/interaction.dart';
import 'package:sylvakru/base/services/jam_bridge_models.dart';
import 'package:sylvakru/base/services/logger.dart';

final jamBridge = JamBridgeSessionManager();

class JamBridgeException implements Exception {
  final String message;
  final int? statusCode;
  const JamBridgeException(this.message, {this.statusCode});

  @override
  String toString() => message;
}

/// Full native JamBridge (`jambridge/v1`) session manager for Sylvakru:
/// - REST lifecycle + secure API key storage
/// - Real-time `dart:io` WebSocket with 3-sample NTP calibration + 25s keepalive
/// - Exponential-backoff auto-reconnect preserving `participant_token`
/// - Battle-tested `media_kit` playback reconciliation (zero seek-flush loops)
class JamBridgeSessionManager extends ChangeNotifier {
  static const _apiKeyStorageKey = 'sylvakru_jambridge_api_key';
  static const _secureStorage = FlutterSecureStorage(
    mOptions: MacOsOptions(usesDataProtectionKeychain: false),
  );

  String _baseUrl = '';
  String _apiKey = '';
  String _displayName = '';

  JamSessionCredentialsDto? _credentials;
  JamRoomSnapshotDto? _room;
  bool _isConnecting = false;
  bool _isConnected = false;
  bool _isReconnecting = false;
  int _clockOffsetMs = 0;
  bool _hasCalibratedClock = false;
  JamReactionBanner? _lastReaction;
  String? _lastError;

  bool isApplyingRemoteState = false;
  bool _isIntentionallyLeaving = false;
  bool _suppressNextWelcomeApply = false;
  int _lastAppliedStateVersion = 0;
  String? _lastAppliedTrackUid;
  DateTime _lastTrackStartAt = DateTime.fromMillisecondsSinceEpoch(0);
  DateTime _lastRemoteSeekAt = DateTime.fromMillisecondsSinceEpoch(0);

  WebSocket? _ws;
  StreamSubscription? _wsSub;
  Timer? _heartbeatTimer;
  Timer? _driftTimer;
  Timer? _reactionTimer;
  final List<Timer> _initPingTimers = [];
  final List<int> _clockSamples = [];

  // Getters
  String get baseUrl => _baseUrl;
  String get apiKey => _apiKey;
  String get displayName => _displayName;
  bool get isConfigured => _baseUrl.isNotEmpty;
  bool get isActive => _room != null && _credentials != null;
  bool get isConnecting => _isConnecting;
  bool get isConnected => _isConnected;
  bool get isReconnecting => _isReconnecting;
  int get clockOffsetMs => _clockOffsetMs;
  JamRoomSnapshotDto? get room => _room;
  JamSessionCredentialsDto? get credentials => _credentials;
  JamReactionBanner? get lastReaction => _lastReaction;
  String? get lastError => _lastError;

  String? get participantId => _credentials?.participantId;
  bool get isHost =>
      _room != null &&
      _credentials != null &&
      _room!.hostId == _credentials!.participantId;
  bool get canControlPlayback =>
      _room != null &&
      (isHost || _room!.permissionMode == JamPermissionMode.everyoneControls);
  bool get canEditQueue =>
      _room != null &&
      (isHost || _room!.permissionMode != JamPermissionMode.hostOnly);
  bool get shouldPlayLocally =>
      _room == null || _room!.mode == JamMode.syncedListen || isHost;
  String get formattedCode =>
      _room == null ? '' : formatDisplayCode(_room!.code);

  File get _configFile => File('${appSupportDir.path}/jambridge_config.json');

  // MARK: - Static Helpers

  static String? normalizeUrl(String raw) {
    final trimmed = raw.trim();
    if (trimmed.isEmpty) return null;
    final clean = trimmed.endsWith('/')
        ? trimmed.substring(0, trimmed.length - 1)
        : trimmed;
    final uri = Uri.tryParse(clean);
    if (uri == null ||
        (uri.scheme != 'http' && uri.scheme != 'https') ||
        uri.host.isEmpty) {
      return null;
    }
    return clean;
  }

  static String normalizeRoomCode(String raw) {
    final buf = StringBuffer();
    for (final unit in raw.toUpperCase().codeUnits) {
      if ((unit >= 48 && unit <= 57) || (unit >= 65 && unit <= 90)) {
        buf.writeCharCode(unit);
        if (buf.length >= 12) break;
      }
    }
    return buf.toString();
  }

  static String formatDisplayCode(String raw) {
    final clean = normalizeRoomCode(raw);
    if (clean.length == 6) {
      return '${clean.substring(0, 3)}-${clean.substring(3)}';
    }
    return clean;
  }

  static String? extractInviteCode(Uri uri) {
    final scheme = uri.scheme.toLowerCase();
    final host = uri.host.toLowerCase();
    final segs = uri.pathSegments.where((s) => s.isNotEmpty).toList();
    if ((scheme == 'sylvakru' || scheme == 'cassette') &&
        host == 'jam' &&
        segs.isNotEmpty) {
      final clean = normalizeRoomCode(segs.first);
      return clean.length >= 4 ? clean : null;
    }
    if (scheme == 'jambridge' &&
        (host == 'join' || host == 'jam') &&
        segs.isNotEmpty) {
      final clean = normalizeRoomCode(segs.first);
      return clean.length >= 4 ? clean : null;
    }
    if ((scheme == 'http' || scheme == 'https') &&
        segs.length >= 2 &&
        segs.first.toLowerCase() == 'join') {
      final clean = normalizeRoomCode(segs[1]);
      return clean.length >= 4 ? clean : null;
    }
    return null;
  }

  // MARK: - Init & Config

  Future<void> init() async {
    try {
      if (_configFile.existsSync()) {
        final raw = jsonDecode(await _configFile.readAsString());
        if (raw is Map<String, dynamic>) {
          _baseUrl = normalizeUrl((raw['baseUrl'] ?? '').toString()) ?? '';
          _displayName = (raw['displayName'] ?? '').toString().trim();
        }
      }
      _apiKey = (await _safeSecureRead(_apiKeyStorageKey))?.trim() ?? '';
      notifyListeners();
    } catch (e) {
      logger.output('[JamBridge] init error: $e');
    }
  }

  Future<void> saveConfiguration({
    required String urlString,
    required String apiKey,
    required String displayName,
  }) async {
    final normalized = normalizeUrl(urlString);
    if (normalized == null) {
      throw const JamBridgeException('Invalid JamBridge server URL.');
    }
    _baseUrl = normalized;
    _apiKey = apiKey.trim();
    _displayName = displayName.trim();

    if (_apiKey.isEmpty) {
      await _safeSecureDelete(_apiKeyStorageKey);
    } else {
      await _safeSecureWrite(_apiKeyStorageKey, _apiKey);
    }
    await _persistConfig();
    notifyListeners();
  }

  Future<void> saveDisplayName(String name) async {
    _displayName = name.trim();
    if (_baseUrl.isNotEmpty) {
      await _persistConfig();
    }
    notifyListeners();
  }

  Future<void> clearConfiguration() async {
    await leaveJam(silent: true);
    _baseUrl = '';
    _apiKey = '';
    _displayName = '';
    await _safeSecureDelete(_apiKeyStorageKey);
    if (_configFile.existsSync()) {
      await _configFile.delete();
    }
    notifyListeners();
  }

  Map<String, String> _headers({String? keyOverride, String? participantTok}) {
    final key = (keyOverride ?? _apiKey).trim();
    return {
      'Accept': 'application/json',
      'Content-Type': 'application/json',
      if (key.isNotEmpty) 'X-API-Key': key,
      if (participantTok != null && participantTok.isNotEmpty)
        'X-Participant-Token': participantTok,
    };
  }

  // MARK: - REST API

  Future<JamHealthDto> checkHealth(String rawUrl, String? key) async {
    final base = normalizeUrl(rawUrl);
    if (base == null) {
      throw const JamBridgeException('Invalid server URL.');
    }
    final resp = await http
        .get(Uri.parse('$base/health'), headers: _headers(keyOverride: key))
        .timeout(const Duration(seconds: 12));
    if (resp.statusCode != 200) {
      throw JamBridgeException(
        'HTTP ${resp.statusCode}',
        statusCode: resp.statusCode,
      );
    }
    return JamHealthDto.fromJson(
      jsonDecode(resp.body) as Map<String, dynamic>,
    );
  }

  Future<void> verifyAuth(String rawUrl, String? key) async {
    final base = normalizeUrl(rawUrl);
    if (base == null) {
      throw const JamBridgeException('Invalid server URL.');
    }
    final resp = await http
        .get(Uri.parse('$base/v1/stats'), headers: _headers(keyOverride: key))
        .timeout(const Duration(seconds: 12));
    if (resp.statusCode == 401) {
      throw const JamBridgeException(
        'JamBridge API key rejected (HTTP 401).',
        statusCode: 401,
      );
    }
    if (resp.statusCode != 200) {
      throw JamBridgeException(
        'HTTP ${resp.statusCode}',
        statusCode: resp.statusCode,
      );
    }
  }

  Future<JamRoomPreviewDto?> previewRoom(String rawCode) async {
    if (!isConfigured) return null;
    final clean = normalizeRoomCode(rawCode);
    if (clean.length < 4) return null;
    try {
      final resp = await http
          .get(Uri.parse('$_baseUrl/v1/rooms/$clean'), headers: _headers())
          .timeout(const Duration(seconds: 10));
      if (resp.statusCode != 200) return null;
      return JamRoomPreviewDto.fromJson(
        jsonDecode(resp.body) as Map<String, dynamic>,
      );
    } catch (_) {
      return null;
    }
  }

  // MARK: - Room Lifecycle

  Future<void> startJam({
    String? roomName,
    required String hostName,
    JamMode mode = JamMode.syncedListen,
    JamPermissionMode permissionMode = JamPermissionMode.everyoneControls,
  }) async {
    if (!isConfigured) {
      _lastError = 'Configure your JamBridge server in Settings first.';
      notifyListeners();
      return;
    }
    final cleanHost = hostName.trim().isEmpty ? 'Host' : hostName.trim();
    await saveDisplayName(cleanHost);

    _isConnecting = true;
    _lastError = null;
    _isIntentionallyLeaving = false;
    notifyListeners();

    final initialTracks = playQueue
        .map(JamTrackInputDto.fromMetadata)
        .toList();
    final idx = initialTracks.isEmpty
        ? 0
        : audioHandler.currentIndex.clamp(0, initialTracks.length - 1);
    final posMs = initialTracks.isEmpty
        ? 0
        : audioHandler.getPosition().inMilliseconds.clamp(0, 86400000);
    final playing = initialTracks.isNotEmpty && isPlayingNotifier.value;

    try {
      final resp = await http
          .post(
            Uri.parse('$_baseUrl/v1/rooms'),
            headers: _headers(),
            body: jsonEncode({
              'host_name': cleanHost,
              'room_name': (roomName?.trim().isNotEmpty ?? false)
                  ? roomName!.trim()
                  : null,
              'device_type': currentJamDeviceType(),
              'mode': mode.wireValue,
              'permission_mode': permissionMode.wireValue,
              'initial_tracks': initialTracks.map((t) => t.toJson()).toList(),
              'initial_index': idx,
              'initial_position_ms': posMs,
              'initial_playing': playing,
            }),
          )
          .timeout(const Duration(seconds: 15));
      if (resp.statusCode != 200) {
        throw _httpError(resp);
      }
      final creds = JamSessionCredentialsDto.fromJson(
        jsonDecode(resp.body) as Map<String, dynamic>,
      );
      _credentials = creds;
      _room = creds.room;
      _lastAppliedStateVersion = creds.room.stateVersion;
      _lastAppliedTrackUid = creds.room.currentTrack?.uid;
      _suppressNextWelcomeApply = true;
      _hasCalibratedClock = false;
      await _openWebSocket(creds, applyInitialSnapshot: false);
      showCenterMessage('Jam started — ${formatDisplayCode(creds.code)}');
    } catch (e) {
      _lastError = e.toString();
      _isConnecting = false;
      notifyListeners();
    }
  }

  Future<void> joinJam({required String code, required String name}) async {
    if (!isConfigured) {
      _lastError = 'Configure your JamBridge server in Settings first.';
      notifyListeners();
      return;
    }
    final cleanCode = normalizeRoomCode(code);
    if (cleanCode.length < 4) {
      _lastError = 'Enter a valid Jam room code.';
      notifyListeners();
      return;
    }
    final cleanName = name.trim().isEmpty ? 'Guest' : name.trim();
    await saveDisplayName(cleanName);

    _isConnecting = true;
    _lastError = null;
    _isIntentionallyLeaving = false;
    notifyListeners();

    try {
      final creds = await _postJoin(cleanCode, cleanName);
      _credentials = creds;
      _room = creds.room;
      _lastAppliedStateVersion = 0;
      _lastAppliedTrackUid = null;
      _suppressNextWelcomeApply = false;
      _hasCalibratedClock = false;
      await _openWebSocket(creds, applyInitialSnapshot: true);
      showCenterMessage('Joined Jam — ${creds.room.name}');
    } catch (e) {
      _lastError = e.toString();
      _isConnecting = false;
      notifyListeners();
    }
  }

  Future<JamSessionCredentialsDto> _postJoin(
    String cleanCode,
    String name, {
    String? participantToken,
  }) async {
    final resp = await http
        .post(
          Uri.parse('$_baseUrl/v1/rooms/$cleanCode/join'),
          headers: _headers(),
          body: jsonEncode({
            'name': name,
            'device_type': currentJamDeviceType(),
            'participant_token': participantToken,
          }),
        )
        .timeout(const Duration(seconds: 15));
    if (resp.statusCode != 200) {
      throw _httpError(resp);
    }
    return JamSessionCredentialsDto.fromJson(
      jsonDecode(resp.body) as Map<String, dynamic>,
    );
  }

  Future<void> leaveJam({bool silent = false}) async {
    final creds = _credentials;
    if (creds == null) {
      _resetSession();
      return;
    }
    _isIntentionallyLeaving = true;
    if (_ws != null && _ws!.readyState == WebSocket.open) {
      _sendWs({'type': 'leave_room'});
    } else {
      try {
        await http
            .post(
              Uri.parse('$_baseUrl/v1/rooms/${creds.code}/leave'),
              headers: _headers(participantTok: creds.participantToken),
            )
            .timeout(const Duration(seconds: 6));
      } catch (_) {}
    }
    _resetSession();
    if (!silent) showCenterMessage('Left Jam session');
  }

  Future<void> endJam() async {
    final creds = _credentials;
    if (creds == null) {
      _resetSession();
      return;
    }
    _isIntentionallyLeaving = true;
    if (_ws != null && _ws!.readyState == WebSocket.open) {
      _sendWs({'type': 'end_room'});
    } else {
      try {
        await http
            .delete(
              Uri.parse('$_baseUrl/v1/rooms/${creds.code}'),
              headers: _headers(participantTok: creds.participantToken),
            )
            .timeout(const Duration(seconds: 6));
      } catch (_) {}
    }
    _resetSession();
    showCenterMessage('Jam ended');
  }

  // MARK: - Direct UI Commands

  void requestPlayPause() {
    if (_room == null) return;
    if (!canControlPlayback) {
      _showPlaybackDenied();
      return;
    }
    final posMs = shouldPlayLocally
        ? audioHandler.getPosition().inMilliseconds.clamp(0, 86400000)
        : _room!.playback.expectedPositionMs(_clockOffsetMs);
    _sendWs({
      'type': _room!.playback.isPlaying ? 'playback_pause' : 'playback_play',
      'position_ms': posMs,
    });
  }

  void requestNext() {
    if (!canControlPlayback) {
      _showPlaybackDenied();
      return;
    }
    _sendWs({'type': 'playback_next'});
  }

  void requestPrevious() {
    if (!canControlPlayback) {
      _showPlaybackDenied();
      return;
    }
    _sendWs({'type': 'playback_prev'});
  }

  void requestJump(int index) {
    if (!canControlPlayback) {
      _showPlaybackDenied();
      return;
    }
    _sendWs({'type': 'playback_jump', 'index': index, 'auto_play': true});
  }

  void requestAddSongs(List<MyAudioMetadata> songs, {bool playNext = false}) {
    if (songs.isEmpty) return;
    if (!canEditQueue) {
      _showQueueDenied();
      return;
    }
    _sendWs({
      'type': 'queue_add',
      'play_next': playNext,
      'tracks': songs.map((s) => JamTrackInputDto.fromMetadata(s).toJson()).toList(),
    });
  }

  void requestRemoveTrack(String uid) {
    if (!canEditQueue) {
      _showQueueDenied();
      return;
    }
    _sendWs({'type': 'queue_remove', 'uid': uid});
  }

  void requestClearUpNext() {
    if (!canEditQueue) {
      _showQueueDenied();
      return;
    }
    _sendWs({'type': 'queue_clear', 'keep_current': true});
  }

  void requestUpdateSettings({
    JamMode? mode,
    JamPermissionMode? permissionMode,
  }) {
    if (!isHost) return;
    final payload = <String, dynamic>{'type': 'update_settings'};
    if (mode != null) payload['mode'] = mode.wireValue;
    if (permissionMode != null) {
      payload['permission_mode'] = permissionMode.wireValue;
    }
    _sendWs(payload);
  }

  void requestTransferHost(String targetId) {
    if (!isHost) return;
    _sendWs({'type': 'transfer_host', 'target_participant_id': targetId});
  }

  void requestKickParticipant(String targetId) {
    if (!isHost) return;
    _sendWs({'type': 'kick_participant', 'target_participant_id': targetId});
  }

  void sendReaction(String emoji) {
    if (!isActive) return;
    _sendWs({'type': 'reaction', 'emoji': emoji});
  }

  // MARK: - Local AudioHandler Interceptors

  /// Returns `true` if JamBridge consumed/blocked the local command so `audioHandler` should not execute it locally.
  bool interceptLocalPlay() {
    if (!isActive || isApplyingRemoteState) return false;
    if (!canControlPlayback) {
      _showPlaybackDenied();
      return true;
    }
    final posMs = shouldPlayLocally
        ? audioHandler.getPosition().inMilliseconds.clamp(0, 86400000)
        : null;
    _sendWs({
      'type': 'playback_play',
      if (posMs != null) 'position_ms': posMs,
    });
    return !shouldPlayLocally;
  }

  bool interceptLocalPause() {
    if (!isActive || isApplyingRemoteState) return false;
    if (!canControlPlayback) {
      _showPlaybackDenied();
      return true;
    }
    final posMs = shouldPlayLocally
        ? audioHandler.getPosition().inMilliseconds.clamp(0, 86400000)
        : null;
    _sendWs({
      'type': 'playback_pause',
      if (posMs != null) 'position_ms': posMs,
    });
    return !shouldPlayLocally;
  }

  bool interceptLocalSeek(Duration position) {
    if (!isActive || isApplyingRemoteState) return false;
    if (!canControlPlayback) {
      _showPlaybackDenied();
      return true;
    }
    _sendWs({
      'type': 'playback_seek',
      'position_ms': position.inMilliseconds.clamp(0, 86400000),
    });
    return !shouldPlayLocally;
  }

  bool interceptLocalSkipToNext() {
    if (!isActive || isApplyingRemoteState) return false;
    if (!canControlPlayback) {
      _showPlaybackDenied();
      return true;
    }
    _sendWs({'type': 'playback_next'});
    return true;
  }

  bool interceptLocalSkipToPrevious() {
    if (!isActive || isApplyingRemoteState) return false;
    if (!canControlPlayback) {
      _showPlaybackDenied();
      return true;
    }
    _sendWs({'type': 'playback_prev'});
    return true;
  }

  bool interceptLocalTrackCompleted() {
    if (!isActive || isApplyingRemoteState) return false;
    final uid = _room?.currentTrack?.uid;
    if (uid == null || uid.isEmpty) return false;
    _sendWs({'type': 'track_ended', 'uid': uid});
    return true;
  }

  bool interceptLocalAddSong(MyAudioMetadata song, {required bool playNext}) {
    if (!isActive || isApplyingRemoteState) return false;
    if (!canEditQueue) {
      _showQueueDenied();
      return true;
    }
    _sendWs({
      'type': 'queue_add',
      'play_next': playNext,
      'tracks': [JamTrackInputDto.fromMetadata(song).toJson()],
    });
    showCenterMessage(
      playNext ? 'Added to Jam up next' : 'Added to Jam queue',
    );
    return true;
  }

  bool interceptLocalDeleteIndex(int index) {
    if (!isActive || isApplyingRemoteState) return false;
    if (!canEditQueue) {
      _showQueueDenied();
      return true;
    }
    if (_room != null && index >= 0 && index < _room!.queue.length) {
      _sendWs({'type': 'queue_remove', 'uid': _room!.queue[index].uid});
    }
    return true;
  }

  bool interceptLocalSetPlayQueue(
    List<MyAudioMetadata> source, {
    int? targetIndex,
  }) {
    if (!isActive || isApplyingRemoteState) return false;
    if (source.isEmpty) return true;
    final idx = (targetIndex ?? 0).clamp(0, source.length - 1);
    final selected = source[idx];

    if (_room != null &&
        idx < _room!.queue.length &&
        _room!.queue[idx].songId == selected.id) {
      if (!canControlPlayback) {
        _showPlaybackDenied();
        return true;
      }
      _sendWs({'type': 'playback_jump', 'index': idx, 'auto_play': true});
      return true;
    }

    if (!canEditQueue) {
      _showQueueDenied();
      return true;
    }
    final wasEmpty = _room?.queue.isEmpty ?? true;
    _sendWs({
      'type': 'queue_add',
      'play_next': !wasEmpty,
      'tracks': [JamTrackInputDto.fromMetadata(selected).toJson()],
    });
    if (canControlPlayback && !wasEmpty) {
      _sendWs({'type': 'playback_next'});
    } else if (!canControlPlayback) {
      showCenterMessage('Added to Jam queue');
    }
    return true;
  }

  // MARK: - WebSocket Stream & Reconciliation

  Future<void> _openWebSocket(
    JamSessionCredentialsDto creds, {
    required bool applyInitialSnapshot,
  }) async {
    _closeSocketOnly();
    _clockSamples.clear();

    final wsBase = _baseUrl.replaceFirst(RegExp(r'^http', caseSensitive: false), 'ws');
    final relPath = creds.wsPath.startsWith('/') ? creds.wsPath : '/${creds.wsPath}';
    final uri = Uri.parse('$wsBase$relPath').replace(
      queryParameters: {'token': creds.participantToken},
    );

    try {
      final ws = await WebSocket.connect(
        uri.toString(),
        headers: _apiKey.isNotEmpty ? {'X-API-Key': _apiKey} : null,
      ).timeout(const Duration(seconds: 12));
      _ws = ws;
      _isConnected = true;
      _isConnecting = false;
      _isReconnecting = false;
      notifyListeners();

      // 3 quick NTP samples + 25s heartbeat keepalive
      _sendClockPing();
      _initPingTimers.add(Timer(const Duration(milliseconds: 350), _sendClockPing));
      _initPingTimers.add(Timer(const Duration(milliseconds: 700), _sendClockPing));
      _heartbeatTimer = Timer.periodic(
        const Duration(seconds: 25),
        (_) => _sendClockPing(),
      );
      _driftTimer = Timer.periodic(
        const Duration(seconds: 4),
        (_) => _checkDrift(),
      );

      if (applyInitialSnapshot) {
        await _applyRemoteRoom(creds.room, action: 'join', actorId: null);
      }

      _wsSub = ws.listen(
        (raw) => _handleInboundRaw(raw),
        onError: (err) {
          logger.output('[JamBridge] WS error: $err');
        },
        onDone: () {
          _isConnected = false;
          notifyListeners();
          if (!_isIntentionallyLeaving && _credentials != null) {
            _attemptReconnect(_credentials!);
          }
        },
      );
    } catch (e) {
      _isConnecting = false;
      _isConnected = false;
      _lastError = e.toString();
      notifyListeners();
    }
  }

  void _handleInboundRaw(dynamic raw) {
    if (raw is! String) return;
    Map<String, dynamic> msg;
    try {
      final decoded = jsonDecode(raw);
      if (decoded is! Map) return;
      msg = Map<String, dynamic>.from(decoded);
    } catch (_) {
      return;
    }

    final type = (msg['type'] ?? '').toString();
    switch (type) {
      case 'clock_pong':
        final t1 = (msg['client_send_ms'] as num?)?.toInt();
        final t2 = (msg['server_recv_ms'] as num?)?.toInt();
        final t3 = (msg['server_send_ms'] as num?)?.toInt();
        if (t1 != null && t2 != null && t3 != null) {
          final t4 = DateTime.now().millisecondsSinceEpoch;
          final sample = JamClockMath.computeOffsetMs(
            t1ClientSend: t1,
            t2ServerRecv: t2,
            t3ServerSend: t3,
            t4ClientRecv: t4,
          );
          _clockSamples.add(sample);
          if (_clockSamples.length > 7) _clockSamples.removeAt(0);
          _clockOffsetMs = JamClockMath.median(_clockSamples);
          _hasCalibratedClock = true;
          notifyListeners();
        }
        return;

      case 'welcome':
        if (msg['room'] is Map) {
          final snap = JamRoomSnapshotDto.fromJson(
            Map<String, dynamic>.from(msg['room'] as Map),
          );
          _room = snap;
          _isConnected = true;
          _isConnecting = false;
          _isReconnecting = false;
          notifyListeners();
          if (_suppressNextWelcomeApply) {
            _suppressNextWelcomeApply = false;
            if (snap.stateVersion > _lastAppliedStateVersion) {
              _lastAppliedStateVersion = snap.stateVersion;
            }
            _lastAppliedTrackUid = snap.currentTrack?.uid;
          } else {
            _applyRemoteRoom(snap, action: 'welcome', actorId: null);
          }
        }
        return;

      case 'room_state':
        if (msg['room'] is Map) {
          final snap = JamRoomSnapshotDto.fromJson(
            Map<String, dynamic>.from(msg['room'] as Map),
          );
          _room = snap;
          notifyListeners();
          _applyRemoteRoom(
            snap,
            action: msg['action']?.toString(),
            actorId: msg['actor_id']?.toString(),
          );
        }
        return;

      case 'participant_joined':
        if (msg['room'] is Map) {
          final snap = JamRoomSnapshotDto.fromJson(
            Map<String, dynamic>.from(msg['room'] as Map),
          );
          _room = snap;
          notifyListeners();
          final p = msg['participant'];
          if (p is Map && p['id']?.toString() != _credentials?.participantId) {
            showCenterMessage('${p['name'] ?? 'Guest'} joined the Jam');
          }
        }
        return;

      case 'reaction':
        final emoji = (msg['emoji'] ?? '').toString();
        final fromName = (msg['from_name'] ?? 'Guest').toString();
        if (emoji.isNotEmpty) {
          _lastReaction = JamReactionBanner(
            emoji,
            fromName,
            DateTime.now().millisecondsSinceEpoch,
          );
          notifyListeners();
          _reactionTimer?.cancel();
          _reactionTimer = Timer(const Duration(seconds: 3), () {
            _lastReaction = null;
            notifyListeners();
          });
        }
        return;

      case 'kicked':
        _isIntentionallyLeaving = true;
        final reason = (msg['reason'] ?? 'Removed by host').toString();
        _resetSession();
        _lastError = reason;
        notifyListeners();
        showCenterMessage('You were removed from the Jam');
        return;

      case 'room_ended':
        _isIntentionallyLeaving = true;
        final endedBy = (msg['ended_by'] ?? 'Host').toString();
        _resetSession();
        showCenterMessage('Jam ended by $endedBy');
        return;

      case 'error':
        _lastError = (msg['message'] ?? 'Server error').toString();
        notifyListeners();
        return;
    }
  }

  Future<void> _attemptReconnect(JamSessionCredentialsDto creds) async {
    if (_isReconnecting) return;
    _isReconnecting = true;
    notifyListeners();

    const delays = [2, 4, 8, 12, 15];
    for (final sec in delays) {
      if (_isIntentionallyLeaving || _credentials?.code != creds.code) {
        _isReconnecting = false;
        notifyListeners();
        return;
      }
      await Future.delayed(Duration(seconds: sec));
      if (_isIntentionallyLeaving) {
        _isReconnecting = false;
        notifyListeners();
        return;
      }
      try {
        String myName = _displayName.isEmpty ? 'Guest' : _displayName;
        final participants = _room?.participants ?? const [];
        for (final p in participants) {
          if (p.id == creds.participantId) {
            myName = p.name;
            break;
          }
        }
        final refreshed = await _postJoin(
          creds.code,
          myName,
          participantToken: creds.participantToken,
        );
        _credentials = refreshed;
        _room = refreshed.room;
        await _openWebSocket(refreshed, applyInitialSnapshot: true);
        return;
      } on JamBridgeException catch (e) {
        if (e.statusCode == 404) {
          _resetSession();
          showCenterMessage('Jam room expired');
          return;
        }
      } catch (e) {
        logger.output('[JamBridge] reconnect retry error: $e');
      }
    }

    _isReconnecting = false;
    _lastError = 'Lost connection to JamBridge server.';
    notifyListeners();
  }

  Future<void> _applyRemoteRoom(
    JamRoomSnapshotDto snapshot, {
    required String? action,
    required String? actorId,
  }) async {
    if (snapshot.stateVersion < _lastAppliedStateVersion &&
        action != 'welcome' &&
        action != 'join') {
      return;
    }
    _lastAppliedStateVersion = snapshot.stateVersion;

    final shouldPlay =
        snapshot.mode == JamMode.syncedListen ||
        _credentials?.participantId == snapshot.hostId;

    // Ignore self-echo of our own play/pause/seek to keep local playback buttery smooth.
    final isOwnEcho =
        actorId != null &&
        actorId == _credentials?.participantId &&
        shouldPlay &&
        (action == 'playback_play' ||
            action == 'playback_pause' ||
            action == 'playback_seek');
    if (isOwnEcho) return;

    isApplyingRemoteState = true;
    try {
      if (!shouldPlay) {
        if (isPlayingNotifier.value) {
          await audioHandler.pause();
        }
        return;
      }

      if (snapshot.queue.isEmpty ||
          snapshot.currentIndex < 0 ||
          snapshot.currentIndex >= snapshot.queue.length) {
        if (isPlayingNotifier.value) {
          await audioHandler.pause();
        }
        _lastAppliedTrackUid = null;
        return;
      }

      final targetTrack = snapshot.queue[snapshot.currentIndex];
      final targetQueue = snapshot.queue.map((t) => t.resolveMetadata()).toList();
      final expectedMs = snapshot.playback.expectedPositionMs(_clockOffsetMs);
      final currentSong = currentSongNotifier.value;
      final trackChanged =
          (_lastAppliedTrackUid != targetTrack.uid) ||
          (currentSong?.id != targetTrack.songId);

      if (trackChanged) {
        _lastAppliedTrackUid = targetTrack.uid;
        _lastTrackStartAt = DateTime.now();
        await audioHandler.applyJamTrackLoad(
          queue: targetQueue,
          index: snapshot.currentIndex,
          startPosition: Duration(milliseconds: expectedMs),
          shouldPlay: snapshot.playback.isPlaying,
        );
      } else {
        // Same track: update queue in place without interrupting audio
        playQueue = targetQueue;
        audioHandler.currentIndex = snapshot.currentIndex;

        if (snapshot.playback.isPlaying && !isPlayingNotifier.value) {
          _lastTrackStartAt = DateTime.now();
          await audioHandler.play();
        } else if (!snapshot.playback.isPlaying && isPlayingNotifier.value) {
          await audioHandler.pause();
        }

        if (action == 'playback_seek') {
          await audioHandler.seek(Duration(milliseconds: expectedMs));
          _lastRemoteSeekAt = DateTime.now();
        } else if (_hasCalibratedClock &&
            snapshot.playback.isPlaying &&
            isPlayingNotifier.value &&
            audioHandler.getPosition().inMilliseconds > 1000 &&
            DateTime.now().difference(_lastTrackStartAt).inSeconds >= 3) {
          final localMs = audioHandler.getPosition().inMilliseconds;
          if (JamClockMath.shouldCorrectDrift(
            localPosMs: localMs,
            expectedPosMs: expectedMs,
            thresholdMs: 1200,
          )) {
            await audioHandler.seek(Duration(milliseconds: expectedMs));
            _lastRemoteSeekAt = DateTime.now();
          }
        }
      }
    } finally {
      isApplyingRemoteState = false;
    }
  }

  Future<void> _checkDrift() async {
    final r = _room;
    if (!_isConnected ||
        !_hasCalibratedClock ||
        !shouldPlayLocally ||
        r == null ||
        r.mode != JamMode.syncedListen ||
        r.onlineCount < 2 ||
        !r.playback.isPlaying ||
        !isPlayingNotifier.value ||
        loadingSong) {
      return;
    }
    final localMs = audioHandler.getPosition().inMilliseconds;
    if (localMs < 1500) return;
    final now = DateTime.now();
    if (now.difference(_lastTrackStartAt).inSeconds < 5 ||
        now.difference(_lastRemoteSeekAt).inSeconds < 8) {
      return;
    }
    final expectedMs = r.playback.expectedPositionMs(_clockOffsetMs);
    final durMs = r.currentTrack?.durationMs ?? 0;
    if (durMs > 0 && expectedMs >= durMs - 1500) return;

    if (JamClockMath.shouldCorrectDrift(
      localPosMs: localMs,
      expectedPosMs: expectedMs,
      thresholdMs: 1200,
    )) {
      isApplyingRemoteState = true;
      try {
        await audioHandler.seek(Duration(milliseconds: expectedMs));
        _lastRemoteSeekAt = DateTime.now();
      } finally {
        isApplyingRemoteState = false;
      }
    }
  }

  void _sendClockPing() {
    _sendWs({
      'type': 'clock_ping',
      'client_send_ms': DateTime.now().millisecondsSinceEpoch,
    });
  }

  void _sendWs(Map<String, dynamic> payload) {
    final socket = _ws;
    if (socket != null && socket.readyState == WebSocket.open) {
      socket.add(jsonEncode(payload));
    }
  }

  void _closeSocketOnly() {
    for (final t in _initPingTimers) {
      t.cancel();
    }
    _initPingTimers.clear();
    _heartbeatTimer?.cancel();
    _heartbeatTimer = null;
    _driftTimer?.cancel();
    _driftTimer = null;
    _wsSub?.cancel();
    _wsSub = null;
    try {
      _ws?.close();
    } catch (_) {}
    _ws = null;
  }

  void _resetSession() {
    _closeSocketOnly();
    _reactionTimer?.cancel();
    _reactionTimer = null;
    _credentials = null;
    _room = null;
    _isConnecting = false;
    _isConnected = false;
    _isReconnecting = false;
    _suppressNextWelcomeApply = false;
    _hasCalibratedClock = false;
    _lastReaction = null;
    _lastAppliedStateVersion = 0;
    _lastAppliedTrackUid = null;
    notifyListeners();
  }

  void _showPlaybackDenied() {
    showCenterMessage('Only the host can control playback in this Jam');
  }

  void _showQueueDenied() {
    showCenterMessage('Only the host can edit the queue in this Jam');
  }

  JamBridgeException _httpError(http.Response resp) {
    if (resp.statusCode == 401) {
      return const JamBridgeException(
        'JamBridge API key rejected (HTTP 401).',
        statusCode: 401,
      );
    }
    if (resp.statusCode == 404) {
      return const JamBridgeException(
        'Jam room not found or expired.',
        statusCode: 404,
      );
    }
    if (resp.statusCode == 409) {
      return const JamBridgeException('This Jam room is full.', statusCode: 409);
    }
    return JamBridgeException(
      'HTTP ${resp.statusCode}: ${resp.body}',
      statusCode: resp.statusCode,
    );
  }

  Future<void> _persistConfig() async {
    await _configFile.create(recursive: true);
    await _configFile.writeAsString(
      jsonEncode({'baseUrl': _baseUrl, 'displayName': _displayName}),
    );
  }

  Future<String?> _safeSecureRead(String key) async {
    try {
      return await _secureStorage.read(key: key);
    } catch (e) {
      logger.output('[JamBridge] secure read failed: $e');
      return null;
    }
  }

  Future<void> _safeSecureWrite(String key, String value) async {
    try {
      await _secureStorage.write(key: key, value: value);
    } catch (e) {
      logger.output('[JamBridge] secure write failed: $e');
    }
  }

  Future<void> _safeSecureDelete(String key) async {
    try {
      await _secureStorage.delete(key: key);
    } catch (e) {
      logger.output('[JamBridge] secure delete failed: $e');
    }
  }
}
