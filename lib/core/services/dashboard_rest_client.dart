import 'dart:convert';
import 'dart:math' as math;

import 'connection_manager.dart';
import 'hermes_rest_client.dart';

/// Raised when the dashboard reports that a profile's state.db is unreadable.
///
/// The dashboard distinguishes "an empty page" from "the store is corrupt"
/// with a non-empty `storage` map. Rendering that as an empty session list
/// would silently tell the user their chats are gone; surface it instead.
class DashboardStorageUnavailable implements Exception {
  const DashboardStorageUnavailable(this.profile);

  final String profile;

  @override
  String toString() => 'Dashboard storage unavailable for profile $profile';
}

class _MutationSnapshot {
  const _MutationSnapshot({
    required this.exists,
    required this.revision,
    required this.generation,
  });

  final bool exists;
  final int revision;
  final int generation;
}

/// A mutation refusal that is not the legacy 404/400 fallback. Keeping the
/// server detail lets callers distinguish busy/conflict/outdated without
/// scraping exception strings.
class SessionMutationException implements Exception {
  const SessionMutationException(this.code, this.statusCode);

  final String code;
  final int statusCode;

  @override
  String toString() => 'Session mutation rejected: $code (HTTP $statusCode)';
}

/// REST adapter for the Hermes dashboard (port 9119).
///
/// The dashboard serves the same data as the legacy API server but with its own
/// envelopes:
/// * `/api/sessions` → `{sessions, total, limit, offset, storage}`
/// * `/api/sessions/{id}` → a bare session object
/// * `/api/sessions/{id}/messages` → `{messages, pagination, ...}`
///
/// It also owns dashboard authentication through [DashboardClient], which
/// handles the password cookie / session token and single-flight 401 retry.
class DashboardRestClient implements HermesRestClient {
  DashboardRestClient(
    this._dashboard, {
    required this.gatewayProfile,
    this.ownsDashboard = false,
  });

  final DashboardClient _dashboard;
  final String? gatewayProfile;
  final bool ownsDashboard;
  final math.Random _random = math.Random.secure();

  String? _profile(String? explicit) {
    final value = (explicit ?? gatewayProfile)?.trim() ?? '';
    return value.isEmpty ? null : value;
  }

  Map<String, String> _scope(String? profile) => {
    'profile': ?profile,
  };

  @override
  Future<SessionListPage> getSessionsPage({
    int limit = 50,
    int offset = 0,
    String? title,
    String? profile,
  }) async {
    final scopedProfile = _profile(profile);
    final effectiveLimit = math.min(limit, 100);
    final trimmedTitle = title?.trim() ?? '';
    if (trimmedTitle.isNotEmpty) {
      final matches = await _searchByTitle(
        trimmedTitle,
        limit: effectiveLimit,
        profile: scopedProfile,
      );
      return SessionListPage(sessions: matches, hasMore: false);
    }

    final data = await _dashboard.apiGet(
      'sessions',
      queryParameters: {
        'limit': '$effectiveLimit',
        'offset': '$offset',
        'order': 'recent',
        'archived': 'exclude',
        ..._scope(scopedProfile),
      },
    );
    final storage = data['storage'];
    if (storage is Map && storage.isNotEmpty) {
      final key = storage.keys.isEmpty ? scopedProfile ?? 'default' : '${storage.keys.first}';
      throw DashboardStorageUnavailable(key);
    }
    final rows = data['sessions'];
    final sessions = <Session>[
      for (final row in (rows is List ? rows : const <dynamic>[]).whereType<Map>())
        Session.fromJson(Map<String, dynamic>.from(row)),
    ];
    final total = data['total'];
    final hasMore = total is int
        ? offset + effectiveLimit < total
        : sessions.length >= effectiveLimit;
    return SessionListPage(sessions: sessions, hasMore: hasMore);
  }

