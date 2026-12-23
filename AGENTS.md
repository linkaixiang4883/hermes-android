# hermes-android 维护手册（AGENTS.md）

本仓库是 Hermes Android 客户端的 fork，维护中文体验增强与上游未覆盖的修复。当前发布线 **V3**（`3.3.11+3020`），开发分支 **V3-dev**；协议基线 **Hermes Webapp / gateway listener（兼容 legacy dashboard）**。本文件只记录当前可执行的规则、命令、不变量和坑；发布历史见 `CHANGELOG.md`，机制细节见项目技能。

## 1. 项目概览

- Flutter Android 客户端：通过一个 Desktop Gateway JSON-RPC 连接完成文本、图片、文件、审批、clarify、通知与会话恢复。
- 技术栈：Flutter 3.44 / Dart `^3.12`、Riverpod、go_router、`web_socket_channel`、`flutter_localizations`。
- 传输：**desktop 连接以 Hermes Webapp / gateway listener 为基线**（`gateway.ready.session_authority=true`，Webapp 可占用 `9119` 或默认 `9120`；同源 REST）；legacy `hermes dashboard` 仅作兼容分支。8642 `api_server` **已废弃**，只保留历史 API-key 兼容，不再新增功能或新连接。
- 当前版本：`3.3.11+3020`；arm64 有效 versionCode `30202`；包名 `com.hermesagent.hermes_android`（debug 后缀 `.dev`）。
- 0.23.2 兼容批次已落地：REST mutation fence、生命周期事件、Projects 缓存与列表刷新修复；当前门禁见 §9。
- 3.3.11 已发布（2026-12-21，build 3020，tag `v3.3.11`）：压缩链（lineage）会话实时事件路由修复（`_mobileSessionIdFor` 三层候选 + `_rememberBinding` touch）、外部跟随补历史/保留流式文本、prompt/审批按别名集合清场；设置页「通知」分区新增 Hermes Mobile 插件只读状态卡（`MobileConnectorClient` + `MobileConnectorStatusCard`，Phase A）。
- 3.3.10 已发布（2026-12-19，build 3019，tag `v3.3.10`）：群聊暂停/继续与 Desktop 对齐——修旧 bounded 横幅在继续/停止/新消息后复现的 fence bug（`_latestBoundedEvent` 镜像 server `paused_discussion`）、Continue 横幅改按 `driver.maxContinues>0` + capability 未明确拒绝判定、转写 settled activity 隐藏 / bounded 本地化 / `members_changed` 本地化、横幅加 Stop、Continue↔Send↔Stop 互斥、窗口外源消息 fence 回退窗口起点−1、新消息 `thread_id` 默认 = `eventId`（对齐 desktop）。
- 3.3.9 已发布（2026-12-15，build 3018，tag `v3.3.9`）：托管群聊房间新增回末按钮（复用 `ChatEndAffordance`）、转写改 reverse `ListView.builder` 并修远距离 `jumpTo` 内存尖峰（5000 条 3.1s/600MB、20000 条被 LMK 杀 → 20000 条 build_max 4ms/堆 34.8MB）、开场按 `groups.state` 的 `latest_seq` 读最新 500 条窗口（`since_seq=max(0,latest-500)`，最多 6 页）。
- 3.3.8（2026-12-09，build 3017，tag `v3.3.8`）修复 MEDIA/文件下载被 20s RPC 总超时掐断：改为流式读取，响应头 60s、正文 2min 空闲超时。3.3.7（2026-12-09，build 3016，tag `v3.3.7`）包含 Hermes 1.0.0 authority 图片附件与 Stop `hold_queue` 修复。历史批次与发布内容见 `CHANGELOG.md`。
- Webapp/authority 迁移：政策已批准（2026-12-06），gateway Webapp 为基线、dashboard 不再考虑、8642 api_server 保持废弃；迁移计划见 `.hermes/plans/2026-12-06_232701-webapp-authority-migration-v2.md`，**已执行并随 3.3.4+3013 发布（2026-12-08，发布提交 `75caf0db`，tag `v3.3.4`）**。App 已按 `gateway.ready.session_authority` 分支，legacy 保留；authority 核心 QA 已过（登录、列表、打开会话、发送/流式回复、Stop、重命名、clarify、Projects 列表/详情）；live approval 未观察到（服务端审批策略未弹卡，单元测试覆盖）；Projects workspace move UI 入口、跨客户端取消、后台恢复仍未验证（见 §9）。
- `session.resume`/replay 对齐：计划 `.hermes/plans/2026-12-08_133133-session-resume-replay-alignment.md` 已随 3.3.5 发布：per-session epoch、`snapshot_required`、replay `open_requests`、resume-only rebind、`session.info` fence、one-shot greeting 等待、列表回前台 full reload。门禁 **1959**（3.3.8 发布基线；3.3.7 为 1957，3.3.6 为 1954，3.3.5 为 1949）；模拟器 QA 已过（列表/会话历史/前后台与断网重连）。竞态修复：replay round 换代、live gap 中止 flush、submitPrompt receipt 门、列表 head 尾页/本地 pin/loadMore 排队。
- 3.3.6 的后台完成卡片投影规则：`display_kind=process_complete` / `async_delegation_complete` 用 `display_metadata.display_text` 投影为 `SystemEventCard`，legacy `[IMPORTANT: … background process(es)]` / `background subagent delegations` 同步折叠；skill bundle 与普通 `[IMPORTANT: …]` 不误判。

## 2. 快速命令

```bash
flutter pub get
flutter gen-l10n

# 与 CI 逐字一致；本机必须先清代理变量
env -u HTTP_PROXY -u HTTPS_PROXY -u http_proxy -u https_proxy \
  NO_PROXY=127.0.0.1,localhost,::1 \
  flutter analyze --no-pub --fatal-infos
env -u HTTP_PROXY -u HTTPS_PROXY -u http_proxy -u https_proxy \
  NO_PROXY=127.0.0.1,localhost,::1 \
  flutter test --no-pub
# 单文件/按名称跑法（改动较小或定位失败时先用）
flutter test --no-pub test/<file>_test.dart
flutter test --no-pub --plain-name "<test name>"
dart format lib test

flutter build apk --debug
flutter build apk --release --split-per-abi
flutter run -d <device-id>
flutter run -d <device-id> --target=test_driver/app.dart --debug --no-pub
```

注意：

