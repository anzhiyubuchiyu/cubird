<p align="center">
  <img src="image/logo.jpg" alt="Cubird Logo" width="108" />
</p>

<h1 align="center">Cubird</h1>

<p align="center">
  <strong>Your AI Agent, code graph, real terminal, remote files, and personal knowledge base — in one local-first desktop workbench.</strong>
</p>

<p align="center">
  <a href="README.md">简体中文</a> | English
</p>

<p align="center">
  Windows 10/11 x64 · Local-First (SQLite) · Flutter + Node Pi Runtime · Codebase Memory MCP · Apache 2.0
</p>

---

Stop bouncing between a note app, a chat sidebar, an IDE, a terminal, and an FTP client.

**Cubird** is a **local-first AI Agent workbench for Windows**, built for individuals and developers who want their tools to actually work together. Beneath it sits an offline-ready, multi-workspace knowledge base; at its center lives an **AGENT** that reads your notes, documents, and todos, understands your repository's symbols and call chains, drives real Windows ConPTY and SSH terminals, transfers files over SFTP, and saves confirmed preferences into a traceable memory graph. Every byte stays on your machine — network access happens only when calling an AI model.

## Why Cubird

- **Not just another chat sidebar**: each AGENT session, working directory, permission snapshot, and toolset binds directly to the active workspace and project, so it can research and then immediately write notes, update todos, edit files, or run commands.
- **One window, full workflow**: notes, knowledge-base docs, todos, wiki-link graph, AI memory graph, local files, ConPTY terminals, and SSH/SFTP/FTP/SMB remote files share a single three-column, nested-split, multi-tab workbench.
- **Local-first and firmly under your control**: every workspace is an isolated SQLite database plus attachment directory. Work offline, back up by copying a folder, and keep AI writes gated behind explicit permissions and editor snapshot checks.
- **Built for developers**: bundled Codebase Memory code indexing, Git change views, Pi global config compatibility (`~/.pi/agent`), and a full VT terminal capable of running vim, less, and Claude Code.

## The Centerpiece: A Built-in AGENT That Gets Work Done

Cubird's AGENT pairs the **Pi runtime (`notemark_pi_worker`)** with a **Dart host**: model requests, tool loops, automatic compaction, and retries run inside an isolated Node child process, while business tools, permission enforcement, and multi-agent coordination stay in the desktop host.

| Scenario | What the AGENT can do |
| --- | --- |
| **Organize knowledge & todos** | Read and write notes, knowledge-base docs, tags, wiki links, and attachments; create, patch in place, move, rename, or trash; takes an editor snapshot before modifying body content so it never overwrites active edits; manage todos, subtasks, and linked notes |
| **Explore project code** | Query repository architecture, files, symbol definitions, call paths, and change impact via the bundled **Codebase Memory** engine, then inspect results alongside long-term memory and Git changes in the graph |
| **Coordinate sub-agents & teams** | Dispatch sub-agents in parallel for independent tasks; spin up persistent teams with shared goals, task dependencies, notifications, and write-scope hints; keep multi-round work on track with persistent goals and worklists |
| **Run commands & real terminals** | Launch one-off async background jobs (`job_start` / `job_output` / `job_kill`) with tracked long-running processes; open ConPTY persistent terminals for PowerShell, CMD, WSL, or authorized SSH hosts with instant human takeover or detach |
| **Manage remote files** | List, upload, and download files over SFTP on authorized SSH hosts via `remote_file` (with optional `sha256` verification), independent of open terminals |
| **Build long-term memory** | Capture explicitly confirmed facts, preferences, conventions, and decisions into the project memory graph, organized by module, linked to `code:` file refs, and traceable back to the source conversation |
| **Search workspace & web** | Use `read` / `write` / `edit` / `grep` / `find` / `ls` inside the workspace (protected by intra-worker CAS concurrency control with `FileState` / `FileConflict` notices), fetch web text with `web_fetch`, and save conclusions back to notes |

**Flexible Models & On-Demand Extensibility**

