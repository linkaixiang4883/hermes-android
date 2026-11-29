// Hosted group rooms, listed.
//
// Rooms are server-owned (`groups.list`), so this pane is a 5s poll and a
// create sheet — no local persistence, no session bookkeeping. Opening a room
// hands the gateway room to [GroupRoomScreen], which owns the log cursor.

import 'dart:async';

import 'package:flutter/material.dart';

import 'package:hermes_android/core/l10n/l10n.dart';

import '../models/bot_profile.dart';
import '../models/legacy_group_chat.dart';
import '../services/connection_manager.dart';
import '../services/desktop_gateway_client.dart';
import '../services/group_rooms_client.dart';
import '../theme/hermes_theme.dart';
import 'group_room_screen.dart';
import 'legacy_group_room_screen.dart';

/// Reads one page of rooms. Injectable for tests and for a host that caches.
typedef GroupRoomsLoader = Future<GroupRoomPage> Function();

/// Reads the seating roster (`capabilities.seatable_profiles`).
typedef GroupCapabilitiesLoader = Future<GroupCapabilities> Function();

/// Reads the gateway's bot profiles when capabilities did not advertise a
/// roster — an older gateway still has bots, just no `seatable_profiles`.
typedef GroupProfilesLoader = Future<List<BotProfile>> Function();

/// Reads Desktop's mirror of its local (legacy) group chats.
typedef LegacyGroupsLoader = Future<List<LegacyGroupChat>> Function();

/// Creates a room. The id is minted by the caller and reused on retry.
typedef GroupRoomCreator =
    Future<GroupRoom> Function({
      required String roomId,
      required String name,
      required List<GroupRoomMember> members,
    });

class GroupRoomsScreen extends StatefulWidget {
  final SavedConnection connection;

  /// Typed gateway client. Built from [client] when null.
  final GroupRoomsClient? rooms;

  /// Shared desktop-gateway client; the rooms client borrows its socket.
  final DesktopGatewayClient? client;

  /// Host-supplied navigation, so this screen can stay a plain page.
  final ValueChanged<GroupRoom>? onOpenRoom;

  /// Poll cadence while visible — the desktop room list uses the same window.
  final Duration refreshInterval;

  @visibleForTesting
  final GroupRoomsLoader? testLoader;

  @visibleForTesting
  final GroupCapabilitiesLoader? testCapabilities;

  @visibleForTesting
  final GroupProfilesLoader? testProfiles;

  @visibleForTesting
  final GroupRoomCreator? testCreate;

  @visibleForTesting
  final LegacyGroupsLoader? testLegacy;

  const GroupRoomsScreen({
    super.key,
    required this.connection,
    this.rooms,
    this.client,
    this.onOpenRoom,
    this.refreshInterval = const Duration(seconds: 5),
    this.testLoader,
    this.testCapabilities,
    this.testProfiles,
    this.testCreate,
    this.testLegacy,
  }) : assert(
         rooms != null || client != null || testLoader != null,
         'GroupRoomsScreen needs a rooms client, a gateway client, or a test loader',
       );

  @override
  State<GroupRoomsScreen> createState() => _GroupRoomsScreenState();
}

class _GroupRoomsScreenState extends State<GroupRoomsScreen> {
  List<GroupRoom> _rooms = const [];
  GroupCapabilities? _capabilities;
  bool _loading = true;
  bool _creating = false;
  String? _error;

  /// Null until a live discovery answers; a test loader leaves it unknown.
  bool? _driverAvailable;
  List<LegacyGroupChat> _legacy = const [];
  String? _legacyError;
  bool _legacyLoaded = false;
  Timer? _poll;

  GroupRoomsClient? _roomsClient;

  @override
  void initState() {
    super.initState();
    _roomsClient = widget.rooms ??
        (widget.client == null
            ? null
            : GroupRoomsClient.forGateway(widget.client!));
    unawaited(_load());
    _poll = Timer.periodic(widget.refreshInterval, (_) => unawaited(_load()));
  }