- `flutter test` 必须清 `HTTP_PROXY`/`HTTPS_PROXY`，否则 flutter_tester 的回环 WebSocket 会被代理拦截，表现为所有用例加载失败。
- 不要用 `| tail` 判断门禁退出码；命令本身返回非 0 就是失败。
- 普通 `lib/main.dart` 没有 Flutter Driver 扩展；driver 操作必须用 `test_driver/app.dart`。
- 构建产物：`build/app/outputs/flutter-apk/app-debug.apk`；3.3.6 分包实测 arm64 ≈26MB、armeabi-v7a ≈24MB、x86_64 ≈27MB（签名后）；胖包约 62MB 为历史数据，当前发布不产胖包。
- `flutter build apk` 结束后 Gradle daemon 默认保留约 3 小时（本机 `-Xmx8G`，RSS 可到数 GB）；本地 release 收尾执行 `gradle --stop`（Gradle 安装目录的 `bin/gradle.bat`），不要让它长期占内存。

## 3. 目录与架构

| 路径 | 作用 |
|---|---|
| `lib/main.dart` | 应用入口、连接初始化、共享 client/registry 下发 |
| `lib/core/screens/` | 页面：Workspace、Chat、Settings、Groups、Cron 等 |
| `lib/core/services/` | 传输与业务服务：`ws_client`、`desktop_gateway_client`、`dashboard_rest_client`、更新/通知/草稿/媒体等 |
| `lib/core/controllers/` | 聊天/语音/slash 等控制器 |
| `lib/core/models/` | 会话、审批、用量、项目等模型 |
| `lib/core/theme/` | `HermesPalette`、`HermesTokens` 等主题令牌 |
| `lib/core/utils/` | `chat_display_items`、`chat_history_paging`、`skill_scaffold` 等工具 |
| `lib/core/widgets/` | 壳层与聊天组件：`hermes_shell`、消息气泡、状态条、审批/提问卡等 |
| `lib/core/l10n/` + `lib/l10n/` | 访问器与 ARB/生成文件；改 ARB 后必须 `flutter gen-l10n` 并提交生成文件 |
| `test/` | 单元与 widget 测试；真实 socket 夹具也在其中 |
| `test_driver/` | Flutter Driver 入口；QA 自动化专用 |
| `integration_test/` | 端到端测试；`-d <device>` 跑法会卸载重装并清 App 数据 |
| `android/` | Kotlin 通道、`MainActivity`、manifest/权限、下载与安装器 |
| `CHANGELOG.md` | 发布与版本历史；不要把历史日志写回本文件 |

### 代码风格

- 遵循 `analysis_options.yaml` 的 `flutter_lints`；改动后 `flutter analyze --no-pub --fatal-infos` 必须为 0。
- Dart 代码用 `dart format` 格式化改动文件；仓库 CI 不设 format gate，但不要提交未格式化的大段改动。
- 文件用 snake_case，类用 UpperCamelCase，变量/方法用 lowerCamelCase；服务/模型按现有目录放置，不新建平行层。
- UI 层禁止硬编码英文（见 §8）；协议字段、日志、品牌名和上游遗留除外。
- 单元/widget 测试放 `test/`，命名 `*_test.dart`；driver 入口放 `test_driver/`，端到端用例放 `integration_test/`，不要混层。

## 4. 分支、版本与发布

> **通道锁定：本仓所有改动（含有关联 issue 的）一律走 `git-workflow` §3 本地开发流程，不开 PR、不建 worktree；唯一例外是站主当次明说开 PR（先停下按 §2 确认）。**（先读这行再碰 git）稳定分支 `V3`，本地开发分支 `V3-dev`（自由提交含 WIP、**永不推远端、没有 upstream tracking**）。技能里的项目示例与别的仓做法不要抄到本仓，尤其**不得删除/改名 `V3-dev`、不得把本地开发分支改成任务分支推远端**。本节与技能不一致时以本节为准。

- **名字对照（照抄命令前先对这一行）**：远端只有 `fork`（本仓；push 用显式 SSH 地址、见发版步骤，不改 remote URL）和 `upstream`（上游，**只 fetch、永不 push**）；**没有 `origin`**。稳定分支是 `V3`（不是 `master`），本地开发分支是 `V3-dev`（不是 `develop`）。命令里出现 `origin`/`master`/`develop` 先停下对照本行，不要直接执行。

| 分支 | 角色 | 规则 |
|---|---|---|
| `main` | 上游镜像 | 只允许快进：`git fetch upstream && git switch main && git merge --ff-only upstream/main`；禁止手改、禁止在 main 开发、禁止向 `upstream` 推任何东西 |
| `V2` | 2.x 稳定线（2.1.33） | 冻结；不加新功能，未经用户许可不得改写 |
| `V3` | fork 3.x 发布线（当前 3.3.11） | **平时不动**；只在发版时接受 `V3-dev` 的一条发布 squash；历史线性；**只有发布 commit 可改版本号** |
| `V3-dev` | 3.x 本地开发分支 | 日常提交（含 WIP）全部在这里；**永不推远端、没有 tracking、不得改名/删除**；相对 `V3` **不得改任何版本文件**（判据见版本规则） |

日常改动（不发版）：

1. `git switch V3-dev` → 改代码 → 改 ARB 时 `flutter gen-l10n` → `flutter analyze --no-pub --fatal-infos`（0）→ `flutter test --no-pub`（全绿）→ commit（可含 WIP，无需逐次请示）。
2. 汇报改了什么、门禁结果，然后**停在这里**：不合 `V3`、不推远端、不打 tag、不改版本文件。攒到发版或等用户另行指示。
3. 工作区只有一个：主工作区（本仓根目录，在 `V3-dev` 上干活）。`git worktree list` 里若有仓外 detached 探针 checkout，不要在那里开发/提交；不要新建 `.worktrees/`。

发版（只在口令「走git流程发版」后；`V3` 只在这里变动）：

