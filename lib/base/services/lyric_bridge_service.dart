import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:crypto/crypto.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:http/http.dart' as http;
import 'package:sylvakru/base/app.dart';
import 'package:sylvakru/base/my_audio_metadata.dart';
import 'package:sylvakru/base/services/logger.dart';
import 'package:sylvakru/base/services/lyric.dart';
import 'package:sylvakru/base/utils/metadata_utils.dart';

final lyricBridge = LyricBridgeService();

class LyricBridgeHealth {
  final String status;
  final String version;
  final String? promptVersion;
  final String postgres;
  final bool deepseekConfigured;

  const LyricBridgeHealth({
    required this.status,
    required this.version,
    required this.promptVersion,
    required this.postgres,
    required this.deepseekConfigured,
  });

  factory LyricBridgeHealth.fromJson(Map<String, dynamic> json) {
    return LyricBridgeHealth(
      status: (json['status'] ?? 'error').toString(),
      version: (json['version'] ?? '1.0.0').toString(),
      promptVersion: json['prompt_version']?.toString(),
      postgres: (json['postgres'] ?? 'unknown').toString(),
      deepseekConfigured: json['deepseek_configured'] == true,
    );
  }
}

class LyricBridgeLineDto {
  final int index;
  final int? timeMs;
  final String original;
  final String? translation;
  final String? romanized;

  const LyricBridgeLineDto({
    required this.index,
    this.timeMs,
    required this.original,
    this.translation,
    this.romanized,
  });

  Map<String, dynamic> toJson() => {
    'index': index,
    'time_ms': timeMs,
    'original': original,
    'translation': translation,
    'romanized': romanized,
  };

  factory LyricBridgeLineDto.fromJson(Map<String, dynamic> json) {
    return LyricBridgeLineDto(
      index: (json['index'] as num?)?.toInt() ?? 0,
      timeMs: (json['time_ms'] as num?)?.toInt(),
      original: (json['original'] ?? '').toString(),
      translation: json['translation']?.toString(),
      romanized: json['romanized']?.toString(),
    );
  }
}

class LyricBridgeException implements Exception {
  final String message;
  final int? statusCode;
  const LyricBridgeException(this.message, {this.statusCode});

  @override
  String toString() => message;
}

/// Manages self-hosted LyricBridge configuration, secure API key storage,
/// offline per-song translation/romanization cache, and live lyrics enrichment.
class LyricBridgeService {
  static const _apiKeyStorageKey = 'sylvakru_lyricbridge_api_key';
  static const _secureStorage = FlutterSecureStorage(
    mOptions: MacOsOptions(usesDataProtectionKeychain: false),
  );

  String _baseUrl = '';
  String _apiKey = '';
  String _targetLanguage = 'auto';

  final isConfiguredNotifier = ValueNotifier<bool>(false);
  final isTranslatingNotifier = ValueNotifier<bool>(false);
  final translationEnabledNotifier = ValueNotifier<bool>(true);
  final romanizationEnabledNotifier = ValueNotifier<bool>(true);
  final lyricsRevisionNotifier = ValueNotifier<int>(0);

  final Map<String, Future<void>> _inFlight = {};

  String get baseUrl => _baseUrl;
  String get apiKey => _apiKey;
  String get targetLanguage => _targetLanguage;
  bool get isConfigured => _baseUrl.isNotEmpty;

  File get _configFile => File('${appSupportDir.path}/lyricbridge_config.json');
  Directory get _cacheDir =>
      Directory('${appSupportDir.path}/lyricbridge_cache');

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

  Future<void> init() async {
    try {
      if (_configFile.existsSync()) {
        final raw = jsonDecode(await _configFile.readAsString());
        if (raw is Map<String, dynamic>) {
          _baseUrl = normalizeUrl((raw['baseUrl'] ?? '').toString()) ?? '';
          _targetLanguage =
              (raw['targetLanguage'] ?? 'auto').toString().trim().toLowerCase();
          if (_targetLanguage.isEmpty) _targetLanguage = 'auto';
          translationEnabledNotifier.value =
              raw['translationEnabled'] as bool? ?? true;
          romanizationEnabledNotifier.value =
              raw['romanizationEnabled'] as bool? ?? true;
        }
      }
      _apiKey = (await _safeSecureRead(_apiKeyStorageKey))?.trim() ?? '';
      isConfiguredNotifier.value = _baseUrl.isNotEmpty;
    } catch (e) {
      logger.output('[LyricBridge] init error: $e');
    }
  }

