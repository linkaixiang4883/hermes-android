# Changelog

All notable changes to this project are documented here. This project adheres to
[Semantic Versioning](https://semver.org/spec/v2.0.0.html). Release notes for
versions prior to 1.0.7 are in the **What's new** sections of the [README](README.md).

## [3.3.11] - 2026-12-21

### Build 3020

- Android versionCode base is `3020` (arm64 effective `30202`); a patch
  release on the fork-owned 3.3 line.

### Chat sync

- Fixed live events for compressed-chain (lineage) sessions landing on the
  wrong binding: the mobile-id lookup now prefers the stored-key list row over
  the session's canonical id, and the most recently bound row wins, so the
  opened chat receives its stream, completion and prompt updates again.
- Prompt and approval clearing now matches the full alias set. External follow
  re-reads the transcript when it has no in-flight prompt, keeps already
  streamed text across a history refresh, retries its follow-prompt read,
  orders history responses and drops stale bindings.

### Hermes Mobile connector status

- Settings -> Notifications shows a read-only status card for the official
  `hermes-mobile-app-connector` plugin (plugin version, protocol, state and
  pairing source). A missing plugin (404 `Not Found`), an unauthenticated
  session and an unknown profile are reported distinctly, with a retry action.
- Added `MobileConnectorClient` (setup / pair status / pair / unpair) with 14
  tests and 6 widget tests for the card. Pairing actions stay out of the UI
  until a push relay exists.

### Maintenance

- 2010 tests passing; `flutter analyze --no-pub --fatal-infos` clean.

## [3.3.10] - 2026-12-19

### Build 3019

- Android versionCode base is `3019` (arm64 effective `30192`); a patch
  release on the fork-owned 3.3 line.

### Group Chats

- Fixed the paused-discussion banner: `_latestBoundedEvent` now mirrors the
  gateway's `paused_discussion` (source-seq fence with stop, roster changes
  and newer same-thread messages; non-bounded activity clears the pause), so
  a stale bound no longer reappears after Continue, Stop or a new message.
- Continue is offered only when `driver_status.max_continues > 0` and the
  capability list does not explicitly reject it (a missing capability map no
  longer hides it); the banner now also carries Stop, and Continue, send and
  Stop are mutually exclusive while one is in flight.
- Settled `room.activity` rows leave the transcript, bounded pauses read as a
  localized sentence, and `room.members_changed` renders as a localized
  removed/added line (two new ARB keys).
- A pause whose source message sits outside the newest-500 window is fenced by
  everything loaded, and a new top-level message now defaults its
  `thread_id` to its own event id (desktop parity).

### Maintenance

- 1981 tests passing; `flutter analyze --no-pub --fatal-infos` clean.

## [3.3.9] - 2026-12-15

### Build 3018

- Android versionCode base is `3018` (arm64 effective `30182`); a patch
  release on the fork-owned 3.3 line.

### Group Chats

- Hosted group rooms now open on their newest events and carry a floating
  `Latest` button: new events only auto-follow while the reader is within
  200 px of the end, otherwise they are counted on the button and the reading
  position stays put. Tapping it returns to the newest event.
- The room transcript is a reversed `ListView.builder` (offset 0 is the newest
  event) so opening no longer jumps over the log. A far `jumpTo` in a lazy
  list makes Flutter lay out every row it passes (measured: 3.1 s and ~600 MB
  for 5,000 events, a 2.4 GB LMK kill at 20,000); far returns now rebuild the
  list at its end instead, and 20,000 events translate to ~35 MB of Dart heap
  with a 4 ms worst build frame.
- A room's first read starts at `latest_seq - 500` (from `groups.state`)
  instead of seq 0, so a long room opens on its newest window in one or two
  pages regardless of its length; gateways without `latest_seq` keep reading
  from the start. The page size follows the advertised `max_log_limit`.
  `groups.log` has no backward cursor, so older events stay unreachable.

### Maintenance

- 1966 tests passing; `flutter analyze --no-pub --fatal-infos` clean.

## [3.3.8] - 2026-12-09

### Build 3017

- Android versionCode base is `3017` (arm64 effective `30172`); a patch
  release on the fork-owned 3.3 line.

### Downloads

- Large MEDIA and file downloads no longer inherit the 20-second REST RPC
  deadline. The download now streams the response body, waits up to 60 seconds
  for headers, and only aborts after two minutes without another body chunk.
  Slow but progressing APK/media downloads can finish; a stalled stream still
  fails instead of hanging forever.

### Maintenance

- Added regression coverage for slow response streams and body-idle timeouts.
- 1959 tests passing; `flutter analyze --no-pub --fatal-infos` clean.

## [3.3.7] - 2026-12-09

### Build 3016

- Android versionCode base is `3016` (arm64 effective `30162`); a patch
  release on the fork-owned 3.3 line.

### Transport

