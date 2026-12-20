import 'dart:io';

import 'package:flutter/services.dart';
import 'package:material_ui/material_ui.dart';
import 'package:sylvakru/base/app.dart';
import 'package:sylvakru/base/data/library.dart';
import 'package:sylvakru/base/my_audio_metadata.dart';
import 'package:sylvakru/base/services/color_manager.dart';
import 'package:sylvakru/base/services/interaction.dart';
import 'package:sylvakru/base/services/jam_bridge_models.dart';
import 'package:sylvakru/base/services/jam_bridge_service.dart';
import 'package:sylvakru/base/utils/metadata_utils.dart';
import 'package:sylvakru/base/widgets/cover_art_widget.dart';
import 'package:sylvakru/base/widgets/jam_bridge_settings_dialog.dart';

/// Opens the editorial JamBridge panel cleanly on both mobile (sheet) and desktop (dialog).
void showJamSessionPanel(BuildContext context, {String? initialInviteCode}) {
  if (isMobile) {
    showModalBottomSheet(
      context: context,
      isScrollControlled: true,
      backgroundColor: Colors.transparent,
      builder: (_) => FractionallySizedBox(
        heightFactor: 0.88,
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
        width: 500,
        height: 620,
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

  int _tab = 0; // 0 = Start, 1 = Join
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
      _tab = 1;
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

  void _openAddSongsSheet() {
    showModalBottomSheet(
      context: context,
      isScrollControlled: true,
      backgroundColor: const Color(0xFF14121E),
      shape: const RoundedRectangleBorder(
        borderRadius: BorderRadius.vertical(top: Radius.circular(20)),
      ),
      builder: (_) => const FractionallySizedBox(
        heightFactor: 0.78,
        child: _JamAddSongsPicker(),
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
                    'JamBridge',
                    style: TextStyle(
                      fontSize: 18,
                      fontWeight: FontWeight.bold,
                      color: fg,
                    ),
                  ),
                  const Spacer(),
                  IconButton(
                    tooltip: 'JamBridge Settings',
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
              'Listen Together with JamBridge',
              textAlign: TextAlign.center,
              style: TextStyle(
                fontSize: 18,
                fontWeight: FontWeight.bold,
                color: fg,
              ),
            ),
            const SizedBox(height: 8),
            Text(
              'Connect your self-hosted JamBridge server to sync playback across Sylvakru, Cassette, and any jambridge/v1 client.',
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
                'Configure JamBridge',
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
            ButtonSegment(value: 0, label: Text('Start Jam')),
            ButtonSegment(value: 1, label: Text('Join Jam')),
          ],
          selected: {_tab},
          onSelectionChanged: (s) => setState(() => _tab = s.first),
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
            labelText: 'Your display name',
            labelStyle: TextStyle(color: subtle),
            border: const OutlineInputBorder(),
          ),
        ),
        const SizedBox(height: 14),
        if (_tab == 0) ...[
          TextField(
            controller: _roomNameCtrl,
            style: TextStyle(color: fg),
            decoration: InputDecoration(
              labelText: 'Room name (optional)',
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
              labelText: 'Audio Mode',
              labelStyle: TextStyle(color: subtle),
              border: const OutlineInputBorder(),
            ),
            items: const [
              DropdownMenuItem(
                value: JamMode.syncedListen,
                child: Text('Synced Listening (all devices play)'),
              ),
              DropdownMenuItem(
                value: JamMode.remoteSpeaker,
                child: Text('Remote Speaker (host speaker only)'),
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
              labelText: 'Permissions',
              labelStyle: TextStyle(color: subtle),
              border: const OutlineInputBorder(),
            ),
            items: const [
              DropdownMenuItem(
                value: JamPermissionMode.everyoneControls,
                child: Text('Everyone Controls'),
              ),
              DropdownMenuItem(
                value: JamPermissionMode.guestsQueueOnly,
                child: Text('Guests Queue Only'),
              ),
              DropdownMenuItem(
                value: JamPermissionMode.hostOnly,
                child: Text('Host Only'),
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
              'Start Jam',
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
              labelText: 'Room Code',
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
                    '${_preview!.hostName} · ${_preview!.participantCount} listening',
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
              'Join Jam',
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
    final cur = room.currentTrack;
    final statusLabel = jamBridge.isReconnecting
        ? 'Reconnecting…'
        : room.mode == JamMode.remoteSpeaker
        ? (jamBridge.isHost
              ? 'Remote Speaker · Host audio'
              : 'Remote Speaker · Audio on host')
        : 'Synced · NTP ${jamBridge.clockOffsetMs >= 0 ? '+' : ''}${jamBridge.clockOffsetMs} ms';

    return ListView(
      padding: const EdgeInsets.all(16),
      children: [
        if (jamBridge.lastReaction != null) ...[
          Container(
            padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 10),
            margin: const EdgeInsets.only(bottom: 12),
            decoration: BoxDecoration(
              color: accent.withAlpha(45),
              borderRadius: BorderRadius.circular(12),
              border: Border.all(color: accent.withAlpha(120)),
            ),
            child: Row(
              children: [
                Text(
                  jamBridge.lastReaction!.emoji,
                  style: const TextStyle(fontSize: 22),
                ),
                const SizedBox(width: 10),
                Text(
                  jamBridge.lastReaction!.fromName,
                  style: TextStyle(color: fg, fontWeight: FontWeight.w600),
                ),
              ],
            ),
          ),
        ],

        // Header + Code card
        Container(
          padding: const EdgeInsets.all(16),
          decoration: BoxDecoration(
            color: Colors.white.withAlpha(14),
            borderRadius: BorderRadius.circular(16),
          ),
          child: Column(
            children: [
              Row(
                children: [
                  Expanded(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Text(
                          room.name,
                          style: TextStyle(
                            fontSize: 18,
                            fontWeight: FontWeight.bold,
                            color: fg,
                          ),
                        ),
                        const SizedBox(height: 4),
                        Row(
                          children: [
                            Container(
                              width: 8,
                              height: 8,
                              decoration: BoxDecoration(
                                color: jamBridge.isConnected
                                    ? Colors.greenAccent
                                    : Colors.orangeAccent,
                                shape: BoxShape.circle,
                              ),
                            ),
                            const SizedBox(width: 6),
                            Text(
                              statusLabel,
                              style: TextStyle(fontSize: 12, color: subtle),
                            ),
                          ],
                        ),
                      ],
                    ),
                  ),
                ],
              ),
              const SizedBox(height: 12),
              Container(
                width: double.infinity,
                padding: const EdgeInsets.symmetric(vertical: 10),
                decoration: BoxDecoration(
                  color: accent.withAlpha(30),
                  borderRadius: BorderRadius.circular(12),
                ),
                child: Text(
                  jamBridge.formattedCode,
                  textAlign: TextAlign.center,
                  style: TextStyle(
                    fontSize: 28,
                    fontWeight: FontWeight.w800,
                    letterSpacing: 4,
                    color: accent,
                  ),
                ),
              ),
              const SizedBox(height: 10),
              Row(
                children: [
                  Expanded(
                    child: OutlinedButton.icon(
                      onPressed: () => _copy(room.code, 'Room code copied'),
                      icon: Icon(Icons.copy_rounded, size: 16, color: fg),
                      label: Text('Copy Code', style: TextStyle(color: fg)),
                    ),
                  ),
                  const SizedBox(width: 8),
                  if (jamBridge.credentials?.joinUrl.isNotEmpty ?? false)
                    Expanded(
                      child: ElevatedButton.icon(
                        style: ElevatedButton.styleFrom(backgroundColor: accent),
                        onPressed: () => _copy(
                          jamBridge.credentials!.joinUrl,
                          'Invite link copied',
                        ),
                        icon: const Icon(
                          Icons.link_rounded,
                          size: 16,
                          color: Colors.white,
                        ),
                        label: const Text(
                          'Copy Link',
                          style: TextStyle(color: Colors.white),
                        ),
                      ),
                    ),
                ],
              ),
              const SizedBox(height: 10),
              SingleChildScrollView(
                scrollDirection: Axis.horizontal,
                child: Row(
                  children: _reactions
                      .map(
                        (emoji) => Padding(
                          padding: const EdgeInsets.only(right: 6),
                          child: InkWell(
                            borderRadius: BorderRadius.circular(20),
                            onTap: () => jamBridge.sendReaction(emoji),
                            child: Container(
                              padding: const EdgeInsets.symmetric(
                                horizontal: 10,
                                vertical: 6,
                              ),
                              decoration: BoxDecoration(
                                color: Colors.white.withAlpha(18),
                                borderRadius: BorderRadius.circular(20),
                              ),
                              child: Text(emoji, style: const TextStyle(fontSize: 18)),
                            ),
                          ),
                        ),
                      )
                      .toList(),
                ),
              ),
            ],
          ),
        ),

        // Now Playing Card
        if (cur != null) ...[
          const SizedBox(height: 14),
          Container(
            padding: const EdgeInsets.all(14),
            decoration: BoxDecoration(
              color: Colors.white.withAlpha(14),
              borderRadius: BorderRadius.circular(16),
            ),
            child: Column(
              children: [
                Row(
                  children: [
                    CoverArtWidget(
                      size: 52,
                      borderRadius: 8,
                      picture: cur.resolveMetadata().picture,
                    ),
                    const SizedBox(width: 12),
                    Expanded(
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          Text(
                            cur.title,
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                            style: TextStyle(
                              color: fg,
                              fontWeight: FontWeight.bold,
                              fontSize: 15,
                            ),
                          ),
                          Text(
                            cur.artist,
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                            style: TextStyle(color: subtle, fontSize: 13),
                          ),
                          Text(
                            'Added by ${cur.addedByName}',
                            style: TextStyle(
                              color: subtle.withAlpha(140),
                              fontSize: 11,
                            ),
                          ),
                        ],
                      ),
                    ),
                  ],
                ),
                const SizedBox(height: 8),
                Row(
                  mainAxisAlignment: MainAxisAlignment.center,
                  children: [
                    IconButton(
                      onPressed: jamBridge.canControlPlayback
                          ? jamBridge.requestPrevious
                          : null,
                      icon: Icon(Icons.skip_previous_rounded, color: fg, size: 30),
                    ),
                    const SizedBox(width: 16),
                    IconButton(
                      onPressed: jamBridge.canControlPlayback
                          ? jamBridge.requestPlayPause
                          : null,
                      icon: Icon(
                        room.playback.isPlaying
                            ? Icons.pause_circle_filled_rounded
                            : Icons.play_circle_filled_rounded,
                        color: jamBridge.canControlPlayback ? accent : subtle,
                        size: 46,
                      ),
                    ),
                    const SizedBox(width: 16),
                    IconButton(
                      onPressed: jamBridge.canControlPlayback
                          ? jamBridge.requestNext
                          : null,
                      icon: Icon(Icons.skip_next_rounded, color: fg, size: 30),
                    ),
                  ],
                ),
              ],
            ),
          ),
        ],

        // Host Live Controls
        if (jamBridge.isHost) ...[
          const SizedBox(height: 14),
          Container(
            padding: const EdgeInsets.all(14),
            decoration: BoxDecoration(
              color: Colors.white.withAlpha(14),
              borderRadius: BorderRadius.circular(16),
            ),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  'Host Controls',
                  style: TextStyle(
                    color: subtle,
                    fontSize: 12,
                    fontWeight: FontWeight.bold,
                  ),
                ),
                const SizedBox(height: 10),
                DropdownButtonFormField<JamMode>(
                  initialValue: room.mode,
                  dropdownColor: const Color(0xFF1F1B2E),
                  style: TextStyle(color: fg),
                  decoration: InputDecoration(
                    labelText: 'Audio Mode',
                    labelStyle: TextStyle(color: subtle),
                    border: const OutlineInputBorder(),
                    isDense: true,
                  ),
                  items: const [
                    DropdownMenuItem(
                      value: JamMode.syncedListen,
                      child: Text('Synced Listening'),
                    ),
                    DropdownMenuItem(
                      value: JamMode.remoteSpeaker,
                      child: Text('Remote Speaker'),
                    ),
                  ],
                  onChanged: (v) {
                    if (v != null) jamBridge.requestUpdateSettings(mode: v);
                  },
                ),
                const SizedBox(height: 10),
                DropdownButtonFormField<JamPermissionMode>(
                  initialValue: room.permissionMode,
                  dropdownColor: const Color(0xFF1F1B2E),
                  style: TextStyle(color: fg),
                  decoration: InputDecoration(
                    labelText: 'Permissions',
                    labelStyle: TextStyle(color: subtle),
                    border: const OutlineInputBorder(),
                    isDense: true,
                  ),
                  items: const [
                    DropdownMenuItem(
                      value: JamPermissionMode.everyoneControls,
                      child: Text('Everyone Controls'),
                    ),
                    DropdownMenuItem(
                      value: JamPermissionMode.guestsQueueOnly,
                      child: Text('Guests Queue Only'),
                    ),
                    DropdownMenuItem(
                      value: JamPermissionMode.hostOnly,
                      child: Text('Host Only'),
                    ),
                  ],
                  onChanged: (v) {
                    if (v != null) {
                      jamBridge.requestUpdateSettings(permissionMode: v);
                    }
                  },
                ),
              ],
            ),
          ),
        ],

        // Participants
        const SizedBox(height: 14),
        Text(
          'Participants (${room.participants.length})',
          style: TextStyle(
            color: subtle,
            fontSize: 12,
            fontWeight: FontWeight.bold,
          ),
        ),
        const SizedBox(height: 6),
        for (final p in room.participants)
          ListTile(
            dense: true,
            contentPadding: const EdgeInsets.symmetric(horizontal: 6),
            leading: Icon(
              p.online ? Icons.circle : Icons.circle_outlined,
              size: 11,
              color: p.online ? Colors.greenAccent : subtle,
            ),
            title: Text(
              p.name + (p.isHost ? ' (Host)' : ''),
              style: TextStyle(
                color: fg,
                fontWeight: p.id == jamBridge.participantId
                    ? FontWeight.bold
                    : FontWeight.normal,
              ),
            ),
            subtitle: Text(
              p.deviceType,
              style: TextStyle(color: subtle, fontSize: 11),
            ),
            trailing: (jamBridge.isHost && !p.isHost)
                ? PopupMenuButton<String>(
                    icon: Icon(Icons.more_horiz, color: subtle),
                    onSelected: (action) {
                      if (action == 'host') {
                        jamBridge.requestTransferHost(p.id);
                      } else if (action == 'kick') {
                        jamBridge.requestKickParticipant(p.id);
                      }
                    },
                    itemBuilder: (_) => const [
                      PopupMenuItem(value: 'host', child: Text('Make Host')),
                      PopupMenuItem(value: 'kick', child: Text('Remove')),
                    ],
                  )
                : null,
          ),

        // Collaborative Queue
        const SizedBox(height: 12),
        Row(
          children: [
            Text(
              'Jam Queue (${room.queue.length})',
              style: TextStyle(
                color: subtle,
                fontSize: 12,
                fontWeight: FontWeight.bold,
              ),
            ),
            const Spacer(),
            if (jamBridge.canEditQueue)
              TextButton.icon(
                onPressed: _openAddSongsSheet,
                icon: Icon(Icons.add_circle_outline, size: 16, color: accent),
                label: Text('Add Songs', style: TextStyle(color: accent)),
              ),
            if (jamBridge.canEditQueue && room.queue.length > 1)
              TextButton(
                onPressed: jamBridge.requestClearUpNext,
                child: const Text(
                  'Clear',
                  style: TextStyle(color: Colors.redAccent, fontSize: 12),
                ),
              ),
          ],
        ),
        for (var i = 0; i < room.queue.length; i++)
          _buildQueueRow(room, i, fg, subtle, accent),

        const SizedBox(height: 16),
        Row(
          children: [
            Expanded(
              child: OutlinedButton(
                onPressed: () => jamBridge.leaveJam(),
                child: const Text(
                  'Leave Jam',
                  style: TextStyle(color: Colors.redAccent),
                ),
              ),
            ),
            if (jamBridge.isHost) ...[
              const SizedBox(width: 10),
              Expanded(
                child: ElevatedButton(
                  style: ElevatedButton.styleFrom(
                    backgroundColor: Colors.redAccent,
                  ),
                  onPressed: () => jamBridge.endJam(),
                  child: const Text(
                    'End for All',
                    style: TextStyle(color: Colors.white),
                  ),
                ),
              ),
            ],
          ],
        ),
      ],
    );
  }

  Widget _buildQueueRow(
    JamRoomSnapshotDto room,
    int index,
    Color fg,
    Color subtle,
    Color accent,
  ) {
    final track = room.queue[index];
    final isCur = index == room.currentIndex;
    return ListTile(
      dense: true,
      contentPadding: const EdgeInsets.symmetric(horizontal: 4),
      leading: CoverArtWidget(
        size: 40,
        borderRadius: 6,
        picture: track.resolveMetadata().picture,
      ),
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
        '${track.artist} · ${track.addedByName}',
        maxLines: 1,
        overflow: TextOverflow.ellipsis,
        style: TextStyle(color: subtle, fontSize: 11),
      ),
      trailing: isCur
          ? Icon(
              room.playback.isPlaying
                  ? Icons.graphic_eq_rounded
                  : Icons.pause_rounded,
              color: accent,
              size: 18,
            )
          : (jamBridge.canEditQueue
                ? IconButton(
                    icon: Icon(
                      Icons.remove_circle_outline,
                      color: subtle,
                      size: 18,
                    ),
                    onPressed: () => jamBridge.requestRemoveTrack(track.uid),
                  )
                : null),
      onTap: jamBridge.canControlPlayback
          ? () => jamBridge.requestJump(index)
          : null,
    );
  }
}

