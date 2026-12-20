import 'package:material_ui/material_ui.dart';
import 'package:sylvakru/base/services/color_manager.dart';
import 'package:sylvakru/base/services/interaction.dart';
import 'package:sylvakru/base/services/lyric_bridge_service.dart';

class LyricBridgeSettingsDialog extends StatefulWidget {
  const LyricBridgeSettingsDialog({super.key});

  @override
  State<LyricBridgeSettingsDialog> createState() =>
      _LyricBridgeSettingsDialogState();
}

class _LyricBridgeSettingsDialogState extends State<LyricBridgeSettingsDialog> {
  static const _languages = <(String, String)>[
    ('auto', 'System Language (auto)'),
    ('es', 'Español (es)'),
    ('en', 'English (en)'),
    ('pt', 'Português (pt)'),
    ('fr', 'Français (fr)'),
    ('de', 'Deutsch (de)'),
    ('it', 'Italiano (it)'),
    ('ja', '日本語 (ja)'),
    ('ko', '한국어 (ko)'),
    ('zh', '中文 (zh)'),
  ];

  late final TextEditingController _urlCtrl;
  late final TextEditingController _keyCtrl;
  late String _targetLang;
  bool _testing = false;
  bool _obscureKey = true;
  String? _statusMsg;
  bool _statusOk = false;

  @override
  void initState() {
    super.initState();
    _urlCtrl = TextEditingController(text: lyricBridge.baseUrl);
    _keyCtrl = TextEditingController(text: lyricBridge.apiKey);
    _targetLang = lyricBridge.targetLanguage;
    if (!_languages.any((e) => e.$1 == _targetLang)) {
      _targetLang = 'auto';
    }
  }

  @override
  void dispose() {
    _urlCtrl.dispose();
    _keyCtrl.dispose();
    super.dispose();
  }

  Future<void> _testAndSave() async {
    setState(() {
      _testing = true;
      _statusMsg = null;
    });
    final url = _urlCtrl.text.trim();
    final key = _keyCtrl.text.trim();
    try {
      final health = await lyricBridge.checkHealth(url, key);
      if (health.status != 'ok') {
        throw LyricBridgeException('PostgreSQL: ${health.postgres}');
      }
      await lyricBridge.verifyAuth(url, key);
      await lyricBridge.saveConfiguration(
        urlString: url,
        apiKey: key,
        targetLanguage: _targetLang,
      );
      final tag = health.promptVersion ?? 'v${health.version}';
      final engine = health.deepseekConfigured
          ? 'DeepSeek OK'
          : 'DeepSeek off';
      if (mounted) {
        setState(() {
          _statusOk = true;
          _statusMsg = 'Connected — LyricBridge $tag · $engine';
        });
      }
    } catch (e) {
      if (mounted) {
        setState(() {
          _statusOk = false;
          _statusMsg = e.toString();
        });
      }
    } finally {
      if (mounted) setState(() => _testing = false);
    }
  }

  Future<void> _disconnect() async {
    await lyricBridge.clearConfiguration();
    if (!mounted) return;
    setState(() {
      _urlCtrl.clear();
      _keyCtrl.clear();
      _targetLang = 'auto';
      _statusMsg = 'Disconnected';
      _statusOk = false;
    });
  }