  Future<List<Session>> _searchByTitle(
    String title, {
    required int limit,
    String? profile,
  }) async {
    final data = await _dashboard.apiGet(
      'sessions/search',
      queryParameters: {
        'q': title,
        'limit': '$limit',
        ..._scope(profile),
      },
    );
    final results = data['results'];
    final wanted = title.trim().toLowerCase();
    final seen = <String>{};
    final sessions = <Session>[];
    for (final raw in (results is List ? results : const <dynamic>[])
        .whereType<Map>()) {
      final row = Map<String, dynamic>.from(raw);
      final rowTitle = row['title']?.toString().trim() ?? '';
      if (rowTitle.toLowerCase() != wanted) continue;
      // Search returns the compression tip in `session_id` and the root in
      // `lineage_root`. Session.fromJson only understands `_lineage_root_id`.
      row.putIfAbsent('id', () => row['session_id']);
      if (row['_lineage_root_id'] == null && row['lineage_root'] is String) {
        row['_lineage_root_id'] = row['lineage_root'];
      }
      final session = Session.fromJson(row);
      if (session.id.isEmpty || !seen.add(session.id)) continue;
      sessions.add(session);
    }
    return sessions;
  }

  Future<Map<String, dynamic>?> _detail(
    String sessionId, {
    String? profile,
  }) async {
    try {
      final data = await _dashboard.apiGet(
        'sessions/${Uri.encodeComponent(sessionId)}',
        queryParameters: _scope(profile),
      );
      final session = data['session'];
      final row = session is Map
          ? Map<String, dynamic>.from(session)
          : Map<String, dynamic>.from(data);
      // The dashboard detail returns the raw SQLite row: pinned/archived are
      // ints (0/1) there, while the list route converts them to JSON booleans.
      // Normalize once so every read-back and local-pin migration compares
      // real bools, not 1 vs true.
      for (final key in const ['pinned', 'archived', 'hidden']) {
        if (row.containsKey(key)) row[key] = _flag(row[key]);
      }
      // The dashboard detail is a raw row: it carries model_config (where the
      // delegate marker lives) but not the API server's derived
      // is_internal_child. The pin resolver filters delegate children, so
      // derive the same bit here instead of letting those rows surface.
      if (row['is_internal_child'] == null) {
        final rawConfig = row['model_config'];
        if (rawConfig is String && rawConfig.trim().isNotEmpty) {
          try {
            final config = jsonDecode(rawConfig);
            if (config is Map) {
              row['is_internal_child'] = config['_delegate_from'] != null;
            }
          } catch (_) {
            // Leave the field absent; a malformed snapshot is not proof of an
            // ordinary row, but it must not fail the whole detail read.
          }
        }
      }
      return row;
    } on DashboardHttpException catch (error) {
      if (error.statusCode == 404) return null;
      rethrow;
    }
  }

  @override
  Future<Session?> getSessionById(
    String sessionId, {
    String? profile,
  }) async {
    final row = await _detail(sessionId, profile: _profile(profile));
    return row == null ? null : Session.fromJson(row);
  }

  @override
  Future<Map<String, dynamic>> getSession(
    String sessionId, {
    String? profile,
  }) async {
    final row = await _detail(sessionId, profile: _profile(profile));
    if (row == null) {
      throw const FormatException('Gateway returned no session metadata');
    }
    return row;
  }

  @override
  Future<String?> resolveLatestDescendant(
    String sessionId, {
    String? profile,
  }) async {
    try {
      final data = await _dashboard.apiGet(
        'sessions/${Uri.encodeComponent(sessionId)}/latest-descendant',
        queryParameters: _scope(_profile(profile)),
      );
      final latest = data['session_id']?.toString().trim() ?? '';
      return latest.isEmpty ? null : latest;
    } on DashboardHttpException catch (error) {
      if (error.statusCode == 404) return null;
      rethrow;
    }
  }

  @override
  Future<List<Map<String, dynamic>>> getMessages(
    String sessionId, {
    int? limit,
    int offset = 0,
    bool latest = false,
    bool includeCompacted = false,
    String? profile,
  }) async {
    final data = await _dashboard.apiGet(
      'sessions/${Uri.encodeComponent(sessionId)}/messages',
      queryParameters: {
        'limit': ?limit?.toString(),
        if (offset != 0) 'offset': '$offset',
        if (latest) 'order': 'latest',
        if (includeCompacted) 'include_compacted': 'true',
        ..._scope(_profile(profile)),
      },
    );
    final rows = data['messages'];
    return <Map<String, dynamic>>[
      for (final raw in (rows is List ? rows : const <dynamic>[]).whereType<Map>())
        _displayMessage(Map<String, dynamic>.from(raw)),
    ];
  }