1. 量差：`git log --oneline V3..V3-dev` + `git diff --shortstat V3 V3-dev`。squash 会带入全部未发布提交，CHANGELOG 必须覆盖它们。
2. `git switch V3` → `git merge --squash V3-dev` → **验树**：`git diff --cached --stat V3-dev` 应为空（此时 staged 树等于 `V3-dev` 树；`merge --squash` 可能打印 Fast-forward，但 HEAD 不动，须以 `git status` 看到 staged 为准）。有差异先查，不要提交。
3. 同一 commit 里改齐版本五处：`pubspec.yaml` 的 `version`、两个 workflow 的 `REQUIRED_BASE_VERSION_CODE`、`test/release_identity_test.dart`（versionName/base/`greaterThan`/arm64 code/两处 workflow 断言）、README、CHANGELOG 正式版本段（§1 当前版本与 §9 门禁计数同步）。base 只 `+1`。
4. 改完先跑 identity 测试（`flutter test --no-pub test/release_identity_test.dart`）→ `git commit -m "release: Hermes Android <version>+<code>"`（正文 `Upstream-Base: v3.2.8`、`Upstream-Commit: aec3041`）→ 跑 analyze + 全量 test 全绿 → 才打 tag：`git tag -a v<version> -m "Hermes Android <version>+<code>"`。
5. 分别推送并对账：`git push git@github.com:linkaixiang4883/hermes-android.git V3` 与同地址推 `v<version>`（`fork` remote 是 HTTPS、对本仓无写权限会 403；不改 remote URL，推送时显式用 SSH 地址）→ `git ls-remote git@github.com:linkaixiang4883/hermes-android.git refs/heads/V3 refs/tags/v<version> 'refs/tags/v<version>{}'`：远端 `V3` 与 peeled tag 都应等于 HEAD，远端不应有 `V3-dev`。禁止 `git push --tags`。
6. 从干净的 `V3`（`git status` 干净、`HEAD == tag`）构建发布包：执行 `flutter build apk --release --split-per-abi`，用 `C:/Users/<user>/.android/debug.keystore` 补签（当前 fork 测试包；正式发布须匹配已安装签名），`apksigner verify --print-certs` + `aapt2 dump badging` 核对 arm64 `base×10+2`，产物复制到 `release-apks/hermes-android-<version>-<base>-<abi>.apk`。发布 APK 只能从 `V3` 的发布提交构建；`V3-dev` 的构建只用于本地验证，不能分发。
7. `git switch V3-dev && git reset --hard V3` 回到同一基点。reset 前工作区必须干净；有未提交改动先处理（提交或 stash），不要让 reset 吞掉它。

版本规则（防爆炸）：

- **只有上一步的发布 commit 可以改版本号**。`V3-dev` 上的任何 commit 不得改 `pubspec.yaml` 的 `version`、两个 workflow 的 `REQUIRED_BASE_VERSION_CODE`、`test/release_identity_test.dart`，也不得改 README/CHANGELOG 的当前版本号。判据：`git diff V3 V3-dev -- pubspec.yaml .github/workflows/release.yml .github/workflows/pr-quality.yml test/release_identity_test.dart README.md CHANGELOG.md` 应为空。注意：reset 后 `V3-dev` 树里显示已发布版本号（如 `3.3.11+3020`）是正常状态（两分支同树），判据看相对 `V3` 的 diff，不要把数字回退。
- 每次 fork 发布只把 `+` 后的 base `+1`（当前 `3020`，arm64 = `30202`）；不发版就不动。`3.2.8` 是最后一个与上游对齐的 `versionName`，之后由 fork 自主决定，同样只在发布时改。逐功能 bump、反复 squash 时重复 bump、跟着上游 tag 改 `versionName` 都是版本号爆炸源，全部禁止。
- **发布只交付本地 `release-apks/` APK，不创建 GitHub Release**；`release.yml` 仅做构建/验证/artifact 上传。
- 从上游包切到 fork 时注意：上游 `v3.2.8` 是 base `3036` / arm64 `30362`，高于 fork 的 `3020`/`30202`，且签名不同；必须先卸载上游包再安装 fork APK。
- 版本 tag 只在**发布**合入 `V3` 后打（当前 `v3.3.11` = build 3020；历史 `v3.3.10` = build 3019，`v3.3.9` = build 3018，`v3.3.8` = build 3017，`v3.3.7` = build 3016，`v3.3.6` = build 3015，`v3.3.5` = build 3014，`v3.3.4` = build 3013，`v3.3.3` = build 3012，`v3.3.2` = build 3011，`v3.3.1` = build 3010，`v3.3.0` = build 3009，`v3.2.8` = build 3007，`v3.2.8-3008` = build 3008；同一 versionName 的后续 build 用 build-qualified tag）；开发期不打 tag。取上一版用 `git tag -l 'v3.*' --sort=-v:refname | head -1`（裸排序第一名是上游 v4/v5 tag，不是 fork 上一版）。`pre-*`/`archive/*` 是本地检查点，不推送。
- CI：`.github/workflows/pr-quality.yml` 跑 analyze/test + versionCode 门禁（`main` 只校验升级 floor，`V3`/`V3-dev` 校验 base）；`release.yml` 仅 `workflow_dispatch`，有 keystore 才产签名包，无 keystore 产 debug 验证包（tag ref 才拒绝）。两个 workflow 里的 pull_request/push 触发分支是继承的 CI 配置、不是本仓的贡献流程：本仓不提 PR、不推 `V3-dev`，不要据触发列表开 PR 或推分支。
- 上游策略：**v2.1.20+ 不整条 merge 上游**；`main` 只做对照镜像（只允许上面的快进），按特性移植。发布历史写入 `CHANGELOG.md`。
- 根 `.gitattributes` 统一 LF（`* text=auto eol=lf`；二进制单独 `binary`；`*.bat/*.cmd/*.ps1` 强制 CRLF）。改换行策略前先看 `git ls-files --eol`。

## 5. 协议与部署基线（0.23.x / Webapp）

### 5.1 部署

- **部署基线：Hermes gateway 的 Webapp listener**（`webapp.enabled=true`；默认 `9120`，可配置为 `9119`）。`hermes dashboard` 已被官方标为 deprecated，**不再作为目标或测试基线**；不要再用 `hermes dashboard` 启动新部署。
- Webapp 复用同一份 dashboard FastAPI app，所以 `/api/*` REST 大体仍在；但 `/api/ws` 由 session authority 接管，`gateway.ready.payload.session_authority=true`。
- **authority 已实现并作为默认分支**：App 按 `gateway.ready.payload.session_authority` 切换；legacy dashboard 仍兼容。不要把默认分支写回 legacy-only，也不要把 authority 差异标成 `N/A_INTENTIONAL`。authority 的硬差异：未知 session 的 `session.resume` 是 **4001 `not_found`**（不是 4007）；`session.resume` 不发 `inline_images`；`session.create` 用 `request_id` 而不是 `idempotency_key`；`prompt.submit` 必须带 `submission_id`；`session.interrupt` 必须带最新 `execution_generation`；改名走 `session.mutate(rename)`；live approval/clarify 用 `prompt_id`；`session.activate` 改用 `session.resume(omit_messages:true)`。
- 不要把历史测试用的 9118 或独立 `serve` 当基线；`serve` 是 headless web server，没有 SPA，也不设置 `session_authority`。
- **8642 `api_server` 仍是废弃状态**：只保留 legacy API-key 连接兼容，不新增功能、不把新连接建到 8642；desktop 连接 `allowLegacyFallback=false`。
- 连接心跳 15s ping / 45s 死链，退避 2–30s；进程被杀没有推送/FCM，后台恢复靠重连 + resume。

