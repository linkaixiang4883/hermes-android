# Hermes Android — v3.3.11 (community fork)

Android client for [Hermes Agent](https://hermes-agent.nousresearch.com/) — chat with your Hermes sessions from a phone or tablet over local Wi-Fi or a private Tailscale network.

> [!IMPORTANT]
> **This is a community fork, not the upstream project.** It is maintained by
> [linkaixiang4883](https://github.com/linkaixiang4883) from
> [rusty4444/hermes-android](https://github.com/rusty4444/hermes-android).
> Upstream created Hermes Android and its documentation; the original authors
> and contributors keep the credit. APKs and issue handling in this repository
> belong to the fork — please report fork-specific bugs here, not upstream. See [About this fork](#about-this-fork) for what changed.

> **中文说明：** 本仓库是
> [rusty4444/hermes-android](https://github.com/rusty4444/hermes-android) 的社区分支，
> 由 [linkaixiang4883](https://github.com/linkaixiang4883) 独立维护，不是上游或
> Nous Research 的官方发布。发布包、Issue 与支持范围均以本仓库为准。

## About this fork

This repository is a community derivative of
[rusty4444/hermes-android](https://github.com/rusty4444/hermes-android),
maintained independently by
[linkaixiang4883](https://github.com/linkaixiang4883). It is **not** an
official Hermes Agent, Nous Research, or upstream Hermes Android release.

The upstream project created the app, its design, screenshots, and most of the
documentation in this file. This fork keeps that history and attribution, and
adds:

- Chinese-first UI work and additional `zh` / `zh_Hans` strings on top of the
  upstream localization catalogue.
- Compatibility with the Hermes **Webapp / gateway listener (session authority)**
  as the primary transport, plus the legacy dashboard: Desktop Gateway
  JSON-RPC over `/api/ws`, same-origin REST, mutation fences, lifecycle
  events, and Projects cache/list refresh.
- A **100-row** chat transcript window with offset backfill; **3.3.2** adds
  `include_compacted=true` durable display history, plus projection of stored
  `/skill` invocations to the typed command instead of the full skill body.
  **3.3.3** adds a **Load more** control for older transcript pages.
  **3.3.4** adds Webapp/session-authority transport, system-event cards, and
  session renaming, and removes the retired pre-V3 screens. **3.3.5** hardens
  session resume/replay and chat-list refresh under reconnects. **3.3.6** folds typed background/async completion notices into compact system cards instead of user bubbles. **3.3.7** aligns Webapp/session-authority image attachment manifests and Stop queue handling with Hermes 1.0.0. **3.3.8** removes the 20-second total timeout from large MEDIA/file downloads so slow-but-progressing transfers can finish. **3.3.9** adds a go-to-end affordance and newest-window loading to hosted group rooms, and fixes the group transcript's far-jump memory spike. **3.3.10** aligns hosted group rooms' paused-discussion banner, Continue/Stop controls and message threading with desktop. **3.3.11** fixes live event routing for compressed-chain (lineage) sessions, external-follow transcript refresh and prompt clearing, and adds a Hermes Mobile connector status card in Settings.
- Independent Android `versionCode` releases with a fork-owned `versionName`
  after the upstream-aligned `3.2.8`. Upstream is ported feature by feature;
  this fork does not merge the upstream tree wholesale.

Upstream snapshot: `v3.2.8` (`aec3041`). Fork APKs are built locally under
`release-apks/` and delivered by the maintainer; this repository does not
publish GitHub Releases. Maintenance is best-effort and may lag upstream;
upstream remains the canonical project for new features.

> **Upstream history (v2.0.0):** merges the community Remote Gateway edition contributed by
> [@CristianGCiocoi](https://github.com/CristianGCiocoi), with review and
> testing from [@AI-Guru](https://github.com/AI-Guru) and
> [@grunjol](https://github.com/grunjol). The merge brings a unified Desktop
> Gateway JSON-RPC transport, per-chat model selection, multi-attachment uploads,
> durable turn recovery, voice dictation, and a comprehensive test suite.
> See [CHANGELOG.md](CHANGELOG.md) for the full list and the
> [merge PR thread](https://github.com/rusty4444/hermes-android/issues/81) for
> the community discussion.

## Current release

- Version: **3.3.11** (build 3020), a patch release on the fork-owned 3.3 line;
  upstream snapshot remains `v3.2.8` (`aec3041`).
- Package: `com.hermesagent.hermes_android` (debug builds use the `.dev` suffix).
- Recommended APK for modern phones: ARM64 build from the local release
  package.
- **Signing:** the fork's current APKs are signed with the Android **debug**
  certificate (`CN=Android Debug`). Treat them as test builds — they are not
  signed with upstream's production release key. Verify the certificate before
  installing if that distinction matters to you.
- **Switching from upstream:** upstream `v3.2.8` packages use base `3036`
  (arm64 `30362`), which is higher than this fork's `3020`/`30202` and is
  signed with a different key. Uninstall the upstream build before installing
  a fork APK; an in-place downgrade is rejected by Android.
- Upstream's own releases remain available from the
  [upstream Releases](https://github.com/rusty4444/hermes-android/releases) page.

> **Load more:** 3.3.3 adds a control at the top of the transcript that fetches
> older pages with `include_compacted=true` and preserves the scroll position.

> **3.3.4:** server-injected background-process, async and goal-scaffolding
> rows render as compact, collapsible system-event cards instead of full user
> bubbles. It also removes audit-confirmed dead chat/UI branches and duplicate
> helpers, adds session rename to the V3 Chats menu, and removes the retired
> pre-V3 session list/Home/Spaces screens.

> **3.3.5:** fixes races in session resume/replay, reconnects and chat-list
> refresh. Replayed live frames are no longer dropped after a gap, prompt
> completion waits for the submit receipt, and head refreshes preserve paged
> chats and local pins.

## Built-in plugin: User todo

This fork can surface the Hermes **user-todo** dashboard plugin as a native
"User todo" list. Open **More → User todo** after enabling it under
**Settings → Plugins** for that connection. The list supports completing,
reopening, archiving, creating, editing and deleting items, plus search,
project filtering and paged loading.

- The app only consumes the plugin's dashboard REST API; it does not install or
  enable the plugin on the server. Enable `user-todo` in the Hermes profile
  first.
- The list is discovered through `GET /api/dashboard/plugins`; when the plugin
  is absent the entry explains why and the app does not keep calling
  `/api/plugins/user-todo/*`.
- The switch is per connection and stored on the device. A blank profile keeps
  the server's current profile; fill the profile only when the dashboard is
  machine-level and you need a specific one.
- Requires a dashboard-capable connection (single sign-in or dashboard
  credentials); the legacy 8642 API-key path does not expose plugin routes.

## Remote Gateway edition highlights

- One Desktop Gateway JSON-RPC session for text, images, and files.
- Copy/select text, Read aloud, Stop, Edit and resend, Regenerate, and export.
- Up to 10 Remote Gateway attachments per draft, capped at 64 MiB total;
  generic files retain the 16 MiB per-file limit.
- File-backed app cache, metadata-sanitized JPEG/PNG/WebP images, ordered
  sequential upload, accessible reordering, remove, and individual retry.
  Sanitized JPEG inputs remain JPEG; PNG and WebP inputs are emitted as PNG.
- Legacy REST remains fail-closed to one image and does not expose multi-select.
- Per-chat model and thinking effort without changing the profile default.
- Search, Rename, Branch, and Delete for remote conversations.
- Pin and unpin chats on this device from the Chats action menu. Local pins
  stay above the dated chat list, including when a chat has moved past the
  first page; they do not change Hermes's server-side pinned flag or another
  device's ordering. Pins are saved per connection and included in app backups.
- Native approval, sudo/secret, clarification, reasoning, tool activity,
  notifications, background results, reviews, and subagent status.
- Persistent reconnect/session resume and defensive retry handling.
- **Background turn notifications** — Android notifications fire when a
  gateway turn completes while the app is backgrounded, mirroring the
  Hermes Desktop tray notification behaviour. Notifications are
  automatically cleared when returning to the app.

### Gateway transport compatibility

The wire profile is selected from `gateway.ready.payload.session_authority`:
present and true selects the authority profile; missing or false selects the
legacy dashboard profile. It is not inferred from the port. Missing
`capabilities.turn_recovery` only disables the durable exactly-once recovery
path; the app still uses the authority transport when the gateway advertises
`session_authority` and re-syncs session history on resume. The background-
recovery banner describes recovery capability, not transport fallback.

See [CHANGELOG.md](CHANGELOG.md) for the complete `.33` change list and
[docs/HERMESAPK_DEVELOPMENT_LOG.md](docs/HERMESAPK_DEVELOPMENT_LOG.md) for the
sanitized implementation and validation record.

## What's new in v2.1.33

- **Fork-aligned update check** — Settings → About can check the fork's release
  feed. Launch checks are off by default; enable them explicitly. This
  repository distributes local `release-apks/` packages and does not publish
  GitHub Releases, so an unavailable release feed is expected.
- **Compact chat density** — Settings → Appearance can switch between
  Comfortable and Compact bubbles. Compact removes the visible You/Hermes
  labels, tightens bubble geometry, and keeps the speaker announced to screen
  readers.

## What's new in v2.1.19

- **Pin chats on this device** — use a chat's action menu to keep it above the
  dated Workspace Chats list or classic session list. Pins persist per saved
  connection, survive app restarts and chat compression, and are included in
  app backups. Pinning does not alter Hermes's server-side state or another
  device's order; search and chat filters still apply (PR #140).

## What's new in v2.1.18

- **Composer controls stay above the keyboard** — multiline captions and
  multiple attachment drafts now remain usable in portrait, landscape, narrow
  screens, large text, and layouts containing gateway notices. Drafts and
  status details scroll before the editor and Send button move off-screen.

## What's new in v2.1.17

- **Model selection on API-only connections** — choose and apply a provider and
  model over port `8642` without enabling the Desktop Dashboard on port `9119`.
  The choice stays attached to the same chat and new chats retain automatic
  titles.

## What's new in v2.1.16

- **Correct Project labels in chat** — the sticky chat header now resolves its
  authoritative server-side Project after opening, reconnecting, or binding a
  new draft to its durable session, without delaying turn recovery.

## What's new in v2.1.15

- **Desktop-parity notifications** — receive configurable Android notifications
  for completed and failed turns, approvals, clarifications, plugin events,
  credit changes, and other background activity, then return safely to the
  owning chat.
- **Inline delivered files** — valid `MEDIA:` references become authenticated,
  tappable file cards without turning streamed fragments or code examples into
  downloads.
- **Drafts survive navigation and restarts** — unsent composer text is kept per
  saved connection and chat, while live session chips refresh only when their
  pane is visible.

## What's new in v2.1.14

- **Navigation labels stay readable** — bottom-bar labels now fit on one line
  on narrow phones at every supported text size and across every shipped
  locale, with concise Russian bar labels that preserve the full pane titles.

## What's new in v2.1.13

- **Select exactly the text you need** — long-press any chat message to open a
  selectable-text dialog, then copy part or all of the message. The dialog is
  readable in light and dark themes and localised in all nine shipped languages.

## What's new in v2.1.12

- **Per-app language selection** — Android 13 and newer now list all nine
  shipped Hermes locales in the system's app-language settings.
- **Accurate idle sessions** — unended chats no longer remain permanently
  active when the Gateway omits a liveness flag; Projects placeholders are
  ignored and recent activity gets a bounded five-minute window.

## What's new in v2.1.11

- **Eight new languages** — the app is now localised in Japanese, Simplified
  Chinese, Korean, Spanish, French, German, Brazilian Portuguese, and Russian.
- **Reliable locale behaviour** — unsupported locales fall back to English,
  Russian counts use the correct plural forms, and Chinese and Portuguese
  region variants do not receive an incompatible catalogue.

## What's new in v2.1.10

- **Existing chats stay on target** — sending from a server-listed chat now
  continues that exact session instead of creating a new sibling session.
- **Single creation path for new chats** — local drafts use recovery v2 without
  racing a second legacy session creation, while explicit fallback remains safe.

## What's new in v2.1.9

- **Interactive Gateway requests on Android** — clarification, approval, sudo,
  and secret prompts now reach the phone during a running turn and recover
  safely across reconnects.
- **Fast, safe large-chat restore** — large sessions load a bounded recent
  transcript without blocking the composer, then reconcile authoritative
  history without losing newer turns.
- **Accurate session status** — Android now uses the Gateway's explicit active
  state instead of treating every unended session as still running.

## What's new in v2.1.8

v2.1.8 fixes two connection-lifecycle problems diagnosed and resolved by
[@igitur](https://github.com/igitur) in PRs #111 and #113.

- **Custom HTTPS ports work as entered** — an explicit Port field value is
  honoured even when it is `8642`; leaving the field blank still infers `443`
  for HTTPS and `8642` for HTTP.
- **Turns survive leaving the chat** — navigating away during a running turn no
  longer closes its SSE connection and interrupts the work server-side. The
  detached client is released after completion, failure, cancellation, or its
  safety timeout.

## What's new in v2.1.7

v2.1.7 brings the Android daily-driver workspace into line with stock Hermes
gateways through the extensive compatibility work contributed by
[@Thaeland](https://github.com/Thaeland) in PR #106.

- **Reliable detached replies** — interrupted socket connections now resume the
  stored session, keep retrying across long-running turns and app backgrounding,
  and use durable message IDs so replies are recovered even when the server's
  capped history window rolls over.
- **Stock Projects support** — new Projects receive safely provisioned folders,
  chat moves use the stock `session.workspace.move` contract, and project labels,
  archived chats, migration, search, and compatibility states follow the real
  gateway wire shapes.
- **Correct session pagination** — pinned-session backfills can no longer skip,
  duplicate, or prematurely end later pages. Mutable OFFSET scans no longer
  delete local assignments they cannot prove are stale.
- **Safer transport and offline state** — stale runtime bindings reattach,
  socket creation and authentication are single-flight, network requests are
  bounded, and concurrent Project mutations cannot persist optimistic or stale
  cache snapshots.
- **Additional resilience** — archived reads are profile-scoped and complete,
  machine sessions stay out of human chat lists, deliberate reconnects are
  explained, and Android can discover installed speech-recognition services.

## What's new in v2.1.6

- **Private gateway certificates** — Android now trusts certificate authorities
  that the device user explicitly installed, so private Caddy and Tailscale
  gateway endpoints can connect without weakening normal certificate checks
  (#108).

## What's new in v2.1.0

v2.1.0 merges the community daily-driver workspace edition from
[@CarlosReyesPena](https://github.com/CarlosReyesPena) (PR #88): a new
Workspace home with Projects, Chats and Activity panes, server-backed session
search, config backup and restore, and quick-chat intents — plus a large
accompanying test suite (900+ tests).

- **Workspace shell** — a new Home with attention-ranked "needs you" digest,
  global New (project or quick) chat button, Activity operational timeline of
  gateway turns, and a More pane that routes Cron, Skills, Memory, Settings
  and the Hermes dashboard.
- **Projects pane** — server-owned Hermes projects via the gateway
  `projects.*` RPC family: project tree overview, per-project chats,
  migration preview and write path for local Spaces, chat moves between
  projects, per-project search, and safe deletion. Legacy gateways degrade
  gracefully to a labelled local-only compatibility mode.
- **Chats browser** — All / Recent / Unassigned / Archived filters, date
  grouping, running/done status, pinned and archived session flags, and a
  session→project label fallback for older APIs.
- **Session search** — three selectable modes: on-device (default), full-text
  via the dashboard FTS5 endpoint with matching-excerpt results, and
  AI-assisted query rewriting through Hermes (requires the corresponding
  server support). Mode is remembered per connection; provider API keys never
  leave the server.
- **Configuration backup & restore** — export all connections and app
  preferences to a single encrypted file (PBKDF2 + AES-256-GCM), import in
  merge or replace mode, with restore reachable from the empty-connection
  state before any server is configured.
- **Quick chat lifecycle** — share-target and app-shortcut entry points,
  share/review sheets for text and files, and a 72-hour quick-chat archive
  policy that never archives blocked or running work.
- **Resilience** — gateway capability discovery (never assume the newest
  server), fresh TCP per request with a 20 s timeout to fix stale keep-alive
  hangs, and runtime Android 13+ notification permission request.
- **Chat UI** — sticky context header (project, model, reasoning effort,
  connection state), You/Hermes role labels, long-press action sheet, real
  fenced code blocks with copy and wrap/scroll toggle, and full tool output
  on expanded activity cards.

## What's new in v2.0.1

- **Background turn notifications** — Android notifications fire when a Desktop
  Gateway turn completes while the app is backgrounded, mirroring Hermes Desktop
  tray notification behaviour. Notifications are automatically cleared when you
  return to the app.
- **Scroll bug resolved** — the inherited mid-history scroll-jump on session
  reopen (from upstream PR #71) has been fully resolved. The
  `ChatScrollCoordinator` only aligns to the end on initial load, never inside
  the streaming completion handler.

## What's new in v2.0.0

v2.0.0 merges the community Remote Gateway edition from
[@CristianGCiocoi](https://github.com/CristianGCiocoi).

- **Unified Desktop Gateway JSON-RPC transport** — text, images, and files share
  one WebSocket session instead of split REST+WebSocket paths.
- **Per-chat model and thinking-effort selection** without changing the profile
  default.
- **Multi-attachment uploads** — up to 10 files per message, 16 MiB each.
- **Copy/Select, Read Aloud, Edit+Resend, Regenerate, Stop, Export, Search,
  Rename, Branch, Delete** for conversations.
- **Native Desktop Gateway event handling** — approvals, sudo, secrets,
  clarifications, reasoning, tool activity, notifications, background results,
  reviews, and subagents.
- **Voice dictation** — stage voice input before explicit send.
- **Durable turn recovery** — completed gateway responses survive Android
  process-kill lifecycle events.
- **Persistent accessible text size** setting.
- **ATLAS document intake metadata** for mobile uploads.
- **Secure Android credential storage** with platform key material.
- **113+ Flutter tests** plus a synthetic gateway contract suite under
  `tools/fake_gateway/`.

## What's new in v1.0.8

- **Reverse-proxy path prefixes** — configure separate path prefixes for the Gateway API and dashboard, e.g. `/profile/peter` before `/api` and `/v1`, and `/dashboard` before dashboard `/api` routes.
- **Proxied dashboard mode** — enable **Dashboard behind proxy** when nginx/Caddy/your host injects dashboard authentication. In this mode the app sends clean dashboard requests without trying to scrape a dashboard session token or perform password login.
- **Prefix-aware validation and chat** — API-key validation, session browsing, existing chat history, streaming chat completions, and dashboard drawer screens all use the configured prefixes.

## What's new in v1.0.7

- **Password-protected dashboards** — the Memory/Cron/Skills/Settings tabs now work against a dashboard secured with basic-auth, not just an open (`--insecure`) one. The app logs in via the dashboard's `/auth/password-login` flow and reuses the session cookie (the same mechanism the desktop client uses).
- **Configurable dashboard port** — set a custom dashboard port per connection when it isn't the default `9119`.
- **Dashboard details in the connection flow** — set the dashboard port/username/password while adding a connection (expand **Custom dashboard details**) or later via **⋮ → Dashboard Login**, with validation before saving.

## What's new in v1.0.6

- **Voice chat support** — tap the microphone in chat to dictate a message to Hermes, and Hermes can speak the response back.
- Spoken replies can be toggled from the chat input bar.
- Android/iOS microphone and speech-recognition permissions are included.

## Features

> The `8642`-specific bullets below describe the legacy API-key path. The
> recommended gateway **Webapp listener** (default `9120`, configurable `9119`)
> provides chat, sessions, approvals, and attachments over `/api/ws`; it also
> powers the dashboard-backed screens.

- **Hermes chat on Android** — browse sessions, create new chats, and send prompts to your Hermes Agent.
- **Streaming responses** — on the legacy `8642` path, chat uses the Hermes Gateway OpenAI-compatible streaming endpoint `POST /v1/chat/completions`; the Webapp listener streams over `/api/ws`. Tokens appear in real-time with smooth auto-scroll.
- **Messaging-style UI** — dark/light/system themes, gold Hermes accent color (`#D4AF37`), markdown rendering, relative timestamps, and responsive phone/tablet layouts.
- **Gold/black Hermes branding** — distinctive gold accent on black background, custom app icon with mipmap densities, agent messages use grey bubbles.
- **Gateway API integration** — on the legacy `8642` path, sessions and chat run through the Hermes Gateway API Server, with HTTP and HTTPS endpoints supported. Reverse-proxy deployments can set a gateway path prefix that is applied before `/api` and `/v1` routes.
- **Dashboard integrations** — Memory, Cron Jobs, Skills, and Settings screens use the Hermes dashboard API exposed by the Webapp listener (default port `9120`, configurable per connection; legacy dashboard `9119`) on the same host. Works with password-protected dashboards and proxied dashboards where auth is injected upstream.
- **Model settings** — view and change the configured Hermes model where the dashboard exposes model settings.
- **Cron management** — list, trigger, pause/resume, create, edit, and delete scheduled Hermes cron jobs.
- **Skills browser** — view available Hermes skills with descriptions and trigger conditions.
- **Memory viewer** — inspect conversation memory across sessions.
- **Verbose mode toggle** — show raw message metadata (role, tool calls, timestamps) in chat.
- **Three-way theme toggle** — Dark / Light / System default.
- **Keyboard handling** — auto-scroll on keyboard open, send action on Enter, FAB to scroll to bottom.
- **Voice chat** — microphone dictation sends recognised speech to Hermes, with optional text-to-speech replies.

## Screenshots

> These screenshots come from upstream and predate the fork's V3 shell. The
> current app uses the five-destination V3 layout (Chats, Crons, Projects,
> Activity, More) with ten palettes.

<table>
  <tr>
    <td align="center"><img src="docs/screenshots/01-session-list.jpg" width="220" alt="Session list"><br><sub>Session list</sub></td>
    <td align="center"><img src="docs/screenshots/02-navigation-drawer.jpg" width="220" alt="Navigation drawer"><br><sub>Navigation drawer</sub></td>
    <td align="center"><img src="docs/screenshots/03-cron-jobs.jpg" width="220" alt="Cron jobs"><br><sub>Cron jobs</sub></td>
  </tr>
  <tr>
    <td align="center"><img src="docs/screenshots/04-add-cron-job.jpg" width="220" alt="Add cron job"><br><sub>Add cron job</sub></td>
    <td align="center"><img src="docs/screenshots/05-memory.jpg" width="220" alt="Memory"><br><sub>Memory</sub></td>
    <td align="center"><img src="docs/screenshots/06-settings.jpg" width="220" alt="Settings"><br><sub>Settings</sub></td>
  </tr>
  <tr>
    <td align="center"><img src="docs/screenshots/07-skills.jpg" width="220" alt="Skills"><br><sub>Skills</sub></td>
  </tr>
</table>

## Quick start

### Connection modes

| Mode | Port | Auth | Notes |
| --- | --- | --- | --- |
| **Hermes Webapp listener (recommended)** | `9120` (configurable `9119`) | Dashboard sign-in when required | Full app, including `session_authority`: sessions, streaming, approvals, clarify, attachments. New connections do not need an API key. |
| **Legacy dashboard** | `9119` when running standalone `hermes dashboard` | Dashboard auth, if configured | Compatibility transport only; `session_authority` is absent. |
| **Legacy API Server (deprecated)** | `8642` | `API_SERVER_KEY` | Compatibility only; one image per message, no multi-select. Do not create new deployments. |

The walkthrough below uses the legacy `8642` API-key path for compatibility.
For the recommended Webapp listener, start the gateway with
`webapp.enabled=true` and connect to its host/port (default `9120`); leave
**API Key** blank.

### Prerequisites

- Android device or emulator (Android 7.0+, API 24).
- Hermes Agent installed on the host machine.
- A reachable transport: the gateway **Webapp listener** (recommended;
  default `9120`, configurable `9119`), or the deprecated Gateway API Server
  on `8642` with `API_SERVER_KEY` for legacy connections.
- Dashboard access for the Webapp listener; it also powers
  Memory/Cron/Skills/Settings.

Hermes Agent docs: <https://hermes-agent.nousresearch.com/docs>

### Install the APK

Download the latest APK from the maintainer; fork builds are local release
packages under `release-apks/`, not GitHub Releases.

For most Android phones, install the ARM64 APK:

```bash
adb install release-apks/hermes-android-3.3.11-3020-arm64-v8a.apk
```

If sideloading directly on Android, enable **Install unknown apps** for your browser or file manager, then open the downloaded APK.

### 1. (Legacy API-key mode) Start the Gateway API Server

The Android chat/session features connect to the Hermes Gateway API Server. It must bind to an address your phone can reach, not only `127.0.0.1`.

Use your normal Hermes gateway/API-server startup command and confirm:

- host/IP is reachable from Android
- port is usually `8642`
- `API_SERVER_KEY` is available in `~/.hermes/.env`

### 2. Start the Webapp listener (recommended transport)

The gateway Webapp listener is the current Desktop Gateway transport. It uses
the gateway's Webapp port (default `9120`; it may be configured to `9119`) and
also hosts the dashboard screens (Memory, Cron Jobs, Skills, Settings). The
standalone `hermes dashboard` command remains only for legacy compatibility.

```bash
hermes config set webapp.enabled true
hermes gateway restart
hermes webapp --status
```

`hermes webapp` prints the URL and port. If you must bind a non-loopback host,
configure `webapp.host` according to the Hermes Webapp documentation; do not
use the deprecated `hermes dashboard --insecure` path for a new deployment.

> The app identifies the wire profile from `gateway.ready`'s
> `session_authority` flag, not from the port. A Webapp listener can occupy
> either `9120` or `9119`; a standalone dashboard has no `session_authority`.

Password-protected Webapp (recommended on shared networks) — configure the
gateway's dashboard auth, then enter the username/password in the app's
**Dashboard / Proxy Settings** dialog (see [Dashboard access](#4-optional-configure-dashboard-access)).

### 3. Connect the app (legacy API-key walkthrough)

1. Put the Android device and Hermes host on the same Wi-Fi/LAN (or connect via Tailscale — see below).
2. Find the Hermes host IP:

   ```bash
   # macOS
   ipconfig getifaddr en0

   # Linux
   hostname -I | awk '{print $1}'
   ```

3. Open the Hermes Android app.
4. Tap **+** to add a connection.
5. Enter:
   - **Label:** any name, e.g. `Home`
   - **Host:** the host IP, e.g. `192.168.1.50`
   - **Port:** `8642`
   - **API Key:** `API_SERVER_KEY` from the Hermes machine
   - **Recommended alternative:** for the gateway Webapp listener, use its port
     (default `9120`, possibly `9119`) and leave **API Key** blank.
6. If your deployment is behind a reverse proxy path, expand **Custom proxy and dashboard details** and set the gateway/dashboard prefixes there. Do not put URL paths in the Host field; the Host field is just the scheme, hostname, and optional port.
7. Tap the saved connection to browse sessions.
8. Tap a session to start chatting, or create a new one.

### 4. Optional: configure dashboard access

The dashboard-backed screens (Memory, Cron Jobs, Skills, Settings) use the
Webapp listener’s dashboard API; it may be password-protected. Configure it per connection — either while adding the
connection (expand **Custom proxy and dashboard details** in the Add Connection dialog) or
afterwards:

1. On the connections list, tap the **⋮** menu on a connection → **Dashboard / Proxy Settings**.
2. Fill in:
   - **Gateway path prefix** — optional reverse-proxy path before gateway `/api`
     and `/v1` routes, e.g. `/profile/peter`.
   - **Dashboard path prefix** — optional reverse-proxy path before dashboard
     `/api` routes, e.g. `/dashboard`.
   - **Dashboard behind proxy** — enable this when the proxy injects dashboard
     authentication and the app should not fetch a dashboard SPA token or log in
     with username/password.
   - **Dashboard Port** — leave blank to use the Webapp listener's port (default
     `9120`; it can be `9119`), or set an explicit port if your deployment differs.
   - **Username / Password** — only for a password-protected dashboard. Leave
     both blank for an open (`--insecure`) dashboard.
   - **Hermes profile** — only when the dashboard is a *machine-level* one
     (`hermes dashboard` / `hermes serve` without `--isolated`) that hosts
     several profiles. Hermes scopes each JSON-RPC call on that socket by a
     `profile` field in the request, and falls back to its own default
     profile when it is missing, so without this field chats can quietly land
     in the wrong profile. Use the profile name exactly as in `hermes profile
     list`, e.g. `sol`. Leave blank for an isolated per-profile dashboard.
3. Tap **Save**. The app validates the settings against the dashboard before
   storing them.

When credentials are set, the app posts
`{"provider":"basic","username":...,"password":...}` to
`/auth/password-login`. Webapp may return two gateway-bound cookies,
`hermes_session_at_<gateway>` and `hermes_webapp_signin_<gateway>`; the app
keeps and re-sends both. Missing the sign-in binding produces `401 signed_out`;
repeated failed logins can trigger the server's rate limit.

## Connect remotely with Tailscale

Tailscale gives your phone and Hermes machine a private encrypted network, so you do **not** need to expose Hermes directly to the public internet.

Tailscale website: <https://tailscale.com/>

### Install Tailscale on Android

1. Install Tailscale for Android: <https://tailscale.com/download/android>
2. Sign in with the same Tailscale account/tailnet used by your Hermes machine.
3. Leave Tailscale connected while using the Hermes app.

### Install Tailscale on the Hermes machine

Install Tailscale for your OS: <https://tailscale.com/download>

Examples:

```bash
# macOS with Homebrew
brew install --cask tailscale

# Debian/Ubuntu
curl -fsSL https://tailscale.com/install.sh | sh
sudo tailscale up
```

After the Hermes machine is connected, get its Tailscale address:

```bash
tailscale ip -4
```

You can also enable MagicDNS and use the machine name instead of the `100.x.y.z` IP:

- MagicDNS docs: <https://tailscale.com/kb/1081/magicdns>

### Connect the app over Tailscale

In the Android app connection dialog:

- **Host:** the Hermes machine Tailscale IP, e.g. `100.64.12.34`, or its MagicDNS name
- **Port:** `8642`
- **API Key:** `API_SERVER_KEY`

For the recommended Webapp listener, use the same Tailscale host with its port
(default `9120`, possibly `9119`) and leave **API Key** blank.

If using Memory/Cron/Skills/Settings remotely, keep the Webapp listener
reachable on the same Tailscale host; its port is the connection port, not a
separate `9119` requirement.

## Connect over HTTPS

> The examples below describe the legacy `8642` API-key path. The Webapp
> listener uses the same HTTPS host with its gateway/Webapp port.

For hosted/reverse-proxy deployments (e.g., Hugging Face Spaces, VPS with nginx/Caddy), enter the full HTTPS URL in the **Host** field:

```text
https://your-hermes-host.example.com
```

If no port is included, the app uses port `443`. If your HTTPS service uses a custom port, either include it in the URL (`https://host.example.com:8443`) or set the Port field to that value before connecting.

Leave the **Port** field blank and the app infers the scheme default — `443` for HTTPS, `8642` for HTTP. A value typed into **Port** is always used as-is, including `8642` over HTTPS (for example a `tailscale serve` endpoint that terminates TLS on the API-server port). A port inside the Host URL (`https://host.example.com:8443`) takes precedence over the Port field.

For HTTPS connections, dashboard screens use the same external HTTPS port. On
the legacy path, local HTTP/LAN chat uses port `8642` and dashboard screens use
the legacy dashboard port; the Webapp listener uses one connection for both.

### Reverse-proxy paths

If your proxy exposes Hermes under URL paths, keep the **Host** field to the origin only and put paths in **Custom proxy and dashboard details**:

```text
Host: https://your-hermes-host.example.com
Port: 443
Gateway path prefix: /profile/peter
Dashboard path prefix: /dashboard
Dashboard behind proxy: on, if the proxy injects dashboard auth
```

With that setup, the app calls gateway routes such as
`https://your-hermes-host.example.com/profile/peter/v1/chat/completions` and
dashboard routes such as
`https://your-hermes-host.example.com/dashboard/api/model/info`.

### Security notes

- Prefer Tailscale/VPN for remote use.
- Do not port-forward the Gateway API Server or dashboard directly to the public internet.
- Rotate `API_SERVER_KEY` if it is shared or exposed.
- Local/Tailscale examples use HTTP, so the private network boundary matters. Use HTTPS for public or hosted endpoints.

## Architecture

```text
Android app (Flutter)
├─ Hermes gateway Webapp listener (primary; default 9120, configurable 9119)
│  ├─ /api/ws  (JSON-RPC; gateway.ready.session_authority=true)
│  └─ /api/*   (sessions, messages, projects, cron, model, memory)
├─ Legacy standalone dashboard (compatibility; 9119 when present)
│  └─ /api/ws  (legacy payloads; no session_authority)
└─ Hermes Gateway API Server, 8642 (deprecated compatibility only)
   ├─ GET /api/sessions
   ├─ GET /api/sessions/{id}/messages
   └─ POST /v1/chat/completions  (SSE streaming)
```

The Webapp listener is this fork's primary transport; standalone dashboard and
the `8642` API server are compatibility paths. HTTPS reverse proxies can front
either listener.

## Using the app

### Chat screen

- **Send messages** — Type in the input field and tap the send button or press Enter.
- **Streaming responses** — The agent's response appears token-by-token in real-time. The chat auto-scrolls to the bottom as new tokens arrive.
- **Tool progress** — When the agent uses tools, inline progress messages show the tool name, status, and progress.
- **Verbose mode** — Toggle in the app settings to show raw message metadata (role, tool call IDs, timestamps).
- **Markdown rendering** — Assistant messages render markdown (code blocks, tables, lists, links).
- **Relative timestamps** — Messages show "2m ago", "3h ago", etc.

### Voice chat

The chat input bar has two voice controls:

| Button | Icon | What it does |
|--------|------|-------------|
| **Mic** | 🎤 / 🎤🔴 | Tap to start voice dictation. Speak your message — it appears in the input field and sends automatically when you pause. Tap again (or the red stop icon) to cancel. |
| **Voice reply toggle** | 🔊 / 🔇 | Toggles whether Hermes reads its response aloud after a voice-input message. On = 🔊 (volume up), Off = 🔇 (volume off). |

**How voice replies work:**

1. Tap the mic, speak your question, and wait for the recognition to finish (the text appears and auto-sends).
2. Hermes streams its response as text in the chat as usual.
3. After the full response arrives, if the voice reply toggle is on (🔊), the app reads the response aloud using text-to-speech.

Voice replies **only** trigger when you send a message via the mic button. Typed messages produce text responses only.

#### Setting up text-to-speech (Android)

Spoken replies require Google Text-to-Speech to be installed and configured on your device. The app uses the device's built-in TTS engine — it does not bundle its own voices.

**Step-by-step:**

1. **Install Google Text-to-Speech** — If not already on your device, install from the Play Store: [Google Text-to-Speech](https://play.google.com/store/apps/details?id=com.google.android.tts)
2. **Set as default engine** — Settings → Accessibility → Text-to-speech output → Preferred engine → **Google Text-to-Speech**
3. **Download voice data** — In the same TTS settings screen, tap the gear icon ⚙️ next to Google Text-to-Speech → Install voice data → select **English (Australia)** or your preferred English voice → download
4. **Check media volume** — TTS uses the **media** audio stream, not the ringer. Turn up media volume and make sure your phone isn't in silent/vibrate-only mode.
5. **Test TTS** — In the TTS settings screen, tap "Play" to hear a test phrase. If you hear it, the app should work.

**Troubleshooting voice:**

- **Mic button does nothing** — Speech recognition may be unavailable on your device. Ensure Google app is installed and has microphone permission.
- **Voice reply toggle is on (🔊) but Hermes doesn't speak** — Google TTS is likely not installed or has no voice data downloaded. Follow the TTS setup steps above.
- **Hermes speaks quietly or too fast** — Adjust speech rate and volume in Settings → Accessibility → Text-to-speech output.
- **Recognition is inaccurate** — Speak clearly, reduce background noise, and check that the device's system language includes English.

### Chats

- Browse sessions in the V3 **Chats** destination.
- Tap a session to open its chat.
- Use a chat's **⋮** menu to pin/unpin it on this device, rename it, or archive it.
  Pinned chats appear first; pins are stored in the Android app, not synced to
  the Hermes server.
- Pull to refresh; use **新** to create a Quick Chat or project chat.

### More

The V3 **More** destination contains Memory, Cron Jobs, Skills, Settings, User
todo (when enabled), and other dashboard-powered screens. V3 has no navigation
drawer or classic session list.

### Theme

- Three-way toggle: **Dark** / **Light** / **System default**.
- Gold Hermes accent (`#D4AF37`) on dark mode; adapted for light mode.

### Cron job management

The Cron Jobs screen supports full CRUD:

- **List** — See all jobs with status (enabled/disabled), next run, and schedule.
- **Create** — Tap **+** to add a new job with schedule (cron expression or interval), prompt, and optional skills.
- **Edit** — Tap a job to modify its schedule, prompt, skills, or status.
- **Trigger** — Manually run a job immediately.
- **Pause/Resume** — Toggle job enabled state.
- **Delete** — Remove a job (with confirmation).

## Development

```bash
cd hermes-android
flutter pub get
env -u HTTP_PROXY -u HTTPS_PROXY -u http_proxy -u https_proxy   NO_PROXY=127.0.0.1,localhost,::1   flutter analyze --no-pub --fatal-infos
env -u HTTP_PROXY -u HTTPS_PROXY -u http_proxy -u https_proxy   NO_PROXY=127.0.0.1,localhost,::1   flutter test --no-pub
flutter test --no-pub test/<file>_test.dart  # focused test
flutter devices          # pick a device id
flutter run -d <device-id>
```

On hosts with an HTTP proxy, clear `HTTP_PROXY` / `HTTPS_PROXY` for
`flutter test` so the loopback WebSocket fixtures are not intercepted.
The analyze command intentionally uses `--no-pub --fatal-infos` to match CI.

## Build release APKs

```bash
flutter clean
flutter pub get
flutter build apk --release --split-per-abi
mkdir -p release-apks
cp build/app/outputs/flutter-apk/app-*-release.apk release-apks/
```

`pubspec.yaml` declares the base Android `versionCode`. The F-Droid ABI-split
block in `android/app/build.gradle.kts` derives per-ABI codes as
`base * 10 + ABI code` (armeabi-v7a = 1, arm64-v8a = 2, x86_64 = 3), so the
codes stay ordered armeabi-v7a < arm64-v8a < x86_64 as fdroiddata requires.
For v3.3.11, base `3020` therefore produces codes `30201`/`30202`/`30203`.
CI reads the completed arm64 APK with `aapt` and fails if that relationship
drifts. Release-floor checks continue to apply to the base value and must not
be weakened to rely on the ABI code.

Output files:

```text
build/app/outputs/flutter-apk/app-arm64-v8a-release.apk
build/app/outputs/flutter-apk/app-armeabi-v7a-release.apk
build/app/outputs/flutter-apk/app-x86_64-release.apk
```

These Gradle outputs are unsigned. The fork's local test packages are signed
with the Android debug keystore; a production package must use the matching
private keystore so in-place upgrades keep working. For the local test-signing
flow:

```bash
apksigner sign --ks ~/.android/debug.keystore --ks-pass pass:android \
  --key-pass pass:android --ks-key-alias androiddebugkey \
  --out release-apks/hermes-android-3.3.11-3020-arm64-v8a.apk \
  build/app/outputs/flutter-apk/app-arm64-v8a-release.apk
apksigner verify --print-certs release-apks/hermes-android-3.3.11-3020-arm64-v8a.apk
```

## Release checklist

Every release PR must complete [`CODE_QUALITY_CHECKLIST.md`](CODE_QUALITY_CHECKLIST.md) before tagging or publishing APKs. The checklist covers analysis, architecture, UX, security, release, and manual smoke-test checks.

Minimum release flow:

1. Update `pubspec.yaml`, both workflow `REQUIRED_BASE_VERSION_CODE` values,
   `test/release_identity_test.dart`, `README.md`, and `CHANGELOG.md` together.
   Only bump on the `V3` release merge; `V3-dev` must not carry the bump.
2. Complete `CODE_QUALITY_CHECKLIST.md` and record any exceptions in the release PR.
3. From a clean `V3` release commit, build split release APKs.
4. Sign with the matching keystore; verify `aapt2 dump badging` and
   `apksigner verify --print-certs` before delivery.
5. Tag the release on `V3`; use a build-qualified tag when re-releasing the same versionName.
6. Copy the signed split APKs into `release-apks/` and deliver the ARM64 package.
7. Do not create a GitHub Release; this fork distributes local release packages only.

## Troubleshooting

### I can see sessions but dashboard screens fail

The recommended path is the gateway Webapp listener (default `9120`, possibly
`9119`); it serves `/api/ws` and the dashboard screens. The deprecated `8642`
API server only covers legacy chat/session calls. Confirm the Webapp listener
is enabled (`webapp.enabled=true`), bound to a reachable host, and that its
port is reachable over Wi-Fi or Tailscale; a port alone does not identify the
wire profile.

### Chat fails with an auth error

Check that the Android connection's API key matches `API_SERVER_KEY` from the Hermes machine (`~/.hermes/.env`).

### The app cannot find the host

- Verify phone and host are on the same Wi-Fi or same Tailscale tailnet.
- Try the raw IP before a hostname.
- Check local firewall rules for ports `8642` and `9119`.
- On Android, ensure the app has network permission (granted by default).

### Streaming stops or messages don't appear

- The SSE connection may have timed out. Pull to refresh the session list and re-enter the chat.
- Check that the Gateway API Server is running and responsive: `curl http://<host>:8642/api/sessions`.
- If using a reverse proxy, ensure it supports long-lived SSE connections (no aggressive timeouts).

### Dashboard screens show empty or error

- Verify the Webapp listener is enabled (`webapp.enabled=true`) and bound to a reachable host. The deprecated standalone dashboard is not the default target.
- If the dashboard is password-protected, set the username/password under **⋮ → Dashboard / Proxy Settings** (or **Custom proxy and dashboard details** when adding the connection). A 401 here means the credentials are wrong.
- If the dashboard sits behind a reverse-proxy path, set **Dashboard path prefix**. If the proxy injects dashboard auth, enable **Dashboard behind proxy** so the app sends clean requests.
- Check the Webapp port matches the connection (default `9120`, possibly `9119`, or the same external HTTPS port; override it in Dashboard / Proxy Settings if needed).
- The Webapp listener must be on the same host as the gateway for the app's dashboard screens to reach it.

### Voice dictation or spoken replies aren't working

- **Spoken replies not working** — Install Google Text-to-Speech, set it as the default engine, and download English voice data. See [Setting up text-to-speech](#setting-up-text-to-speech-android) above for step-by-step instructions.
- **Speech recognition not working** — Ensure the Google app is installed and has microphone permission (Settings → Apps → Hermes → Permissions → Microphone).
- **Voice reply toggle is off** — Check the speaker icon in the chat input bar: 🔊 = on, 🔇 = off. Tap it to enable spoken replies.
- **Media volume is zero** — TTS uses the media audio stream, not the ringer. Turn up media volume with the physical volume buttons while on the home screen.
- **Hermes speaks but audio is quiet or fast** — Adjust speech rate and volume in Settings → Accessibility → Text-to-speech output.

### Host field examples

The app accepts any of these forms and normalizes them when saving:

```text
192.168.1.50
192.168.1.50:8642
http://192.168.1.50:8642
100.64.12.34
hermes-machine.tailnet-name.ts.net
https://your-hermes-host.example.com
https://your-hermes-host.example.com:8443
```

For hosted paths such as `https://your-hermes-host.example.com/profile/peter`, enter `https://your-hermes-host.example.com` as the host and `/profile/peter` as the **Gateway path prefix**.

## Project structure

> This tree is an upstream-era overview. The current V3 shell lives under
> `lib/core/screens/` (Workspace, Chat, Projects, Crons, Settings).

```text
lib/
├── main.dart                          # App shell, saved connections, V3 destinations
├── core/
│   ├── models/
│   │   ├── attachment_draft.dart       # File-backed image/file composer model
│   │   ├── connection.dart             # SavedConnection model and host normalization
│   │   └── session.dart                # Session model
│   ├── screens/
│   │   ├── workspace_sessions_screen.dart # V3 Chats list, rename/archive menu
│   │   ├── chat_screen.dart           # Chat and live gateway streaming
│   │   ├── settings_screen.dart       # Model/theme/app settings
│   │   ├── memory_screen.dart         # Memory viewer
│   │   ├── skills_screen.dart         # Skills browser
│   │   └── cron_screen.dart           # Cron job manager
│   ├── services/
│   │   ├── attachment_draft_service.dart # Cache, sanitization, limits, upload order
│   │   ├── connection_manager.dart    # Saved connections, Gateway API, Dashboard API
│   │   └── ws_client.dart             # Desktop Gateway JSON-RPC client; wire-profile, resume/prompt/interrupt
│   └── utils/
│       └── responsive.dart            # Phone/tablet breakpoints
└── assets/
    └── icon/
        └── icon.png                   # App icon source
```

### Wire profiles (Webapp authority vs legacy dashboard)

The app selects the wire profile from the `gateway.ready` payload: a true
`params.payload.session_authority` selects the authority profile; a missing or
false value selects the legacy dashboard profile. The port is not the identity.

This repository does not ship an OpenAPI/Swagger spec: the gateway contract is
JSON-RPC over `/api/ws`, not a REST-only API. The table below records the wire
profile differences that matter to a third-party client.

| Concern | Authority (Webapp) | Legacy dashboard |
| --- | --- | --- |
| Unknown `session.resume` | `4001 not_found` | `4007` / session not found |
| `session.resume` image field | omit `inline_images` | `inline_images` accepted |
| New session | `session.create` with `request_id` | legacy create fields, including `idempotency_key` |
| Submit | `prompt.submit` with `submission_id` | legacy prompt payload |
| Stop | `session.interrupt` with the latest `execution_generation` | no generation fence |
| Rename | `session.mutate` with `operation: rename`, `expected_revision` | `session.title` |
| Live approval/clarify | `prompt_id` + `execution_generation`; four-field responder | server-request path |
| Project move | `session.mutate` with `operation: workspace`, `expected_revision`, `expected_generation` | `session.workspace.move` |

Webapp sign-in returns `hermes_session_at_<gateway>` and
`hermes_webapp_signin_<gateway>`; both cookies must be sent. The app retains the
legacy dashboard payloads for compatibility. Implementation-level details live
in `AGENTS.md` §5.3 and the project skill `hermes-android-client`.

## Credits

- **rusty4444 (Sam Russell)** — created Hermes Android: the upstream app,
  documentation, screenshots, and release infrastructure. This fork starts
  from upstream `v3.2.8` (`aec3041`).
- **The upstream contributors** — their work is described throughout this
  README and in the upstream repository's history.
- **simplaerai-sv** — kept the attachment composer, multiline captions, and
  Send button usable above the keyboard across narrow, landscape, and
  large-text layouts, with focused widget regressions in PR #139 (v2.1.18).
- **HorCyChangGenitek** — reported and documented the API-only model-picker
  failure that incorrectly required the Desktop Dashboard on port `9119`
  (#129). Fixed in v2.1.17.
- **maebahesioru** — corrected Gateway session liveness handling with focused
  regressions in PR #121 (v2.1.9), added complete Flutter localisation and
  on-device Japanese QA in PR #115 (v2.1.11), then added Android per-app locale
  support and the bounded idle-session fallback in PRs #125 and #123 (v2.1.12),
  selectable message text with dark-theme and localisation coverage in PR #127
  (v2.1.13), and accessible single-line navigation labels across every shipped
  locale in PR #126 (v2.1.14), followed by desktop-parity notifications in PR
  #128 and durable per-chat drafts with live status refresh in PR #131
  (v2.1.15).
- **igitur** — diagnosed and fixed explicit HTTPS port handling (PR #111) and
  preserved running Hermes turns when leaving a chat (PR #113), with focused
  regression coverage for both fixes. Released in v2.1.8.
- **Thaeland** — contributed the extensive stock-gateway compatibility and
  reliability work in PR #106: durable reconnect recovery, Projects and Chats
  wire-contract fixes, safe pagination and folder ownership, transport
  hardening, and the accompanying regression suite. Released in v2.1.7. They
  later added secure inline `MEDIA:` delivery cards and the complete gateway
  file-type contract in PR #137 (v2.1.15).
- **spsDrop** — reported that Android could not connect through a private
  Caddy/Tailscale gateway whose CA was installed in the device trust store
  (#108). Fixed in v2.1.6.
- **kon1z** — supplied the detailed tablet reproduction, measurements, and root-cause analysis for clipped long messages (#104). Fixed in v2.1.4.
- **AletheiaVox** — Hermes-profile plumbing on the Desktop Gateway socket (PR #98): optional profile field on connections, injected into every JSON-RPC payload so machine-level dashboards scope chats to the right profile. Merged in v2.1.3.
- **software-greg** — gateway-less chat model listing and application (PR #97). Merged in v2.1.3.
- **realchrisolin** — removed the hardcoded desktop gateway URL default and made optional connection fields clearable (PR #86). Merged in v2.1.3.
- **Thaeland** — diagnosed that Project chats were blocked on stock Hermes gateways (#100) and contributed the cwd-based fallback and stock `session.create` wire shape so Project chats open everywhere (PR #102). Merged in v2.1.2.
- **CarlosReyesPena** — community daily-driver workspace edition (PR #88): Workspace shell with Home/Projects/Chats/Activity/More, gateway projects integration, three-mode session search (on-device / FTS5 full-text / AI-assisted), encrypted config backup & restore, quick-chat lifecycle and share intents, capability discovery, and 900+ tests. Merged in v2.1.0.
- **CristianGCiocoi** — community Remote Gateway edition: unified JSON-RPC transport, per-chat model selection, multi-attachment uploads, durable turn recovery, voice dictation, gateway contract test suite, and the comprehensive CHANGELOG. Merged in v2.0.0.
- **AI-Guru** — detailed review, independent testing, and scroll-offset bug identification for the community edition.
- **grunjol** — technical review and transport-architecture feedback for the community edition; also contributed PR #68: reverse-proxy path prefix and proxied dashboard support.
- **louquillio** — contributed PR #74: session source filters in Settings.
- **sternbergm** — contributed PR #67: password-protected dashboards and configurable dashboard port.

## License

MIT. Upstream Hermes Android is Copyright (c) 2026 Sam Russell and
contributors; the upstream license text is preserved in [LICENSE](LICENSE).
This fork's changes are released under the same terms. See [NOTICE.md](NOTICE.md)
for the fork status and attribution.
