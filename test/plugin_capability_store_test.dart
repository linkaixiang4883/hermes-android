import 'dart:async';

import 'package:flutter_test/flutter_test.dart';
import 'package:hermes_android/core/models/plugin_capability.dart';
import 'package:hermes_android/core/services/connection_manager.dart';
import 'package:hermes_android/core/services/plugin_capability_store.dart';

void main() {
  test('disabled never calls the loader', () async {
    var loads = 0;
    final store = PluginCapabilityStore(
      pluginId: 'user-todo',
      loadEnabled: () async => false,
      loadPlugins: () async {
        loads++;
        return const [];
      },
    );
    addTearDown(store.dispose);

    await store.refresh();

    expect(store.snapshot.status, PluginCapabilityStatus.disabled);
    expect(loads, 0);
  });

  test('available stores the plugin version and caches the answer', () async {
    var loads = 0;
    final store = PluginCapabilityStore(
      pluginId: 'user-todo',
      loadEnabled: () async => true,
      loadPlugins: () async {
        loads++;
        return [
          {'name': 'user-todo', 'version': '0.3.1', 'has_api': true},
        ];
      },
    );
    addTearDown(store.dispose);

    await store.refresh();
    expect(store.snapshot.status, PluginCapabilityStatus.available);
    expect(store.snapshot.version, '0.3.1');

    await store.refresh();
    expect(loads, 1);
    await store.refresh(force: true);
    expect(loads, 2);
  });

  test('an empty list is a cached not-enabled answer', () async {
    var loads = 0;
    final store = PluginCapabilityStore(
      pluginId: 'user-todo',
      loadEnabled: () async => true,
      loadPlugins: () async {
        loads++;
        return const [];
      },
    );
    addTearDown(store.dispose);

    await store.refresh();
    expect(store.snapshot.status, PluginCapabilityStatus.unavailable);
    expect(store.snapshot.reason, PluginCapabilityReason.notEnabled);
    expect(store.snapshot.fetchedAt, isNotNull);

    await store.refresh();
    expect(loads, 1);
  });

  test('transient failures are not cached and retry', () async {
    var loads = 0;
    final store = PluginCapabilityStore(
      pluginId: 'user-todo',
      loadEnabled: () async => true,
      loadPlugins: () async {
        loads++;
        throw const DashboardHttpException(500);
      },
    );
    addTearDown(store.dispose);

    await store.refresh();
    expect(store.snapshot.reason, PluginCapabilityReason.probeFailed);
    expect(store.snapshot.fetchedAt, isNull);
    await store.refresh();
    expect(loads, 2);
  });

  test('404 is a failed probe, not a missing plugin', () async {
    final store = PluginCapabilityStore(
      pluginId: 'user-todo',
      loadEnabled: () async => true,
      loadPlugins: () async {
        throw const DashboardHttpException(404);
      },
    );
    addTearDown(store.dispose);

    await store.refresh();
    expect(store.snapshot.reason, PluginCapabilityReason.probeFailed);
    expect(store.snapshot.fetchedAt, isNull);
  });

  test('401 and 403 map to auth required and are not cached', () async {
    for (final status in [401, 403]) {
      var loads = 0;
      final store = PluginCapabilityStore(
        pluginId: 'user-todo',
        loadEnabled: () async => true,
        loadPlugins: () async {
          loads++;
          throw DashboardHttpException(status);
        },
      );
      addTearDown(store.dispose);

      await store.refresh();
      expect(store.snapshot.status, PluginCapabilityStatus.unavailable);
      expect(store.snapshot.reason, PluginCapabilityReason.authRequired);
      expect(store.snapshot.fetchedAt, isNull);
      await store.refresh();
      expect(loads, 2);
    }
  });

  test('concurrent refreshes share one loader call', () async {
    var loads = 0;
    final gate = Completer<List<dynamic>>();
    final store = PluginCapabilityStore(
      pluginId: 'user-todo',
      loadEnabled: () async => true,
      loadPlugins: () {
        loads++;
        return gate.future;
      },
    );
    addTearDown(store.dispose);

    final first = store.refresh();
    final second = store.refresh();
    gate.complete([
      {'name': 'user-todo', 'has_api': true},
    ]);
    await Future.wait([first, second]);

    expect(loads, 1);
    expect(store.snapshot.status, PluginCapabilityStatus.available);
  });

  test('a forced refresh queues behind an in-flight probe', () async {
    var loads = 0;
    final gate = Completer<List<dynamic>>();
    final store = PluginCapabilityStore(
      pluginId: 'user-todo',
      loadEnabled: () async => true,
      loadPlugins: () {
        loads++;
        if (loads == 1) return gate.future;
        return Future.value([
          {'name': 'user-todo', 'has_api': true},
        ]);
      },
    );
    addTearDown(store.dispose);

    final first = store.refresh();
    final forced = store.refresh(force: true);
    gate.complete(const []);
    await Future.wait([first, forced]);

    expect(loads, 2);
    expect(store.snapshot.status, PluginCapabilityStatus.available);
  });

  test(
    'a prefs failure becomes a failed probe instead of an uncaught error',
    () async {
      final store = PluginCapabilityStore(
        pluginId: 'user-todo',
        loadEnabled: () async => throw StateError('prefs'),
        loadPlugins: () async => const [],
      );
      addTearDown(store.dispose);

      await store.refresh();

      expect(store.snapshot.status, PluginCapabilityStatus.unavailable);
      expect(store.snapshot.reason, PluginCapabilityReason.probeFailed);
    },
  );
}
