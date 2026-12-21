import 'dart:io';

import 'package:flutter/services.dart';
import 'package:material_ui/material_ui.dart';
import 'package:sylvakru/base/app.dart';
import 'package:sylvakru/base/data/library.dart';
import 'package:sylvakru/base/data/playlist.dart';
import 'package:sylvakru/base/my_audio_metadata.dart';
import 'package:sylvakru/base/services/color_manager.dart';
import 'package:sylvakru/base/services/interaction.dart';
import 'package:sylvakru/base/services/jam_bridge_models.dart';
import 'package:sylvakru/base/services/jam_bridge_service.dart';
import 'package:sylvakru/base/utils/metadata_utils.dart';
import 'package:sylvakru/base/widgets/cover_art_widget.dart';
import 'package:sylvakru/base/widgets/jam_bridge_settings_dialog.dart';
import 'package:sylvakru/base/widgets/playlist_widgets.dart';

/// Opens the JamBridge panel cleanly on both mobile (sheet) and desktop (dialog).
void showJamSessionPanel(BuildContext context, {String? initialInviteCode}) {
  if (isMobile) {
    showModalBottomSheet(
      context: context,
      isScrollControlled: true,
      backgroundColor: Colors.transparent,
      builder: (_) => FractionallySizedBox(
        heightFactor: 0.90,
        child: ClipRRect(
          borderRadius: const BorderRadius.vertical(top: Radius.circular(24)),
          child: Material(
            color: const Color(0xFF14121E),
            child: JamSessionPanel(initialInviteCode: initialInviteCode),
          ),
        ),
      ),
    );
  } else {
    showAnimationDialog(
      context: context,
      child: SizedBox(
        width: 520,
        height: 660,
        child: JamSessionPanel(initialInviteCode: initialInviteCode),
      ),
    );
  }
}

class JamSessionPanel extends StatefulWidget {
  final String? initialInviteCode;
  const JamSessionPanel({super.key, this.initialInviteCode});

  @override
  State<JamSessionPanel> createState() => _JamSessionPanelState();
}

class _JamSessionPanelState extends State<JamSessionPanel> {
  static const _reactions = ['🔥', '❤️', '🎉', '👏', '😮', '😭', '🎵', '⚡'];

  late final TextEditingController _nameCtrl;
  late final TextEditingController _roomNameCtrl;
  late final TextEditingController _codeCtrl;

  int _lobbyTab = 0; // 0 = Crear, 1 = Unirse
  int _roomTab = 0; // 0 = Cola, 1 = Historial, 2 = Sugerencias
  bool _showHostSettings = false;
  JamMode _mode = JamMode.syncedListen;
  JamPermissionMode _permission = JamPermissionMode.everyoneControls;
  JamRoomPreviewDto? _preview;

  @override
  void initState() {
    super.initState();
    final defaultName = jamBridge.displayName.isNotEmpty
        ? jamBridge.displayName
        : (Platform.isAndroid
              ? 'Android'
              : Platform.isWindows
              ? 'Windows'
              : 'Sylvakru');
    _nameCtrl = TextEditingController(text: defaultName);
    _roomNameCtrl = TextEditingController();
    _codeCtrl = TextEditingController(text: widget.initialInviteCode ?? '');
    if (widget.initialInviteCode != null &&
        widget.initialInviteCode!.isNotEmpty) {
      _lobbyTab = 1;
      _loadPreview(widget.initialInviteCode!);
    }
  }

  @override
  void dispose() {
    _nameCtrl.dispose();
    _roomNameCtrl.dispose();
    _codeCtrl.dispose();
    super.dispose();
  }

  Future<void> _loadPreview(String code) async {
    final clean = JamBridgeSessionManager.normalizeRoomCode(code);
    if (clean.length < 6) {
      if (mounted) setState(() => _preview = null);
      return;
    }
    final res = await jamBridge.previewRoom(clean);
    if (mounted) setState(() => _preview = res);
  }

  void _copy(String value, String message) {
    Clipboard.setData(ClipboardData(text: value));
    showCenterMessage(message);
  }

  void _openAddSongsSheet({bool suggestOnly = false}) {
    showModalBottomSheet(
      context: context,
      isScrollControlled: true,
      backgroundColor: const Color(0xFF14121E),
      shape: const RoundedRectangleBorder(
        borderRadius: BorderRadius.vertical(top: Radius.circular(20)),
      ),
      builder: (_) => FractionallySizedBox(
        heightFactor: 0.84,
        child: _JamAddSongsPicker(suggestOnly: suggestOnly),
      ),
    );
  }

  Widget _trackThumbnail(JamTrackDto track) {
    final local = library.id2Song[track.songId];
    if (local != null) {
      return CoverArtWidget(size: 40, borderRadius: 6, picture: local.picture);
    }
    final coverUrl = jamBridge.proxyCoverUrlFor(track.uid);
    if (coverUrl != null) {
      return ClipRRect(
        borderRadius: BorderRadius.circular(6),
        child: Image.network(
          coverUrl,
          width: 40,
          height: 40,
          fit: BoxFit.cover,
          headers: jamBridge.proxyHeaders,
          errorBuilder: (_, _, _) => _fallbackCover(),
        ),
      );
    }
    return _fallbackCover();
  }