  @override
  Widget build(BuildContext context) {
    final fg = colorManager.getSpecificTextColor();
    final subtle = fg.withAlpha(160);
    return SizedBox(
      width: 420,
      child: SingleChildScrollView(
        padding: const EdgeInsets.all(20),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Row(
              children: [
                Icon(Icons.translate_rounded, color: fg),
                const SizedBox(width: 10),
                Text(
                  'LyricBridge',
                  style: TextStyle(
                    fontSize: 18,
                    fontWeight: FontWeight.bold,
                    color: fg,
                  ),
                ),
                const Spacer(),
                IconButton(
                  onPressed: () => Navigator.pop(context),
                  icon: Icon(Icons.close_rounded, color: subtle),
                ),
              ],
            ),
            const SizedBox(height: 6),
            Text(
              'Connect your self-hosted LyricBridge server for contextual AI lyric translation, romanization, and synced lyrics fallback.',
              style: TextStyle(fontSize: 12, color: subtle),
            ),
            const SizedBox(height: 16),
            TextField(
              controller: _urlCtrl,
              style: TextStyle(color: fg),
              keyboardType: TextInputType.url,
              decoration: InputDecoration(
                labelText: 'Server URL',
                hintText: 'https://lyrics.example.com',
                labelStyle: TextStyle(color: subtle),
                hintStyle: TextStyle(color: subtle.withAlpha(120)),
                border: const OutlineInputBorder(),
              ),
            ),
            const SizedBox(height: 12),
            TextField(
              controller: _keyCtrl,
              obscureText: _obscureKey,
              style: TextStyle(color: fg),
              decoration: InputDecoration(
                labelText: 'API Key (optional)',
                labelStyle: TextStyle(color: subtle),
                border: const OutlineInputBorder(),
                suffixIcon: IconButton(
                  icon: Icon(
                    _obscureKey
                        ? Icons.visibility_rounded
                        : Icons.visibility_off_rounded,
                    color: subtle,
                  ),
                  onPressed: () => setState(() => _obscureKey = !_obscureKey),
                ),
              ),
            ),
            const SizedBox(height: 12),
            DropdownButtonFormField<String>(
              initialValue: _targetLang,
              dropdownColor: Theme.of(context).dialogTheme.backgroundColor,
              style: TextStyle(color: fg),
              decoration: InputDecoration(
                labelText: 'Translation Language',
                labelStyle: TextStyle(color: subtle),
                border: const OutlineInputBorder(),
              ),
              items: _languages
                  .map(
                    (item) => DropdownMenuItem<String>(
                      value: item.$1,
                      child: Text(item.$2, style: TextStyle(color: fg)),
                    ),
                  )
                  .toList(),
              onChanged: (val) {
                if (val != null) setState(() => _targetLang = val);
              },
            ),
            if (_statusMsg != null) ...[
              const SizedBox(height: 12),
              Row(
                children: [
                  Icon(
                    _statusOk
                        ? Icons.check_circle_rounded
                        : Icons.warning_amber_rounded,
                    color: _statusOk ? Colors.greenAccent : Colors.orangeAccent,
                    size: 18,
                  ),
                  const SizedBox(width: 8),
                  Expanded(
                    child: Text(
                      _statusMsg!,
                      style: TextStyle(
                        fontSize: 12,
                        color: _statusOk
                            ? Colors.greenAccent
                            : Colors.orangeAccent,
                      ),
                    ),
                  ),
                ],
              ),
            ],
            const SizedBox(height: 16),
            Row(
              children: [
                Expanded(
                  child: ElevatedButton.icon(
                    onPressed: _testing ? null : _testAndSave,
                    icon: _testing
                        ? const SizedBox(
                            width: 14,
                            height: 14,
                            child: CircularProgressIndicator(strokeWidth: 2),
                          )
                        : const Icon(Icons.cloud_done_rounded, size: 18),
                    label: Text(
                      lyricBridge.isConfigured ? 'Test & Update' : 'Connect',
                    ),
                  ),
                ),
              ],
            ),
            const SizedBox(height: 8),
            Row(
              mainAxisAlignment: MainAxisAlignment.spaceBetween,
              children: [
                TextButton(
                  onPressed: () async {
                    await lyricBridge.clearOfflineCache();
                    showCenterMessage('LyricBridge cache cleared');
                  },
                  child: Text('Clear Cache', style: TextStyle(color: subtle)),
                ),
                if (lyricBridge.isConfigured)
                  TextButton(
                    onPressed: _disconnect,
                    child: const Text(
                      'Disconnect',
                      style: TextStyle(color: Colors.redAccent),
                    ),
                  ),
              ],
            ),
          ],
        ),
      ),
    );
  }
}
