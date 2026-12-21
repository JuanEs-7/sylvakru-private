import 'dart:convert';
import 'dart:io';

import 'package:http/http.dart' as http;
import 'package:material_ui/material_ui.dart';
import 'package:sylvakru/base/app.dart';
import 'package:sylvakru/base/services/color_manager.dart';
import 'package:sylvakru/base/services/interaction.dart';
import 'package:sylvakru/base/services/logger.dart';
import 'package:sylvakru/base/utils/common_utils.dart';
import 'package:url_launcher/url_launcher.dart';

final sideFeedUpdater = SideFeedUpdaterService();

class SideFeedAndroidRelease {
  final String appName;
  final String version;
  final int build;
  final String date;
  final String releaseNotes;
  final int sizeBytes;
  final String downloadUrl;

  const SideFeedAndroidRelease({
    required this.appName,
    required this.version,
    required this.build,
    required this.date,
    required this.releaseNotes,
    required this.sizeBytes,
    required this.downloadUrl,
  });

  factory SideFeedAndroidRelease.fromJson(Map<String, dynamic> json) {
    return SideFeedAndroidRelease(
      appName: (json['app_name'] ?? 'Sylvakru').toString(),
      version: (json['version'] ?? '0.0.0').toString(),
      build: (json['build'] as num?)?.toInt() ?? 0,
      date: (json['date'] ?? '').toString(),
      releaseNotes: (json['release_notes'] ?? '').toString(),
      sizeBytes: (json['size'] as num?)?.toInt() ?? 0,
      downloadUrl: (json['download_url'] ?? '').toString(),
    );
  }
}

/// Private Android OTA updater backed by the user's self-hosted SideFeed server.
/// Uses the compile-time `--dart-define=SIDEFEED_ANDROID_FEED_URL` by default (never committed to git)
/// and allows overriding the URL in local settings without recompiling.
class SideFeedUpdaterService {
  static const String _compiledFeedUrl = String.fromEnvironment(
    'SIDEFEED_ANDROID_FEED_URL',
    defaultValue: '',
  );
  static const int currentBuildNumber = int.fromEnvironment(
    'SYLVAKRU_BUILD_NUMBER',
    defaultValue: 0,
  );

  String _overrideFeedUrl = '';
  bool _startupChecked = false;

  File get _configFile =>
      File('${appSupportDir.path}/sidefeed_android_config.json');

  String get feedUrl {
    final custom = _overrideFeedUrl.trim();
    if (custom.isNotEmpty) return custom;
    return _compiledFeedUrl.trim();
  }

  bool get isConfigured => feedUrl.isNotEmpty;

  Future<void> init() async {
    try {
      if (_configFile.existsSync()) {
        final raw = jsonDecode(await _configFile.readAsString());
        if (raw is Map<String, dynamic>) {
          _overrideFeedUrl = (raw['feedUrl'] ?? '').toString().trim();
        }
      }
    } catch (e) {
      logger.output('[SideFeedUpdater] init error: $e');
    }
  }

  Future<void> saveFeedUrl(String rawUrl) async {
    _overrideFeedUrl = rawUrl.trim();
    await _configFile.create(recursive: true);
    await _configFile.writeAsString(
      jsonEncode({'feedUrl': _overrideFeedUrl}),
    );
  }

  bool isNewer(SideFeedAndroidRelease remote) {
    if (currentBuildNumber > 0 && remote.build > 0) {
      return remote.build > currentBuildNumber;
    }
    return compareVersion(remote.version, versionNumber) > 0;
  }

  Future<SideFeedAndroidRelease> fetchLatest() async {
    final target = feedUrl;
    if (target.isEmpty) {
      throw Exception('Feed privado de SideFeed no configurado.');
    }
    final uri = Uri.tryParse(target);
    if (uri == null || (uri.scheme != 'http' && uri.scheme != 'https')) {
      throw Exception('URL de SideFeed inválida.');
    }
    final resp = await http.get(uri).timeout(const Duration(seconds: 10));
    if (resp.statusCode != 200) {
      throw Exception('HTTP ${resp.statusCode}');
    }
    final data = jsonDecode(resp.body) as Map<String, dynamic>;
    return SideFeedAndroidRelease.fromJson(data);
  }

  /// Checks once quietly after launch on Android when a SideFeed feed URL is configured.
  void scheduleStartupCheck() {
    if (_startupChecked || !Platform.isAndroid || !isConfigured) return;
    _startupChecked = true;
    Future.delayed(const Duration(seconds: 4), () async {
      try {
        final latest = await fetchLatest();
        if (!isNewer(latest) || latest.downloadUrl.isEmpty) return;
        final ctx = globalNavigatorKey.currentContext;
        if (ctx != null && ctx.mounted) {
          showUpdateDialog(ctx, latest);
        }
      } catch (e) {
        logger.output('[SideFeedUpdater] startup check skipped: $e');
      }
    });
  }