  @override
  void dispose() {
    _poll?.cancel();
    super.dispose();
  }

  /// Desktop mirrors its local rooms into profile metadata; a phone can only
  /// read them (no hosted room exists yet). A mirror failure never hides the
  /// hosted rooms, so it keeps its own error line.
  Future<void> _loadLegacy() async {
    final injected = widget.testLegacy;
    final client = _roomsClient;
    if (injected == null && client == null) return;
    try {
      final rooms = injected != null
          ? await injected()
          : await client!.legacyGroups();
      if (!mounted) return;
      setState(() {
        _legacy = rooms;
        _legacyError = null;
        _legacyLoaded = true;
      });
    } catch (error) {
      if (!mounted) return;
      setState(() => _legacyError = error.toString());
    }
  }

  Future<GroupRoomPage> _readRooms() async {
    final injected = widget.testLoader;
    if (injected != null) return injected();
    final discovery = await _roomsClient!.discover();
    _driverAvailable = discovery.driverAvailable;
    return GroupRoomPage(rooms: discovery.rooms);
  }

  Future<void> _load({bool refreshLegacy = false}) async {
    if (!mounted) return;
    // The mirror can be large and changes only while Desktop is used; poll the
    // hosted rooms, but read legacy metadata once and on pull-to-refresh.
    if (refreshLegacy || !_legacyLoaded) {
      unawaited(_loadLegacy());
    }
    try {
      final page = await _readRooms();
      if (!mounted) return;
      setState(() {
        _rooms = page.rooms;
        _error = null;
        _loading = false;
      });
    } catch (error) {
      if (!mounted) return;
      setState(() {
        // Keep the last listing behind the notice; only a first read with
        // nothing to show becomes a full error state.
        _error = error.toString();
        _loading = false;
      });
    }
  }

  /// Loaded lazily: the create sheet is the only consumer, and a gateway
  /// without `groups.capabilities` must not break the list.
  Future<GroupCapabilities?> _loadCapabilities() async {
    final cached = _capabilities;
    if (cached != null) return cached;
    final loader = widget.testCapabilities ?? () => _roomsClient!.capabilities();
    try {
      final loaded = await loader();
      if (!mounted) return loaded;
      setState(() => _capabilities = loaded);
      return loaded;
    } catch (_) {
      return null;
    }
  }

  /// Who may be seated. A gateway that answers `groups.capabilities` without
  /// `seatable_profiles` still has bots, so fall back to `profiles.list`
  /// rather than showing an empty picker that can never create a room.
  Future<List<String>> _seatableProfiles(GroupCapabilities? caps) async {
    if (caps != null && caps.seatableProfilesKnown) {
      return caps.seatableProfiles;
    }
    final injected = widget.testProfiles;
    if (injected != null) {
      return (await injected()).map((bot) => bot.name).toList();
    }
    final client = widget.client;
    if (client == null) return const [];
    return (await client.listProfiles()).map((bot) => bot.name).toList();
  }

  Future<void> _openCreate() async {
    if (_creating) return;
    setState(() => _creating = true);
    try {
      final capabilities = await _loadCapabilities();
      if (!mounted) return;
      final seatable = await _seatableProfiles(capabilities);
      if (!mounted) return;
      final draft = await showDialog<_NewRoomDraft>(
        context: context,
        builder: (_) => _CreateRoomDialog(
          seatableProfiles: seatable,
        ),
      );
      if (draft == null || !mounted) return;
      final creator = widget.testCreate ?? _createOnGateway;
      final created = await creator(
        roomId: newGroupIdentifier(),
        name: draft.name,
        members: [
          for (final profile in draft.profiles)
            GroupRoomMember(
              memberId: profile,
              profile: profile,
              handle: profile,
              displayName: profile,
              target: {'kind': 'local', 'profile': profile},
            ),
        ],
      );
      if (!mounted) return;
      setState(() {
        _rooms = [
          created,
          for (final room in _rooms)
            if (room.roomId != created.roomId) room,
        ];
        _error = null;
      });
      unawaited(_load());
    } catch (error) {
      if (!mounted) return;
      _showError(error.toString());
    } finally {
      if (mounted) setState(() => _creating = false);
    }
  }