  Widget _fallbackCover() {
    return Container(
      width: 40,
      height: 40,
      decoration: BoxDecoration(
        color: Colors.white.withAlpha(18),
        borderRadius: BorderRadius.circular(6),
      ),
      child: const Icon(
        Icons.music_note_rounded,
        color: Colors.white54,
        size: 20,
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final fg = isMobile ? Colors.white : colorManager.getSpecificTextColor();
    final subtle = fg.withAlpha(165);
    const accent = Color(0xFF8B5CF6);

    return ListenableBuilder(
      listenable: jamBridge,
      builder: (context, _) {
        return Column(
          children: [
            // Top bar
            Padding(
              padding: const EdgeInsets.fromLTRB(18, 14, 10, 8),
              child: Row(
                children: [
                  const Icon(Icons.group_rounded, color: accent),
                  const SizedBox(width: 8),
                  Text(
                    'Jam',
                    style: TextStyle(
                      fontSize: 18,
                      fontWeight: FontWeight.bold,
                      color: fg,
                    ),
                  ),
                  const Spacer(),
                  IconButton(
                    tooltip: 'Ajustes de JamBridge',
                    icon: Icon(Icons.settings_rounded, color: subtle, size: 20),
                    onPressed: () {
                      showAnimationDialog(
                        context: context,
                        child: const JamBridgeSettingsDialog(),
                      );
                    },
                  ),
                  IconButton(
                    icon: Icon(Icons.close_rounded, color: subtle),
                    onPressed: () => Navigator.pop(context),
                  ),
                ],
              ),
            ),
            const Divider(height: 1, color: Colors.white12),
            Expanded(
              child: !jamBridge.isConfigured
                  ? _buildUnconfigured(fg, subtle, accent)
                  : jamBridge.isActive && jamBridge.room != null
                  ? _buildActiveRoom(jamBridge.room!, fg, subtle, accent)
                  : _buildLobby(fg, subtle, accent),
            ),
          ],
        );
      },
    );
  }

  Widget _buildUnconfigured(Color fg, Color subtle, Color accent) {
    return Center(
      child: Padding(
        padding: const EdgeInsets.all(28),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            Icon(Icons.group_rounded, size: 54, color: accent),
            const SizedBox(height: 14),
            Text(
              'Escucha sincronizada con JamBridge',
              textAlign: TextAlign.center,
              style: TextStyle(
                fontSize: 18,
                fontWeight: FontWeight.bold,
                color: fg,
              ),
            ),
            const SizedBox(height: 8),
            Text(
              'Conecta tu servidor JamBridge para sincronizar reproducción entre Sylvakru, Cassette y cualquier cliente compatible.',
              textAlign: TextAlign.center,
              style: TextStyle(fontSize: 13, color: subtle),
            ),
            const SizedBox(height: 20),
            ElevatedButton.icon(
              style: ElevatedButton.styleFrom(backgroundColor: accent),
              onPressed: () {
                showAnimationDialog(
                  context: context,
                  child: const JamBridgeSettingsDialog(),
                );
              },
              icon: const Icon(Icons.tune_rounded, color: Colors.white),
              label: const Text(
                'Configurar JamBridge',
                style: TextStyle(color: Colors.white),
              ),
            ),
          ],
        ),
      ),
    );
  }