  Future<void> saveConfiguration({
    required String urlString,
    required String apiKey,
    required String targetLanguage,
  }) async {
    final normalized = normalizeUrl(urlString);
    if (normalized == null) {
      throw const LyricBridgeException('Invalid LyricBridge server URL.');
    }
    _baseUrl = normalized;
    _apiKey = apiKey.trim();
    _targetLanguage = targetLanguage.trim().isEmpty
        ? 'auto'
        : targetLanguage.trim().toLowerCase();

    if (_apiKey.isEmpty) {
      await _safeSecureDelete(_apiKeyStorageKey);
    } else {
      await _safeSecureWrite(_apiKeyStorageKey, _apiKey);
    }
    await _persistSettings();
    isConfiguredNotifier.value = true;
  }

  Future<void> clearConfiguration() async {
    _baseUrl = '';
    _apiKey = '';
    _targetLanguage = 'auto';
    await _safeSecureDelete(_apiKeyStorageKey);
    if (_configFile.existsSync()) {
      await _configFile.delete();
    }
    isConfiguredNotifier.value = false;
  }

  Future<void> toggleTranslation() async {
    translationEnabledNotifier.value = !translationEnabledNotifier.value;
    await _persistSettings();
  }

  Future<void> toggleRomanization() async {
    romanizationEnabledNotifier.value = !romanizationEnabledNotifier.value;
    await _persistSettings();
  }

  Future<void> clearOfflineCache() async {
    try {
      if (_cacheDir.existsSync()) {
        await _cacheDir.delete(recursive: true);
      }
    } catch (e) {
      logger.output('[LyricBridge] clearOfflineCache error: $e');
    }
  }

  String resolvedTargetLanguage() {
    if (_targetLanguage.isNotEmpty && _targetLanguage != 'auto') {
      return _targetLanguage;
    }
    final appLocale = localeNotifier.value?.languageCode;
    if (appLocale != null && appLocale.isNotEmpty) {
      return appLocale.toLowerCase();
    }
    final sysLocale = PlatformDispatcher.instance.locale.languageCode;
    return sysLocale.isEmpty ? 'en' : sysLocale.toLowerCase();
  }

  Map<String, String> _headers(String? keyOverride) {
    final key = (keyOverride ?? _apiKey).trim();
    return {
      'Accept': 'application/json',
      'Content-Type': 'application/json',
      if (key.isNotEmpty) 'X-API-Key': key,
    };
  }

  Future<LyricBridgeHealth> checkHealth(String rawUrl, String? key) async {
    final base = normalizeUrl(rawUrl);
    if (base == null) {
      throw const LyricBridgeException('Invalid server URL.');
    }
    final resp = await http
        .get(Uri.parse('$base/health'), headers: _headers(key))
        .timeout(const Duration(seconds: 12));
    if (resp.statusCode != 200 && resp.statusCode != 503) {
      throw LyricBridgeException(
        'HTTP ${resp.statusCode}',
        statusCode: resp.statusCode,
      );
    }
    final data = jsonDecode(resp.body) as Map<String, dynamic>;
    return LyricBridgeHealth.fromJson(data);
  }

  Future<void> verifyAuth(String rawUrl, String? key) async {
    final base = normalizeUrl(rawUrl);
    if (base == null) {
      throw const LyricBridgeException('Invalid server URL.');
    }
    final resp = await http
        .get(Uri.parse('$base/v1/stats'), headers: _headers(key))
        .timeout(const Duration(seconds: 12));
    if (resp.statusCode == 401) {
      throw const LyricBridgeException(
        'LyricBridge API key rejected (HTTP 401).',
        statusCode: 401,
      );
    }
    if (resp.statusCode != 200) {
      throw LyricBridgeException(
        'HTTP ${resp.statusCode}',
        statusCode: resp.statusCode,
      );
    }
  }