### 5.2 REST（Webapp / 同源 dashboard app）

- `/api/sessions` 返回 `{sessions,total,limit,offset,storage}`；必须带 `order=recent`、`limit<=100`、`profile`。`storage` 非空要抛 typed error，不能渲染空列表。
- Webapp 登录 cookie 不是裸 `hermes_session_at`：Webapp 命名 `hermes_session_at_<gateway>`，并额外要求 `hermes_webapp_signin_<gateway>` HMAC 绑定；只保存 access cookie 会先“登录成功”后 `401 signed_out`。登录后两个 cookie 必须一起放进后续 `Cookie` 头；不要在 cookie 解析错误时循环重登（约 10 次/60s 触发 429）。
- 详情是裸对象；`pinned`/`archived` 是 SQLite int `0/1`，`DashboardRestClient.getSession`/`Session.fromJson` 已归一 bool；读回和本地 pin 迁移不要直接拿原始 JSON 与 Dart bool 比较。
- messages 是 `{messages,pagination}`；`display_kind=hidden` 行不得在 REST 层丢弃（页长用于 offset 回填），由 `buildChatDisplayItems` 在气泡投影时丢弃；用 `display_content` 作显示正文。
- Chat 首绘只取最新 **100** 行（`chatHistoryPageSize`，`getMessages` 带 `include_compacted=true` 读 DISPLAY 视图）；若该页没有 user 或 prose 不足 8 条，按 `offset=已取原始行数` 回填更老页（最多 8 页 / 800 行）；按 message id 去重升序合并，回填页只前置，不插入 live 尾部。
- 顶部 **Load more** 逐页向前取更老历史：`offset=已加载 durable rows`，同样带 `include_compacted=true`，按 id 去重前置并保持滚动位置；不要假设 100 行就是会话开头。
- 用户消息的 `/skill` 或 skill-bundle scaffold 在 `chat_display_items` 里投影为 `/<label> <instruction>`（`lib/core/utils/skill_scaffold.dart`），气泡渲染闪电 chip + 指令；不要显示技能正文（desktop 同款 `skillInvocationText`）。
- PATCH body 带 `request_id` + `expected_revision` + `profile`；DELETE query 带三者 + `expected_generation`。旧网关没有 `mutation-snapshot` 时走无 fence 兼容。
- PATCH 200 是 `{ok,session_id,revision,execution_generation,operation,pinned|archived}`，没有 `session`/`id` 包装。
- `revision_conflict`/`stale_generation` 要重读 snapshot 后重试；owner 503 与 `session_busy` 要保留服务端原文。archive 时 `clearPin`；本地 pin 迁移成功后才删除旧记录。
- 更新检查只指向 **fork 仓库**（见 README/`app_update_service.dart`），不要指向上游，否则会引导安装 stock 版。
- **文件下载不得套用 20s RPC 总超时**：`DashboardClient.apiGetBytes` 用流式响应，等待响应头最多 60s、正文每 2min 无数据才超时；26MB APK 在慢速移动网络超过 20s 是正常的，旧的总超时会直接断流。

### 5.3 WebSocket 事件

- `approval.cancelled` 的 `request_ids` 是 approval 队列 uuid，不是 registry key 或 `srq-…`；匹配要覆盖三套 id，清 registry 后合成 `request.cancel` 关闭已弹审批框。
- `session.reclaimed` 只在重连宽限窗口可达；重绑必须 **resume-only**，不要 create。
- **replay epoch 双轨**：`gateway.ready.replay_epoch` 是进程 epoch；`session.resume` / live frame / `session.events.since` 的 `replay_epoch` 是 SessionEvents 的 session-local epoch。`WsClient` 用独立 `_sessionReplayEpochs` 学习，进程 epoch 变化只清未学到 session epoch 的 cursor，session epoch 变化只清单个 session；`snapshot_required` 清该 session 的 seq+turn 并报 hole。`session.replay_gap` 同样视为 hole。
- **replay 轮次与中止**：`_replayRoundKey(generation, session)` 统一 hold/overflow/hole/abort；`connect/close` 清理旧轮；live `session.replay_gap` 会 `_abortReplayRound` 移除 `_replaying` 屏障并 flush 已 park live 帧，迟到 answer 不再派发；gap 的一次性 marker 报完即清，同一 socket 第二次 gap 仍回调。
- **submitPrompt 终局门**：listener 必须等 `prompt.submit` receipt 后（`receiptSeen` + `acceptedGeneration`）才接受 `isComplete`，避免 replay 旧 `turn.end` 提前结束新提交。
- **replay 请求与 open_requests**：`session.events.since` 必须带该 session 的 `replay_epoch`；答案里的 `open_requests` 在 epoch/snapshot/truncated early return 之前投递，同一 `srq-` id 只注册一次。
- **one-shot greeting 等待**：每个 socket 首次 profile-sensitive resume 可等 `gateway.ready` 最多 2s；不要对每个 stored session 都等。
- `sessions.changed` / `projects.changed` / `groups.changed` 是 live-only（无 seq/replay）；消费点分别在 `WorkspaceSessionsScreen`、`ProjectsPane`、`GroupRoomScreen`。**不得据此删除轮询**。
- 严格参数：`session.create` 不带 `session_id`；`file.attach` 不带 `source_channel`/`source_profile`。改任何 `send('x', {...})` 前做参数级审计：允许字段 = 对应 contracts 类的字段及其基类，未知字段直接报错。
- 旧 `*.respond` 线只用于 ≤0.21.2 兼容；新服务端走 server→client 请求，客户端用同 id 响应帧、不能带 `method`。
- server→client 回包：approval→`{choice}`；clarify 单题→`{answer}`、批量→逐题 `clarify.lock`；sudo/secret/vault→`{value}`（空串=跳过）。审批默认 300s fail-closed，clarify 默认 3600s；`session.resume` 的 `open_requests[]` 要重投递卡片。
- 每个全新 `gateway.ready` 发一次 `client.capabilities {server_requests:true}`（裸帧、不带 `profile`）；否则服务端不发 approval/clarify。上游已实现，勿删。
- authority 的 live `approval.request`/`clarify.request` 是**事件**，键是 `prompt_id` + `execution_generation`，不是 server-request `request_id`；回答发 `approval.respond`/`clarify.respond` 四字段（`session_id`、`execution_generation`、`prompt_id`、`choice`/`answer`），不要回 JSON-RPC result 帧。`*.settled` 按 `prompt_id` 关卡。