  /// Normalizes a dashboard transcript row to the shape the chat renderer
  /// expects.
  ///
  /// The dashboard excludes compaction scaffolding via `display_kind=hidden`
  /// and carries a display-only body in `display_content`; the app reads
  /// `content`, so a projection row would otherwise render its raw storage
  /// form (or a hidden scaffold). Hidden rows stay in the paging result so
  /// `loadRecentChatHistory` can trust a full server page; the bubble
  /// projection drops them.
  Map<String, dynamic> _displayMessage(Map<String, dynamic> row) {
    final display = row['display_content'];
    if (display is String && display.isNotEmpty) {
      row['raw_content'] = row['content'];
      row['content'] = display;
    }
    return row;
  }

  @override
  Future<void> deleteSession(String sessionId, {String? profile}) async {
    final scopedProfile = _profile(profile);
    final snapshot = await _mutationSnapshot(sessionId, scopedProfile);
    if (snapshot == null) {
      // Legacy dashboard: the pre-fence DELETE contract.
      try {
        await _dashboard.apiDelete(
          'sessions/${Uri.encodeComponent(sessionId)}',
          queryParameters: _scope(scopedProfile),
        );
      } on DashboardHttpException catch (error) {
        if (error.statusCode == 404) return;
        rethrow;
      }
      return;
    }
    var current = snapshot;
    for (var attempt = 0; attempt < 2; attempt++) {
      final requestId = _newRequestId();
      try {
        await _dashboard.apiDelete(
          'sessions/${Uri.encodeComponent(sessionId)}',
          queryParameters: {
            ..._scope(scopedProfile),
            'request_id': requestId,
            'expected_revision': '${current.revision}',
            // A delete fence is mandatory on 0.23.x even for an absent row;
            // 0 is the client convention, not a server-side comparison.
            'expected_generation': '${current.generation}',
          },
        );
        return;
      } on DashboardHttpException catch (error) {
        final detail = _errorDetail(error.body);
        if (attempt == 0 && _shouldRefreshFence(error, detail)) {
          current = await _mutationSnapshot(sessionId, scopedProfile) ??
              current;
          continue;
        }
        if (attempt == 0 && _shouldRetryOwner(error, detail)) {
          await Future<void>.delayed(const Duration(milliseconds: 200));
          continue;
        }
        if (error.statusCode == 404 &&
            !current.exists &&
            _isNotFoundDetail(detail)) {
          return;
        }
        _throwMappedDashboardError(error, sessionId);
      }
    }
  }

  String _newRequestId() =>
      'm${DateTime.now().microsecondsSinceEpoch}-${_random.nextInt(0x7fffffff)}';

  String _errorDetail(String? body) {
    if (body == null || body.trim().isEmpty) return '';
    try {
      final decoded = jsonDecode(body);
      if (decoded is Map) {
        final detail = decoded['detail'];
        if (detail is String && detail.trim().isNotEmpty) {
          return detail.trim();
        }
        if (detail is Map) {
          final detailCode = detail['code'];
          if (detailCode is String) return detailCode;
          final detailMessage = detail['message'];
          if (detailMessage is String) return detailMessage;
        }
        final code = decoded['code'];
        if (code is String) return code;
        final error = decoded['error'];
        if (error is Map && error['code'] is String) {
          return error['code'] as String;
        }
      }
    } catch (_) {
      // A non-JSON error body still carries the HTTP status; callers use that.
    }
    return '';
  }

  bool _isNotFoundDetail(String detail) {
    final normalized = detail.trim().toLowerCase();
    return normalized == 'session not found' ||
        normalized == 'session_not_found' ||
        normalized == 'not_found';
  }