- Aligned Webapp/session-authority image delivery with Hermes 1.0.0: the app
  negotiates explicit attachments with `runtime.describe`, then sends the
  non-empty `attachments: [{path, mime}]` manifest on `prompt.submit`. This
  prevents stale staged images from leaking into later turns.
- Text-only authority submits never send an empty attachment list, which the
  1.0.0 gateway rejects as `invalid_params`.
- Stop/interrupt now sends `hold_queue: true` on authority connections so
  queued work is held while the active turn is interrupted. The legacy payload
  is unchanged.

### Maintenance

- Added authority regression coverage for explicit image manifests,
  text-only submits, and legacy interrupt payloads.
- 1957 tests passing; `flutter analyze --no-pub --fatal-infos` clean.

## [3.3.6] - 2026-12-08

### Build 3015

- Android versionCode base is `3015` (arm64 effective `30152`); a patch
  release on the fork-owned 3.3 line.

### Chat

- Background and async completion notices now match the desktop transcript:
  `display_kind=process_complete` and `async_delegation_complete` rows use
  `display_metadata.display_text` as a compact system-event headline, and
  legacy batch `[IMPORTANT: … background process(es) …]` /
  `background subagent delegations` notices fold into the same collapsible
  card instead of a user bubble.
- Skill-bundle and ordinary `[IMPORTANT: …]` text remains a normal message;
  system-event rows are still excluded from paging heuristics and markdown
  export.

### Maintenance

- Added regression coverage for typed and legacy completion notices.
- 1954 tests passing; `flutter analyze --no-pub --fatal-infos` clean.

## [3.3.5] - 2026-12-08

### Build 3014

- Android versionCode base is `3014` (arm64 effective `30142`); a patch
  release on the fork-owned 3.3 line.

### Transport

- Aligned session resume/replay with the gateway authority: per-session replay
  epochs, `snapshot_required`, replay `open_requests`, resume-only rebinds,
  one-shot `gateway.ready` greeting waits, and `session.info` fences.
- Closed reconnect races: replay rounds are generation-scoped; a live
  `session.replay_gap` aborts the stale answer, flushes already parked live
  frames and reports one hole per gap. `prompt.submit` only accepts terminal
  events after the receipt, and duplicate `open_requests` are idempotent.
- Foreground resume and real reconnects now refresh chats while retaining the
  10-second head poll.

### UI

- Hardened chat-list pagination and refresh races: head refreshes preserve
  paged tails and local pins, full-page heads keep rows pushed beyond rank
  100, empty pages no longer erase tail state, and a scroll-triggered
  `loadMore` queues behind an in-flight read.
- Project labels and titles ignore stale reads through generation guards.

### Maintenance

- Updated `AGENTS.md`, the project skill references and the regression
  fixtures for the authority replay and list-refresh behavior.
- 1949 tests passing; `flutter analyze --no-pub --fatal-infos` clean.

## [3.3.4] - 2026-12-08

### Build 3013

- Android versionCode base is `3013` (arm64 effective `30132`); a patch
  release on the fork-owned 3.3 line.

### Transport

- Added Hermes Webapp / gateway listener (`session_authority`) support while
  retaining the legacy dashboard transport. Webapp sign-in now carries both
  gateway-bound cookies; authority sessions use the canonical resume/create,
  prompt receipt, interrupt, rename and live-prompt contracts.
- Project workspace moves on authority gateways use
  `session.mutate(operation: workspace)` with the revision/generation fences;
  the legacy `session.workspace.move` RPC is not sent.

### Chat

- Server-injected `[IMPORTANT: Background process …]`, `[ASYNC … COMPLETE]`
  and `[Goal set]` rows render as compact, collapsible system-event cards
  instead of full user bubbles.
- Background/goal system events are excluded from the prose-paging gate and
  markdown export; heartbeat and failed async delegations are recognized.
- The V3 Chats menu can rename a session. Authority gateways use
  `session.mutate` (`operation: rename`, revision fence); legacy dashboards
  keep `session.title`. The shared name dialog no longer depends on the
  retired session list.
- Removed the production-dead `SessionListScreen`, `SpacesScreen`, `HomePane`
  and `home_digest` (plus their tests). The old profile selector existed only
  in that dead screen; profiles are now configured on the connection.

### Maintenance

- Removed audit-confirmed dead fields/branches and duplicate chat/attachment
  helpers.
- Release CI resolves the cached `jni-*` CMakeLists path instead of pinning
  `jni-1.0.0` and fails the build when jni is absent.

### Tests

- 1931 passing (down from 1955 because the removed pre-V3 screens' tests went
  with them); `flutter analyze --no-pub --fatal-infos` clean.

## [3.3.3] - 2026-12-01

### Build 3012

- Android versionCode base is `3012` (arm64 effective `30122`); a patch release
  on the fork-owned 3.3 line.

### Chat