  Future<void> checkManually(BuildContext context) async {
    try {
      final latest = await fetchLatest();
      if (!context.mounted) return;
      if (isNewer(latest) && latest.downloadUrl.isNotEmpty) {
        showUpdateDialog(context, latest);
      } else {
        showCenterMessage(
          'Ya tienes la última versión (v${latest.version} · build ${latest.build})',
        );
      }
    } catch (e) {
      if (context.mounted) {
        showCenterMessage('Error al revisar SideFeed: $e', duration: 4000);
      }
    }
  }

  void showUpdateDialog(
    BuildContext context,
    SideFeedAndroidRelease release,
  ) {
    final sizeMb = release.sizeBytes > 0
        ? ' · ${(release.sizeBytes / (1024 * 1024)).toStringAsFixed(1)} MB'
        : '';
    showAnimationDialog(
      context: context,
      child: SizedBox(
        width: isMobile ? 330 : 420,
        child: Padding(
          padding: const EdgeInsets.all(20),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Row(
                children: [
                  const Icon(
                    Icons.system_update_rounded,
                    color: Color(0xFF8B5CF6),
                  ),
                  const SizedBox(width: 8),
                  Expanded(
                    child: Text(
                      'Actualización disponible',
                      style: TextStyle(
                        fontSize: 18,
                        fontWeight: FontWeight.bold,
                        color: colorManager.getSpecificTextColor(),
                      ),
                    ),
                  ),
                ],
              ),
              const SizedBox(height: 6),
              Text(
                '${release.appName} v${release.version} (build ${release.build})$sizeMb',
                style: TextStyle(
                  fontSize: 13,
                  color: colorManager.getSpecificTextColor().withAlpha(175),
                ),
              ),
              const SizedBox(height: 12),
              ConstrainedBox(
                constraints: const BoxConstraints(maxHeight: 180),
                child: SingleChildScrollView(
                  child: Text(
                    release.releaseNotes.isEmpty
                        ? 'Nueva versión lista para instalar encima sin perder tus datos.'
                        : release.releaseNotes,
                    style: TextStyle(
                      fontSize: 13,
                      color: colorManager.getSpecificTextColor(),
                    ),
                  ),
                ),
              ),
              const SizedBox(height: 18),
              Row(
                mainAxisAlignment: MainAxisAlignment.end,
                children: [
                  TextButton(
                    onPressed: () => Navigator.pop(context),
                    child: const Text('Más tarde'),
                  ),
                  const SizedBox(width: 10),
                  ElevatedButton.icon(
                    style: ElevatedButton.styleFrom(
                      backgroundColor: const Color(0xFF8B5CF6),
                    ),
                    onPressed: () async {
                      Navigator.pop(context);
                      final uri = Uri.tryParse(release.downloadUrl);
                      if (uri != null) {
                        await launchUrl(
                          uri,
                          mode: LaunchMode.externalApplication,
                        );
                      }
                    },
                    icon: const Icon(
                      Icons.download_rounded,
                      color: Colors.white,
                      size: 18,
                    ),
                    label: const Text(
                      'Descargar APK',
                      style: TextStyle(color: Colors.white),
                    ),
                  ),
                ],
              ),
            ],
          ),
        ),
      ),
    );
  }

  void showConfigDialog(BuildContext context) {
    final ctrl = TextEditingController(text: feedUrl);
    final fg = colorManager.getSpecificTextColor();
    final subtle = fg.withAlpha(160);
    showAnimationDialog(
      context: context,
      child: SizedBox(
        width: isMobile ? 330 : 420,
        child: Padding(
          padding: const EdgeInsets.all(20),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text(
                'Actualizaciones (SideFeed)',
                style: TextStyle(
                  fontSize: 17,
                  fontWeight: FontWeight.bold,
                  color: fg,
                ),
              ),
              const SizedBox(height: 6),
              Text(
                'URL privada de tu servidor SideFeed (ej. https://feed.tudominio.com/s/<token>/android/latest.json).',
                style: TextStyle(fontSize: 12, color: subtle),
              ),
              const SizedBox(height: 12),
              TextField(
                controller: ctrl,
                style: TextStyle(color: fg, fontSize: 13),
                keyboardType: TextInputType.url,
                decoration: InputDecoration(
                  labelText: 'Android Feed URL',
                  labelStyle: TextStyle(color: subtle),
                  border: const OutlineInputBorder(),
                ),
              ),
              const SizedBox(height: 16),
              Row(
                mainAxisAlignment: MainAxisAlignment.end,
                children: [
                  TextButton(
                    onPressed: () => Navigator.pop(context),
                    child: const Text('Cancelar'),
                  ),
                  const SizedBox(width: 8),
                  ElevatedButton(
                    onPressed: () async {
                      await saveFeedUrl(ctrl.text);
                      if (context.mounted) {
                        Navigator.pop(context);
                        showCenterMessage('URL de SideFeed guardada');
                      }
                    },
                    child: const Text('Guardar'),
                  ),
                ],
              ),
            ],
          ),
        ),
      ),
    );
  }
}