  bool _shouldRefreshFence(DashboardHttpException error, String detail) {
    if (error.statusCode != 409) return false;
    return detail == 'revision_conflict' ||
        detail == 'stale_generation' ||
        detail == 'admission_conflict';
  }

  bool _shouldRetryOwner(DashboardHttpException error, String detail) {
    if (error.statusCode != 503) return false;
    return detail.startsWith('owner_unavailable') ||
        detail == 'owner_unreachable' ||
        detail == 'session_authority_unavailable';
  }

  Never _throwMappedDashboardError(
    DashboardHttpException error,
    String sessionId,
  ) {
    final detail = _errorDetail(error.body);
    if (error.statusCode == 404 && _isNotFoundDetail(detail)) {
      throw SessionNotFoundException(sessionId);
    }
    if (error.statusCode == 400 && detail == 'unsupported_session_field') {
      throw const SyncedPinsUnsupportedException();
    }
    if (detail.isNotEmpty) {
      throw SessionMutationException(detail, error.statusCode);
    }
    throw error;
  }

  bool _flag(dynamic value) => value == true || value == 1;

  Future<_MutationSnapshot?> _mutationSnapshot(
    String sessionId,
    String? profile,
  ) async {
    try {
      final data = await _dashboard.apiGet(
        'sessions/${Uri.encodeComponent(sessionId)}/mutation-snapshot',
        queryParameters: _scope(profile),
      );
      final exists = data['exists'] == true;
      final revision = data['runtime_revision'];
      final generation = data['runtime_generation'];
      if (exists && (revision is! int || generation is! int)) {
        throw const FormatException(
          'Gateway returned an incomplete mutation snapshot',
        );
      }
      return _MutationSnapshot(
        exists: exists,
        revision: revision is int ? revision : 0,
        generation: generation is int ? generation : 0,
      );
    } on DashboardHttpException catch (error) {
      // 404: the whole route is absent on a pre-fence dashboard. 405 is only
      // defensive; an absent GET is a 404 in FastAPI.
      if (error.statusCode == 404 || error.statusCode == 405) return null;
      rethrow;
    }
  }

  Map<String, dynamic> _mutationResult(
    Map<String, dynamic> data, {
    required String sessionId,
    required Map<String, bool> expected,
  }) {
    final session = data['session'];
    final row = session is Map
        ? Map<String, dynamic>.from(session)
        : Map<String, dynamic>.from(data);
    final returnedId = row['session_id'] ?? row['id'];
    if (returnedId != null && returnedId.toString() != sessionId) {
      throw const FormatException('Gateway returned a different session id');
    }
    for (final entry in expected.entries) {
      if (!row.containsKey(entry.key)) {
        throw FormatException('Gateway returned no confirmed ${entry.key}');
      }
      if (_flag(row[entry.key]) != entry.value) {
        throw FormatException('Gateway returned no confirmed ${entry.key} state');
      }
    }
    return row;
  }

  @override
  Future<bool> setSessionPinned({
    required String sessionId,
    required bool pinned,
    String? profile,
  }) async {
    if (sessionId.trim().isEmpty) {
      throw ArgumentError.value(sessionId, 'sessionId', 'must not be blank');
    }
    final scopedProfile = _profile(profile);
    var snapshot = await _mutationSnapshot(sessionId, scopedProfile);
    for (var attempt = 0; attempt < 2; attempt++) {
      final body = <String, dynamic>{'pinned': pinned};
      if (snapshot != null) {
        body.addAll({
          'request_id': _newRequestId(),
          'expected_revision': snapshot.revision,
          'profile': ?scopedProfile,
        });
      }
      try {
        final data = await _dashboard.apiPatch(
          'sessions/${Uri.encodeComponent(sessionId)}',
          body: body,
          queryParameters: snapshot == null ? _scope(scopedProfile) : null,
        );
        _mutationResult(
          data,
          sessionId: sessionId,
          expected: {'pinned': pinned},
        );
        final confirmed = await getSession(sessionId, profile: scopedProfile);
        if (confirmed['id'] != sessionId || confirmed['pinned'] != pinned) {
          throw const FormatException('Gateway pin read-back did not match');
        }
        return pinned;
      } on DashboardHttpException catch (error) {
        final detail = _errorDetail(error.body);
        if (attempt == 0 &&
            snapshot != null &&
            (_shouldRefreshFence(error, detail) ||
                _shouldRetryOwner(error, detail))) {
          if (_shouldRetryOwner(error, detail)) {
            await Future<void>.delayed(const Duration(milliseconds: 200));
          }
          snapshot = await _mutationSnapshot(sessionId, scopedProfile) ??
              snapshot;
          continue;
        }
        _throwMappedDashboardError(error, sessionId);
      }
    }
    throw const SessionMutationException('mutation_retry_exhausted', 409);
  }

