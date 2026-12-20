import 'package:material_ui/material_ui.dart';
import 'package:sylvakru/base/services/color_manager.dart';
import 'package:sylvakru/base/services/jam_bridge_service.dart';

class JamBridgeSettingsDialog extends StatefulWidget {
  const JamBridgeSettingsDialog({super.key});

  @override
  State<JamBridgeSettingsDialog> createState() =>
      _JamBridgeSettingsDialogState();
}

class _JamBridgeSettingsDialogState extends State<JamBridgeSettingsDialog> {
  late final TextEditingController _urlCtrl;
  late final TextEditingController _keyCtrl;
  late final TextEditingController _nameCtrl;
  bool _testing = false;
  bool _obscureKey = true;
  String? _statusMsg;
  bool _statusOk = false;

  @override
  void initState() {
    super.initState();
    _urlCtrl = TextEditingController(text: jamBridge.baseUrl);
    _keyCtrl = TextEditingController(text: jamBridge.apiKey);
    _nameCtrl = TextEditingController(text: jamBridge.displayName);
  }

  @override
  void dispose() {
    _urlCtrl.dispose();
    _keyCtrl.dispose();
    _nameCtrl.dispose();
    super.dispose();
  }

  Future<void> _testAndSave() async {
    setState(() {
      _testing = true;
      _statusMsg = null;
    });
    final url = _urlCtrl.text.trim();
    final key = _keyCtrl.text.trim();
    final name = _nameCtrl.text.trim();
    try {
      final health = await jamBridge.checkHealth(url, key);
      if (health.status != 'ok') {
        throw JamBridgeException('Status: ${health.status}');
      }
      await jamBridge.verifyAuth(url, key);
      await jamBridge.saveConfiguration(
        urlString: url,
        apiKey: key,
        displayName: name,
      );
      if (mounted) {
        setState(() {
          _statusOk = true;
          _statusMsg =
              'Connected — JamBridge v${health.version} · ${health.protocol}';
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
    await jamBridge.clearConfiguration();
    if (!mounted) return;
    setState(() {
      _urlCtrl.clear();
      _keyCtrl.clear();
      _nameCtrl.clear();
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
                Icon(Icons.group_rounded, color: fg),
                const SizedBox(width: 10),
                Text(
                  'JamBridge',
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
              'Connect your self-hosted JamBridge server to listen in sync with friends across Cassette, Sylvakru, and any jambridge/v1 client.',
              style: TextStyle(fontSize: 12, color: subtle),
            ),
            const SizedBox(height: 16),
            TextField(
              controller: _urlCtrl,
              style: TextStyle(color: fg),
              keyboardType: TextInputType.url,
              decoration: InputDecoration(
                labelText: 'Server URL',
                hintText: 'https://jam.example.com',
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
            TextField(
              controller: _nameCtrl,
              style: TextStyle(color: fg),
              decoration: InputDecoration(
                labelText: 'Display Name',
                hintText: 'Your name in Jam rooms',
                labelStyle: TextStyle(color: subtle),
                hintStyle: TextStyle(color: subtle.withAlpha(120)),
                border: const OutlineInputBorder(),
              ),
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
                      jamBridge.isConfigured ? 'Test & Update' : 'Connect',
                    ),
                  ),
                ),
              ],
            ),
            if (jamBridge.isConfigured) ...[
              const SizedBox(height: 8),
              Align(
                alignment: Alignment.centerRight,
                child: TextButton(
                  onPressed: _disconnect,
                  child: const Text(
                    'Disconnect',
                    style: TextStyle(color: Colors.redAccent),
                  ),
                ),
              ),
            ],
          ],
        ),
      ),
    );
  }
}