### 5.4 会话列表与项目

- Chats/Home 首绘只取一页 100；滚动到底用 `loadMore` 追加；10s 静默 tick 只拉头部第一页。`_hasTailRows`（一旦有非空页就锁存，空页不清）、`_lastHeadIds` 与 `localPinIdForSession` 共同决定 head 合并：首屏/本地 pin 保留，已翻页 tail 保留；只有 head 短页（<100）时，旧 head 中消失的行才按归档/删除移除，head 满页时保留被挤出前 100 的行；全量 load 才重置分页 offset。
- `_loadMore` 撞上进行中的全量/head load 时置 `_loadMorePending`，由 `_load` finally 补发；用户下拉/重试走 `_load(queueIfBusy:true)`，周期 tick 仍不排队。
- `sessions.changed` 只走 `refreshSignal` → 400ms 去抖 → `_load(headOnly:true)`，不重算 `projectLabels`。
- 回前台/resume：`WorkspaceSessionsScreen` 在 `resumed` 且曾 paused/hidden 时触发 full reload，同时保留 10s head poll；在途 load 只置 `_fullReloadPending`，由 `_load` 的 finally 补跑。`WorkspaceScreen` 只在真实断线后的 connected bump `reloadSignal`，首连不 reload。
- `ProjectsRepository.invalidateProjects()` 清 `_sessionsCache` + `_overviewCache` 并递增 generation；项目内新建/移动后调用，在途读按 generation 丢弃旧写回。
- 项目内新建/移动、归档、项目详情返回必须走完整 load：`reloadSignal`；归档异步撞上 `_loadInFlight` 时置 `_fullReloadPending`，在 `finally` 补跑。
- 新建项目聊天用 `session.create {cwd: 项目目录}`（resume 分支不带 cwd）。移动分两路：legacy 用 `session.workspace.move {session_key, cwd}`；authority 用 `session.mutate {session_id, request_id, expected_revision, expected_generation, operation:'workspace', payload:{cwd}}`，无 runtime 绑定时先 `session.resume`。移动到 Unassigned 随上游拒绝。
- `/api/sessions` 的 pinned 行每页重复回填，`has_more` 按非 pin 行计算；列表外的本地 pin 要 `GET /api/sessions/{id}` + 按 title 的 rich 页（每 pin 2 请求），缓存 10 分钟。归档列表按 id 去重，archived copy 胜出。
- 系统提示词每会话只构建一次：move 后新项目文档要等下次压缩或运行时重建才加载，UI 用 `context.l10n.project_move_context_pending`（`project_detail_screen.dart`）说明。
- `projects.assign_session` 从未被官方实现，已从 App 全链路删除；不要带回来。

### 5.5 内置插件（user-todo）

- `user-todo` 是 dashboard 插件，不是 8642 API-server 功能；能力清单用 `GET /api/dashboard/plugins?profile=...`（公开、裸数组），数据走 `/api/plugins/user-todo/*`（dashboard 登录）。
- App 侧 `PluginCapabilityStore` 只做一次探测（缓存 5 分钟，不轮询）；`PluginPreferences` 按连接存本地开关；未启用/未装插件时只显示 unavailable，不请求插件 API。
- profile 选填：空值不拼 `profile`，由服务端用启动/当前 profile；非空才透传。不要改成必填，也不要空值强制 `default`。
- 共享 `GatewayClientRegistry` 的 `.dashboard`；不要每屏新建 `DashboardClient`（会重复密码登录）。插件页用 `UserTodoClient`，写操作 404/401 按 `DashboardHttpException` 降级。
- 插件 API 的 counts 是平铺、projects/action 有 envelope；解析在 `lib/core/models/user_todo.dart` + `services/user_todo_client.dart`。
- user-todo 页面已含新建/编辑/删除、搜索 `q`、项目过滤、offset 翻页；`UserTodoClient.create/update` 的 PATCH 不含 `project`（服务端 ItemPatch 无此字段），due_at 清空用 `clearDue`。
- user-todo 写路径细节：编辑只发送实际改动的 title/detail；due_at 用本地午夜 epoch 秒（避免服务器时区偏一天）；create 的 404 映射「插件未启用」；More 在 idle/loading 先刷新、不跳 Settings；Dashboard 登录失败抛 typed 401。

### 5.6 Hermes Mobile 插件（hermes-mobile-app-connector）

- 官方默认 dashboard 插件（v2.0.4，`requires_hermes >= 0.23.6`）：push 平台 + 12 个 lifecycle hooks（manifest `provides_hooks` 列 13 个名字）+ 16 个 `mobile_device` 工具；`tab.hidden: true`，不在 `/api/dashboard/plugins` 列表里；配对数据在 `plugin-data/hermes-mobile-push/`（未配对时只有 `preview_key`/`preview_key.lock`，无 `pairing.json`）。
- 状态探测直接打 `/api/plugins/hermes-mobile-app-connector/setup`（`protocol_version`/`plugin_version`/`state`/`profiles`）与 `pair`（`paired`/`install_id`/`relay_url`/`source`/`notifications_ready`）；**404 只在 `detail` 为 `Not Found`（路由未挂载）时算未安装/未启用——带 `profile` 的未知 profile 404（`detail: "Profile '…' does not exist."`）按错误抛；401 是未登录（`no_cookie`）不是 404**；`/setup` 不带 `profile` query。客户端 `MobileConnectorClient`（`lib/core/services/mobile_connector_client.dart`，`setup`/`pairStatus`/`pair`/`unpair`）；`unpair()` 必须 DELETE 后再 `pairStatus()` 重读（`DashboardClient.apiDelete` 丢响应体）。
- 设置页「通知」分区的只读状态卡 `MobileConnectorStatusCard`（`lib/core/widgets/mobile_connector_status_card.dart`）复用 `_SettingsScreenState._client` + `profile: widget.connection.gatewayProfile`，不新建 `DashboardClient`；5 个 ARB key `mobile_connector_*`（en/zh/zh_Hans）。`pair`/`unpair` 方法有但**不暴露 UI**（`POST /pair` 必填 https `relay_url`）。
- 未做（另开计划 + G2）：设备能力（`PUT /devices` + 35s 租约轮询，官方文档标注 Device Access 尚未启用，Android 无 reminders）与推送（需自建 relay + FCM + AES-256-GCM 解密，AAD `hermes-preview-v1:` + `install_id`；与本地通知事件重叠需设计去重）。