- **Multi-provider & per-session models**: configure custom providers or ChatGPT sign-in across Chat Completions, Responses, and Messages protocols, fetch model lists from endpoints, and remember model and reasoning effort per conversation.
- **Full MCP exposure modes**: configure each MCP server independently with transport (`STDIO` / `HTTP`) and tool exposure — `direct`, `deferred` (search on demand), `codemode` (scripted calls), or `hidden`.
- **Skills & slash commands**: discover `SKILL.md` in priority order (built-in `codebase-memory` → workspace `.agents/skills` & `.notemark/skills` → global/custom roots → Pi-compatible root); trigger `/compact`, prompt templates, and `/skill:<name>` in the composer, or mention `$skill-name` inline.
- **On-demand tool discovery**: enable `tool_search` to defer domain tools until needed, with `load_tool_group` to pull in a whole authorized group for bulk operations and keep context lean.
- **Pi integration** shares provider settings and global rules with Pi. Enable Pi skills and MCP servers in settings and authorize extensions individually. Workspace `AGENTS.md`, `CLAUDE.md`, and `.local.md` rules load automatically each turn.

**Clear Permission Boundaries**

- Toggle read and write independently per data domain (notes, knowledge base, todos, memory), plus separate **Remote** and **Runtime Memory** controls; revoking permissions during a run takes effect immediately.
- Every write passes through the permission gate; sensitive changes such as theme edits or remote file transfers require revision checks or explicit confirmation.
- Sub-agents and team members inherit the parent's current permissions and visible toolset, but cannot recursively dispatch, create teams, prompt you directly, or control terminals and remote tasks.

## A Fast, Capable Desktop Foundation

- **Block-based Markdown editor**: in-house editing engine with headings, lists, tables (cross-cell rectangular selection with header-preserving copy), syntax-highlighted code blocks, math formulas, native Mermaid diagrams, annotations, outlines, find/replace, wiki-link insertion, and DOCX / PDF export; supports save-on-switch or manual save.
- **Knowledge organization & global search**: nested knowledge-base folders, flat notes, project- and tag-filtered todos, link sets, wiki-link graph, attachment reference scanning and cleanup, restorable recycle bin, full-text search, and a `Ctrl+K` command palette.
- **Three-column split workbench**: up to three columns with horizontal/vertical nested splits, symmetric squircle tabs, cross-column tab dragging, pinned tabs, reopen closed tab (`Ctrl+Shift+T`), `Ctrl+Tab` cycling, and `Ctrl+1..9` jump; back/forward navigation history skips sidebar hub routes, drops closed tabs from both stacks, and supports mouse side buttons and browser back/forward keys.
- **Windows ConPTY terminal**: PowerShell, CMD, WSL, and SSH (password / key / agent auth with credentials kept in secure storage); full VT screen model runs vim, less, Claude Code, and other full-screen TUIs; take over input or detach the AI link at any time.
- **Local & remote file management**: browse and edit local text/Markdown files from the sidebar; manage **SFTP / FTP / SMB** hosts in the dedicated **Remote Files** view with host-key trust storage, transfer queue, and drag-and-drop upload.
- **External access (local MCP server)**: optionally enable a loopback-only Streamable HTTP MCP server (`127.0.0.1:17321/mcp` by default) under Settings → External Access to expose authorized SSH hosts and derived SFTP (`ssh_list_hosts`, `ssh_open`, `ssh_read`, `ssh_send`, `ssh_close`, `remote_file`) to external MCP clients; validates Bearer Token (stored in secure storage), `Host`, and `Origin`, enforces per-category allow/confirm/deny policies (read, terminal, transfer), and keeps the latest 200 audit entries.
- **Cross-device encrypted sync**: under Settings → Sync, supports the dedicated `cubird-server` (`sync-server/cloudflare`, Cloudflare Workers + Durable Objects + R2 with WebSocket streaming) plus **S3 / WebDAV / SFTP** (manual and polling); uses PBKDF2-HMAC-SHA256 + AES-256-GCM end-to-end encrypted envelopes with independent space domains (knowledge, todos, attachments, AI memories, learning) and global domains (app settings, AI config, Pi global config, space registry, plus opt-in sensitive AI/remote credential domains) and configurable conflict policies (keep copy, prefer local, prefer remote).
- **Data portability & customization**: MD / TXT / JSONL / portable ZIP (with attachments) import/export, space backup/restore, built-in and custom JSON themes, custom fonts, system tray, desktop notifications, single-instance guard, and data-directory locking.