- The transcript top now exposes **Load more**: it fetches the next older
  page with `include_compacted=true`, dedupes by message id, prepends it, and
  keeps the reader's scroll position. A 100-row page is no longer treated as
  the start of the session.

### Tests

- 1955 passing; `flutter analyze --no-pub --fatal-infos` clean.

## [3.3.2] - 2026-12-01

### Build 3011

- Android versionCode base is `3011` (arm64 effective `30112`); a patch release
  on the fork-owned 3.3 line.

### Chat

- Chat history now reads the dashboard DISPLAY view with
  `include_compacted=true`, so turns archived by context compaction are
  preserved in the transcript instead of stopping at the compaction boundary.

### Fixes

- Chat history keeps `display_kind=hidden` rows in the REST page used for
  offset backfill and drops them only in the bubble projection; a full server
  page no longer looks short and stops paging at the first hidden row.
- Live Work expires completed background-process rows after 30 seconds and
  keeps the two newest completions, so the status stack stops polling a
  finished process forever.
- User todo: editing sends only changed title/detail, create-time 404 maps to
  plugin unavailable, due dates use the device's local-midnight epoch, More
  refreshes an idle probe instead of opening Settings, dashboard login failures
  are classified as auth errors, and paging uses a server offset counter.

### Tests

- 1955 passing; `flutter analyze --no-pub --fatal-infos` clean.

## [3.3.1] - 2026-12-01

### Build 3010

- Android versionCode base is `3010` (arm64 effective `30102`); a patch release
  on the fork-owned 3.3 line.

### Fixes

- Legacy dashboard image attachments no longer send `attachments` on
  `prompt.submit`; the strict dashboard schema rejects that field with
  `Extra inputs are not permitted`. Images are staged by `image.attach_bytes`
  and consumed from the session by the following text-only submit.

### Tests

- 1947 passing; `flutter analyze --no-pub --fatal-infos` clean.

## [3.3.0] - 2026-12-01

### Build 3009

- Android versionCode base is `3009` (arm64 effective `30092`). `3.3.0` is
  the first fork-owned version name after the upstream-aligned `3.2.8`.
- Chat history now hydrates in 100-row pages, up to 8 pages / 800 rows, so each
  REST response stays small on mobile while tool-heavy turns still page back to
  the prompt.

### Plugins

- Built-in **User todo** capability for the `user-todo` dashboard plugin:
  per-connection switch, one-shot `/api/dashboard/plugins` discovery, native
  list with complete/reopen/archive, create/edit/delete, search and project
  filters, and offset paging. No repeated plugin API calls when the plugin is
  absent.

### Chat

- Completed subagents are removed from the Live Work stack instead of
  remaining as stale “done” rows.

### Fixes

- User todo: save failures keep the editor open with an inline server error;
  write errors are classified by action; due/priority/kind are only sent when
  changed; archived rows reopen; action labels are accessible; the header
  scrolls and the FAB no longer covers the last row.

### Tests

- 1947 passing; `flutter analyze --no-pub --fatal-infos` clean. Added coverage
  for project filtering, paging, delete confirmation, large-text layout,
  action tooltips, capability force/prefs failures and client action endpoints.

## [3.2.8] - 2026-11-30

### Build 3008

- Android versionCode base is `3008` (arm64 effective `30082`).
- Chat: stored `/skill` and skill-bundle turns now render as the typed
  invocation — the bundle label plus the user's instruction, with a compact
  bolt chip — instead of the full skill body. This mirrors the desktop
  client's `skillInvocationText` projection.
- Tests: 1905 passing; analyze clean.

### Build 3007

- Android versionCode base is `3007` (arm64 effective `30072`).
- Chat: the composer is now an M3 Expressive floating pill — elevated tonal
  surface, 28 dp radius, hairline border, soft shadow, and a borderless editor
  that collapses the outer inset while the IME is open. Send is a filled accent
  FAB that morphs from a circle to a squircle during a turn; Stop is a separate
  control and the voice start button yields its slot to Stop while a turn runs.
  Send stays inert mid-turn: this fork has no mid-turn steering, so the UI does
  not pretend otherwise.
- Chat: restored the draft-only formatting row (code / bold / italic) that the
  V3 shell rebuild had dropped from upstream 3.2.7, with localized labels
  (English, Simplified and Traditional Chinese; other locales fall back).
- Chat: the newest completed assistant reply now shows 40 dp quick-action chips
  (copy, select text, read aloud, regenerate) whenever no turn is running.
  Long-pressing any chip still opens the full message action sheet.
- Chat: the whole-page error state scrolls on a foldable cover display with the
  keyboard open instead of overflowing.
- Chat history: the transcript hydrates the newest 100 rows and, while that
  page is dominated by tool rows, pages back with `offset` until the prompt
  (and enough prose) is in view. A long tool-heavy turn no longer leaves one
  orphaned final reply on screen with no context.