## 6. 关键不变量（改传输/聊天前必读）

1. **重连必须复用同一 `WsClient`**：`rotateTicket` 换单次票；重连/掉线路径绝不 `close()`——close 会清水位/replay 代际。
2. **每连接一个应用级共享 client**：registry 持有；聊天页 dispose 只按 token 摘监听，绝不 close；控制器借用时其 close 跳过 client 级动作。
3. **连接身份字段变化或删除必须 `closeConnection`**；仅标签变化不得掐断 socket。
4. **`ensureSession(refresh:true)` 只 resume、绝不 create**；进页/回前台用它，refresh=false 保持已映射早退。自动 rebind 走 `allowCreate:false`；用户显式打开/新建才允许 create。
5. **跟随态**：重建幂等；历史整体替换后必须经 `_reconcileFollowAfterTranscriptReplace` 重放投影或一致退出；退出必 `_fetchMessages()`；本地提交进行中 `_localSubmitActive` 优先于异步桥。
6. **截断回读**：`onReplayTruncated` 经 token 监听从 WsClient 转达；未绑定报告暂存在 `_unmappedReplayTruncations`，由 `_rememberBinding` 投递。
7. **外部回合接驳**：陌生流帧（非跟随、非本地提交）→ 单飞 `resume(refresh:true)`；服务端本就扇出，缺的只是快照。
8. **跟随贴底**：`_enterFollowMode` 首入 `beginStreaming`（重入保留用户位置），`_exitFollowMode` 以 `endStreaming` 收口。
9. **审批生命周期**：终帧（`message.complete`/`turn.end`/`turn.error`）清本会话 blocking prompts；跨客户端应答服务端不会发撤销帧，App 侧自愈；不要用 registry key 当 wire id。
10. **压缩链事件路由**：`_mobileSessionIdFor` 三层排序——非 runtime 的 stored-key 行（lineage tip/列表行）> 会话自己的 canonical id > draft 等非 stored 别名；`_rememberBinding` 重绑要移到末尾（最新打开的列表行胜出）。canonical 先命中会让聊天页 `_isMySession` 全 false、事件全丢（不显示/不退出跟随/卡运行中）；外部跟随无 `inflight.user` 时补一次历史读取，并用 `_followStreamedText` 保留已流式的助手文本（只在重放同一快照时兜底，`identical(projection, _followProjectionSource)`）。prompt 清场/审批队列按别名集合匹配（`_mobileAliasesFor` / `_activeApprovalFor`），否则 root 注册的 prompt 在 tip 路由下清不掉。

## 7. overlay 守卫（不要为了补 UI 重写）

| overlay | 位置/规则 |
|---|---|
| 用量条 / 上下文面板 / 压缩 | `chat_screen` + `context_usage_bar` + `session_context`；刷新点 init/提交成功/流尾/`message.complete`；压缩走 `slash.exec`，`status.update` 必须在 `_asyncEventTypes` 白名单 |
| 思考块防覆盖 | `gateway_insight.isAnswerPreview` + `chat_screen` replace 前守卫；`reasoning.available` 可能是回答摘要，不能覆盖真思考 |
| TTS / STT | `tts_voice_config` 跟随应用语言；`voice_composer_controller` 的键盘引导与 l10n key；上游无这些实现 |
| FAB heroTag | `workspace_screen`/`projects_pane` 保活双 FAB 必须不同 tag，否则 debug 断言刷屏 |
| clarify 双-pop | `gateway_clarify_dialog` 自 pop 前查 `ModalRoute.isCurrent`；上游竞态可能连聊天页一起 pop |
| 审批卡终帧清场 | 回合终帧清本会话审批/提问；跨客户端撤卡缺口由 App 侧自愈，服务端不补 |
| MEDIA 保存 / 安装 | `media_artifact_card` + `media_download_saver` + `MainActivity`；文件落 Downloads 并发通知；仅 APK 自动安装；`install_cleanup_v1` 下次启动按 versionCode 清理 |
| YOLO | `chat_screen` 会话内按钮；服务端返回 OR 结果（全局 `approvals.mode=off`/冻结时 session 关不掉）；不要把它当全局开关 |
| 更新检查 / 安装门控 | 启动检查默认关闭；更新源只指 fork；生产 `inAppInstallerEnabled=false`，只保留 View release |
| 聊天密度 | `chat_density_preference` + `MessageBubble.density` + 列表 padding；compact 不动 live-follow/内容/MEDIA/长按 |
| 图片附件 | **legacy 分支（dashboard 兼容）**：`image.attach_bytes` 把图片放进会话 `attached_images`，随后 `prompt.submit` 只发文本、**不能带 `attachments`**（严格 schema 会报 Extra inputs）；只有 canonical/turn-recovery `prompt.submit@2` 才带 manifest；`image.attach_bytes` -32601 才回退 `file.attach` |
| Slash 命令 | `commands.catalog` + `slash.exec`；`mobileBlockedSlashCommands` 一处过滤 UI 与执行（当前集合为空，机制保留）；`/compress` 是首个手机端 slash |
| Live Work | `subagent.list`/`process.list`/`subagent.roster` 只读展示；仅前台/resumed 轮询；断线清空；子智能体 terminal 即移除；后台进程完成行 30s TTL、最多 2 条（最新优先） |
| 系统事件卡 | `system_event.dart` + `system_event_card.dart`；优先识别 `display_kind=process_complete` / `async_delegation_complete` 并用 `display_metadata.display_text` 作标题（desktop `BackgroundResult` 同款），兼容 legacy `[IMPORTANT: … background process(es) …]`、`[IMPORTANT: … background subagent delegations …]`、`[Background process … heartbeat`、`[ASYNC ... COMPLETE]`、`[Goal set]`；默认折叠，点卡片展开详情；不做逐卡关闭/持久化；普通用户消息/技能 bundle 通知不得误判。分页/导出同样跳过这些行（不能当人类 prompt/在 You 标题下导出） |
| 会话重命名 | `WorkspaceSessionsScreen` 会话菜单 + 共享 `showSessionNameDialog`；`onRename` 走 `DesktopGatewayClient.renameSession`；旧 SessionListScreen/HomePane/SpacesScreen 已删除（lib 无引用）；profile 只在连接配置里改 |
| Bot/群组 | `groups.create` 2–6 人且成员带 `member_id`；approve/retry/discard `execution_generation` 必 int；stop/disband 每次新 `cancel_id`；context 只读；房间转写是 `ListView(reverse:true)`（offset 0=最新；喂 `ChatEndAffordance` 时用 `maxScrollExtent - pixels`），离末尾 >200px 显示回末按钮并计新消息；**禁止对 builder 列表远距离 `jumpTo`**（Flutter 逐行构建中间行：5000 条≈3s/600MB，20000 条被 LMK 杀；>2400px 改 `_resetTranscriptScroll` 重建回末尾）；`groups.log` 只有 `since_seq` 前向游标，无历史分页；开场按 `groups.state` 的 `latest_seq` 读最新 500 条窗口（`since_seq=max(0, latest-500)`、`limit=capabilities.effectiveLogLimit` 仅 `max_log_limit>0` 才传，最多 6 页追平；`latest_seq` 缺失回退 from 0）；暂停横幅按 server `paused_discussion` 判定（源消息 seq 之后的 `room.stop_requested`/`room.members_changed`/同 thread 新 `message.user` 都 fence，discussion 最后 activity 非 bounded 即清）；`room.stop_requested`/`message.user` 没有 `discussion_event_id`，不能先按空 discussionId `continue` 掉（曾导致继续后旧 bounded 复现）；暂停横幅只在 `driver.maxContinues > 0` 且 capability 未明确拒绝时显示（capability 为 null 视为未知允许；`discard` 仍走 `_offers` 严格规则），横幅带 Continue+Stop（Stop 复用 `_confirmStop` 确认框），Continue↔Send↔Stop 互斥；转写里 settled `room.activity` 不显示、bounded 用本地化暂停文案、`room.members_changed` 按 previous_members/members 求差显示「已移除/已加入」本地化行（缺字段隐藏）；源消息在最新 500 条窗口外时 fence 以窗口起点−1 为 source（`lastFence`/`lastUserInThread` 初值 −1）；新消息 `thread_id` 默认 = 自己的 `eventId`（每条顶层消息新 thread，对齐 desktop；`threadId` 参数可覆盖） |