  Future<GroupRoom> _createOnGateway({
    required String roomId,
    required String name,
    required List<GroupRoomMember> members,
  }) {
    return _roomsClient!.create(
      roomId: roomId,
      name: name,
      members: members,
    );
  }

  Future<void> _open(GroupRoom room) async {
    final host = widget.onOpenRoom;
    if (host != null) {
      host(room);
      return;
    }
    final client = _roomsClient;
    if (client == null) return;
    await Navigator.of(context).push(
      MaterialPageRoute<void>(
        builder: (_) => GroupRoomScreen(
          connection: widget.connection,
          rooms: client,
          gatewayClient: widget.client,
          room: room,
          capabilities: _capabilities,
        ),
      ),
    );
    if (mounted) unawaited(_load());
  }

  void _showError(String message) {
    final messenger = ScaffoldMessenger.of(context);
    messenger
      ..hideCurrentSnackBar()
      ..showSnackBar(
        SnackBar(content: Text(context.l10n.failed(message))),
      );
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      appBar: AppBar(title: Text(context.l10n.groups)),
      floatingActionButton: FloatingActionButton.extended(
        onPressed: _creating ? null : () => unawaited(_openCreate()),
        icon: _creating
            ? const SizedBox.square(
                dimension: 18,
                child: CircularProgressIndicator(strokeWidth: 2),
              )
            : const Icon(Icons.add),
        label: Text(context.l10n.group_new),
      ),
      body: Column(
        children: [
          if (_driverAvailable == false)
            _DriverOfflineStrip(
              key: const ValueKey('group-driver-offline'),
              text: context.l10n.group_driver_offline,
            ),
          Expanded(
            child: RefreshIndicator(
              onRefresh: () => _load(refreshLegacy: true),
              child: _buildBody(context),
            ),
          ),
        ],
      ),
    );
  }

  Widget _buildBody(BuildContext context) {
    final theme = Theme.of(context);
    if (_loading && _rooms.isEmpty && _legacy.isEmpty) {
      return const Center(child: CircularProgressIndicator());
    }
    if (_rooms.isEmpty && _legacy.isEmpty && _error != null) {
      return ListView(
        padding: const EdgeInsets.all(HermesSpacing.lg),
        children: [
          Icon(
            Icons.cloud_off_outlined,
            size: 44,
            color: theme.colorScheme.onSurfaceVariant,
          ),
          const SizedBox(height: HermesSpacing.md),
          Text(
            context.l10n.failed(''),
            textAlign: TextAlign.center,
            style: theme.textTheme.titleMedium,
          ),
          const SizedBox(height: HermesSpacing.sm),
          Text(
            _error!,
            textAlign: TextAlign.center,
            style: theme.textTheme.bodySmall,
          ),
          const SizedBox(height: HermesSpacing.lg),
          Center(
            child: FilledButton(
              onPressed: () => unawaited(_load()),
              child: Text(context.l10n.retry),
            ),
          ),
        ],
      );
    }
    if (_rooms.isEmpty && _legacy.isEmpty) {
      return ListView(
        padding: const EdgeInsets.all(HermesSpacing.lg),
        children: [
          Icon(
            Icons.forum_outlined,
            size: 44,
            color: theme.colorScheme.onSurfaceVariant,
          ),
          const SizedBox(height: HermesSpacing.md),
          Text(
            context.l10n.group_empty,
            textAlign: TextAlign.center,
            style: theme.textTheme.titleMedium,
          ),
          const SizedBox(height: HermesSpacing.sm),
          Text(
            context.l10n.group_legacy_hint,
            textAlign: TextAlign.center,
            style: theme.textTheme.bodySmall?.copyWith(
              color: theme.colorScheme.onSurfaceVariant,
            ),
          ),
        ],
      );
    }
    return ListView(
      padding: const EdgeInsets.only(bottom: 96),
      children: [
        if (_legacy.isNotEmpty) ...[
          Padding(
            padding: const EdgeInsets.fromLTRB(
              HermesSpacing.md,
              HermesSpacing.md,
              HermesSpacing.md,
              HermesSpacing.xs,
            ),
            child: Row(
              children: [
                Icon(
                  Icons.computer_outlined,
                  size: 16,
                  color: theme.colorScheme.onSurfaceVariant,
                ),
                const SizedBox(width: HermesSpacing.sm),
                Expanded(
                  child: Text(
                    context.l10n.group_legacy_section,
                    style: theme.textTheme.labelMedium?.copyWith(
                      color: theme.colorScheme.onSurfaceVariant,
                    ),
                  ),
                ),
              ],
            ),
          ),
          for (final legacy in _legacy) ...[
            ListTile(
              key: ValueKey('legacy-group-${legacy.key}'),
              leading: CircleAvatar(
                backgroundColor: theme.colorScheme.tertiaryContainer,
                child: const Icon(Icons.history, size: 20),
              ),
              title: Text(
                legacy.title,
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
              ),
              subtitle: Text(
                '${legacy.messages.length} 条 · ${context.l10n.group_legacy_section}',
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
              ),
              trailing: const Icon(Icons.lock_outline, size: 18),
              onTap: () => Navigator.of(context).push(
                MaterialPageRoute<void>(
                  builder: (_) => LegacyGroupRoomScreen(room: legacy),
                ),
              ),
            ),
            const Divider(height: 1),
          ],
        ],
        if (_legacyError != null)
          Padding(
            padding: const EdgeInsets.symmetric(
              horizontal: HermesSpacing.md,
              vertical: HermesSpacing.sm,
            ),
            child: Text(
              context.l10n.failed(_legacyError!),
              style: theme.textTheme.labelSmall?.copyWith(
                color: theme.colorScheme.error,
              ),
            ),
          ),
        for (final room in _rooms) ...[
          Builder(
            builder: (context) {
              final members = room.members
                  .map((member) => member.label)
                  .toList();
              return ListTile(
                leading: CircleAvatar(
                  backgroundColor: room.isDisbanded
                      ? theme.colorScheme.surfaceContainerHighest
                      : theme.colorScheme.secondaryContainer,
                  child: Icon(
                    room.isDisbanded
                        ? Icons.group_off_outlined
                        : Icons.groups_outlined,
                    size: 20,
                  ),
                ),
                title: Text(
                  room.title,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: room.isDisbanded
                      ? TextStyle(color: theme.colorScheme.onSurfaceVariant)
                      : null,
                ),
                subtitle: Text(
                  members.isEmpty
                      ? context.l10n.group_members
                      : members.join(' · '),
                  maxLines: 2,
                  overflow: TextOverflow.ellipsis,
                ),
                trailing: room.isDisbanded
                    ? Text(
                        context.l10n.group_disbanded,
                        style: theme.textTheme.labelSmall,
                      )
                    : const Icon(Icons.chevron_right),
                onTap: () => unawaited(_open(room)),
              );
            },
          ),
          const Divider(height: 1),
        ],
      ],
    );
  }
}

