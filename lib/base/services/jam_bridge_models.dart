import 'dart:io';

import 'package:audio_tags_lofty/audio_tags_lofty.dart';
import 'package:sylvakru/base/data/library.dart';
import 'package:sylvakru/base/my_audio_metadata.dart';
import 'package:sylvakru/base/services/stream_client.dart';
import 'package:sylvakru/base/utils/metadata_utils.dart';

enum JamMode {
  syncedListen('synced_listen'),
  remoteSpeaker('remote_speaker');

  final String wireValue;
  const JamMode(this.wireValue);

  static JamMode fromWire(String? raw) => values.firstWhere(
    (e) => e.wireValue == raw,
    orElse: () => JamMode.syncedListen,
  );
}

enum JamPermissionMode {
  everyoneControls('everyone_controls'),
  guestsQueueOnly('guests_queue_only'),
  hostOnly('host_only');

  final String wireValue;
  const JamPermissionMode(this.wireValue);

  static JamPermissionMode fromWire(String? raw) => values.firstWhere(
    (e) => e.wireValue == raw,
    orElse: () => JamPermissionMode.everyoneControls,
  );
}

String currentJamDeviceType() {
  if (Platform.isAndroid) return 'android';
  if (Platform.isIOS) return 'ios';
  if (Platform.isMacOS) return 'macos';
  if (Platform.isWindows) return 'windows';
  if (Platform.isLinux) return 'linux';
  return 'unknown';
}

class JamTrackInputDto {
  final String songId;
  final String title;
  final String artist;
  final String? album;
  final int durationMs;
  final String? coverArtId;
  final String? streamU;
  final String? streamT;
  final String? streamS;

  const JamTrackInputDto({
    required this.songId,
    required this.title,
    required this.artist,
    this.album,
    this.durationMs = 0,
    this.coverArtId,
    this.streamU,
    this.streamT,
    this.streamS,
  });

  factory JamTrackInputDto.fromMetadata(MyAudioMetadata song) {
    final artist = getArtist(song).trim();
    String? streamU;
    String? streamT;
    String? streamS;
    if (streamClient != null && library.id2Song.containsKey(song.id)) {
      try {
        final uri = Uri.tryParse(streamClient!.getStreamUrl(song.id));
        final qp = uri?.queryParameters;
        final u = qp?['u']?.trim();
        final t = qp?['t']?.trim();
        final s = qp?['s']?.trim();
        if (u != null &&
            u.isNotEmpty &&
            t != null &&
            t.isNotEmpty &&
            s != null &&
            s.isNotEmpty) {
          streamU = u;
          streamT = t;
          streamS = s;
        }
      } catch (_) {}
    }
    return JamTrackInputDto(
      songId: song.id,
      title: getTitle(song),
      artist: artist.isEmpty ? 'Unknown Artist' : artist,
      album: song.album,
      durationMs: (song.duration?.inMilliseconds ?? 0).clamp(0, 86400000),
      coverArtId: song.coverId ?? song.id,
      streamU: streamU,
      streamT: streamT,
      streamS: streamS,
    );
  }

  Map<String, dynamic> toJson() => {
    'song_id': songId,
    'title': title,
    'artist': artist,
    'album': album,
    'duration_ms': durationMs,
    'cover_art_id': coverArtId,
    if (streamU != null) 'stream_u': streamU,
    if (streamT != null) 'stream_t': streamT,
    if (streamS != null) 'stream_s': streamS,
  };
}

class JamTrackDto {
  final String uid;
  final String songId;
  final String title;
  final String artist;
  final String? album;
  final int durationMs;
  final String? coverArtId;
  final String addedById;
  final String addedByName;
  final int addedAtMs;

  const JamTrackDto({
    required this.uid,
    required this.songId,
    required this.title,
    required this.artist,
    this.album,
    required this.durationMs,
    this.coverArtId,
    required this.addedById,
    required this.addedByName,
    required this.addedAtMs,
  });

  factory JamTrackDto.fromJson(Map<String, dynamic> json) {
    return JamTrackDto(
      uid: (json['uid'] ?? '').toString(),
      songId: (json['song_id'] ?? '').toString(),
      title: (json['title'] ?? 'Unknown').toString(),
      artist: (json['artist'] ?? 'Unknown Artist').toString(),
      album: json['album']?.toString(),
      durationMs: (json['duration_ms'] as num?)?.toInt() ?? 0,
      coverArtId: json['cover_art_id']?.toString(),
      addedById: (json['added_by_id'] ?? '').toString(),
      addedByName: (json['added_by_name'] ?? 'Guest').toString(),
      addedAtMs: (json['added_at_ms'] as num?)?.toInt() ?? 0,
    );
  }