  Widget _buildLobby(Color fg, Color subtle, Color accent) {
    return ListView(
      padding: const EdgeInsets.all(18),
      children: [
        SegmentedButton<int>(
          segments: const [
            ButtonSegment(value: 0, label: Text('Crear Jam')),
            ButtonSegment(value: 1, label: Text('Unirse')),
          ],
          selected: {_lobbyTab},
          onSelectionChanged: (s) => setState(() => _lobbyTab = s.first),
        ),
        if (jamBridge.lastError != null) ...[
          const SizedBox(height: 12),
          Container(
            padding: const EdgeInsets.all(10),
            decoration: BoxDecoration(
              color: Colors.orange.withAlpha(35),
              borderRadius: BorderRadius.circular(10),
            ),
            child: Text(
              jamBridge.lastError!,
              style: const TextStyle(color: Colors.orangeAccent, fontSize: 12),
            ),
          ),
        ],
        const SizedBox(height: 16),
        TextField(
          controller: _nameCtrl,
          style: TextStyle(color: fg),
          decoration: InputDecoration(
            labelText: 'Tu nombre',
            labelStyle: TextStyle(color: subtle),
            border: const OutlineInputBorder(),
          ),
        ),
        const SizedBox(height: 14),
        if (_lobbyTab == 0) ...[
          TextField(
            controller: _roomNameCtrl,
            style: TextStyle(color: fg),
            decoration: InputDecoration(
              labelText: 'Nombre de la sala (opcional)',
              labelStyle: TextStyle(color: subtle),
              border: const OutlineInputBorder(),
            ),
          ),
          const SizedBox(height: 14),
          DropdownButtonFormField<JamMode>(
            initialValue: _mode,
            dropdownColor: const Color(0xFF1F1B2E),
            style: TextStyle(color: fg),
            decoration: InputDecoration(
              labelText: 'Modo de audio',
              labelStyle: TextStyle(color: subtle),
              border: const OutlineInputBorder(),
            ),
            items: const [
              DropdownMenuItem(
                value: JamMode.syncedListen,
                child: Text('Escucha sincronizada (todos escuchan)'),
              ),
              DropdownMenuItem(
                value: JamMode.remoteSpeaker,
                child: Text('Altavoz remoto (solo suena anfitrión)'),
              ),
            ],
            onChanged: (v) {
              if (v != null) setState(() => _mode = v);
            },
          ),
          const SizedBox(height: 14),
          DropdownButtonFormField<JamPermissionMode>(
            initialValue: _permission,
            dropdownColor: const Color(0xFF1F1B2E),
            style: TextStyle(color: fg),
            decoration: InputDecoration(
              labelText: 'Permisos',
              labelStyle: TextStyle(color: subtle),
              border: const OutlineInputBorder(),
            ),
            items: const [
              DropdownMenuItem(
                value: JamPermissionMode.everyoneControls,
                child: Text('Todos controlan'),
              ),
              DropdownMenuItem(
                value: JamPermissionMode.guestsQueueOnly,
                child: Text('Invitados solo agregan a la cola'),
              ),
              DropdownMenuItem(
                value: JamPermissionMode.hostOnly,
                child: Text('Solo anfitrión (invitados sugieren)'),
              ),
            ],
            onChanged: (v) {
              if (v != null) setState(() => _permission = v);
            },
          ),
          const SizedBox(height: 18),
          ElevatedButton.icon(
            style: ElevatedButton.styleFrom(
              backgroundColor: accent,
              padding: const EdgeInsets.symmetric(vertical: 14),
            ),
            onPressed: jamBridge.isConnecting
                ? null
                : () => jamBridge.startJam(
                    roomName: _roomNameCtrl.text,
                    hostName: _nameCtrl.text,
                    mode: _mode,
                    permissionMode: _permission,
                  ),
            icon: jamBridge.isConnecting
                ? const SizedBox(
                    width: 16,
                    height: 16,
                    child: CircularProgressIndicator(
                      strokeWidth: 2,
                      color: Colors.white,
                    ),
                  )
                : const Icon(Icons.podcasts_rounded, color: Colors.white),
            label: const Text(
              'Iniciar Jam',
              style: TextStyle(
                color: Colors.white,
                fontWeight: FontWeight.bold,
              ),
            ),
          ),
        ] else ...[
          TextField(
            controller: _codeCtrl,
            style: TextStyle(
              color: fg,
              fontSize: 20,
              letterSpacing: 3,
              fontWeight: FontWeight.bold,
            ),
            textCapitalization: TextCapitalization.characters,
            decoration: InputDecoration(
              labelText: 'Código de sala',
              hintText: 'K7M-4P9',
              labelStyle: TextStyle(color: subtle),
              border: const OutlineInputBorder(),
            ),
            onChanged: _loadPreview,
          ),
          if (_preview != null) ...[
            const SizedBox(height: 12),
            Container(
              padding: const EdgeInsets.all(12),
              decoration: BoxDecoration(
                color: Colors.white.withAlpha(14),
                borderRadius: BorderRadius.circular(12),
              ),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(
                    _preview!.name,
                    style: TextStyle(
                      color: fg,
                      fontWeight: FontWeight.bold,
                      fontSize: 15,
                    ),
                  ),
                  const SizedBox(height: 2),
                  Text(
                    'Anfitrión: ${_preview!.hostName} · ${_preview!.participantCount} en sala',
                    style: TextStyle(color: subtle, fontSize: 12),
                  ),
                  if (_preview!.currentTrack != null) ...[
                    const SizedBox(height: 4),
                    Text(
                      '♪ ${_preview!.currentTrack!.title} — ${_preview!.currentTrack!.artist}',
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: TextStyle(color: accent, fontSize: 12),
                    ),
                  ],
                ],
              ),
            ),
          ],
          const SizedBox(height: 18),
          ElevatedButton.icon(
            style: ElevatedButton.styleFrom(
              backgroundColor: accent,
              padding: const EdgeInsets.symmetric(vertical: 14),
            ),
            onPressed: jamBridge.isConnecting
                ? null
                : () => jamBridge.joinJam(
                    code: _codeCtrl.text,
                    name: _nameCtrl.text,
                  ),
            icon: jamBridge.isConnecting
                ? const SizedBox(
                    width: 16,
                    height: 16,
                    child: CircularProgressIndicator(
                      strokeWidth: 2,
                      color: Colors.white,
                    ),
                  )
                : const Icon(Icons.login_rounded, color: Colors.white),
            label: const Text(
              'Unirse al Jam',
              style: TextStyle(
                color: Colors.white,
                fontWeight: FontWeight.bold,
              ),
            ),
          ),
        ],
      ],
    );
  }

  Widget _buildActiveRoom(
    JamRoomSnapshotDto room,
    Color fg,
    Color subtle,
    Color accent,
  ) {
    final statusLabel = jamBridge.isReconnecting
        ? 'Reconectando…'
        : room.mode == JamMode.remoteSpeaker
        ? (jamBridge.isHost
              ? 'Altavoz remoto · Suena aquí'
              : 'Altavoz remoto · Suena en anfitrión')
        : 'Sincronizado · NTP ${jamBridge.clockOffsetMs >= 0 ? '+' : ''}${jamBridge.clockOffsetMs} ms';
    final pendingSug = room.suggestions.length;

    return Column(
      children: [
        // Compact header + invite + reactions + participants (NO now-playing/playback controls!)
        Padding(
          padding: const EdgeInsets.fromLTRB(16, 12, 16, 8),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              if (jamBridge.lastReaction != null)
                Container(
                  padding: const EdgeInsets.symmetric(
                    horizontal: 12,
                    vertical: 8,
                  ),
                  margin: const EdgeInsets.only(bottom: 10),
                  decoration: BoxDecoration(
                    color: accent.withAlpha(45),
                    borderRadius: BorderRadius.circular(12),
                    border: Border.all(color: accent.withAlpha(120)),
                  ),
                  child: Row(
                    children: [
                      Text(
                        jamBridge.lastReaction!.emoji,
                        style: const TextStyle(fontSize: 20),
                      ),
                      const SizedBox(width: 8),
                      Expanded(
                        child: Text(
                          '${jamBridge.lastReaction!.fromName} reaccionó',
                          style: TextStyle(
                            color: fg,
                            fontWeight: FontWeight.w600,
                            fontSize: 13,
                          ),
                        ),
                      ),
                    ],
                  ),
                ),

              // Room title + code + copy actions
              Container(
                padding: const EdgeInsets.all(12),
                decoration: BoxDecoration(
                  color: Colors.white.withAlpha(12),
                  borderRadius: BorderRadius.circular(14),
                ),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Row(
                      children: [
                        Container(
                          width: 9,
                          height: 9,
                          decoration: BoxDecoration(
                            shape: BoxShape.circle,
                            color: jamBridge.isConnected
                                ? Colors.greenAccent
                                : Colors.orangeAccent,
                          ),
                        ),
                        const SizedBox(width: 8),
                        Expanded(
                          child: Text(
                            room.name,
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                            style: TextStyle(
                              color: fg,
                              fontWeight: FontWeight.bold,
                              fontSize: 15,
                            ),
                          ),
                        ),
                        if (jamBridge.isHost)
                          IconButton(
                            visualDensity: VisualDensity.compact,
                            tooltip: 'Opciones de sala',
                            icon: Icon(
                              _showHostSettings
                                  ? Icons.tune_rounded
                                  : Icons.tune_outlined,
                              color: _showHostSettings ? accent : subtle,
                              size: 20,
                            ),
                            onPressed: () => setState(
                              () => _showHostSettings = !_showHostSettings,
                            ),
                          ),
                      ],
                    ),
                    Text(
                      statusLabel,
                      style: TextStyle(color: subtle, fontSize: 11),
                    ),
                    const SizedBox(height: 8),
                    Row(
                      children: [
                        Container(
                          padding: const EdgeInsets.symmetric(
                            horizontal: 10,
                            vertical: 5,
                          ),
                          decoration: BoxDecoration(
                            color: accent.withAlpha(35),
                            borderRadius: BorderRadius.circular(8),
                          ),
                          child: Text(
                            jamBridge.formattedCode,
                            style: const TextStyle(
                              color: Color(0xFFC4B5FD),
                              fontWeight: FontWeight.bold,
                              fontSize: 15,
                              letterSpacing: 2,
                            ),
                          ),
                        ),
                        const SizedBox(width: 8),
                        OutlinedButton.icon(
                          style: OutlinedButton.styleFrom(
                            visualDensity: VisualDensity.compact,
                            padding: const EdgeInsets.symmetric(horizontal: 10),
                          ),
                          onPressed: () => _copy(room.code, 'Código copiado'),
                          icon: const Icon(Icons.copy_rounded, size: 15),
                          label: const Text('Código', style: TextStyle(fontSize: 12)),
                        ),
                        const SizedBox(width: 6),
                        if (jamBridge.credentials != null &&
                            jamBridge.credentials!.joinUrl.isNotEmpty)
                          OutlinedButton.icon(
                            style: OutlinedButton.styleFrom(
                              visualDensity: VisualDensity.compact,
                              padding: const EdgeInsets.symmetric(
                                horizontal: 10,
                              ),
                            ),
                            onPressed: () => _copy(
                              jamBridge.credentials!.joinUrl,
                              'Enlace copiado',
                            ),
                            icon: const Icon(Icons.link_rounded, size: 15),
                            label: const Text('Link', style: TextStyle(fontSize: 12)),
                          ),
                      ],
                    ),
                    if (_showHostSettings && jamBridge.isHost) ...[
                      const SizedBox(height: 10),
                      Row(
                        children: [
                          Expanded(
                            child: DropdownButtonFormField<JamMode>(
                              initialValue: room.mode,
                              isExpanded: true,
                              dropdownColor: const Color(0xFF1F1B2E),
                              style: TextStyle(color: fg, fontSize: 12),
                              decoration: InputDecoration(
                                labelText: 'Modo',
                                isDense: true,
                                labelStyle: TextStyle(color: subtle, fontSize: 11),
                                border: const OutlineInputBorder(),
                              ),
                              items: const [
                                DropdownMenuItem(
                                  value: JamMode.syncedListen,
                                  child: Text('Sincronizado'),
                                ),
                                DropdownMenuItem(
                                  value: JamMode.remoteSpeaker,
                                  child: Text('Altavoz remoto'),
                                ),
                              ],
                              onChanged: (v) {
                                if (v != null) {
                                  jamBridge.requestUpdateSettings(mode: v);
                                }
                              },
                            ),
                          ),
                          const SizedBox(width: 8),
                          Expanded(
                            child: DropdownButtonFormField<JamPermissionMode>(
                              initialValue: room.permissionMode,
                              isExpanded: true,
                              dropdownColor: const Color(0xFF1F1B2E),
                              style: TextStyle(color: fg, fontSize: 12),
                              decoration: InputDecoration(
                                labelText: 'Permisos',
                                isDense: true,
                                labelStyle: TextStyle(color: subtle, fontSize: 11),
                                border: const OutlineInputBorder(),
                              ),
                              items: const [
                                DropdownMenuItem(
                                  value: JamPermissionMode.everyoneControls,
                                  child: Text('Todos'),
                                ),
                                DropdownMenuItem(
                                  value: JamPermissionMode.guestsQueueOnly,
                                  child: Text('Solo cola'),
                                ),
                                DropdownMenuItem(
                                  value: JamPermissionMode.hostOnly,
                                  child: Text('Solo host'),
                                ),
                              ],
                              onChanged: (v) {
                                if (v != null) {
                                  jamBridge.requestUpdateSettings(
                                    permissionMode: v,
                                  );
                                }
                              },
                            ),
                          ),
                        ],
                      ),
                    ],
                  ],
                ),
              ),

              const SizedBox(height: 8),

              // Participants horizontal strip + reactions
              SizedBox(
                height: 32,
                child: ListView(
                  scrollDirection: Axis.horizontal,
                  children: [
                    for (final p in room.participants)
                      Padding(
                        padding: const EdgeInsets.only(right: 6),
                        child: _participantChip(p, fg, subtle, accent),
                      ),
                  ],
                ),
              ),
              const SizedBox(height: 6),
              SizedBox(
                height: 32,
                child: ListView(
                  scrollDirection: Axis.horizontal,
                  children: [
                    for (final emoji in _reactions)
                      Padding(
                        padding: const EdgeInsets.only(right: 6),
                        child: InkWell(
                          borderRadius: BorderRadius.circular(14),
                          onTap: () => jamBridge.sendReaction(emoji),
                          child: Container(
                            padding: const EdgeInsets.symmetric(
                              horizontal: 9,
                              vertical: 4,
                            ),
                            decoration: BoxDecoration(
                              color: Colors.white.withAlpha(14),
                              borderRadius: BorderRadius.circular(14),
                            ),
                            child: Text(
                              emoji,
                              style: const TextStyle(fontSize: 16),
                            ),
                          ),
                        ),
                      ),
                  ],
                ),
              ),
              const SizedBox(height: 10),

              // Tabs: Cola · Historial · Sugerencias
              SizedBox(
                width: double.infinity,
                child: SegmentedButton<int>(
                  showSelectedIcon: false,
                  segments: [
                    ButtonSegment(
                      value: 0,
                      label: Text('Cola (${room.queue.length})', style: const TextStyle(fontSize: 12)),
                    ),
                    ButtonSegment(
                      value: 1,
                      label: Text('Historial (${room.history.length})', style: const TextStyle(fontSize: 12)),
                    ),
                    ButtonSegment(
                      value: 2,
                      label: Row(
                        mainAxisSize: MainAxisSize.min,
                        children: [
                          const Text('Sugerir', style: TextStyle(fontSize: 12)),
                          if (pendingSug > 0) ...[
                            const SizedBox(width: 4),
                            Container(
                              padding: const EdgeInsets.symmetric(
                                horizontal: 5,
                                vertical: 1,
                              ),
                              decoration: BoxDecoration(
                                color: accent,
                                borderRadius: BorderRadius.circular(8),
                              ),
                              child: Text(
                                '$pendingSug',
                                style: const TextStyle(
                                  color: Colors.white,
                                  fontSize: 10,
                                  fontWeight: FontWeight.bold,
                                ),
                              ),
                            ),
                          ],
                        ],
                      ),
                    ),
                  ],
                  selected: {_roomTab},
                  onSelectionChanged: (s) => setState(() => _roomTab = s.first),
                ),
              ),
            ],
          ),
        ),

        const Divider(height: 1, color: Colors.white12),

        // Tab content
        Expanded(
          child: _roomTab == 0
              ? _buildQueueTab(room, fg, subtle, accent)
              : _roomTab == 1
              ? _buildHistoryTab(room, fg, subtle, accent)
              : _buildSuggestionsTab(room, fg, subtle, accent),
        ),

        // Bottom bar: Add / Suggest + Leave / End Jam
        const Divider(height: 1, color: Colors.white12),
        Padding(
          padding: const EdgeInsets.fromLTRB(14, 8, 14, 12),
          child: Row(
            children: [
              ElevatedButton.icon(
                style: ElevatedButton.styleFrom(
                  backgroundColor: accent,
                  visualDensity: VisualDensity.compact,
                ),
                onPressed: () => _openAddSongsSheet(
                  suggestOnly: !jamBridge.canEditQueue || _roomTab == 2,
                ),
                icon: Icon(
                  (!jamBridge.canEditQueue || _roomTab == 2)
                      ? Icons.lightbulb_outline_rounded
                      : Icons.add_rounded,
                  color: Colors.white,
                  size: 18,
                ),
                label: Text(
                  (!jamBridge.canEditQueue || _roomTab == 2)
                      ? 'Sugerir'
                      : 'Agregar',
                  style: const TextStyle(color: Colors.white, fontSize: 12),
                ),
              ),
              const Spacer(),
              TextButton.icon(
                onPressed: () => jamBridge.leaveJam(),
                icon: const Icon(
                  Icons.exit_to_app_rounded,
                  color: Colors.orangeAccent,
                  size: 18,
                ),
                label: const Text(
                  'Salir',
                  style: TextStyle(color: Colors.orangeAccent, fontSize: 12),
                ),
              ),
              if (jamBridge.isHost)
                TextButton.icon(
                  onPressed: () => jamBridge.endJam(),
                  icon: const Icon(
                    Icons.stop_circle_outlined,
                    color: Colors.redAccent,
                    size: 18,
                  ),
                  label: const Text(
                    'Terminar',
                    style: TextStyle(color: Colors.redAccent, fontSize: 12),
                  ),
                ),
            ],
          ),
        ),
      ],
    );
  }

  Widget _participantChip(
    JamParticipantDto p,
    Color fg,
    Color subtle,
    Color accent,
  ) {
    final isMe = p.id == jamBridge.participantId;
    final canManage = jamBridge.isHost && !isMe;

    final chip = Container(
      padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 4),
      decoration: BoxDecoration(
        color: p.isHost ? accent.withAlpha(45) : Colors.white.withAlpha(14),
        borderRadius: BorderRadius.circular(14),
        border: Border.all(
          color: p.online ? Colors.greenAccent.withAlpha(110) : Colors.white12,
        ),
      ),
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          Container(
            width: 7,
            height: 7,
            decoration: BoxDecoration(
              shape: BoxShape.circle,
              color: p.online ? Colors.greenAccent : Colors.grey,
            ),
          ),
          const SizedBox(width: 6),
          Text(
            '${p.name}${p.isHost ? ' ★' : ''}${isMe ? ' (tú)' : ''}',
            style: TextStyle(color: fg, fontSize: 12),
          ),
          if (canManage) ...[
            const SizedBox(width: 2),
            Icon(Icons.more_vert, size: 14, color: subtle),
          ],
        ],
      ),
    );

    if (!canManage) return chip;
    return PopupMenuButton<String>(
      onSelected: (val) {
        if (val == 'host') {
          jamBridge.requestTransferHost(p.id);
        } else if (val == 'kick') {
          jamBridge.requestKickParticipant(p.id);
        }
      },
      itemBuilder: (_) => const [
        PopupMenuItem(value: 'host', child: Text('Hacer anfitrión')),
        PopupMenuItem(
          value: 'kick',
          child: Text('Expulsar', style: TextStyle(color: Colors.redAccent)),
        ),
      ],
      child: chip,
    );
  }

  Widget _buildQueueTab(
    JamRoomSnapshotDto room,
    Color fg,
    Color subtle,
    Color accent,
  ) {
    if (room.queue.isEmpty) {
      return Center(
        child: Text(
          'La cola está vacía. Agrega canciones abajo.',
          style: TextStyle(color: subtle, fontSize: 13),
        ),
      );
    }

    return Column(
      children: [
        if (jamBridge.canEditQueue && room.queue.length > 1)
          Padding(
            padding: const EdgeInsets.fromLTRB(16, 4, 12, 0),
            child: Row(
              children: [
                Text(
                  'Usa el reproductor de la app para controlar el audio',
                  style: TextStyle(color: subtle, fontSize: 11),
                ),
                const Spacer(),
                TextButton(
                  onPressed: () => jamBridge.requestClearUpNext(),
                  child: const Text(
                    'Limpiar cola',
                    style: TextStyle(fontSize: 12, color: Colors.orangeAccent),
                  ),
                ),
              ],
            ),
          ),
        Expanded(
          child: ListView.builder(
            padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 4),
            itemCount: room.queue.length,
            itemBuilder: (_, index) {
              final track = room.queue[index];
              final isCur = index == room.currentIndex;
              final localSong = library.id2Song[track.songId];
              return ListTile(
                dense: true,
                leading: _trackThumbnail(track),
                title: Text(
                  track.title,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: TextStyle(
                    color: isCur ? accent : fg,
                    fontWeight: isCur ? FontWeight.bold : FontWeight.normal,
                  ),
                ),
                subtitle: Text(
                  '${track.artist} · ${track.addedByName}${localSong == null ? ' · Streaming' : ''}',
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: TextStyle(color: subtle, fontSize: 11),
                ),
                trailing: Row(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    if (localSong != null)
                      IconButton(
                        tooltip: 'Agregar a mi playlist',
                        icon: Icon(
                          Icons.playlist_add_rounded,
                          color: subtle,
                          size: 19,
                        ),
                        onPressed: () =>
                            showAddPlaylistDialog(context, [localSong]),
                      ),
                    if (isCur)
                      Icon(
                        room.playback.isPlaying
                            ? Icons.graphic_eq_rounded
                            : Icons.pause_rounded,
                        color: accent,
                        size: 18,
                      )
                    else if (jamBridge.canEditQueue)
                      IconButton(
                        tooltip: 'Quitar de la cola',
                        icon: Icon(
                          Icons.remove_circle_outline,
                          color: subtle,
                          size: 18,
                        ),
                        onPressed: () =>
                            jamBridge.requestRemoveTrack(track.uid),
                      ),
                  ],
                ),
                onTap: jamBridge.canControlPlayback
                    ? () => jamBridge.requestJump(index)
                    : null,
              );
            },
          ),
        ),
      ],
    );
  }

  Widget _buildHistoryTab(
    JamRoomSnapshotDto room,
    Color fg,
    Color subtle,
    Color accent,
  ) {
    if (room.history.isEmpty) {
      return Center(
        child: Text(
          'Aún no hay historial en este Jam.',
          style: TextStyle(color: subtle, fontSize: 13),
        ),
      );
    }

    return ListView.builder(
      padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 6),
      itemCount: room.history.length,
      itemBuilder: (_, index) {
        final entry = room.history[index];
        final localSong = library.id2Song[entry.songId];
        return ListTile(
          dense: true,
          leading: _trackThumbnail(entry),
          title: Text(
            entry.title,
            maxLines: 1,
            overflow: TextOverflow.ellipsis,
            style: TextStyle(color: fg),
          ),
          subtitle: Text(
            '${entry.artist} · ${entry.addedByName}',
            maxLines: 1,
            overflow: TextOverflow.ellipsis,
            style: TextStyle(color: subtle, fontSize: 11),
          ),
          trailing: Row(
            mainAxisSize: MainAxisSize.min,
            children: [
              IconButton(
                tooltip: jamBridge.canEditQueue
                    ? 'Agregar a la cola'
                    : 'Sugerir al anfitrión',
                icon: Icon(
                  jamBridge.canEditQueue
                      ? Icons.add_to_queue_rounded
                      : Icons.lightbulb_outline_rounded,
                  color: accent,
                  size: 20,
                ),
                onPressed: () => jamBridge.requestAddHistoryTrack(entry),
              ),
              IconButton(
                tooltip: localSong != null
                    ? 'Agregar a mi playlist'
                    : 'No está en tu biblioteca',
                icon: Icon(
                  Icons.playlist_add_rounded,
                  color: localSong != null ? fg : subtle.withAlpha(70),
                  size: 20,
                ),
                onPressed: localSong != null
                    ? () => showAddPlaylistDialog(context, [localSong])
                    : null,
              ),
            ],
          ),
        );
      },
    );
  }

  Widget _buildSuggestionsTab(
    JamRoomSnapshotDto room,
    Color fg,
    Color subtle,
    Color accent,
  ) {
    if (room.suggestions.isEmpty) {
      return Center(
        child: Padding(
          padding: const EdgeInsets.all(24),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              Icon(Icons.lightbulb_outline_rounded, color: subtle, size: 36),
              const SizedBox(height: 8),
              Text(
                'No hay sugerencias pendientes.',
                style: TextStyle(color: subtle, fontSize: 13),
              ),
              const SizedBox(height: 4),
              Text(
                'Los invitados pueden sugerir canciones (incluso si el anfitrión no las tiene en su carpeta).',
                textAlign: TextAlign.center,
                style: TextStyle(color: subtle.withAlpha(140), fontSize: 11),
              ),
            ],
          ),
        ),
      );
    }

    return ListView.builder(
      padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 6),
      itemCount: room.suggestions.length,
      itemBuilder: (_, index) {
        final sug = room.suggestions[index];
        final inMyLib = library.id2Song.containsKey(sug.songId);
        final isMine = sug.addedById == jamBridge.participantId;
        return ListTile(
          dense: true,
          leading: _trackThumbnail(sug),
          title: Text(
            sug.title,
            maxLines: 1,
            overflow: TextOverflow.ellipsis,
            style: TextStyle(color: fg),
          ),
          subtitle: Text(
            '${sug.artist} · Sugerida por ${sug.addedByName}${inMyLib ? '' : ' · Streaming proxy'}',
            maxLines: 1,
            overflow: TextOverflow.ellipsis,
            style: TextStyle(color: subtle, fontSize: 11),
          ),
          trailing: jamBridge.isHost
              ? Row(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    IconButton(
                      tooltip: 'Aceptar como siguiente',
                      icon: const Icon(
                        Icons.queue_play_next_rounded,
                        color: Colors.greenAccent,
                        size: 20,
                      ),
                      onPressed: () => jamBridge.requestAcceptSuggestion(
                        sug.uid,
                        playNext: true,
                      ),
                    ),
                    IconButton(
                      tooltip: 'Aceptar al final de la cola',
                      icon: Icon(
                        Icons.check_circle_rounded,
                        color: accent,
                        size: 20,
                      ),
                      onPressed: () => jamBridge.requestAcceptSuggestion(
                        sug.uid,
                        playNext: false,
                      ),
                    ),
                    IconButton(
                      tooltip: 'Rechazar',
                      icon: const Icon(
                        Icons.cancel_outlined,
                        color: Colors.redAccent,
                        size: 20,
                      ),
                      onPressed: () =>
                          jamBridge.requestRejectSuggestion(sug.uid),
                    ),
                  ],
                )
              : (isMine
                    ? IconButton(
                        tooltip: 'Retirar sugerencia',
                        icon: Icon(
                          Icons.close_rounded,
                          color: subtle,
                          size: 19,
                        ),
                        onPressed: () =>
                            jamBridge.requestRejectSuggestion(sug.uid),
                      )
                    : null),
        );
      },
    );
  }
}