class _NewRoomDraft {
  final String name;
  final List<String> profiles;

  const _NewRoomDraft(this.name, this.profiles);
}

/// Name + seating. The room id is not asked for: it is a UUID minted by the
/// caller, because `groups.create` is idempotent on it and a human-chosen id
/// would collide across attempts.
class _CreateRoomDialog extends StatefulWidget {
  final List<String> seatableProfiles;

  const _CreateRoomDialog({required this.seatableProfiles});

  @override
  State<_CreateRoomDialog> createState() => _CreateRoomDialogState();
}

class _CreateRoomDialogState extends State<_CreateRoomDialog> {
  late final TextEditingController _name = TextEditingController();
  final Set<String> _selected = {};

  bool get _canCreate =>
      widget.seatableProfiles.isNotEmpty &&
      _name.text.trim().isNotEmpty &&
      _selected.length >= 2 &&
      _selected.length <= 6;

  String? _rosterProblem(BuildContext context) {
    // No roster at all: say why Create stays disabled instead of showing an
    // empty picker that looks like the user's fault.
    if (widget.seatableProfiles.isEmpty) {
      return context.l10n.group_roster_unavailable;
    }
    if (_selected.length < 2) return context.l10n.group_roster_need_two;
    if (_selected.length > 6) return context.l10n.group_roster_too_many;
    return null;
  }