  static final Map<String, MyAudioMetadata> _peerSongCache = {};

  /// Resolves this track in O(1) from Sylvakru's synced library or reuses a cached
  /// streaming metadata entry so `parsedLyrics`, translations, and `picture` persist across room updates.
  MyAudioMetadata resolveMetadata() {
    final existing = library.id2Song[songId];
    if (existing != null) return existing;
    final cached = _peerSongCache[songId];
    if (cached != null) {
      cached.title = title;
      cached.artist = artist;
      cached.album = album;
      if (durationMs > 0) {
        cached.duration = Duration(milliseconds: durationMs);
      }
      if (!cached.picture.isExist && cached.picture.isLoaded) {
        cached.picture.reset();
      }
      return cached;
    }
    if (_peerSongCache.length > 300) {
      _peerSongCache.clear();
    }
    final created = MyAudioMetadata(
      AudioMetadata(
        title: title,
        artist: artist,
        album: album,
        duration: durationMs > 0 ? Duration(milliseconds: durationMs) : null,
      ),
      id: songId,
      coverId: coverArtId ?? songId,
    );
    if (!created.picture.isExist && created.picture.isLoaded) {
      created.picture.reset();
    }
    _peerSongCache[songId] = created;
    return created;
  }
}

class JamHistoryEntryDto extends JamTrackDto {
  final int playedAtMs;

  const JamHistoryEntryDto({
    required super.uid,
    required super.songId,
    required super.title,
    required super.artist,
    super.album,
    required super.durationMs,
    super.coverArtId,
    required super.addedById,
    required super.addedByName,
    required super.addedAtMs,
    required this.playedAtMs,
  });

  factory JamHistoryEntryDto.fromJson(Map<String, dynamic> json) {
    final base = JamTrackDto.fromJson(json);
    return JamHistoryEntryDto(
      uid: base.uid,
      songId: base.songId,
      title: base.title,
      artist: base.artist,
      album: base.album,
      durationMs: base.durationMs,
      coverArtId: base.coverArtId,
      addedById: base.addedById,
      addedByName: base.addedByName,
      addedAtMs: base.addedAtMs,
      playedAtMs: (json['played_at_ms'] as num?)?.toInt() ?? 0,
    );
  }
}

class JamSuggestionDto extends JamTrackDto {
  final int suggestedAtMs;

  const JamSuggestionDto({
    required super.uid,
    required super.songId,
    required super.title,
    required super.artist,
    super.album,
    required super.durationMs,
    super.coverArtId,
    required super.addedById,
    required super.addedByName,
    required super.addedAtMs,
    required this.suggestedAtMs,
  });

  factory JamSuggestionDto.fromJson(Map<String, dynamic> json) {
    final base = JamTrackDto.fromJson(json);
    return JamSuggestionDto(
      uid: base.uid,
      songId: base.songId,
      title: base.title,
      artist: base.artist,
      album: base.album,
      durationMs: base.durationMs,
      coverArtId: base.coverArtId,
      addedById: base.addedById,
      addedByName: base.addedByName,
      addedAtMs: base.addedAtMs,
      suggestedAtMs: (json['suggested_at_ms'] as num?)?.toInt() ?? 0,
    );
  }
}

class JamPlaybackAnchorDto {
  final bool isPlaying;
  final int anchorPositionMs;
  final int anchorServerTimeMs;
  final double playbackRate;

  const JamPlaybackAnchorDto({
    required this.isPlaying,
    required this.anchorPositionMs,
    required this.anchorServerTimeMs,
    this.playbackRate = 1.0,
  });

  factory JamPlaybackAnchorDto.fromJson(Map<String, dynamic> json) {
    return JamPlaybackAnchorDto(
      isPlaying: json['is_playing'] == true,
      anchorPositionMs: (json['anchor_position_ms'] as num?)?.toInt() ?? 0,
      anchorServerTimeMs:
          (json['anchor_server_time_ms'] as num?)?.toInt() ?? 0,
      playbackRate: (json['playback_rate'] as num?)?.toDouble() ?? 1.0,
    );
  }

  /// Positive if the server scheduled this anchor in the future (`lead` ms ahead).
  int scheduledDelayMs(int clockOffsetMs, {int? nowLocalMs}) {
    final now = nowLocalMs ?? DateTime.now().millisecondsSinceEpoch;
    final estServerNow = now + clockOffsetMs;
    return anchorServerTimeMs - estServerNow;
  }