V3 UI 壳：10 套配色、5 目的地（Chats/Crons/Projects/Activity/More）、设置页 Appearance 置顶、Quiet transcript、Crons Upcoming/History、模型选择器搜索、fallback chains、IME viewport。不要整体重写 `chat_screen` 去“补 UI”；先做哈希/行为审计。

**已知未尽**：overlay 新增 l10n key 只有 en/zh/zh_Hans（其余 8 语种回落英文）；`projects_pane` 的 `_CompatibilityMode` 说明仍是上游硬编码英文；More → Assets 仍 unavailable（无服务端权威索引）；部分路由仍是 route-local socket（`WorkspaceScreen(projects)`/`CronScreen`）。

## 8. i18n 规则

- 采用上游官方 gen-l10n 体系：`lib/l10n/app_{en,zh,zh_Hans,ja,ko,es,fr,de,pt,pt_BR,ru}.arb`；en/zh/zh_Hans 含全部 overlay key，其余语种缺失回落英文。
- 新增 UI 文案必须走 `context.l10n.xxx`；禁止硬编码英文（品牌名/协议字段/日志/上游自身遗留除外）。
- 服务端下发数据（消息内容、工具名、模型名）不翻译。
- 带参数 key 必须在 `app_en.arb` 写 `@key` placeholders；≥2 个占位符不声明会被 gen-l10n 按字母序重排，编译期查不出。
- 改 ARB 后 `flutter gen-l10n` + `flutter analyze --no-pub --fatal-infos` + `flutter test --no-pub`，并提交生成文件；测试 pump 用 `testAppWithL10n` 或 `AppLocalizations.localizationsDelegates` + `preferredSupportedLocales()`。

## 9. 测试与 QA