  /// Enriches [song.parsedLyrics] with LyricBridge contextual translation and romanization.
  /// Checks local offline cache first; if native lyrics are missing, fetches synced lyrics
  /// directly from LyricBridge as fallback.
  Future<void> enrichLyricsForSong(
    MyAudioMetadata song, {
    bool force = false,
  }) async {
    if (!isConfigured) return;
    if (!force &&
        !translationEnabledNotifier.value &&
        !romanizationEnabledNotifier.value) {
      return;
    }

    final lang = resolvedTargetLanguage();
    final key = '${song.id}::$lang';
    if (!force && _inFlight.containsKey(key)) {
      return _inFlight[key]!;
    }

    final task = _runEnrich(song, lang: lang, force: force);
    _inFlight[key] = task;
    try {
      await task;
    } finally {
      _inFlight.remove(key);
    }
  }

  Future<void> _runEnrich(
    MyAudioMetadata song, {
    required String lang,
    required bool force,
  }) async {
    final cacheFile = _cacheFileFor(song.id, lang);

    // 1. Instant offline cache hit
    if (!force && cacheFile.existsSync()) {
      try {
        final cachedJson =
            jsonDecode(await cacheFile.readAsString()) as Map<String, dynamic>;
        final cachedLines = ((cachedJson['lines'] as List?) ?? const [])
            .map((e) => LyricBridgeLineDto.fromJson(Map<String, dynamic>.from(e as Map)))
            .toList();
        if (cachedLines.isNotEmpty) {
          _applyBridgeLinesToSong(song, cachedLines);
          lyricsRevisionNotifier.value++;
          return;
        }
      } catch (e) {
        logger.output('[LyricBridge] cache read error: $e');
      }
    }

    isTranslatingNotifier.value = true;
    try {
      final hasNativeLyrics = _hasRealNativeLyrics(song.parsedLyrics);
      final title = getTitle(song);
      final artist = getArtist(song);
      final album = song.album;
      final durationSec = song.duration?.inSeconds;

      List<LyricBridgeLineDto> resultLines;
      if (hasNativeLyrics) {
        final existing = song.parsedLyrics!.lines;
        final payload = {
          'artist': artist,
          'title': title,
          'album': album,
          'duration_sec': (durationSec != null && durationSec > 0)
              ? durationSec
              : null,
          'navidrome_song_id': song.id,
          'target_lang': lang,
          'romanize': true,
          'force': force,
          'lines': [
            for (var i = 0; i < existing.length; i++)
              {
                'index': i,
                'time_ms': existing[i].start.inMilliseconds,
                'original': existing[i].text,
              },
          ],
        };
        final resp = await http
            .post(
              Uri.parse('$_baseUrl/v1/lyrics/translate'),
              headers: _headers(null),
              body: jsonEncode(payload),
            )
            .timeout(const Duration(seconds: 75));
        if (resp.statusCode != 200) {
          throw LyricBridgeException(
            'HTTP ${resp.statusCode}',
            statusCode: resp.statusCode,
          );
        }
        final data = jsonDecode(resp.body) as Map<String, dynamic>;
        resultLines = ((data['lines'] as List?) ?? const [])
            .map((e) => LyricBridgeLineDto.fromJson(Map<String, dynamic>.from(e as Map)))
            .toList();
      } else {
        final query = <String, String>{
          'artist': artist,
          'title': title,
          'lang': lang,
          'romanize': 'true',
          'force': force ? 'true' : 'false',
          if (album != null && album.isNotEmpty) 'album': album,
          if (durationSec != null && durationSec > 0)
            'duration': durationSec.toString(),
          if (song.id.isNotEmpty) 'song_id': song.id,
        };
        final uri = Uri.parse('$_baseUrl/v1/lyrics').replace(
          queryParameters: query,
        );
        final resp = await http
            .get(uri, headers: _headers(null))
            .timeout(const Duration(seconds: 75));
        if (resp.statusCode != 200) {
          return;
        }
        final data = jsonDecode(resp.body) as Map<String, dynamic>;
        resultLines = ((data['lines'] as List?) ?? const [])
            .map((e) => LyricBridgeLineDto.fromJson(Map<String, dynamic>.from(e as Map)))
            .toList();
      }

      if (resultLines.isEmpty) return;

      _applyBridgeLinesToSong(song, resultLines);

      // Persist offline cache atomically
      try {
        await _cacheDir.create(recursive: true);
        await cacheFile.writeAsString(
          jsonEncode({
            'song_id': song.id,
            'target_lang': lang,
            'lines': resultLines.map((e) => e.toJson()).toList(),
          }),
        );
      } catch (e) {
        logger.output('[LyricBridge] cache write error: $e');
      }

      lyricsRevisionNotifier.value++;
    } catch (e) {
      logger.output('[LyricBridge] enrich error for "${song.title}": $e');
    } finally {
      isTranslatingNotifier.value = false;
    }
  }