  int expectedPositionMs(int clockOffsetMs, {int? nowLocalMs}) {
    if (!isPlaying) return anchorPositionMs < 0 ? 0 : anchorPositionMs;
    final now = nowLocalMs ?? DateTime.now().millisecondsSinceEpoch;
    final estServerNow = now + clockOffsetMs;
    final elapsed = estServerNow - anchorServerTimeMs;
    final safeElapsed = elapsed > 0 ? elapsed : 0;
    final pos = anchorPositionMs + (safeElapsed * playbackRate).round();
    return pos < 0 ? 0 : pos;
  }
}

class JamParticipantDto {
  final String id;
  final String name;
  final String role;
  final String deviceType;
  final bool online;
  final int joinedAtMs;

  const JamParticipantDto({
    required this.id,
    required this.name,
    required this.role,
    required this.deviceType,
    required this.online,
    required this.joinedAtMs,
  });

  bool get isHost => role == 'host';

  factory JamParticipantDto.fromJson(Map<String, dynamic> json) {
    return JamParticipantDto(
      id: (json['id'] ?? '').toString(),
      name: (json['name'] ?? 'Guest').toString(),
      role: (json['role'] ?? 'guest').toString(),
      deviceType: (json['device_type'] ?? 'unknown').toString(),
      online: json['online'] == true,
      joinedAtMs: (json['joined_at_ms'] as num?)?.toInt() ?? 0,
    );
  }
}

class JamRoomSnapshotDto {
  final String code;
  final String name;
  final JamMode mode;
  final JamPermissionMode permissionMode;
  final String hostId;
  final int currentIndex;
  final JamPlaybackAnchorDto playback;
  final List<JamTrackDto> queue;
  final List<JamHistoryEntryDto> history;
  final List<JamSuggestionDto> suggestions;
  final List<JamParticipantDto> participants;
  final int stateVersion;
  final int serverTimeMs;

  const JamRoomSnapshotDto({
    required this.code,
    required this.name,
    required this.mode,
    required this.permissionMode,
    required this.hostId,
    required this.currentIndex,
    required this.playback,
    required this.queue,
    this.history = const [],
    this.suggestions = const [],
    required this.participants,
    required this.stateVersion,
    required this.serverTimeMs,
  });

  JamTrackDto? get currentTrack =>
      (currentIndex >= 0 && currentIndex < queue.length)
      ? queue[currentIndex]
      : null;

  int get onlineCount => participants.where((p) => p.online).length;

  factory JamRoomSnapshotDto.fromJson(Map<String, dynamic> json) {
    return JamRoomSnapshotDto(
      code: (json['code'] ?? '').toString(),
      name: (json['name'] ?? 'Jam').toString(),
      mode: JamMode.fromWire(json['mode']?.toString()),
      permissionMode: JamPermissionMode.fromWire(
        json['permission_mode']?.toString(),
      ),
      hostId: (json['host_id'] ?? '').toString(),
      currentIndex: (json['current_index'] as num?)?.toInt() ?? 0,
      playback: JamPlaybackAnchorDto.fromJson(
        Map<String, dynamic>.from((json['playback'] as Map?) ?? const {}),
      ),
      queue: ((json['queue'] as List?) ?? const [])
          .map((e) => JamTrackDto.fromJson(Map<String, dynamic>.from(e as Map)))
          .toList(),
      history: ((json['history'] as List?) ?? const [])
          .map(
            (e) => JamHistoryEntryDto.fromJson(
              Map<String, dynamic>.from(e as Map),
            ),
          )
          .toList(),
      suggestions: ((json['suggestions'] as List?) ?? const [])
          .map(
            (e) =>
                JamSuggestionDto.fromJson(Map<String, dynamic>.from(e as Map)),
          )
          .toList(),
      participants: ((json['participants'] as List?) ?? const [])
          .map(
            (e) =>
                JamParticipantDto.fromJson(Map<String, dynamic>.from(e as Map)),
          )
          .toList(),
      stateVersion: (json['state_version'] as num?)?.toInt() ?? 1,
      serverTimeMs: (json['server_time_ms'] as num?)?.toInt() ?? 0,
    );
  }
}

class JamRoomPreviewDto {
  final String code;
  final String name;
  final JamMode mode;
  final JamPermissionMode permissionMode;
  final String hostName;
  final int participantCount;
  final int onlineCount;
  final JamTrackDto? currentTrack;
  final bool isPlaying;

  const JamRoomPreviewDto({
    required this.code,
    required this.name,
    required this.mode,
    required this.permissionMode,
    required this.hostName,
    required this.participantCount,
    required this.onlineCount,
    this.currentTrack,
    required this.isPlaying,
  });