- Sessions and Projects (0.23.2 dashboard): mutations now carry the
  read-modify-write fence (`request_id`, `expected_revision`,
  `expected_generation`); `revision_conflict` and `stale_generation` re-read
  the snapshot before retrying; empty `storage` responses stay typed errors.
  Live `sessions.changed` / `projects.changed` / `groups.changed` events refresh
  the panes while the pollers stay in place.
- Projects: labels refresh after create or move; archiving an idle chat queues
  a full reload when a load is already in flight. `projects.assign_session`
  remains retired.
- Tests: 1897 passing; analyze clean.

Fork build `3.2.8+3007`: the version name aligns with upstream `v3.2.8`
(commit `aec3041`) while the fork keeps its own Android versionCode line.
PR #271 was ported by hand because this fork's chat screen carries its own i18n
overlay and transcript state machine.

## [3.2.7] - 2026-11-10

### Build 3006

- Android versionCode base is `3006` (arm64 effective `30062`).
- Chat history refreshes keep the reader's scroll position; near-end refreshes
  still follow the newest message instead of swapping the transcript for a
  spinner.
- Group room details (members, context, member activity) moved from the top of
  the transcript into an app-bar info sheet.
- The Bots entry is now Groups by default: profile rows are hidden until a
  profile-switching design is agreed; the group-chat list stays available.
- Automatic GitHub tag builds are disabled; releases are built locally.
- Tests: 1862 passing; analyze clean.

### Build 3005

- Android versionCode base is `3005` (arm64 effective `30052`).
- Closed the final v0.23.1 group-chat review gaps: bounded pause now honours
  `max_continues` and `reason_code`; `groups.retry` requires the exact
  member/generation tuple; capability seeding, cancel-id minting, and negative
  capability gating have direct tests.
- Tests: 1861 passing; analyze clean.

### Build 3004

- Android versionCode base is `3004` (arm64 effective `30042`).
- Bot Mode group chats now match the local Hermes v0.23.1 contract:
  `groups.create` requires 2–6 members with `member_id` and local `target`;
  capabilities are tri-state with a `seatable_profiles` fallback to
  `profiles.list`; `groups.state.context` and `member_activity` are read-only;
  `groups.continue` and `groups.discard` are wired; approve/retry/discard send
  an integer `execution_generation`; Stop/Disband mint a fresh `cancel_id`;
  and `room.assignment` / `room.continued` / `room.routed` /
  `room.context_set` render as room events.
- Added 20 group l10n keys in en/zh/zh_Hans; other locales fall back to English.
- Tests: 1856 passing; analyze clean.

### Build 3003

- Android versionCode base is `3003` (arm64 effective `30032`).
- Fixed the slash-command double-send guard and routed typed `/compress` /
  `/compact` through the existing compaction lifecycle.
- Hardened the gated updater: candidate and installed signers must match,
  native ABI/minSdk checks were added, and startup no longer validates a
  leftover APK while the production gate is off.
- Kept `View release` available during download and corrected the fork install
  link.

Fork build `3.2.7+3002`: this port aligns the user-visible version with upstream
`v3.2.7` (commit `43eebf7`) while keeping the fork's Android versionCode line.

### Added

- Slash-command catalogue and composer autocomplete backed by the desktop
  remote gateway's `commands.catalog`.
- `slash.exec` command results as local notice cards; `/compress` keeps its
  existing one-tap menu and only executes once.
- `mobileBlockedSlashCommands` policy hook for commands that are not practical
  on a phone.
- GitHub Release update-asset parsing with ABI selection, size and SHA-256
  metadata, plus a private `update_provider` and native verification installer.

### Changed

- **In-app installer is production-gated off** (`AppUpdatePolicy.inAppInstallerEnabled
  = false`). Startup and taps only offer `View release`; no download, signature
  check, permission prompt, or install intent runs until the constant is
  explicitly enabled.
- Android versionCode base is `3002` (arm64 effective `30022`).

## [3.2.5] - 2026-11-10

Fork build `3.2.5+3001`: same user-visible version as the upstream baseline,
with an independently incremented Android versionCode. The matching upstream
baseline is `v3.2.5` at commit `899f504`.

### Added

- Desktop-parity image attachments: `image.attach_bytes` staging followed by
  `prompt.submit.attachments: [{path, mime}]` delivery; user bubbles render
  thumbnails/file chips, and history restores `@image:`/image parts.
- Live Work visibility: session subagents and background processes in a
  collapsible composer stack, plus `subagent.roster` badges in the chat list.
- APK attachments restore the system install prompt; non-APK media remains
  download-only.

### Changed

- Android versionCode base is `3001` (arm64 effective `30012`); the app's
  versionName remains `3.2.5`. A same-versionName build is installed manually
  and then participates in the normal update flow for later versions.
- `install_cleanup_v1` removes the saved APK from Downloads and the installer
  cache after the next launch confirms the upgrade; Android 9 also deletes the
  exact public Downloads path.

## [3.0.0] - 2026-11-07