class _JamAddSongsPicker extends StatefulWidget {
  final bool suggestOnly;
  const _JamAddSongsPicker({this.suggestOnly = false});

  @override
  State<_JamAddSongsPicker> createState() => _JamAddSongsPickerState();
}

class _JamAddSongsPickerState extends State<_JamAddSongsPicker> {
  final _searchCtrl = TextEditingController();
  final Set<String> _acted = {};
  int _tab = 0; // 0 = Canciones, 1 = Playlists, 2 = Buscar
  String _query = '';
  Playlist? _selectedPlaylist;

  @override
  void dispose() {
    _searchCtrl.dispose();
    super.dispose();
  }

  List<MyAudioMetadata> _filteredSongs(List<MyAudioMetadata> source) {
    final clean = _query.trim().toLowerCase();
    if (clean.isEmpty) return source;
    return source
        .where((s) {
          return getTitle(s).toLowerCase().contains(clean) ||
              getArtist(s).toLowerCase().contains(clean) ||
              getAlbum(s).toLowerCase().contains(clean);
        })
        .toList();
  }

  bool get _canAddDirectly => !widget.suggestOnly && jamBridge.canEditQueue;

  void _addSong(MyAudioMetadata song, {required bool playNext}) {
    setState(() => _acted.add(song.id));
    if (_canAddDirectly) {
      jamBridge.requestAddSongs([song], playNext: playNext);
      showCenterMessage(
        playNext ? 'Agregada como siguiente' : 'Agregada a la cola del Jam',
      );
    } else {
      jamBridge.requestSuggestSongs([song]);
    }
  }

