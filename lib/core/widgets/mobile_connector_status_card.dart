import 'package:flutter/material.dart';

import '../l10n/l10n.dart';
import '../services/mobile_connector_client.dart';

/// Read-only status of the official `hermes-mobile-app-connector` dashboard
/// plugin for the current profile. Shows whether the plugin responds and
/// whether the gateway profile is paired; this app has no push receiver yet.
class MobileConnectorStatusCard extends StatefulWidget {
  const MobileConnectorStatusCard({required this.client, super.key});

  final MobileConnectorClient client;

  @override
  State<MobileConnectorStatusCard> createState() =>
      _MobileConnectorStatusCardState();
}

class _MobileConnectorStatusCardState extends State<MobileConnectorStatusCard> {
  bool _loading = true;
  bool _unavailable = false;
  Object? _error;
  MobileConnectorSetup? _setup;
  MobileConnectorPairStatus? _pair;
  int _loadToken = 0;

  @override
  void initState() {
    super.initState();
    _load();
  }

  Future<void> _load() async {
    final token = ++_loadToken;
    setState(() {
      _loading = true;
      _error = null;
    });
    try {
      final setup = await widget.client.setup();
      if (!mounted || token != _loadToken) return;
      if (setup == null) {
        setState(() {
          _loading = false;
          _unavailable = true;
          _setup = null;
          _pair = null;
        });
        return;
      }
      final pair = await widget.client.pairStatus();
      if (!mounted || token != _loadToken) return;
      setState(() {
        _loading = false;
        _unavailable = false;
        _setup = setup;
        _pair = pair;
      });
    } catch (error) {
      if (!mounted || token != _loadToken) return;
      setState(() {
        _loading = false;
        _error = error;
      });
    }
  }

  static String _display(String? value) {
    final text = value?.trim() ?? '';
    return text.isEmpty ? '—' : text;
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final l10n = context.l10n;
    return Card(
      key: const Key('mobile-connector-status-card'),
      child: Padding(
        padding: const EdgeInsets.all(12),
        child: _buildBody(context, theme, l10n),
      ),
    );
  }

  Widget _buildBody(
    BuildContext context,
    ThemeData theme,
    AppLocalizations l10n,
  ) {
    if (_loading) {
      return const SizedBox(height: 20);
    }
    if (_error != null) {
      return Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text(l10n.mobile_connector_error, style: theme.textTheme.bodyMedium),
          const SizedBox(height: 4),
          Text(
            '$_error',
            maxLines: 2,
            overflow: TextOverflow.ellipsis,
            style: theme.textTheme.bodySmall,
          ),
          Align(
            alignment: Alignment.centerLeft,
            child: TextButton(
              key: const Key('mobile-connector-retry'),
              onPressed: _load,
              child: Text(l10n.retry),
            ),
          ),
        ],
      );
    }
    if (_unavailable || _setup == null) {
      return Text(
        l10n.mobile_connector_unavailable,
        style: theme.textTheme.bodyMedium,
      );
    }
    final setup = _setup!;
    final pair = _pair;
    final String pairLine;
    if (pair == null || !pair.paired) {
      pairLine = l10n.mobile_connector_not_paired;
    } else {
      pairLine = l10n.mobile_connector_paired(_display(pair.source));
    }
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Text(
          l10n.mobile_connector_ready(
            _display(setup.pluginVersion),
            setup.protocolVersion,
            _display(setup.state),
          ),
          style: theme.textTheme.bodyMedium,
        ),
        const SizedBox(height: 4),
        Text(pairLine, style: theme.textTheme.bodySmall),
      ],
    );
  }
}