V3 release line: the V3.0.0 UI shell on the V2 desktop-gateway transport. The
message/approval/transcript state machine remains the fork's V2 implementation;
V3's `chat_screen`, receipts, and event gates are not part of this release.

### Added

- Ten-palette appearance system (Gold, Purple, Orange, Green, Blue, Red, Teal,
  Pink, Indigo, Cyan) with independent System/Light/Dark brightness, a Settings
  picker, persistence, and configuration-backup support.
- Five-destination shell: Chats, Crons, Projects, Activity, and More. Chats is
  the default; the standalone Home destination is gone.
- Crons conversation browser with All/Recent/Archived filters, separate from
  human chats.
- Quiet transcript: with Verbose off, tool, reasoning, subagent, and notice
  cards stay out of the transcript while prose, MEDIA cards, approvals, and the
  current-work indicator remain visible.
- Settings now places Appearance first and keeps device-local controls reachable
  when model information is loading or unavailable.

### Changed

- Version and F-Droid ABI version-code base: `3.0.0+3000`; arm64 effective code
  `30002`.
- `V3` is the release line; `V3-dev` is the development line. The previous
  frozen V3-dev is preserved as `V3-dev-legacy` and its archive tag.

## [2.1.33] - 2026-11-07

Version aligned with upstream 2.1.33 (build 2176) for the fork's next stable
release. This is a fork overlay release, not a wholesale merge of the upstream
2.1.20–2.1.33 feature set.

### Added

- Fork release update check: launch-time prompt (throttled, skippable), manual
  check in Settings → About, and an opt-out for launch checks. The feed points
  at this fork, never at the stock upstream v3 stream.
- Compact chat density: a Settings → Appearance choice that removes the visible
  You/Hermes labels, tightens bubble geometry, and keeps the speaker in the
  accessibility tree. The preference is included in configuration backups.

### Changed

- Version and F-Droid ABI version-code base aligned with upstream 2.1.33
  (`2.1.33+2176`; arm64 effective code `21762`).

## [2.1.19] - 2026-10-12

### Added

