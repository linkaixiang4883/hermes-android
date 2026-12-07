import 'message_content.dart';
import 'system_event.dart';

/// Newest-page size for the chat transcript.
///
/// 100 raw rows keeps each REST response small on mobile while still giving
/// the paging loop room to find prose; older pages are fetched on demand.
const int chatHistoryPageSize = 100;

/// How many displayable user/assistant rows make a window "contextual".
const int chatHistoryMinProseRows = 8;

/// Hard cap on pages fetched during one hydration (100 x 8 = 800 rows).
const int chatHistoryMaxPages = 8;

typedef ChatHistoryPageLoader =
    Future<List<Map<String, dynamic>>> Function(int offset);

/// True when a server row becomes a user/assistant bubble on screen.
///
/// Tool results and empty assistant rows (tool-call placeholders) never count
/// toward the prose budget: a long turn can persist hundreds of them, which is
/// exactly how a 50-row window ended up showing a single final reply.
bool chatHistoryRowIsProse(Map<String, dynamic> row) {
  if (row['display_kind'] == 'hidden') return false;
  final role = row['role'];
  if (role != 'user' && role != 'assistant' && role != 'agent') return false;
  final display = row['display_content'];
  final text = display is String && display.trim().isNotEmpty
      ? display
      : messageContentToText(row['content']);
  if (role == 'user' &&
      SystemEvent.parse(content: text, identity: '') != null) {
    // Injected background/goal scaffolding renders as a system card, not the
    // human prompt; it must not satisfy the "one user row" paging heuristic.
    return false;
  }
  return text.trim().isNotEmpty;
}

/// Merge an older transcript page with the rows already on screen.
///
/// The merge preserves the paging contract: rows with durable ids are sorted
/// ascending; id-less optimistic rows are appended in their input order.
List<Map<String, dynamic>> mergeChatHistoryRows(
  Iterable<Map<String, dynamic>> older,
  Iterable<Map<String, dynamic>> current,
) {
  final byId = <Object, Map<String, dynamic>>{};
  final withoutId = <Map<String, dynamic>>[];
  for (final row in [...older, ...current]) {
    final id = row['id'];
    if (id == null) {
      withoutId.add(row);
    } else {
      // Newer copy wins when offset drift made two pages overlap.
      byId[id] = row;
    }
  }

  final sorted = byId.values.toList()
    ..sort((a, b) {
      final aId = a['id'];
      final bId = b['id'];
      if (aId is int && bId is int) return aId.compareTo(bId);
      return 0;
    });
  // Optimistic/live rows have no durable id and belong after the transcript;
  // their relative input order is preserved.
  return <Map<String, dynamic>>[...sorted, ...withoutId];
}

/// Loads the newest transcript page and, while it is too tool-heavy, pages
/// backwards until there is enough prose to give the reader context.
///
/// The backend pages back from the newest durable row (`offset=0` is the tail),
/// so a fetched page can overlap the previously read tail while a turn is
/// persisting. Rows are merged by durable id and returned in ascending id order;
/// older pages are never inserted into the middle of the live tail.
Future<List<Map<String, dynamic>>> loadRecentChatHistory({
  required ChatHistoryPageLoader loadPage,
  int pageSize = chatHistoryPageSize,
  int minProseRows = chatHistoryMinProseRows,
  int maxPages = chatHistoryMaxPages,
}) async {
  final pages = <List<Map<String, dynamic>>>[];
  var offset = 0;
  var proseRows = 0;
  var userRows = 0;

  for (var pageIndex = 0; pageIndex < maxPages; pageIndex++) {
    final page = await loadPage(offset);
    pages.add(page);
    for (final row in page) {
      if (!chatHistoryRowIsProse(row)) continue;
      proseRows += 1;
      if (row['role'] == 'user') userRows += 1;
    }
    // A short page means offset 0 reached the session start: nothing older.
    if (page.length < pageSize) break;
    // One user row gives the reader the prompt that started the visible turn;
    // without one, keep paging until there is a minimum amount of prose.
    if (userRows >= 1 || proseRows >= minProseRows) break;
    offset += page.length;
  }

  final merged = mergeChatHistoryRows(
    pages.reversed.expand((page) => page),
    const <Map<String, dynamic>>[],
  );
  // Keep the function's return shape stable; the helper owns the merge rule.
  return merged;
}