  factory JamRoomPreviewDto.fromJson(Map<String, dynamic> json) {
    final ct = json['current_track'];
    return JamRoomPreviewDto(
      code: (json['code'] ?? '').toString(),
      name: (json['name'] ?? 'Jam').toString(),
      mode: JamMode.fromWire(json['mode']?.toString()),
      permissionMode: JamPermissionMode.fromWire(
        json['permission_mode']?.toString(),
      ),
      hostName: (json['host_name'] ?? 'Host').toString(),
      participantCount: (json['participant_count'] as num?)?.toInt() ?? 0,
      onlineCount: (json['online_count'] as num?)?.toInt() ?? 0,
      currentTrack: ct is Map
          ? JamTrackDto.fromJson(Map<String, dynamic>.from(ct))
          : null,
      isPlaying: json['is_playing'] == true,
    );
  }
}

class JamSessionCredentialsDto {
  final String code;
  final String participantId;
  final String participantToken;
  final String role;
  final String joinUrl;
  final String deepLinkUrl;
  final String wsPath;
  final JamRoomSnapshotDto room;

  const JamSessionCredentialsDto({
    required this.code,
    required this.participantId,
    required this.participantToken,
    required this.role,
    required this.joinUrl,
    required this.deepLinkUrl,
    required this.wsPath,
    required this.room,
  });

  factory JamSessionCredentialsDto.fromJson(Map<String, dynamic> json) {
    return JamSessionCredentialsDto(
      code: (json['code'] ?? '').toString(),
      participantId: (json['participant_id'] ?? '').toString(),
      participantToken: (json['participant_token'] ?? '').toString(),
      role: (json['role'] ?? 'guest').toString(),
      joinUrl: (json['join_url'] ?? '').toString(),
      deepLinkUrl: (json['deep_link_url'] ?? '').toString(),
      wsPath: (json['ws_path'] ?? '').toString(),
      room: JamRoomSnapshotDto.fromJson(
        Map<String, dynamic>.from((json['room'] as Map?) ?? const {}),
      ),
    );
  }
}

class JamHealthDto {
  final String status;
  final String version;
  final String protocol;
  final int activeRooms;
  final int connectedClients;
  final bool authEnabled;

  const JamHealthDto({
    required this.status,
    required this.version,
    required this.protocol,
    required this.activeRooms,
    required this.connectedClients,
    required this.authEnabled,
  });

  factory JamHealthDto.fromJson(Map<String, dynamic> json) {
    return JamHealthDto(
      status: (json['status'] ?? 'error').toString(),
      version: (json['version'] ?? '1.0.0').toString(),
      protocol: (json['protocol'] ?? 'jambridge/v1').toString(),
      activeRooms: (json['active_rooms'] as num?)?.toInt() ?? 0,
      connectedClients: (json['connected_clients'] as num?)?.toInt() ?? 0,
      authEnabled: json['auth_enabled'] == true,
    );
  }
}

class JamReactionBanner {
  final String emoji;
  final String fromName;
  final int timestampMs;
  const JamReactionBanner(this.emoji, this.fromName, this.timestampMs);
}

class JamClockSample {
  final int offsetMs;
  final int rttMs;
  const JamClockSample({required this.offsetMs, required this.rttMs});
}

class JamClockMath {
  static int computeOffsetMs({
    required int t1ClientSend,
    required int t2ServerRecv,
    required int t3ServerSend,
    required int t4ClientRecv,
  }) {
    return ((t2ServerRecv - t1ClientSend) + (t3ServerSend - t4ClientRecv)) ~/ 2;
  }

  static int computeRttMs({
    required int t1ClientSend,
    required int t2ServerRecv,
    required int t3ServerSend,
    required int t4ClientRecv,
  }) {
    final rtt = (t4ClientRecv - t1ClientSend) - (t3ServerSend - t2ServerRecv);
    return rtt < 0 ? 0 : rtt;
  }

  /// Picks the offset from the sample with the lowest network RTT (least jitter).
  static int pickBestOffsetMs(List<JamClockSample> samples) {
    if (samples.isEmpty) return 0;
    var best = samples.first;
    for (final s in samples.skip(1)) {
      if (s.rttMs < best.rttMs) {
        best = s;
      }
    }
    return best.offsetMs;
  }

  static int median(List<int> samples) {
    if (samples.isEmpty) return 0;
    final sorted = List<int>.from(samples)..sort();
    return sorted[sorted.length ~/ 2];
  }

  static bool shouldCorrectDrift({
    required int localPosMs,
    required int expectedPosMs,
    int thresholdMs = 700,
  }) {
    return (localPosMs - expectedPosMs).abs() >= thresholdMs;
  }
}