- Android-only chat pins now keep chosen conversations above the Chats browser
  and classic session list. Pins are per connection, survive app restarts and
  compression continuations, and travel with app backups without changing the
  Gateway's server-side pinned flag or other clients. Filters and search still
  apply (PR #140).

### Thanks

- No external contributors in this patch.

## [2.1.18] - 2026-10-12

### Fixed

- Multiline captions, multiple attachment drafts, large text, gateway notices,
  and the on-screen keyboard no longer push the chat editor or Send button
  below the visible viewport. Composer extras scroll before the fixed controls,
  including in narrow landscape and unusually short layouts (PR #139).

### Thanks

- @simplaerai-sv for the responsive composer implementation and regression
  coverage across portrait, landscape, narrow-screen, and large-text layouts.

## [2.1.17] - 2026-10-11

### Fixed

- The model picker now works on API-server-only connections over port `8642`
  without requiring the Desktop Dashboard on port `9119`. The selected provider
  and model are applied to subsequent chat turns while preserving the current
  session and normal automatic chat titles (#129, PR #138).

### Thanks

- @HorCyChangGenitek for the detailed API-only reproduction that identified the
  model picker's unintended Dashboard dependency (#129).

## [2.1.16] - 2026-10-10

### Fixed

- Chat headers now resolve the authoritative server-side Project instead of
  remaining **Unassigned** when navigation context is missing. Project metadata
  refreshes after durable-session binding and reconnect without blocking turn
  recovery, and stale or disposed routes cannot overwrite a newer label (#132,
  PR #133).

### Thanks

- No external contributors in this patch.

## [2.1.15] - 2026-10-10

### Added

- Android notifications now match the Desktop experience for completed and
  failed turns, approvals, clarifications, plugin events, credit changes, and
  other background activity, with per-kind controls and safe routing back to
  the owning chat (PR #128).
- `MEDIA:` deliveries now render as authenticated, tappable file cards with
  safe streaming detection, complete gateway file-type support, and coalesced
  downloads (PR #137).
- Composer drafts now persist per saved connection and session, survive route
  changes and process restarts, and are removed when their chat or connection
  is deleted (PR #131).

### Changed

- Session status chips refresh while their pane is visible without overlapping
  requests or continuing to poll under another route (PR #131).

### Thanks

- @maebahesioru for the desktop-parity notification system, durable composer
  drafts, live session refresh, and extensive lifecycle regression coverage in
  PRs #128 and #131.
- @Thaeland for the secure inline `MEDIA:` delivery cards, complete extension
  contract, and streaming/download race coverage in PR #137.

## [2.1.14] - 2026-10-08

### Fixed

- Bottom navigation labels now stay on one line on narrow phones at every
  supported text size and across every shipped locale. Concise Russian bar
  labels preserve the full pane titles (PR #126).

### Thanks

- @maebahesioru for the responsive navigation-label implementation,
  localisation updates, accessibility handling, and focused regression
  coverage in PR #126.

## [2.1.13] - 2026-10-05

### Added

- Long-pressing a chat message now opens a selectable-text dialog so any part
  of the message can be copied, with readable light and dark themes and
  complete localisation across all shipped languages (PR #127).

### Thanks

- @maebahesioru for the selectable-message-text implementation, localisation,
  dark-theme handling, and focused regression coverage in PR #127.

## [2.1.12] - 2026-10-04

### Added

- Android 13 and newer now expose a per-app language picker for all nine shipped
  locales (PR #125).

### Fixed

- Unended sessions no longer appear permanently active when the Gateway omits
  an authoritative liveness flag. Recent activity keeps them active for five
  minutes, while fixed `is_active: false` placeholders in Projects responses
  are ignored (PR #123).

### Thanks

- @maebahesioru for the Android locale declaration, session-liveness fix, and
  focused regression coverage in PRs #125 and #123.

## [2.1.11] - 2026-10-04

### Added

- Added complete app localisation for Japanese, Simplified Chinese, Korean,
  Spanish, French, German, Brazilian Portuguese, and Russian, with English kept
  as the fallback for unsupported locales (PR #115).

### Changed

- App copy now uses generated Flutter localisation catalogues, including
  locale-aware Russian plurals and region-safe Chinese and Portuguese
  resolution.

### Thanks

- @maebahesioru for the localisation implementation, regression coverage,
  on-device Japanese QA, and thorough review follow-up in PR #115.

## [2.1.10] - 2026-10-02

### Fixed

- Sending from an existing server-side chat now targets that exact session
  instead of opening and submitting into a new sibling session (#120, PR #122).
- Local drafts no longer race legacy `session.create` against recovery v2
  `session.open`; explicit legacy fallback still establishes one session.

### Thanks

- No external contributors in this patch.

## [2.1.9] - 2026-10-02

### Fixed

- Gateway clarification, approval, sudo, and secret requests now reach the
  phone during a running turn, with safe socket ownership and reconnect replay
  (#116, PR #118).
- Large server-side chats open with a bounded recent transcript, keep the
  composer usable during hydration, and preserve authoritative history across
  failed, concurrent, completed, and stopped turns (#117, PR #119).
- Session activity now follows the Gateway's explicit `is_active` state while
  retaining compatibility with older gateways that omit it (PR #121).

### Thanks

- @maebahesioru for correcting session liveness handling and adding focused
  regression coverage in PR #121.

## [2.1.8] - 2026-09-30

### Fixed

- HTTPS connections now honour an explicit Port field value, including `8642`;
  scheme defaults are inferred only when the field is blank (#110, PR #111).
- Leaving a chat during a running turn no longer closes its SSE connection and
  interrupts the work server-side. Detached clients now remain open until the
  stream settles, with failure and timeout paths still releasing them (#112,
  PR #113).

### Thanks

- @igitur for diagnosing and fixing both connection-lifecycle issues and for
  the comprehensive regression coverage in PRs #111 and #113.

## [2.1.7] - 2026-09-28

### Added

- Safely provision folders for name-only Projects, while refusing to adopt a
  directory whose ownership cannot be established.
- Show complete project ownership and server-archived chat information in the
  workspace using stock Hermes gateway contracts.

### Fixed

- Detached replies now recover across long outages, app backgrounding, capped
  message-history rollover, temporary fetch failures, and retained terminal
  failures without restoring the composer too early or polling forever.
- Session pagination now handles repeated pinned backfills without skipping or
  duplicating rows, and no longer prunes assignments from a mutable OFFSET scan
  that cannot prove deletion.
- Project creation, rename, archive, delete, selection, refresh, and cache writes
  now reconcile concurrent optimistic changes without persisting placeholders,
  losing confirmed updates, or allowing a disposed repository to overwrite a
  newer one.
- Stock gateway session moves use `session.workspace.move`; the never-shipped
  `projects.assign_session` dependency has been removed.
- Archived reads are profile-scoped and paged completely; machine-generated
  sessions stay out of human chat lists and unknown project maps no longer label
  chats as unassigned.
- WebSocket creation, session resume, dashboard authentication, HTTP timeouts,
  SSE cancellation, and stale runtime-session recovery are hardened against
  duplicate sockets, leaked streams, zombie reconnects, and stale in-flight
  state.
- Android now declares speech-recognition service visibility, restoring voice
  dictation discovery on Android 11 and newer.

### Thanks

- @Thaeland for the extensive stock-Hermes compatibility implementation,
  diagnostics, and regression coverage in PR #106.

## [2.1.6] - 2026-09-26

### Fixed

- Android now trusts certificate authorities that the device user explicitly
  installed, allowing private Caddy and Tailscale reverse proxies to reach the
  Hermes Gateway while retaining normal system certificate validation (#108).

### Thanks

- @spsDrop for reporting the private-CA connection failure and confirming the
  affected Caddy/Tailscale setup (#108).

## [2.1.5] - 2026-09-24

### Changed

- Android release APKs and app bundles no longer embed dependency metadata,
  matching F-Droid's build requirements.

## [2.1.4] - 2026-09-23

### Fixed

- Long user and Hermes messages now wrap inside the capped tablet chat column
  instead of sizing from the full screen and being clipped (PR #105, #104).

### Thanks

- @kon1z for the precise tablet reproduction, measurements, and root-cause
  analysis in #104.

## [2.1.3] - 2026-09-17

### Fixed

- Chats over the Desktop Gateway transport could silently run under the
  server's *default* profile instead of the profile the connection was meant
  for. A machine-level `hermes dashboard`/`hermes serve` hosts every profile
  and scopes each `/api/ws` JSON-RPC call by a `profile` field in its params
  (`session.create` / `session.resume` store it on the session), which the app
  never sent. Connections now have an optional **Hermes profile** field (under
  *Custom proxy and dashboard details*) that is added to every JSON-RPC
  payload on that socket, the way Hermes Desktop does. Leave it blank for
  isolated per-profile dashboards.
- Chat models can be listed and applied without a Desktop Gateway configured (PR #97).
- The desktop gateway URL field no longer hard-codes a default, and optional connection fields can now be cleared (PR #86).
- The release pipeline pins the production APK signing certificate so a wrong keystore aborts the release instead of publishing a broken APK (PR #99).

### Thanks

- @AletheiaVox for the Hermes-profile plumbing on the Desktop Gateway socket (PR #98).
- @software-greg for the gateway-less chat model picker (PR #97).
- @realchrisolin for the desktop gateway URL field fixes (PR #86).

## [2.1.2] - 2026-09-17

### Fixed

- Project chats open on stock Hermes gateways. The commit-before-open path no
  longer depends on `projects.assign_session` (never shipped upstream): a
  missing sibling falls back to binding the chat through the session `cwd`
  that the stock gateway already honours for project grouping, and the
  `session.create` request now matches stock `SessionCreateParams` (no
  client-supplied `session_id`).
- Reconnects after a dropped socket now resume the gateway-minted stored
  session identity instead of creating a second session, and remember the
  Project working directory so a recreated session stays in its project.

### Thanks

- @Thaeland for the stock-gateway diagnosis in #100 and the cwd-fallback fix
  in PR #102.

## [2.1.1] - 2026-09-06

### Fixed

- Parse the batch `questions[]` clarify payload emitted by stock Hermes
  gateways, not just the custom desktop gateway shape (PR #95).

### Changed

- Release builds now fail when an APK lacks a valid signing block, so unsigned
  artefacts can no longer be tagged and published (PR #96).

## [2.1.0] - 2026-09-03

Community daily-driver workspace edition from
[@CarlosReyesPena](https://github.com/CarlosReyesPena) (PR #88).

### Added

- Workspace shell: Home attention digest, global New chat button, Activity
  operational timeline, More pane routing Cron/Skills/Memory/Settings/dashboard.
- Projects pane over the gateway `projects.*` RPC family: tree overview,
  per-project chats, Spaces→Projects migration preview and write path, chat
  moves between projects, per-project search, safe deletion, and legacy-gateway
  compatibility mode.
- Chats browser with All/Recent/Unassigned/Archived filters, date grouping,
  status and project labels.
- Session search with three per-connection modes: on-device, dashboard FTS5
  full-text with matching excerpts, and AI-assisted query rewriting.
- Encrypted configuration export/import (PBKDF2 + AES-256-GCM), with restore
  available from the empty-connection state.
- Quick chat lifecycle: app shortcut, share-target intents, share review
  sheets, 72-hour archive policy.
- Gateway capability discovery (CapabilityRegistry) so older gateways degrade
  gracefully instead of erroring.
- Runtime Android 13+ notification permission request.
- Chat UI: sticky context header, You/Hermes role labels, long-press action
  sheet, fenced code blocks with copy and wrap/scroll toggle, full tool output
  on expanded activity cards.

### Fixed

- Fresh TCP per request with a 20 s timeout fixes stale keep-alive hangs.
- FAB no longer swallows taps on the More destination.

### Validation

- `flutter analyze` clean; 941 Flutter tests pass (including release-identity
  gates), CI green on PR #88.
- Secret scan of the merged diff: no real credentials (test fixtures only).

## [1.0.14-hermesapk.14] - 2026-07-30

### Added

- Remote Gateway attachments now identify the mobile source channel and active
  ATLAS profile so the server can register them in the canonical document inbox.
- The attachment response carries the document-intake status without exposing
  credentials or raw user/session identifiers.

### Changed

- Chat upload remains available if document catalog registration is temporarily
  unavailable and shows a non-blocking pending notice to the operator.

### Validation

- Static analysis passes with `--fatal-infos`.
- 113 Flutter tests pass.
- The synthetic Desktop Gateway contract suite passes with the extended
  `atlas_intake` response.
- An ARM64 debug APK builds successfully. It remains a private test artifact
  signed with the Android debug certificate.

## [1.0.13-hermesapk.13] - 2026-07-30

Community Remote Gateway edition based on Hermes Android 1.0.13.

### Added

- A unified Desktop Gateway JSON-RPC chat transport with session resume/create,
  reconnect handling, streaming, interruption, and persistent chat mapping.
- Per-chat model and thinking-effort selection. Supported effort values follow
  the Hermes Desktop contract: `none`, `minimal`, `low`, `medium`, `high`,
  `xhigh`, `max`, and `ultra`.
- Up to 10 mixed attachments per message, 16 MiB each, uploaded through
  `file.attach`, with per-file progress, remove, failure, and retry states.
- Selectable Markdown, Copy, Read aloud, Edit and resend, Regenerate, Stop,
  conversation export, session search, Rename, Branch, and Delete.
- Native handling for approval, sudo, secret, clarification, notification,
  reasoning, interim message, tool activity, background result, review summary,
  and subagent events from Hermes Desktop Gateway.
- A local synthetic Desktop Gateway fixture and contract test suite under
  `tools/fake_gateway`.
- A separate debug application ID (`com.hermesagent.hermes_android.dev`) so the
  community test build can coexist with the upstream application.

### Changed

- Text, images, and files in Desktop Gateway profiles now share one session and
  one JSON-RPC transport instead of splitting new messages across REST and
  WebSocket paths.
- Model and thinking overrides are scoped to one conversation; the profile
  default remains controlled from Settings.
- Release signing no longer falls back to the Android debug key. A real release
  requires an explicitly configured private keystore.

### Fixed

- Branch actions no longer open a dialog while the popup route is being torn
  down, preventing the Flutter `_dependents.isEmpty` assertion.
- If Hermes creates a branch but returns a late JSON-RPC error, the app refreshes
  history and reconciles the successful result instead of showing a false
  failure.
- Dashboard dialogs no longer refresh their parent while an IME-dependent route
  is closing.
- Microphone permission is requested only after an explicit microphone action.
- Session identity, official terminal events, retry state, delayed events, and
  duplicate tool progress are handled defensively.

### Validation

- 110 Flutter tests pass.
- The synthetic gateway contract suite covers Dashboard authentication,
  session lifecycle, model/reasoning configuration, attachments, streaming,
  interruption, interactive requests, activity, notifications, and subagents.
- The ARM64 debug build was validated on a physical Android phone connected to a
  private Remote Gateway network.

## [1.0.13]

### Changed
- Updated the Flutter package version to `1.0.13+113` so generated Android
  builds report the same version as the GitHub `v1.0.13` release.

## [1.0.12]

### Added
- **Session source filters** in Settings. Mobile users can now choose which
  Hermes session origins appear in the session list, including scheduled tasks,
  developer tool calls, CLI chats, desktop sessions, and messaging platforms.
- Filter preferences are scoped per saved connection so settings for one Hermes
  gateway do not affect another.

### Changed
- Session filtering is performed client-side against each session's recorded
  source, so it works without any Hermes Gateway API changes.

## [1.0.8]

### Added
- **Reverse-proxy path prefixes** for Gateway API and dashboard routes. Gateway
  prefixes are applied before `/api` and `/v1` routes; dashboard prefixes are
  applied before dashboard `/api` routes.
- **Proxied dashboard mode** for deployments where nginx/Caddy/another proxy
  injects dashboard authentication. In this mode the app sends clean dashboard
  requests without scraping the SPA token or using password login.
- **Dashboard / Proxy Settings** can edit gateway prefix, dashboard prefix,
  proxied-dashboard mode, dashboard port, and dashboard credentials after a
  connection is created.

### Fixed
- Existing chat history, streaming chat completions, session browsing, API-key
  validation, and dashboard validation now consistently use configured path
  prefixes.

## [1.0.7]

### Added
- Support for **password-protected dashboards**: the Memory, Cron Jobs, Skills,
  and Settings screens now authenticate against a basic-auth dashboard via the
  `/auth/password-login` flow and reuse the returned session cookie. Open
  (`--insecure`) dashboards continue to work via the existing token scrape.
- **Configurable dashboard port** per connection (`dashboardPortOverride`),
  defaulting to the previous behaviour (`9119` for HTTP, the external port for
  HTTPS) when unset.
- **Dashboard details in the Add Connection dialog** under a collapsible
  "Custom dashboard details" section, plus a **Dashboard Login** entry on each
  connection's overflow menu. Both validate the dashboard before saving.

### Changed
- `DashboardClient` accepts an optional `http.Client` for testability and
  de-duplicates concurrent login / token requests.

### Fixed
- Updating a connection's API key no longer clears its saved dashboard settings.