  void _suggestSong(MyAudioMetadata song) {
    setState(() => _acted.add(song.id));
    jamBridge.requestSuggestSongs([song]);
  }

  void _addWholePlaylist(Playlist playlist) {
    if (playlist.songList.isEmpty) return;
    final songs = playlist.songList.take(_canAddDirectly ? 100 : 20).toList();
    if (_canAddDirectly) {
      jamBridge.requestAddSongs(songs, playNext: false);
      showCenterMessage('${songs.length} canciones agregadas a la cola');
    } else {
      jamBridge.requestSuggestSongs(songs);
    }
    setState(() {
      for (final s in songs) {
        _acted.add(s.id);
      }
    });
  }

  @override
  Widget build(BuildContext context) {
    const accent = Color(0xFF8B5CF6);
    final title = _canAddDirectly
        ? 'Agregar canciones al Jam'
        : 'Sugerir canciones al anfitrión';

    return Column(
      children: [
        Padding(
          padding: const EdgeInsets.fromLTRB(16, 14, 10, 8),
          child: Row(
            children: [
              if (_tab == 1 && _selectedPlaylist != null)
                IconButton(
                  icon: const Icon(Icons.arrow_back_rounded, color: Colors.white),
                  onPressed: () => setState(() => _selectedPlaylist = null),
                ),
              Expanded(
                child: Text(
                  (_tab == 1 && _selectedPlaylist != null)
                      ? _selectedPlaylist!.name
                      : title,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: const TextStyle(
                    color: Colors.white,
                    fontSize: 17,
                    fontWeight: FontWeight.bold,
                  ),
                ),
              ),
              IconButton(
                icon: const Icon(Icons.close_rounded, color: Colors.white70),
                onPressed: () => Navigator.pop(context),
              ),
            ],
          ),
        ),
        Padding(
          padding: const EdgeInsets.symmetric(horizontal: 16),
          child: SizedBox(
            width: double.infinity,
            child: SegmentedButton<int>(
              showSelectedIcon: false,
              segments: const [
                ButtonSegment(value: 0, label: Text('Canciones')),
                ButtonSegment(value: 1, label: Text('Playlists')),
                ButtonSegment(value: 2, label: Text('Buscar')),
              ],
              selected: {_tab},
              onSelectionChanged: (s) {
                setState(() {
                  _tab = s.first;
                  _selectedPlaylist = null;
                });
              },
            ),
          ),
        ),
        if (_tab == 0 || _tab == 2) ...[
          const SizedBox(height: 10),
          Padding(
            padding: const EdgeInsets.symmetric(horizontal: 16),
            child: TextField(
              controller: _searchCtrl,
              autofocus: _tab == 2,
              style: const TextStyle(color: Colors.white),
              decoration: InputDecoration(
                hintText: 'Filtrar canciones, artistas, álbumes…',
                hintStyle: const TextStyle(color: Colors.white54),
                prefixIcon: const Icon(
                  Icons.search_rounded,
                  color: Colors.white54,
                ),
                suffixIcon: _query.isNotEmpty
                    ? IconButton(
                        icon: const Icon(
                          Icons.clear_rounded,
                          color: Colors.white54,
                        ),
                        onPressed: () {
                          _searchCtrl.clear();
                          setState(() => _query = '');
                        },
                      )
                    : null,
                border: const OutlineInputBorder(),
                isDense: true,
              ),
              onChanged: (v) => setState(() => _query = v),
            ),
          ),
        ],
        const SizedBox(height: 8),
        Expanded(
          child: _tab == 1
              ? _buildPlaylistsBody(accent)
              : _buildSongsList(_filteredSongs(library.songList), accent),
        ),
      ],
    );
  }