  bool _hasRealNativeLyrics(ParsedLyrics? parsed) {
    if (parsed == null || parsed.lines.isEmpty) return false;
    if (parsed.lines.length == 1 && parsed.lines.first.tokens.isEmpty) {
      return false;
    }
    return true;
  }

  void _applyBridgeLinesToSong(
    MyAudioMetadata song,
    List<LyricBridgeLineDto> bridgeLines,
  ) {
    final parsed = song.parsedLyrics;
    if (!_hasRealNativeLyrics(parsed)) {
      // Build full synced ParsedLyrics from LyricBridge fallback
      final built = ParsedLyrics();
      for (final b in bridgeLines) {
        if (b.original.trim().isEmpty) continue;
        final start = Duration(milliseconds: b.timeMs ?? 0);
        final line = LyricLine(start, b.original, [LyricToken(start, b.original)]);
        final tr = b.translation?.trim();
        if (tr != null && tr.isNotEmpty) {
          line.translates = [tr];
        }
        final rom = b.romanized?.trim();
        if (rom != null && rom.isNotEmpty) {
          line.romanized = rom;
        }
        built.lines.add(line);
      }
      if (built.lines.isNotEmpty) {
        finalizeParsedLyricEnds(built, song.duration);
        song.parsedLyrics = built;
      }
      return;
    }

    final nativeLines = parsed!.lines;
    if (nativeLines.length == bridgeLines.length) {
      for (var i = 0; i < nativeLines.length; i++) {
        _assignLayers(nativeLines[i], bridgeLines[i]);
      }
      return;
    }

    // Fallback alignment by nearest timestamp (within 1500 ms)
    for (final line in nativeLines) {
      final lineMs = line.start.inMilliseconds;
      LyricBridgeLineDto? best;
      var bestDelta = 1500;
      for (final b in bridgeLines) {
        final bMs = b.timeMs;
        if (bMs == null) continue;
        final delta = (bMs - lineMs).abs();
        if (delta < bestDelta) {
          bestDelta = delta;
          best = b;
        }
      }
      if (best != null) {
        _assignLayers(line, best);
      }
    }
  }

  void _assignLayers(LyricLine target, LyricBridgeLineDto src) {
    final tr = src.translation?.trim();
    if (tr != null && tr.isNotEmpty) {
      target.translates = [tr];
    }
    final rom = src.romanized?.trim();
    target.romanized = (rom != null && rom.isNotEmpty) ? rom : null;
  }

  File _cacheFileFor(String songId, String lang) {
    final hash = md5.convert(utf8.encode('$songId::$lang')).toString();
    return File('${_cacheDir.path}/$hash.json');
  }

  Future<void> _persistSettings() async {
    await _configFile.create(recursive: true);
    await _configFile.writeAsString(
      jsonEncode({
        'baseUrl': _baseUrl,
        'targetLanguage': _targetLanguage,
        'translationEnabled': translationEnabledNotifier.value,
        'romanizationEnabled': romanizationEnabledNotifier.value,
      }),
    );
  }

  Future<String?> _safeSecureRead(String key) async {
    try {
      return await _secureStorage.read(key: key);
    } catch (e) {
      logger.output('[LyricBridge] secure read failed: $e');
      return null;
    }
  }

  Future<void> _safeSecureWrite(String key, String value) async {
    try {
      await _secureStorage.write(key: key, value: value);
    } catch (e) {
      logger.output('[LyricBridge] secure write failed: $e');
    }
  }

  Future<void> _safeSecureDelete(String key) async {
    try {
      await _secureStorage.delete(key: key);
    } catch (e) {
      logger.output('[LyricBridge] secure delete failed: $e');
    }
  }
}