## Screenshots

| Workbench home | AGENT interface |
| :---: | :---: |
| ![Workbench home: search, quick start, recent items, and todo overview](image/工作台首页.png) | ![AGENT interface: conversations grouped by workspace with the floating composer showing model, reasoning effort, and permission controls](image/agent界面.png) |
| **Memory graph** | **Project cognition** |
| ![Memory graph: project memory and module relationships with 2D / 3D / mind-map views](image/记忆图谱.png) | ![Project cognition: file, node, and call-graph view powered by bundled Codebase Memory](image/项目认知.png) |
| **ConPTY terminal** | **Todos** |
| ![Terminal: ConPTY-based PowerShell session running full-screen TUIs such as Claude Code](image/终端.png) | ![Todos: task filter sidebar and new-todo view](image/待办与搜索.png) |

## For Developers

> The product brand is **Cubird**. Underlying package names, executable names, environment variables, and default data directory paths currently retain `Notemark` / `notemark_*` identifiers.

### Tech Stack

| Area | Choice |
| --- | --- |
| Language / framework | Dart `^3.13.0`, Flutter `>=3.47.0` (Windows x64) |
| State / routing | Riverpod 3, `go_router` |
| Local storage | SQLite (`sqlite3`, native library bundled via build hooks) |
| Desktop integration | `nativeapi` + `nativeapi_flutter` (window / tray / displays), `local_notifier`, Windows ConPTY (`dart:ffi`) |
| Secure storage | `flutter_secure_storage` plus encrypted credential store |
| Remote protocols | `dartssh2` (SSH / SFTP), `ftpconnect` (FTP), and SMB client |
| Rich text & export | In-house block editing core, `flutter_math_fork`, code highlighting, native Mermaid rendering, `pdf` / `printing`, DOCX export |
| AI & code index | Node child process `notemark_pi_worker` (`@earendil-works/pi-coding-agent`, `@earendil-works/pi-ai` over private stdio IPC; single-file SEA also embeds the official Pi CLI runtime) + lightweight Pi CLI launcher (`notemark_pi_cli\pi.exe` and `pi.cmd`, exposing `~/.pi/agent` config to standalone gateways such as `magpie`) + `codebase-memory-mcp` v0.12.1 |

### Repository Layout

```text
.
├─ apps/notemark_desktop/        # Windows desktop client (pages, workbench, platform adapters, packaging)
├─ packages/
│  ├─ notemark_core/             # Pure domain layer: models, ports, repository contracts, routes, workbench models
│  ├─ notemark_data/             # Data layer: SQLite schema, repository implementations, space sessions, import/export
│  ├─ notemark_application/      # Application layer: Riverpod controllers, providers, space orchestration
│  ├─ notemark_richtext/         # Block-level rich-text editor core and renderers (including Mermaid)
│  ├─ notemark_design_system/    # Design system: themes, tokens, components, motion, fonts, icons
│  ├─ notemark_ai/               # AI protocol layer: Pi gateway, tools, MCP, sub-agents, memory
│  ├─ notemark_diagnostics/      # Diagnostics: in-memory ring logger
│  └─ notemark_pi_worker/        # Node child process: AGENT runtime host (outside the Dart workspace)
├─ sync-server/cloudflare/       # Optional sync server: Cloudflare Workers + Durable Objects + R2
├─ third_party/codebase-memory/  # Codebase Memory MCP v0.12.1 release info and licensing
├─ docs/                         # Topic docs (tool layers & inventory, memory graph)
├─ image/                        # README logo and screenshots
├─ prompt-audit.md               # Source-location index for host and worker prompts
├─ CONTEXT.md                    # Domain glossary
├─ pubspec.yaml                  # Dart Pub Workspace root manifest
└─ LICENSE                       # Apache License 2.0
```

Dependencies flow strictly downward: `notemark_core` stays pure Dart with no Flutter or infrastructure dependencies; repository contracts live in `notemark_core`, implementations in `notemark_data`, and UI code never touches SQLite directly.

### Data Locations & Isolation

Resolved at startup in priority order (all paths derived via `NotemarkV2Paths` / `NotemarkAiPaths`):