  @override
  void dispose() {
    _name.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final rosterProblem = _rosterProblem(context);
    return AlertDialog(
      title: Text(context.l10n.group_new),
      content: SingleChildScrollView(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            TextField(
              controller: _name,
              autofocus: true,
              textInputAction: TextInputAction.done,
              decoration: InputDecoration(labelText: context.l10n.name),
              onChanged: (_) => setState(() {}),
            ),
            const SizedBox(height: HermesSpacing.lg),
            Text(
              context.l10n.group_members,
              style: Theme.of(context).textTheme.labelLarge,
            ),
            const SizedBox(height: HermesSpacing.sm),
            Wrap(
              spacing: HermesSpacing.sm,
              runSpacing: HermesSpacing.xs,
              children: [
                for (final profile in widget.seatableProfiles)
                  FilterChip(
                    label: Text(profile),
                    selected: _selected.contains(profile),
                    onSelected: (selected) => setState(() {
                      if (selected) {
                        _selected.add(profile);
                      } else {
                        _selected.remove(profile);
                      }
                    }),
                  ),
              ],
            ),
            if (rosterProblem != null) ...[
              const SizedBox(height: HermesSpacing.sm),
              Text(
                rosterProblem,
                style: Theme.of(context).textTheme.bodySmall?.copyWith(
                  color: Theme.of(context).colorScheme.error,
                ),
              ),
            ],
          ],
        ),
      ),
      actions: [
        TextButton(
          onPressed: () => Navigator.of(context).pop(),
          child: Text(context.l10n.cancel),
        ),
        FilledButton(
          onPressed: _canCreate
              ? () => Navigator.of(context).pop(
                    _NewRoomDraft(_name.text.trim(), _selected.toList()),
                  )
              : null,
          child: Text(context.l10n.create),
        ),
      ],
    );
  }
}

/// The gateway answered `groups.capabilities` with `driver: false`: rooms may
/// exist but no member will ever answer. Say so instead of letting the user
/// type into a dead room.
class _DriverOfflineStrip extends StatelessWidget {
  final String text;

  const _DriverOfflineStrip({super.key, required this.text});

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    return Material(
      color: theme.colorScheme.tertiaryContainer,
      child: Padding(
        padding: const EdgeInsets.symmetric(
          horizontal: HermesSpacing.md,
          vertical: HermesSpacing.sm,
        ),
        child: Row(
          children: [
            Icon(
              Icons.portable_wifi_off_outlined,
              size: 16,
              color: theme.colorScheme.onTertiaryContainer,
            ),
            const SizedBox(width: HermesSpacing.sm),
            Expanded(
              child: Text(
                text,
                style: theme.textTheme.bodySmall?.copyWith(
                  color: theme.colorScheme.onTertiaryContainer,
                ),
              ),
            ),
          ],
        ),
      ),
    );
  }
}
