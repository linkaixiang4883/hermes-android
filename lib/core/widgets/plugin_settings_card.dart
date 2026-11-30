import 'package:flutter/material.dart';

import '../models/plugin_capability.dart';
import '../services/connection_manager.dart';
import '../services/plugin_capability_store.dart';
import '../services/plugin_preferences.dart';
import 'package:hermes_android/core/l10n/l10n.dart';

/// Device-local switch + last capability result for the user-todo plugin.
class PluginSettingsCard extends StatefulWidget {
  final SavedConnection connection;
  final PluginCapabilityStore? userTodoCapability;

  const PluginSettingsCard({
    required this.connection,
    this.userTodoCapability,
    super.key,
  });

  @override
  State<PluginSettingsCard> createState() => _PluginSettingsCardState();
}

class _PluginSettingsCardState extends State<PluginSettingsCard> {
  bool _enabled = false;
  bool _loading = true;

  @override
  void initState() {
    super.initState();
    _loadEnabled();
  }

  Future<void> _loadEnabled() async {
    try {
      final enabled = await PluginPreferences.isEnabled(
        widget.connection.id,
        'user-todo',
      );
      if (!mounted) return;
      setState(() {
        _enabled = enabled;
        _loading = false;
      });
    } catch (_) {
      if (!mounted) return;
      setState(() => _loading = false);
    }
  }

  Future<void> _setEnabled(bool value) async {
    final previous = _enabled;
    setState(() => _enabled = value);
    try {
      await PluginPreferences.setEnabled(
        widget.connection.id,
        'user-todo',
        value,
      );
      if (!mounted) return;
      if (value) {
        await widget.userTodoCapability?.refresh(force: true);
      }
    } catch (_) {
      if (!mounted) return;
      setState(() => _enabled = previous);
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(content: Text(context.l10n.user_todo_toggle_failed)),
      );
    }
  }

  @override
  Widget build(BuildContext context) {
    final l10n = context.l10n;
    final store = widget.userTodoCapability;
    if (store == null) return _card(context, l10n, null);
    return ListenableBuilder(
      listenable: store,
      builder: (context, _) => _card(context, l10n, store.snapshot),
    );
  }

  Widget _card(
    BuildContext context,
    AppLocalizations l10n,
    PluginCapabilitySnapshot? snapshot,
  ) {
    return Card(
      key: const Key('plugin-settings-card'),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          SwitchListTile(
            key: const Key('user-todo-enabled'),
            title: Text(l10n.user_todo),
            subtitle: Text(l10n.user_todo_settings_subtitle),
            value: _enabled,
            onChanged: _loading ? null : _setEnabled,
          ),
          if (_enabled || snapshot != null)
            Padding(
              padding: const EdgeInsets.fromLTRB(16, 0, 16, 8),
              child: Row(
                children: [
                  Expanded(
                    child: Text(
                      _statusText(l10n, snapshot),
                      style: Theme.of(context).textTheme.bodySmall,
                    ),
                  ),
                  if (storeHasRecheck(snapshot))
                    TextButton(
                      onPressed: () =>
                          widget.userTodoCapability?.refresh(force: true),
                      child: Text(l10n.user_todo_recheck),
                    ),
                ],
              ),
            ),
          Padding(
            padding: const EdgeInsets.fromLTRB(16, 0, 16, 12),
            child: Text(
              l10n.user_todo_profile_hint,
              style: Theme.of(context).textTheme.bodySmall,
            ),
          ),
        ],
      ),
    );
  }

  bool storeHasRecheck(PluginCapabilitySnapshot? snapshot) {
    return snapshot != null &&
        (snapshot.status == PluginCapabilityStatus.unavailable ||
            snapshot.status == PluginCapabilityStatus.idle);
  }

  String _statusText(
    AppLocalizations l10n,
    PluginCapabilitySnapshot? snapshot,
  ) {
    if (!_enabled) return l10n.user_todo_disabled_in_settings;
    if (snapshot == null || snapshot.status == PluginCapabilityStatus.idle) {
      return l10n.user_todo_not_detected;
    }
    switch (snapshot.status) {
      case PluginCapabilityStatus.loading:
        return l10n.user_todo_checking;
      case PluginCapabilityStatus.available:
        return l10n.user_todo_detected(snapshot.version ?? '');
      case PluginCapabilityStatus.disabled:
        return l10n.user_todo_disabled_in_settings;
      case PluginCapabilityStatus.unavailable:
        switch (snapshot.reason) {
          case PluginCapabilityReason.notEnabled:
            return l10n.user_todo_not_enabled_on_connection;
          case PluginCapabilityReason.authRequired:
            return l10n.user_todo_requires_dashboard_login;
          case PluginCapabilityReason.probeFailed:
            return l10n.user_todo_probe_failed;
          case PluginCapabilityReason.none:
            return l10n.user_todo_not_detected;
        }
      case PluginCapabilityStatus.idle:
        return l10n.user_todo_not_detected;
    }
  }
}