- **Content data root**: `--data-root=<path>` → `NOTEMARK_DATA_ROOT` → `%APPDATA%\Notemark`
  Stores `registry.db`, `user-settings.db`, `workbench-session.json`, `window-geometry.json`, `logs/`, and isolated `spaces/<spaceId>/` directories (`space.db`, attachments, exports, Pi sessions under `assistant/pi/`, and wire diagnostics under `assistant/wire/`).
- **AI config root**: `--ai-data-root=<path>` → `NOTEMARK_AI_DATA_ROOT` → `%APPDATA%\com.notemark`
  Stores in-app AI preferences (`user-settings.db`) and shared `skills/` and `prompts/`.
- **Pi agent directory** (`PI_CODING_AGENT_DIR` → `~/.pi/agent`)
  Pi stores provider and model definitions in `models.json`, API keys and OAuth credentials in `auth.json`, and model defaults, thinking level and compaction settings in `settings.json`. Reload the settings page to pick up changes from the Pi CLI.

### Getting Started

#### Prerequisites

- Windows 10/11 x64
- Flutter `>=3.47.0` (Dart `^3.13.0`), with `flutter config --enable-windows-desktop`
- Visual Studio 2022 ("Desktop development with C++" workload)
- Rust `stable-x86_64-pc-windows-msvc` (Cargokit compiles `super_native_extensions` during CMake)
- Node.js `>=22.19.0` with SEA support (copy `node.exe` into `packages\notemark_pi_worker\node-runtime\node.exe` before the first release build)
- PowerShell 7 (`pwsh`; `installer\` scripts use UTF-8 without BOM, and `.cmd` wrappers delegate to `pwsh`)
- Inno Setup 6.5+ (only needed for building the installer: `winget install -e --id JRSoftware.InnoSetup`)

#### Install & Run

```powershell
# Fetch Dart workspace dependencies from the repository root
dart pub get

# Launch the desktop client
cd apps/notemark_desktop
flutter run -d windows

# Optional: override content and AI config roots
flutter run -d windows -- --data-root=D:\CubirdData --ai-data-root=D:\CubirdAiConfig
```

Or via environment variables:

```powershell
$env:NOTEMARK_DATA_ROOT = "D:\CubirdData"
$env:NOTEMARK_AI_DATA_ROOT = "D:\CubirdAiConfig"
```

#### Build & Package

Release builds bundle the single-file **Pi worker / CLI runtime** (`notemark_pi_worker.exe`, embedding the Node runtime, worker/CLI bundles, `quickjs.wasm`, `photon_rs_bg.wasm`, and Pi CLI static assets), the lightweight **Pi CLI launcher** (`notemark_pi_cli\pi.exe` and `pi.cmd`, sharing the worker SEA and defaulting to `~/.pi/agent`), and **Codebase Memory MCP v0.12.1** (CMake verifies SHA-256 and extracts into `notemark_codebase\`, with no separate engine install or `PATH` setup required). `notemark_desktop.exe` **cannot be distributed on its own**.

```powershell
# Build and generate installer -> apps\notemark_desktop\dist\Cubird-<version>-setup.exe
apps\notemark_desktop\installer\build-installer.cmd

# Build and pack as single-file executable -> apps\notemark_desktop\dist\Cubird-<version>-boxed.exe
apps\notemark_desktop\installer\build-boxed.cmd
```

<details>
<summary>Manual release build, script flags & distribution notes</summary>

1. **Build the single-file Pi worker and Pi CLI launcher** (run inside `packages\notemark_pi_worker`; rebuild after modifying the worker or Pi dependencies):

   ```powershell
   node-runtime\node.exe scripts\build-sea.mjs dist\notemark_pi_worker.exe --node node-runtime\node.exe
   node-runtime\node.exe scripts\build-pi-cli.mjs dist\notemark_pi_cli --worker dist\notemark_pi_worker.exe
   ```

2. **Build Flutter release with obfuscation** (run inside `apps\notemark_desktop`; symbolicate crash stacks with `build\symbols` via `flutter symbolize`):

   ```powershell
   flutter build windows --release --obfuscate --split-debug-info=build\symbols
   ```

3. **Artifacts & checks**: output goes to `apps\notemark_desktop\build\windows\x64\runner\Release\`. Packaging scripts verify `app.so` obfuscation markers, embedded Pi worker assets, `notemark_pi_cli` version and runtime files, `notemark_codebase\` engine/license/skill files, and reject unregistered `notemark_*` directories.
4. **Common script flags**:
   - `build-installer.cmd -SkipBuild`: rebuild only the installer from an existing obfuscated Release directory.
   - `build-installer.cmd -IsccPath "<path to ISCC.exe>"`: override the Inno Setup compiler path.
   - `build-boxed.cmd -SkipBuild [-ReleaseDir "<dir>"]`: repackage an existing Release directory (powered by Enigma Virtual Box, freeware; `-ReleaseDir` is invalid when running a full build).
5. **Install & distribution notes**:
   - The installer targets `%LOCALAPPDATA%\Programs\Cubird` per user without admin rights. It adds `{app}\notemark_pi_cli` to the current user `PATH` by default and records it under `HKCU\Software\Notemark\PiCliPathEntry` (removed and replaced on directory change or unchecked during upgrade). Uninstall removes the recorded `PATH` entry and registry key, then offers an interactive option to delete `%APPDATA%\Notemark`, `%APPDATA%\com.notemark`, and any boxed residual `%LOCALAPPDATA%\Notemark\pi-cli` (silent uninstall keeps all data).
   - Run the new installer directly to upgrade in place: before copying files, it stops residual processes located under the install directory (requesting graceful exit first, then forcing the process tree on timeout) without touching an independently installed `%LOCALAPPDATA%\Programs\codebase-memory-mcp`. On the app side, child processes are attached to a kill-on-close Job object so they terminate with the app.
   - The boxed single-file build extracts `pi.exe`, `pi.cmd`, and `notemark_pi_worker.exe` to `%LOCALAPPDATA%\Notemark\pi-cli` on first launch (verified idempotently by SHA-256 manifest) and adds it to the current user `PATH`; run `Cubird-<version>-boxed.exe --cleanup-pi-cli` to remove the extracted directory and `PATH` entry.
   - Release artifacts are unsigned; production distribution requires a code-signing certificate (sign the boxed executable after packing). Review Inno Setup 6.5+ commercial licensing before commercial redistribution.
   - Do not pack `flutter_windows.dll` with UPX; `data\app.so` is ELF and relies on Dart obfuscation. Enigma Virtual Box is packaging, not encryption.

</details>

#### Tests & Verification

```powershell
# Pure Dart packages (notemark_core / data / application / ai / diagnostics)
cd packages\notemark_core
dart test

# Flutter packages (notemark_design_system / richtext) and desktop app
cd apps\notemark_desktop
flutter test

# Pi worker bundle, unit tests, and cross-language gateway integration test
cd packages\notemark_pi_worker
npm run verify:pi
```

#### Conventions

- UI text and documentation use Simplified Chinese in `README.md` / `docs/`; all files use **UTF-8 (no BOM)**.
- Keep `notemark_core` pure Dart and derive paths exclusively through `NotemarkV2Paths` / `NotemarkAiPaths`.
- Place temporary inspection scripts under `dshtmp/` (untracked).

## Documentation

The following detailed documents are maintained in Simplified Chinese:

- [docs/agent-tools.md](docs/agent-tools.md) — AGENT tool layers, runtime boundaries, concurrency control, and inventory
- [docs/memory-graph.md](docs/memory-graph.md) — AI memory graph, modules, and project cognition
- [prompt-audit.md](prompt-audit.md) — Source-location index for host and Pi worker prompts
- [CONTEXT.md](CONTEXT.md) — Domain glossary for wiki-link graph, memory, project cognition, and MCP
- [third_party/codebase-memory/README.md](third_party/codebase-memory/README.md) — Bundled code-index engine release and SHA-256 notes

## License

Licensed under the Apache License 2.0; see [LICENSE](LICENSE).

The bundled third-party component [Codebase Memory MCP v0.12.1](third_party/codebase-memory/README.md) is licensed under the MIT License; full notices ship in `notemark_codebase\THIRD_PARTY_NOTICES.md`.