- 当前门禁：`flutter analyze --no-pub --fatal-infos` **0**；`flutter test --no-pub` **2010**（3.3.11 发布基线；3.3.10 基线 1990 + Hermes Mobile 插件状态卡 20 = 客户端 14 + 卡片 6；3.3.9 基线 1966 + 群聊暂停/继续对齐 desktop 15（fence 5 + T01–T07 10）；3.3.8 基线 1959（+群聊 7：回末按钮/内存修复/最新窗口）；3.3.7 为 1957，3.3.6 为 1954，3.3.5 为 1949，3.3.4 为 1931；不要仅凭数量判断用例完整性）。
- 2026-12-15 群聊转写内存/帧耗实测（Pixel_10、profile、合成房间）：reverse 列表修复后 5000 条开场 build_max 2ms、PSS 128MB、堆 16.9MB；20000 条 build_max 4ms、PSS 177MB、堆 34.8MB（≈1.2KB/条）、滑动 build≤5ms；修复前 20000 条一次读入 + `jumpTo` 峰值 2.4GB 被 LMK 杀。`groups.log` 单页上限 500 条/2MB；App 开场按 `latest_seq` 读最新 500 条窗口（最多 6 页），真实 `maccms项目群`（490 条）实测堆 +1.7MB / PSS 高水位 +23MB、加载 build_max 10ms。
- 2026-12-15 群聊最新窗口/回末按钮模拟器 QA（Pixel_10 profile，harness 给合成 1200 条房间 + 真实 `maccms项目群` 490 条导出）：1200 条房间首调 `since_seq=700`、5 页到 1200、开场即最新（post 1200 可见）；上滑出现 `↓ Latest`，点击回最新并隐藏按钮（build_max 17ms/点击 3 帧）；490 条房间 `since=0` 5 页全量、标题与最新活动行正常、无报错。**未连真实网关**（harness 喂导出数据，非整机登录回归）。
- `test_driver` QA：必须 `--target=test_driver/app.dart`；先 `mcp__dart__dtd` 连接，再 `flutter_driver_command get_health` 确认 `{status:ok}`。
- 选择器先 `widget_inspector get_widget_tree summaryOnly:true`，用真实 key/语义；`set_semantics true`，必要时 `set_frame_sync false`。
- 本 App 有常驻 timer/流式帧，driver `tap` 常 10s 超时；fallback `adb shell input tap`。driver 继续用于 tree/health/hot reload/runtime errors。
- 不要并发或连发 guarded 操作（`tap`/`get_text`/`scroll`），否则报 `Guarded function conflict`；`get_text` 不支持 FAB 等非文本 widget。
- test_driver 下 `adb shell input text` 不进 Flutter 输入框：先 adb tap 聚焦，再 driver `enter_text`，最后 adb tap 发送。**键盘/输入法验收必须用普通 `lib/main.dart` 构建**。
- `get_runtime_errors` 先清理 driver 自身错误，再判断 App 错误；截图用 `adb exec-out screencap -p` + `vision_analyze`。
- `flutter test integration_test/... -d <device>` 会卸载重装 dev 包并清 App 数据；跑完需重建连接，MIUI 锁屏会静默拦截安装。
- 0.23.2 QA 已过：Quick Chat 发送/停止、审批允许/拒绝、置顶、空闲会话归档、项目标签、Projects 页面。
- 2026-12-07 Webapp/authority 核心 QA（Pixel_10，Webapp 9119）：登录（`hermes_session_at_<gateway>` + `hermes_webapp_signin_<gateway>`）、会话列表、打开已有会话、Quick Chat 发送与流式回复、Stop、重命名（`session.mutate`）、clarify 卡问答、Projects 列表/详情均通过。**live approval 未观察到**（当前服务端审批策略未弹卡；authority 单元测试覆盖 `prompt_id` + `generation` 回包）。**未验证**：Projects workspace move 的实际 UI 入口、跨客户端取消、后台恢复（当前 Webapp 未广告 turn_recovery）。
- 2026-12-09 下载超时修复（3.3.8，`ef25488d`）：`remote_files_client_test` 覆盖慢速流不设总超时、正文空闲超时；全量 1959 通过；尚未真机验证（等待用户实测）。
- 3.3.3 / Load more 模拟器 QA（2026-12-01，Pixel_10，发布前 debug `3.3.2-dev` / code 3011）：压缩会话上翻出现 `加载更多…`，连续加载两页后按钮消失，未见重复或崩溃；首启曾报一次 `workspace-sessions load failed`，冷启无复现。
- 2026-12-08 后台完成系统事件卡目视验收（`V3-dev`，Pixel_10 debug）：用户确认无问题；**看聊天前先关闭 Settings → Verbose Mode**，verbose 会把 `role`/`session_id`/`_display_content` 等 metadata 画进气泡，看起来像原始消息泄漏，与系统事件卡无关。
- 2026-12-21 Hermes Mobile 插件状态卡模拟器 QA（Pixel_10，debug 3.3.10+3019，连接 10.0.2.2 dashboard）：Settings → 通知分区显示 `2.0.4 · 协议 v2 · ready` + `未配对 · 推送未配置`，无报错。
- **未确认**：运行中会话归档（DB 仍 `archived=0`，推断服务端 `session_busy`，需先 Stop）、`approval.cancelled` 跨客户端取消、`session.reclaimed` 现场事件、删除 UI 入口（后端 DELETE fence 有单测）。

## 10. 本机构建环境（Windows）

- Flutter SDK 通常在 `C:\flutter`；Android SDK 在 `%LOCALAPPDATA%\Android\Sdk`；`adb`/`apksigner` 不在 PATH，用完整路径。
- 国内网络：`~/.gradle/init.d/aliyun-mirror.gradle`（阿里云镜像，勿提交到仓库）。
- Windows Kotlin 缓存锁：`~/.gradle/gradle.properties` 设 `kotlin.incremental=false` + `kotlin.compiler.execution.strategy=in-process`。
- 本机 Gradle 可能因 `integration_test` 的 `androidx.test:runner/rules/espresso` 仓库解析失败而卡住 `assembleDebug`；这是构建环境/镜像问题，不是 Dart 代码错误。临时摘掉 `dev_dependencies.integration_test` 构建后再 `git checkout -- pubspec.yaml pubspec.lock && flutter pub get` 恢复；不要把这个临时改动留在仓库。
- release APK 无签名配置：用 `apksigner` + `~/.android/debug.keystore` 补签；debug keystore 口令是公开的 `android`，不要把 release 私钥/口令写进仓库。
- 模拟器访问宿主回环服务用 `10.0.2.2`；debug 包名 `com.hermesagent.hermes_android.dev`。

## 11. 禁止与安全

- 不修改 Hermes 源码或服务端代码来适配客户端；服务端严格契约是唯一演进方，版本不匹配时升级服务端。
- 不把密码、API Key、私钥、release keystore、真实服务器地址/账号写进 AGENTS、README 或任何会提交的文件；项目专属敏感信息放项目技能并经用户授权。
- 不重新引入 `projects.assign_session`、整条上游 merge、legacy dashboard-only 部署基线或已退役的语言切换器；8642 `api_server` 继续保持废弃，不新增功能。
- 不擅自推 V3-dev、不改写已共享历史、不在开发分支打版本 tag；推送/合并前取得用户许可。
- 不无脑批量替换/删除；批量改文件先给清单、字面量、计数断言和 dry-run。
- 新增 UI 文案必须走 l10n；服务端数据不翻译。

## 12. 参考

- 项目技能（按需加载）：`hermes-android-client`（传输/事件/聊天/审批/群聊/发布/QA 全图）、`flutter-i18n-localization`（ARB/gen-l10n/const）、`flutter-android-build-verify`（构建/签名/模拟器/Driver QA）、`flutter-development`（测试/大文件编辑等通用方法；本项目状态管理是 Riverpod，不要按 GetX 改状态层）、`git-workflow`（提交/squash/tag）。
- 发布历史：`CHANGELOG.md`；人类上手说明：`README.md`。
- 旧的维护日志、逐次 merge/QA 记录见 `CHANGELOG.md` 与技能 `references/`；本文件不再重复历史。