  @override
  Future<bool> setSessionArchived({
    required String sessionId,
    required bool archived,
    bool clearPin = false,
    String? profile,
  }) async {
    if (sessionId.trim().isEmpty) {
      throw ArgumentError.value(sessionId, 'sessionId', 'must not be blank');
    }
    final scopedProfile = _profile(profile);
    var snapshot = await _mutationSnapshot(sessionId, scopedProfile);
    for (var attempt = 0; attempt < 2; attempt++) {
      var unpin = archived && clearPin;
      final body = <String, dynamic>{
        'archived': archived,
        if (unpin) 'pinned': false,
      };
      if (snapshot != null) {
        body.addAll({
          'request_id': _newRequestId(),
          'expected_revision': snapshot.revision,
          'profile': ?scopedProfile,
        });
      }
      try {
        final data = await _dashboard.apiPatch(
          'sessions/${Uri.encodeComponent(sessionId)}',
          body: body,
          queryParameters: snapshot == null ? _scope(scopedProfile) : null,
        );
        _mutationResult(
          data,
          sessionId: sessionId,
          expected: {
            'archived': archived,
            if (unpin) 'pinned': false,
          },
        );
        var confirmed = await getSession(sessionId, profile: scopedProfile);
        if (archived && !unpin && confirmed['pinned'] == true) {
          // A stale row may have been pinned on Desktop since it was read.
          // The PATCH 200 only echoes fields present in the payload, so this
          // decision must use the detail read, not `saved['pinned']`.
          await setSessionPinned(
            sessionId: sessionId,
            pinned: false,
            profile: scopedProfile,
          );
          unpin = true;
          confirmed = await getSession(sessionId, profile: scopedProfile);
        }
        if (confirmed['id'] != sessionId ||
            confirmed['archived'] != archived ||
            (unpin && confirmed['pinned'] != false)) {
          throw const FormatException(
            'Gateway archive read-back did not match',
          );
        }
        return archived;
      } on DashboardHttpException catch (error) {
        final detail = _errorDetail(error.body);
        if (attempt == 0 &&
            snapshot != null &&
            (_shouldRefreshFence(error, detail) ||
                _shouldRetryOwner(error, detail))) {
          if (_shouldRetryOwner(error, detail)) {
            await Future<void>.delayed(const Duration(milliseconds: 200));
          }
          snapshot = await _mutationSnapshot(sessionId, scopedProfile) ??
              snapshot;
          continue;
        }
        _throwMappedDashboardError(error, sessionId);
      }
    }
    throw const SessionMutationException('mutation_retry_exhausted', 409);
  }

  @override
  Future<Map<String, dynamic>> getModelInfo() => _dashboard.getModelInfo();

  @override
  Future<Map<String, dynamic>> getModelOptions() =>
      _dashboard.getModelOptions();

  @override
  Future<void> setSessionModel({
    required String sessionId,
    required String provider,
    required String model,
    bool createSessionIfMissing = false,
  }) {
    throw UnsupportedError(
      'Dashboard sessions switch models through the gateway WebSocket '
      '(config.set key=model), not REST.',
    );
  }

  @override
  Future<bool> healthCheck() async {
    try {
      await _dashboard.apiGet('status');
      await _dashboard.apiGet(
        'sessions',
        queryParameters: {'limit': '1', ..._scope(_profile(null))},
      );
      return true;
    } catch (_) {
      return false;
    }
  }

  @override
  void close() {
    if (ownsDashboard) _dashboard.close();
  }
}