  Widget _buildPlaylistsBody(Color accent) {
    final selected = _selectedPlaylist;
    if (selected != null) {
      return Column(
        children: [
          Padding(
            padding: const EdgeInsets.fromLTRB(16, 0, 16, 8),
            child: Row(
              children: [
                Text(
                  '${selected.songList.length} canciones',
                  style: const TextStyle(color: Colors.white60, fontSize: 12),
                ),
                const Spacer(),
                ElevatedButton.icon(
                  style: ElevatedButton.styleFrom(
                    backgroundColor: accent,
                    visualDensity: VisualDensity.compact,
                  ),
                  onPressed: selected.songList.isEmpty
                      ? null
                      : () => _addWholePlaylist(selected),
                  icon: const Icon(
                    Icons.playlist_play_rounded,
                    color: Colors.white,
                    size: 18,
                  ),
                  label: Text(
                    _canAddDirectly ? 'Agregar todas' : 'Sugerir todas',
                    style: const TextStyle(color: Colors.white, fontSize: 12),
                  ),
                ),
              ],
            ),
          ),
          Expanded(child: _buildSongsList(selected.songList, accent)),
        ],
      );
    }

    final lists = playlistManager.playlists;
    if (lists.isEmpty) {
      return const Center(
        child: Text(
          'No tienes playlists sincronizadas.',
          style: TextStyle(color: Colors.white60),
        ),
      );
    }

    return ListView.builder(
      itemCount: lists.length,
      itemBuilder: (_, i) {
        final pl = lists[i];
        return ListTile(
          leading: CoverArtWidget(size: 44, borderRadius: 6, picture: pl.picture),
          title: Text(
            pl.name,
            maxLines: 1,
            overflow: TextOverflow.ellipsis,
            style: const TextStyle(color: Colors.white),
          ),
          subtitle: Text(
            '${pl.totalCount} canciones',
            style: const TextStyle(color: Colors.white60, fontSize: 12),
          ),
          trailing: const Icon(
            Icons.chevron_right_rounded,
            color: Colors.white54,
          ),
          onTap: () => setState(() => _selectedPlaylist = pl),
        );
      },
    );
  }

