import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:http/http.dart' as http;
import 'package:sylvakru/base/app.dart';
import 'package:sylvakru/base/audio_handler.dart';
import 'package:sylvakru/base/data/library.dart';
import 'package:sylvakru/base/my_audio_metadata.dart';
import 'package:sylvakru/base/services/interaction.dart';
import 'package:sylvakru/base/services/jam_bridge_models.dart';
import 'package:sylvakru/base/services/logger.dart';
import 'package:sylvakru/base/services/navidrome_client.dart';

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
  int _applyGeneration = 0;
  DateTime _lastSyncAt = DateTime.fromMillisecondsSinceEpoch(0);
  int _localSeekLeadMs = 220;
  int _proxySeekLeadMs = 380;
  bool _currentTrackUsesProxy = false;
  int _driftTickCounter = 0;

  int get _activeSeekLeadMs =>
      _currentTrackUsesProxy ? _proxySeekLeadMs : _localSeekLeadMs;

  void _updateActiveSeekLead(int nextLeadMs) {
    final clamped = nextLeadMs.clamp(60, 950);
    if (_currentTrackUsesProxy) {
      _proxySeekLeadMs = clamped;
    } else {
      _localSeekLeadMs = clamped;
    }
  }

  /// Lightweight badge notifier so full-screen shader/blur views (PlayBar, LyricsPage, Sidebar)
  /// ONLY rebuild when active state, online count, or room code changes — never on pings, seeks, or queue edits.
  final ValueNotifier<({bool active, int count, String code})> badgeNotifier =
      ValueNotifier((active: false, count: 0, code: ''));

  WebSocket? _ws;
  StreamSubscription? _wsSub;
  Timer? _heartbeatTimer;
  Timer? _driftTimer;
  Timer? _postOpenSyncTimer;
  Timer? _seekCalibrateTimer;
  Timer? _streamRetryTimer;
  Timer? _reactionTimer;
  final List<Timer> _initPingTimers = [];
  final List<JamClockSample> _clockSamples = [];
  final Map<String, String> _uidByMediaId = {};
  String? _retryTrackUid;
  int _retryCountForUid = 0;

  void _rebuildMediaIndex() {
    _uidByMediaId.clear();
    final r = _room;
    if (r == null) return;
    void indexTrack(JamTrackDto t) {
      if (t.uid.isEmpty) return;
      if (t.songId.isNotEmpty) {
        _uidByMediaId[t.songId] = t.uid;
      }
      if (t.coverArtId != null && t.coverArtId!.isNotEmpty) {
        _uidByMediaId[t.coverArtId!] = t.uid;
      }
    }

    for (final t in r.suggestions) {
      indexTrack(t);
    }
    for (final t in r.history) {
      indexTrack(t);
    }
    for (final t in r.queue) {
      indexTrack(t);
    }
  }

  void _syncBadge() {
    _rebuildMediaIndex();
    final next = (
      active: isActive,
      count: _room?.onlineCount ?? 0,
      code: _room?.code ?? '',
    );
    if (badgeNotifier.value != next) {
      badgeNotifier.value = next;
    }
  }

  @override
  void notifyListeners() {
    _syncBadge();
    super.notifyListeners();
  }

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
        : audioHandler.getInterpolatedPositionMs().clamp(0, 86400000);
    final playing = initialTracks.isNotEmpty && isPlayingNotifier.value;

    try {
      final tReqStart = DateTime.now().millisecondsSinceEpoch;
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
      final tReqEnd = DateTime.now().millisecondsSinceEpoch;
      if (resp.statusCode != 200) {
        throw _httpError(resp);
      }
      final creds = JamSessionCredentialsDto.fromJson(
        jsonDecode(resp.body) as Map<String, dynamic>,
      );
      _seedClockFromRest(creds.room.serverTimeMs, tReqStart, tReqEnd);
      _credentials = creds;
      _room = creds.room;
      _rebuildMediaIndex();
      _lastAppliedStateVersion = creds.room.stateVersion;
      _lastAppliedTrackUid = creds.room.currentTrack?.uid;
      _suppressNextWelcomeApply = true;
      await _openWebSocket(creds, applyInitialSnapshot: false);
      sendDiag('jam_started', data: {'code': creds.code, 'q_len': creds.room.queue.length});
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
      _rebuildMediaIndex();
      _lastAppliedStateVersion = 0;
      _lastAppliedTrackUid = null;
      _suppressNextWelcomeApply = false;
      await _openWebSocket(creds, applyInitialSnapshot: true);
      sendDiag('jam_joined', data: {'code': creds.code, 'q_len': creds.room.queue.length});
      showCenterMessage('Joined Jam — ${creds.room.name}');
    } catch (e) {
      _lastError = e.toString();
      _isConnecting = false;
      notifyListeners();
    }
  }

  void _seedClockFromRest(int serverTimeMs, int t1Ms, int t4Ms) {
    if (serverTimeMs <= 0) return;
    final midLocal = (t1Ms + t4Ms) ~/ 2;
    _clockOffsetMs = serverTimeMs - midLocal;
    _hasCalibratedClock = true;
  }

  Future<JamSessionCredentialsDto> _postJoin(
    String cleanCode,
    String name, {
    String? participantToken,
  }) async {
    final tReqStart = DateTime.now().millisecondsSinceEpoch;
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
    final tReqEnd = DateTime.now().millisecondsSinceEpoch;
    if (resp.statusCode != 200) {
      throw _httpError(resp);
    }
    final creds = JamSessionCredentialsDto.fromJson(
      jsonDecode(resp.body) as Map<String, dynamic>,
    );
    _seedClockFromRest(creds.room.serverTimeMs, tReqStart, tReqEnd);
    return creds;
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
    if (shouldPlayLocally) {
      audioHandler.togglePlay();
      return;
    }
    final posMs = _room!.playback.expectedPositionMs(_clockOffsetMs);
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

  void requestSuggestSongs(List<MyAudioMetadata> songs) {
    if (!isActive || songs.isEmpty) return;
    _sendWs({
      'type': 'suggest_add',
      'tracks': songs.map((s) => JamTrackInputDto.fromMetadata(s).toJson()).toList(),
    });
    showCenterMessage(
      songs.length == 1
          ? 'Sugerencia enviada al anfitrión'
          : '${songs.length} sugerencias enviadas',
    );
  }

  void requestAcceptSuggestion(String uid, {bool playNext = false}) {
    if (!isHost) return;
    _sendWs({'type': 'suggest_accept', 'uid': uid, 'play_next': playNext});
  }

  void requestRejectSuggestion(String uid) {
    if (!isActive) return;
    _sendWs({'type': 'suggest_reject', 'uid': uid});
  }

  void requestAddHistoryTrack(
    JamHistoryEntryDto entry, {
    bool playNext = false,
  }) {
    if (!isActive) return;
    final localSong = library.id2Song[entry.songId];
    final payload = localSong != null
        ? JamTrackInputDto.fromMetadata(localSong).toJson()
        : {
            'song_id': entry.songId,
            'title': entry.title,
            'artist': entry.artist,
            'album': entry.album,
            'duration_ms': entry.durationMs,
            'cover_art_id': entry.coverArtId,
          };
    if (canEditQueue) {
      _sendWs({
        'type': 'queue_add',
        'play_next': playNext,
        'tracks': [payload],
      });
      showCenterMessage(
        playNext ? 'Agregada como siguiente' : 'Agregada a la cola del Jam',
      );
    } else {
      _sendWs({
        'type': 'suggest_add',
        'tracks': [payload],
      });
      showCenterMessage('Sugerencia enviada al anfitrión');
    }
  }

  String _appendApiKeyParam(String url) {
    final key = _apiKey.trim();
    if (key.isEmpty) return url;
    return '$url&api_key=${Uri.encodeQueryComponent(key)}';
  }

  String? proxyStreamUrlFor(String uid, {String format = 'jam_mp3'}) {
    final creds = _credentials;
    if (_baseUrl.isEmpty || creds == null || uid.isEmpty) return null;
    final tok = Uri.encodeQueryComponent(creds.participantToken);
    final fmt = Uri.encodeQueryComponent(format);
    return _appendApiKeyParam(
      '$_baseUrl/v1/rooms/${creds.code}/stream/$uid?token=$tok&format=$fmt',
    );
  }

  String? proxyCoverUrlFor(String uid, {int size = 300}) {
    final creds = _credentials;
    if (_baseUrl.isEmpty || creds == null || uid.isEmpty) return null;
    final tok = Uri.encodeQueryComponent(creds.participantToken);
    return _appendApiKeyParam(
      '$_baseUrl/v1/rooms/${creds.code}/cover/$uid?token=$tok&size=$size',
    );
  }

  String? proxyLyricsUrlFor(String uid) {
    final creds = _credentials;
    if (_baseUrl.isEmpty || creds == null || uid.isEmpty) return null;
    final tok = Uri.encodeQueryComponent(creds.participantToken);
    return _appendApiKeyParam(
      '$_baseUrl/v1/rooms/${creds.code}/lyrics/$uid?token=$tok',
    );
  }

  /// Sends structured client telemetry to JamBridge (`/data/jambridge_diag.jsonl`) via WS or HTTP fallback.
  void sendDiag(
    String event, {
    String level = 'info',
    Map<String, dynamic>? data,
  }) {
    if (_baseUrl.isEmpty) return;
    final socket = _ws;
    if (socket != null && socket.readyState == WebSocket.open) {
      socket.add(
        jsonEncode({
          'type': 'client_log',
          'event': event,
          'level': level,
          if (data != null) 'data': data,
        }),
      );
      return;
    }
    unawaited(
      http
          .post(
            Uri.parse('$_baseUrl/v1/diag'),
            headers: _headers(),
            body: jsonEncode({
              'source': 'client:${currentJamDeviceType()}',
              'event': event,
              'level': level,
              'room': _credentials?.code,
              'pid': _credentials?.participantId,
              'device': '${currentJamDeviceType()}:$_displayName',
              if (data != null) 'data': data,
            }),
          )
          .timeout(const Duration(seconds: 5))
          .then((_) {}, onError: (_) {}),
    );
  }

  String? resolveUidForMediaId(String mediaId) => _uidByMediaId[mediaId];

  Future<Uint8List?> fetchProxyCoverBytesForId(
    String pictureId, {
    int size = 600,
  }) async {
    if (!isActive || pictureId.isEmpty) return null;
    final uid = _uidByMediaId[pictureId];
    if (uid == null) {
      sendDiag(
        'cover_uid_miss',
        level: 'warn',
        data: {'picture_id': pictureId, 'map_size': _uidByMediaId.length},
      );
      return null;
    }
    final url = proxyCoverUrlFor(uid, size: size);
    if (url == null) return null;
    try {
      final resp = await http
          .get(Uri.parse(url), headers: proxyHeaders)
          .timeout(const Duration(seconds: 10));
      if (resp.statusCode == 200 && resp.bodyBytes.isNotEmpty) {
        sendDiag(
          'cover_proxy_ok',
          data: {'picture_id': pictureId, 'uid': uid, 'bytes': resp.bodyBytes.length},
        );
        return resp.bodyBytes;
      }
      sendDiag(
        'cover_proxy_http_err',
        level: 'warn',
        data: {'picture_id': pictureId, 'uid': uid, 'status': resp.statusCode},
      );
    } catch (e) {
      logger.output('[JamBridge] proxy cover error: $e');
      sendDiag(
        'cover_proxy_exc',
        level: 'error',
        data: {'picture_id': pictureId, 'uid': uid, 'err': e.toString()},
      );
    }
    return null;
  }

  Future<String> fetchProxyLyricsLrc(String songId) async {
    if (!isActive || songId.isEmpty) return '';
    final uid = _uidByMediaId[songId];
    if (uid == null) {
      sendDiag('lyrics_uid_miss', level: 'warn', data: {'song_id': songId});
      return '';
    }
    final url = proxyLyricsUrlFor(uid);
    if (url == null) return '';
    try {
      final resp = await http
          .get(Uri.parse(url), headers: proxyHeaders)
          .timeout(const Duration(seconds: 10));
      if (resp.statusCode != 200) {
        sendDiag(
          'lyrics_proxy_http_err',
          level: 'warn',
          data: {'song_id': songId, 'uid': uid, 'status': resp.statusCode},
        );
        return '';
      }
      final decoded = jsonDecode(resp.body);
      if (decoded is! Map) return '';
      final structured = decoded['structured_lyrics'];
      if (structured is List && structured.isNotEmpty) {
        final lrc = structuredLyricsToLrc(structured);
        if (lrc.trim().isNotEmpty) {
          sendDiag(
            'lyrics_proxy_ok',
            data: {'song_id': songId, 'uid': uid, 'kind': 'structured', 'chars': lrc.length},
          );
          return lrc;
        }
      }
      final plain = decoded['lyrics_value']?.toString() ?? '';
      sendDiag(
        'lyrics_proxy_ok',
        data: {'song_id': songId, 'uid': uid, 'kind': 'plain', 'chars': plain.length},
      );
      return plain;
    } catch (e) {
      logger.output('[JamBridge] proxy lyrics error: $e');
      sendDiag(
        'lyrics_proxy_exc',
        level: 'error',
        data: {'song_id': songId, 'uid': uid, 'err': e.toString()},
      );
      return '';
    }
  }

  /// Auto-heals transient Cloudflare Tunnel / HTTP stream drops on the guest (max 2 retries per track).
  void notifyStreamFailure({String reason = 'unknown'}) {
    sendDiag(
      'stream_failure',
      level: 'error',
      data: {
        'reason': reason,
        'uid': _room?.currentTrack?.uid,
        'pos_ms': audioHandler.getPosition().inMilliseconds,
        'dur_ms': audioHandler.getCurrentDuration().inMilliseconds,
      },
    );
    if (!isActive || !_isConnected || !shouldPlayLocally) {
      return;
    }
    final r = _room;
    final cur = r?.currentTrack;
    if (r == null || cur == null || !r.playback.isPlaying) return;
    if (_retryTrackUid != cur.uid) {
      _retryTrackUid = cur.uid;
      _retryCountForUid = 0;
    }
    if (_retryCountForUid >= 3) return;
    _retryCountForUid++;
    final attemptNum = _retryCountForUid;
    final retryDelayMs = attemptNum == 1 ? 700 : (attemptNum == 2 ? 1200 : 1500);
    _streamRetryTimer?.cancel();
    _streamRetryTimer = Timer(
      Duration(milliseconds: retryDelayMs),
      () {
        _streamRetryTimer = null;
        final latest = _room;
        if (!isActive ||
            !_isConnected ||
            latest == null ||
            latest.currentTrack?.uid != cur.uid) {
          return;
        }
        sendDiag(
          'stream_retry',
          level: 'warn',
          data: {
            'uid': cur.uid,
            'attempt': attemptNum,
            'fallback_fmt': attemptNum >= 3 ? 'raw' : 'jam_mp3',
          },
        );
        _lastAppliedTrackUid = null;
        unawaited(
          _applyRemoteRoom(latest, action: 'retry_stream', actorId: null),
        );
      },
    );
  }

  Map<String, String>? get proxyHeaders =>
      _apiKey.isNotEmpty ? {'X-API-Key': _apiKey} : null;

  // MARK: - Authoritative Local AudioHandler Interceptors

  /// Event-driven JamBridge model:
  /// When [shouldPlayLocally] is true, play/pause/seek execute immediately on the local player (0ms lag)
  /// while broadcasting exact `position_ms` to peers, and we ignore our own echo to avoid double-seek stutters.
  bool interceptLocalPlay() {
    if (!isActive || !_isConnected || isApplyingRemoteState) return false;
    if (!canControlPlayback) {
      _showPlaybackDenied();
      return true;
    }
    _postOpenSyncTimer?.cancel();
    _postOpenSyncTimer = null;
    _seekCalibrateTimer?.cancel();
    _seekCalibrateTimer = null;
    final nowMs = DateTime.now().millisecondsSinceEpoch;
    final posMs = shouldPlayLocally
        ? audioHandler.getInterpolatedPositionMs().clamp(0, 86400000)
        : (_room?.playback.expectedPositionMs(_clockOffsetMs) ?? 0);
    _sendWs({
      'type': 'playback_play',
      'position_ms': posMs,
      if (_hasCalibratedClock) 'client_server_time_ms': nowMs + _clockOffsetMs,
    });
    _lastSyncAt = DateTime.now();
    return !shouldPlayLocally;
  }

  bool interceptLocalPause() {
    if (!isActive || !_isConnected || isApplyingRemoteState) return false;
    if (!canControlPlayback) {
      _showPlaybackDenied();
      return true;
    }
    _postOpenSyncTimer?.cancel();
    _postOpenSyncTimer = null;
    _seekCalibrateTimer?.cancel();
    _seekCalibrateTimer = null;
    final posMs = shouldPlayLocally
        ? audioHandler.getInterpolatedPositionMs().clamp(0, 86400000)
        : (_room?.playback.expectedPositionMs(_clockOffsetMs) ?? 0);
    _sendWs({'type': 'playback_pause', 'position_ms': posMs});
    _lastSyncAt = DateTime.now();
    return !shouldPlayLocally;
  }

  bool interceptLocalSeek(Duration position) {
    if (!isActive || !_isConnected || isApplyingRemoteState) return false;
    if (!canControlPlayback) {
      _showPlaybackDenied();
      return true;
    }
    _postOpenSyncTimer?.cancel();
    _postOpenSyncTimer = null;
    _seekCalibrateTimer?.cancel();
    _seekCalibrateTimer = null;
    final nowMs = DateTime.now().millisecondsSinceEpoch;
    _sendWs({
      'type': 'playback_seek',
      'position_ms': position.inMilliseconds.clamp(0, 86400000),
      if (_hasCalibratedClock) 'client_server_time_ms': nowMs + _clockOffsetMs,
    });
    _lastSyncAt = DateTime.now();
    return !shouldPlayLocally;
  }

  void _broadcastHostSpeakerAnchor(int localPosMs, {required String reason}) {
    if (!isActive || !_isConnected || !isHost) return;
    final nowMs = DateTime.now().millisecondsSinceEpoch;
    final safePos = localPosMs.clamp(0, 86400000);
    _sendWs({
      'type': 'playback_play',
      'position_ms': safePos,
      if (_hasCalibratedClock) 'client_server_time_ms': nowMs + _clockOffsetMs,
    });
    _lastSyncAt = DateTime.now();
    sendDiag(
      'host_anchor_broadcast',
      data: {
        'reason': reason,
        'uid': _room?.currentTrack?.uid,
        'pos_ms': safePos,
        'ntp_ms': _clockOffsetMs,
      },
    );
  }

  bool interceptLocalSkipToNext() {
    if (!isActive || !_isConnected || isApplyingRemoteState) return false;
    if (!canControlPlayback) {
      _showPlaybackDenied();
      return true;
    }
    _sendWs({'type': 'playback_next'});
    return true;
  }

  bool interceptLocalSkipToPrevious() {
    if (!isActive || !_isConnected || isApplyingRemoteState) return false;
    if (!canControlPlayback) {
      _showPlaybackDenied();
      return true;
    }
    _sendWs({'type': 'playback_prev'});
    return true;
  }

  bool interceptLocalTrackCompleted() {
    if (!isActive || !_isConnected || isApplyingRemoteState) return false;
    final uid = _room?.currentTrack?.uid;
    if (uid == null || uid.isEmpty) return false;
    _sendWs({'type': 'track_ended', 'uid': uid});
    return true;
  }

  bool interceptLocalAddSong(MyAudioMetadata song, {required bool playNext}) {
    if (!isActive || !_isConnected || isApplyingRemoteState) return false;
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
    if (!isActive || !_isConnected || isApplyingRemoteState) return false;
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
    if (!isActive || !_isConnected || isApplyingRemoteState) return false;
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

      // 3 calm initial NTP pings (300ms apart) + 30s keepalive + 12s emergency-only drift watchdog
      _sendClockPing();
      for (int i = 1; i <= 2; i++) {
        _initPingTimers.add(
          Timer(Duration(milliseconds: 300 * i), _sendClockPing),
        );
      }
      _heartbeatTimer = Timer.periodic(
        const Duration(seconds: 30),
        (_) => _sendClockPing(),
      );
      _driftTimer = Timer.periodic(
        const Duration(milliseconds: 3500),
        (_) => _checkDrift(),
      );

      // `welcome` arrives immediately on WS open and triggers the single authoritative initial sync
      // (unless suppressed for a freshly-created host room).
      if (!applyInitialSnapshot) {
        _suppressNextWelcomeApply = true;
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
          final offset = JamClockMath.computeOffsetMs(
            t1ClientSend: t1,
            t2ServerRecv: t2,
            t3ServerSend: t3,
            t4ClientRecv: t4,
          );
          final rtt = JamClockMath.computeRttMs(
            t1ClientSend: t1,
            t2ServerRecv: t2,
            t3ServerSend: t3,
            t4ClientRecv: t4,
          );
          _clockSamples.add(JamClockSample(offsetMs: offset, rttMs: rtt));
          if (_clockSamples.length > 8) _clockSamples.removeAt(0);
          _clockOffsetMs = JamClockMath.pickBestOffsetMs(_clockSamples);
          if (_clockSamples.length >= 2) {
            _hasCalibratedClock = true;
          }
          // Silent update: NEVER call notifyListeners() on clock_pong (prevents UI/shader rebuild storm!)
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
          final prevHostId = _room?.hostId;
          final snap = JamRoomSnapshotDto.fromJson(
            Map<String, dynamic>.from(msg['room'] as Map),
          );
          final action = msg['action']?.toString();
          _room = snap;
          notifyListeners();
          if (action == 'host_transferred' &&
              snap.hostId == _credentials?.participantId &&
              prevHostId != snap.hostId) {
            showCenterMessage('Ahora eres el anfitrión del Jam');
          }
          _applyRemoteRoom(
            snap,
            action: action,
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

    // Cancel any pending post-open catchup or calibration timer and bump generation so superseded loads abort.
    _postOpenSyncTimer?.cancel();
    _postOpenSyncTimer = null;
    _seekCalibrateTimer?.cancel();
    _seekCalibrateTimer = null;
    final gen = ++_applyGeneration;

    final shouldPlay =
        snapshot.mode == JamMode.syncedListen ||
        _credentials?.participantId == snapshot.hostId;

    isApplyingRemoteState = true;
    try {
      if (!shouldPlay) {
        if (isPlayingNotifier.value) {
          await audioHandler.pauseLocalOnly();
        }
        return;
      }

      if (snapshot.queue.isEmpty ||
          snapshot.currentIndex < 0 ||
          snapshot.currentIndex >= snapshot.queue.length) {
        if (isPlayingNotifier.value) {
          await audioHandler.pauseLocalOnly();
        }
        _lastAppliedTrackUid = null;
        return;
      }

      final targetTrack = snapshot.queue[snapshot.currentIndex];
      final targetQueue = snapshot.queue.map((t) => t.resolveMetadata()).toList();
      final anchor = snapshot.playback;
      final currentSong = currentSongNotifier.value;
      final trackChanged =
          (_lastAppliedTrackUid != targetTrack.uid) ||
          (currentSong?.id != targetTrack.songId);

      // Own-echo skip: we already applied play/pause/seek locally in 0ms!
      if (!trackChanged &&
          actorId != null &&
          actorId == _credentials?.participantId &&
          (action == 'playback_play' ||
              action == 'playback_anchor_sync' ||
              action == 'playback_pause' ||
              action == 'playback_seek')) {
        playQueue = targetQueue;
        audioHandler.currentIndex = snapshot.currentIndex;
        _lastSyncAt = DateTime.now();
        return;
      }

      if (trackChanged) {
        _lastAppliedTrackUid = targetTrack.uid;
        if (action != 'retry_stream') {
          _retryTrackUid = targetTrack.uid;
          _retryCountForUid = 0;
        }

        final inLocalLibrary = library.id2Song.containsKey(targetTrack.songId);
        _currentTrackUsesProxy = !inLocalLibrary;
        final useRawFallback =
            action == 'retry_stream' &&
            _retryTrackUid == targetTrack.uid &&
            _retryCountForUid >= 3;
        final proxyFormat = useRawFallback ? 'raw' : 'jam_mp3';
        final proxyUrl = inLocalLibrary
            ? null
            : proxyStreamUrlFor(targetTrack.uid, format: proxyFormat);
        final amHost = _credentials?.participantId == snapshot.hostId;
        final isFreshHostTrack =
            amHost &&
            anchor.anchorPositionMs < 1500 &&
            action != 'welcome' &&
            action != 'join' &&
            action != 'retry_stream';
        final expectedMs = anchor.expectedPositionMs(_clockOffsetMs);
        final maxStartMs = targetTrack.durationMs > 800
            ? targetTrack.durationMs - 500
            : 86400000;
        final leadMs = _activeSeekLeadMs;
        final startMs = (!isFreshHostTrack && expectedMs > 400)
            ? (anchor.isPlaying ? (expectedMs + leadMs) : expectedMs)
                  .clamp(0, maxStartMs)
            : 0;

        sendDiag(
          'track_load',
          data: {
            'uid': targetTrack.uid,
            'song_id': targetTrack.songId,
            'title': targetTrack.title,
            'source': inLocalLibrary
                ? 'local_lib'
                : (useRawFallback ? 'raw_proxy_fallback' : 'jam_mp3_proxy'),
            'start_ms': startMs,
            'expected_ms': expectedMs,
            'lead_ms': leadMs,
            'playing': anchor.isPlaying,
            'host_fresh': isFreshHostTrack,
            'ntp_ms': _clockOffsetMs,
            'action': action,
          },
        );

        await audioHandler.applyJamTrackLoad(
          queue: targetQueue,
          index: snapshot.currentIndex,
          startPosition: Duration(milliseconds: startMs),
          shouldPlay: anchor.isPlaying,
          overrideResource: proxyUrl,
          overrideHeaders: proxyUrl != null ? proxyHeaders : null,
        );
        _lastSyncAt = DateTime.now();

        if (anchor.isPlaying && snapshot.mode == JamMode.syncedListen) {
          _schedulePostOpenCatchup(
            gen: gen,
            trackUid: targetTrack.uid,
            attempt: 1,
            prevLocalMs: -1,
            isFreshHostTrack: isFreshHostTrack,
          );
        }
      } else {
        // Same track: update queue in place without re-opening the stream
        playQueue = targetQueue;
        audioHandler.currentIndex = snapshot.currentIndex;

        final isPlaybackEvent =
            action == 'playback_play' ||
            action == 'playback_anchor_sync' ||
            action == 'playback_pause' ||
            action == 'playback_seek' ||
            action == 'playback_prev' ||
            action == 'welcome' ||
            action == 'join';

        if (!isPlaybackEvent) {
          return;
        }

        final expectedMs = anchor.expectedPositionMs(_clockOffsetMs);

        if (anchor.isPlaying) {
          if (!isPlayingNotifier.value) {
            await audioHandler.playLocalOnly();
          }
          if (gen != _applyGeneration) return;
          final localMs = await audioHandler.getLivePositionMs();
          if (gen != _applyGeneration) return;
          // If the stream is still opening/buffering, re-arm post-open catchup instead of seeking into a frozen decoder!
          if (loadingSong || audioHandler.isBuffering || localMs < 180) {
            if (snapshot.mode == JamMode.syncedListen) {
              _schedulePostOpenCatchup(
                gen: gen,
                trackUid: targetTrack.uid,
                attempt: 1,
                prevLocalMs: -1,
                isFreshHostTrack: false,
              );
            }
            return;
          }
          final freshExpectedMs = anchor.expectedPositionMs(_clockOffsetMs);
          if (action == 'playback_seek' ||
              action == 'playback_prev' ||
              (localMs - freshExpectedMs).abs() >= 150) {
            await _syncedSeek(
              anchor: anchor,
              trackUid: targetTrack.uid,
              durMs: targetTrack.durationMs,
              gen: gen,
              allowFineTune: true,
            );
          }
          _lastSyncAt = DateTime.now();
        } else {
          if (isPlayingNotifier.value) {
            await audioHandler.pauseLocalOnly();
          }
          final localMs = audioHandler.getInterpolatedPositionMs();
          if ((localMs - anchor.anchorPositionMs).abs() > 350) {
            await audioHandler.seekLocalOnly(
              Duration(milliseconds: anchor.anchorPositionMs),
            );
          }
          _lastSyncAt = DateTime.now();
        }
      }
    } finally {
      if (gen == _applyGeneration) {
        isApplyingRemoteState = false;
      }
    }
  }

  /// Waits until `mpv` genuinely starts advancing PCM audio (`localMs >= prevLocalMs + 80`) —
  /// avoiding premature seeks while `state.position` is frozen at `start_ms`!
  /// If this device is the Host starting a fresh track, broadcasts its true hardware speaker anchor;
  /// otherwise aligns once to the room anchor within <100ms.
  void _schedulePostOpenCatchup({
    required int gen,
    required String trackUid,
    required int attempt,
    required int prevLocalMs,
    required bool isFreshHostTrack,
  }) {
    _postOpenSyncTimer?.cancel();
    _postOpenSyncTimer = Timer(const Duration(milliseconds: 300), () async {
      _postOpenSyncTimer = null;
      if (gen != _applyGeneration || !isActive || !shouldPlayLocally) return;
      final r = _room;
      if (r == null ||
          !r.playback.isPlaying ||
          r.currentTrack?.uid != trackUid) {
        return;
      }
      final localMs = await audioHandler.getLivePositionMs();
      if (gen != _applyGeneration || !isActive || !shouldPlayLocally) return;
      final isAdvancing = prevLocalMs >= 0 && (localMs >= prevLocalMs + 60);
      if (loadingSong ||
          audioHandler.isBuffering ||
          !isPlayingNotifier.value ||
          localMs < 120 ||
          !isAdvancing) {
        if (attempt < 45) {
          _schedulePostOpenCatchup(
            gen: gen,
            trackUid: trackUid,
            attempt: attempt + 1,
            prevLocalMs: (!loadingSong && !audioHandler.isBuffering && isPlayingNotifier.value)
                ? localMs
                : -1,
            isFreshHostTrack: isFreshHostTrack,
          );
        }
        return;
      }

      // Host fresh track start: lock the room's clock directly to the Host's exact live speaker!
      if (isFreshHostTrack && isHost) {
        _broadcastHostSpeakerAnchor(localMs, reason: 'track_start');
        return;
      }

      final expectedMs = r.playback.expectedPositionMs(_clockOffsetMs);
      final durMs = r.currentTrack?.durationMs ?? 0;
      if (durMs > 0 && expectedMs >= durMs - 2000) return;
      final diffMs = expectedMs - localMs;
      if (diffMs.abs() >= 130) {
        sendDiag(
          'post_open_catchup',
          data: {
            'uid': trackUid,
            'local_ms': localMs,
            'expected_ms': expectedMs,
            'diff_ms': diffMs,
            'lead_ms': _activeSeekLeadMs,
            'attempt': attempt,
            'did_seek': true,
          },
        );
        isApplyingRemoteState = true;
        try {
          await _syncedSeek(
            anchor: r.playback,
            trackUid: trackUid,
            durMs: durMs,
            gen: gen,
            allowFineTune: true,
          );
          _lastSyncAt = DateTime.now();
        } finally {
          if (gen == _applyGeneration) {
            isApplyingRemoteState = false;
          }
        }
      } else {
        sendDiag(
          'post_open_catchup',
          data: {
            'uid': trackUid,
            'local_ms': localMs,
            'expected_ms': expectedMs,
            'diff_ms': diffMs,
            'lead_ms': _activeSeekLeadMs,
            'attempt': attempt,
            'did_seek': false,
          },
        );
        _lastSyncAt = DateTime.now();
      }
    });
  }

  /// Closed-loop seek that accounts for end-to-end HTTP Range + audio pipeline refill latency (`_activeSeekLeadMs`)
  /// and measures actual post-seek residual error 1.15s later using libmpv's instantaneous `time-pos`.
  Future<void> _syncedSeek({
    required JamPlaybackAnchorDto anchor,
    required String trackUid,
    required int durMs,
    required int gen,
    required bool allowFineTune,
  }) async {
    _seekCalibrateTimer?.cancel();
    _seekCalibrateTimer = null;

    final maxMs = durMs > 800 ? durMs - 500 : 86400000;
    final rawTarget = anchor.expectedPositionMs(_clockOffsetMs) + _activeSeekLeadMs;
    final safeMs = rawTarget.clamp(0, maxMs);
    await audioHandler.seekLocalOnly(Duration(milliseconds: safeMs));
    _lastSyncAt = DateTime.now();

    _seekCalibrateTimer = Timer(const Duration(milliseconds: 1150), () async {
      _seekCalibrateTimer = null;
      if (gen != _applyGeneration || !isActive || !shouldPlayLocally) return;
      final r = _room;
      if (r == null ||
          !r.playback.isPlaying ||
          r.currentTrack?.uid != trackUid ||
          _lastAppliedTrackUid != trackUid ||
          currentSongNotifier.value?.id != r.currentTrack?.songId ||
          loadingSong ||
          audioHandler.isBuffering ||
          !isPlayingNotifier.value) {
        return;
      }
      final nowLocal = await audioHandler.getLivePositionMs();
      if (gen != _applyGeneration || !isActive || !shouldPlayLocally) return;
      // Ignore calibration if position is still frozen right at safeMs (e.g. Range seek still in flight)
      if (nowLocal < 250 || (nowLocal - safeMs).abs() < 60) return;
      final nowExp = r.playback.expectedPositionMs(_clockOffsetMs);
      final residual = nowExp - nowLocal;
      if (residual.abs() < 1800) {
        _updateActiveSeekLead(_activeSeekLeadMs + (residual * 0.65).round());
      }
      final trackDur = r.currentTrack?.durationMs ?? durMs;
      final nearEnd = trackDur > 0 && nowExp >= trackDur - 2200;
      final willFineTune = allowFineTune && !nearEnd && residual.abs() >= 130;
      sendDiag(
        'seek_calibrated',
        data: {
          'uid': trackUid,
          'local_ms': nowLocal,
          'expected_ms': nowExp,
          'residual_ms': residual,
          'lead_ms': _activeSeekLeadMs,
          'proxy': _currentTrackUsesProxy,
          'fine_tune': willFineTune,
        },
      );
      if (willFineTune) {
        isApplyingRemoteState = true;
        try {
          await _syncedSeek(
            anchor: r.playback,
            trackUid: trackUid,
            durMs: trackDur,
            gen: gen,
            allowFineTune: false,
          );
        } finally {
          if (gen == _applyGeneration) {
            isApplyingRemoteState = false;
          }
        }
      }
    });
  }

  Future<void> _checkDrift() async {
    final r = _room;
    final curTrack = r?.currentTrack;
    if (!_isConnected ||
        !_hasCalibratedClock ||
        !shouldPlayLocally ||
        r == null ||
        curTrack == null ||
        _lastAppliedTrackUid != curTrack.uid ||
        currentSongNotifier.value?.id != curTrack.songId ||
        r.mode != JamMode.syncedListen ||
        !r.playback.isPlaying ||
        !isPlayingNotifier.value ||
        loadingSong ||
        audioHandler.isBuffering ||
        isApplyingRemoteState ||
        _postOpenSyncTimer != null ||
        _seekCalibrateTimer != null) {
      return;
    }
    if (DateTime.now().difference(_lastSyncAt).inMilliseconds < 5000) {
      return;
    }

    final localMs = await audioHandler.getLivePositionMs();
    if (!isActive ||
        _room?.currentTrack?.uid != curTrack.uid ||
        _lastAppliedTrackUid != curTrack.uid ||
        currentSongNotifier.value?.id != curTrack.songId ||
        loadingSong ||
        audioHandler.isBuffering ||
        isApplyingRemoteState) {
      return;
    }
    final expectedMs = r.playback.expectedPositionMs(_clockOffsetMs);
    final durMs = curTrack.durationMs;
    if (durMs > 0 && expectedMs >= durMs - 2500) {
      return;
    }
    if (localMs < 1000) return;
    final diffMs = expectedMs - localMs;

    _driftTickCounter++;
    if (_driftTickCounter % 4 == 0) {
      sendDiag(
        'sync_heartbeat',
        data: {
          'uid': curTrack.uid,
          'role': isHost ? 'host' : 'guest',
          'local_ms': localMs,
          'expected_ms': expectedMs,
          'diff_ms': diffMs,
          'lead_ms': _activeSeekLeadMs,
          'ntp_ms': _clockOffsetMs,
        },
      );
    }

    // Host is the authoritative real-world speaker clock: if Host drifted >=120ms,
    // re-anchor the room to Host's exact live speaker (0ms stutter on Host!).
    if (isHost) {
      if (diffMs.abs() >= 120) {
        _broadcastHostSpeakerAnchor(localMs, reason: 'host_drift_reanchor');
      }
      return;
    }

    if (diffMs.abs() < 140) {
      return;
    }

    sendDiag(
      'drift_correction',
      data: {
        'uid': curTrack.uid,
        'local_ms': localMs,
        'expected_ms': expectedMs,
        'diff_ms': diffMs,
        'lead_ms': _activeSeekLeadMs,
      },
    );
    isApplyingRemoteState = true;
    try {
      await _syncedSeek(
        anchor: r.playback,
        trackUid: curTrack.uid,
        durMs: durMs,
        gen: _applyGeneration,
        allowFineTune: diffMs.abs() >= 280,
      );
      _lastSyncAt = DateTime.now();
    } finally {
      isApplyingRemoteState = false;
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
    _postOpenSyncTimer?.cancel();
    _postOpenSyncTimer = null;
    _seekCalibrateTimer?.cancel();
    _seekCalibrateTimer = null;
    _streamRetryTimer?.cancel();
    _streamRetryTimer = null;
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
    _applyGeneration++;
    isApplyingRemoteState = false;
    notifyListeners();
  }

  void _showPlaybackDenied() {
    showCenterMessage('Solo el anfitrión puede controlar la reproducción en este Jam');
  }

  void _showQueueDenied() {
    showCenterMessage('Solo el anfitrión puede editar la cola en este Jam');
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