class _JamAddSongsPicker extends StatefulWidget {
  const _JamAddSongsPicker();

  @override
  State<_JamAddSongsPicker> createState() => _JamAddSongsPickerState();
}

class _JamAddSongsPickerState extends State<_JamAddSongsPicker> {
  final _searchCtrl = TextEditingController();
  final Set<String> _added = {};
  List<MyAudioMetadata> _results = [];

  @override
  void initState() {
    super.initState();
    _results = library.songList.take(40).toList();
  }

  @override
  void dispose() {
    _searchCtrl.dispose();
    super.dispose();
  }

  void _filter(String q) {
    final clean = q.trim().toLowerCase();
    if (clean.isEmpty) {
      setState(() => _results = library.songList.take(40).toList());
      return;
    }
    final matches = library.songList
        .where((s) {
          return getTitle(s).toLowerCase().contains(clean) ||
              getArtist(s).toLowerCase().contains(clean) ||
              getAlbum(s).toLowerCase().contains(clean);
        })
        .take(50)
        .toList();
    setState(() => _results = matches);
  }

  @override
  Widget build(BuildContext context) {
    return Column(
      children: [
        Padding(
          padding: const EdgeInsets.fromLTRB(16, 14, 10, 8),
          child: Row(
            children: [
              const Expanded(
                child: Text(
                  'Add Songs to Jam',
                  style: TextStyle(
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
          child: TextField(
            controller: _searchCtrl,
            style: const TextStyle(color: Colors.white),
            decoration: const InputDecoration(
              hintText: 'Search library songs, artists, albums…',
              hintStyle: TextStyle(color: Colors.white54),
              prefixIcon: Icon(Icons.search_rounded, color: Colors.white54),
              border: OutlineInputBorder(),
              isDense: true,
            ),
            onChanged: _filter,
          ),
        ),
        const SizedBox(height: 8),
        Expanded(
          child: ListView.builder(
            itemCount: _results.length,
            itemBuilder: (_, i) {
              final song = _results[i];
              final isAdded = _added.contains(song.id);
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
                trailing: isAdded
                    ? const Icon(
                        Icons.check_circle_rounded,
                        color: Colors.greenAccent,
                      )
                    : Row(
                        mainAxisSize: MainAxisSize.min,
                        children: [
                          IconButton(
                            tooltip: 'Play Next',
                            icon: const Icon(
                              Icons.queue_play_next_rounded,
                              color: Colors.white70,
                              size: 20,
                            ),
                            onPressed: () {
                              setState(() => _added.add(song.id));
                              jamBridge.requestAddSongs([song], playNext: true);
                            },
                          ),
                          IconButton(
                            tooltip: 'Add to Queue',
                            icon: const Icon(
                              Icons.add_circle_rounded,
                              color: Color(0xFF8B5CF6),
                              size: 22,
                            ),
                            onPressed: () {
                              setState(() => _added.add(song.id));
                              jamBridge.requestAddSongs(
                                [song],
                                playNext: false,
                              );
                            },
                          ),
                        ],
                      ),
              );
            },
          ),
        ),
      ],
    );
  }
}