  Widget _buildSongsList(List<MyAudioMetadata> songs, Color accent) {
    if (songs.isEmpty) {
      return const Center(
        child: Text(
          'Sin resultados.',
          style: TextStyle(color: Colors.white60),
        ),
      );
    }

    return ListView.builder(
      itemCount: songs.length,
      itemBuilder: (_, i) {
        final song = songs[i];
        final done = _acted.contains(song.id);
        return ListTile(
          dense: true,
          leading: CoverArtWidget(
            size: 40,
            borderRadius: 6,
            picture: song.picture,
          ),
          title: Text(
            getTitle(song),
            maxLines: 1,
            overflow: TextOverflow.ellipsis,
            style: const TextStyle(color: Colors.white),
          ),
          subtitle: Text(
            getArtist(song),
            maxLines: 1,
            overflow: TextOverflow.ellipsis,
            style: const TextStyle(color: Colors.white60, fontSize: 12),
          ),
          trailing: done
              ? const Icon(
                  Icons.check_circle_rounded,
                  color: Colors.greenAccent,
                )
              : (_canAddDirectly
                    ? Row(
                        mainAxisSize: MainAxisSize.min,
                        children: [
                          if (!jamBridge.isHost)
                            IconButton(
                              tooltip: 'Sugerir al anfitrión',
                              icon: const Icon(
                                Icons.lightbulb_outline_rounded,
                                color: Colors.amberAccent,
                                size: 20,
                              ),
                              onPressed: () => _suggestSong(song),
                            ),
                          IconButton(
                            tooltip: 'Reproducir siguiente',
                            icon: const Icon(
                              Icons.queue_play_next_rounded,
                              color: Colors.white70,
                              size: 20,
                            ),
                            onPressed: () => _addSong(song, playNext: true),
                          ),
                          IconButton(
                            tooltip: 'Agregar a la cola',
                            icon: Icon(
                              Icons.add_circle_rounded,
                              color: accent,
                              size: 22,
                            ),
                            onPressed: () => _addSong(song, playNext: false),
                          ),
                        ],
                      )
                    : IconButton(
                        tooltip: 'Sugerir al anfitrión',
                        icon: const Icon(
                          Icons.lightbulb_outline_rounded,
                          color: Colors.amberAccent,
                          size: 22,
                        ),
                        onPressed: () => _suggestSong(song),
                      )),
        );
      },
    );
  }
}
