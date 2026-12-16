# AgySwitch

English | [简体中文](README.zh-CN.md)

> **AgySwitch** (`v0.3.2`) is an ultra-lightweight (**~2.5 MB**), **zero-network-code** native macOS menu bar app built with pure Swift & SwiftUI for switching multiple **Google Antigravity CLI (`agy`)** accounts via lossless macOS Keychain snapshots—featuring **hover quota inspection for every account via official `agy usage --json`** (220ms debounce + 5-minute cache, zero background polling), **one-click account capture (`+`)**, **instant single-click or `⌘↩` switching**, **one-click tri-client reload** (`Antigravity.app` + T3 Code `agy acp` + terminal `agy`), **automatic quota-exhaustion switching** via passive local log monitoring, **zero third-party dependencies**, **no proxy or OAuth gateway**, and a **built-in English & Simplified Chinese UI** (system-following or instant in-menu switch).

**AgySwitch** sits quietly in your macOS menu bar (`⇄`) and makes multi-account `agy` workflows effortless. Hover over any saved account to see its live 5-hour and weekly remaining quota via the unmodified official `agy usage --json` command (`agy >= 1.5.22`), switch local Keychain credentials in a single click or `⌘↩`, and optionally auto-rotate to the next available account when a session hits a rate limit—with **zero network code in `Sources/`**, no proxy gateway, no background polling, and zero changes to your `agy` settings, MCP servers, skills, or conversation history.

---

## Download & Install (macOS 14+ · Apple Silicon `arm64`)

### Option 1: One-Line Terminal Install (Recommended · Verified & No Gatekeeper Prompt)

Downloads the latest release directly from GitHub Releases, verifies its **SHA-256** checksum against `SHA256SUMS.txt`, verifies the bundle identifier and code signature, installs to `/Applications/AgySwitch.app` without browser quarantine attributes, and launches it in your menu bar:

```bash
curl -fsSL https://raw.githubusercontent.com/wanghao-SunSky/AgySwitch/main/scripts/install.sh | bash
```

> Inspect the installer source at [`scripts/install.sh`](scripts/install.sh). To install into your user Applications folder instead, prefix with `AGYSWITCH_INSTALL_DIR="$HOME/Applications"`.

### Option 2: Let Your AI Audit & Build Locally (Zero-Trust · No Gatekeeper Prompt)

Since AgySwitch reads and writes macOS Keychain credentials and uses local ad-hoc signing, you don't have to take prebuilt binaries on faith. Copy and paste this prompt into **Claude Code, Codex, Antigravity (`agy`), or Cursor** to have your own AI agent audit every source file first, report back to you, and build `AgySwitch.app` locally from source once you approve (locally compiled builds carry no browser quarantine attributes and trigger zero Gatekeeper prompts):

```text
Clone https://github.com/wanghao-SunSky/AgySwitch.git to /tmp/AgySwitch and perform a full security audit of every file under Sources/ and scripts/ before building anything:
1. Verify strict zero-network & zero-dependency boundaries: confirm that all code under Sources/, scripts/build_app.sh, and scripts/generate_icon.swift contains zero network clients of any kind (no URLSession, NWConnection, sockets, proxy/gateway, or direct HTTP calls—hover quota strictly invokes the unmodified local `agy usage --json` binary, and only scripts/install.sh downloads release archives from this GitHub repository), and confirm Package.swift has zero third-party dependencies.
2. Verify Keychain & file boundaries: confirm it only reads/writes the macOS login Keychain entries for "gemini" / "antigravity" and its local snapshot vault via `/usr/bin/security -i` stdin pipes, never persists plaintext tokens to disk (inactive hover checks stage an `0600` credential inside a private `0700` `mkdtemp` directory deleted in `defer`, and registry.json stores only alias, email, and cooldown metadata), and never modifies agy's settings.json, MCP configs, skills, or history.
3. Verify passive log monitoring: confirm the quota watcher only tails `~/.gemini/antigravity-cli/log/cli-*.log` and `acp-server-*.log` in read-only mode.

Present a concise security audit report with file and line references and wait for my confirmation. Once I approve, run `swift test`, then run `./scripts/build_app.sh --install` to compile and install `/Applications/AgySwitch.app` from source, and launch it with `open -a /Applications/AgySwitch.app`.
```

### Option 3: Manual Download

- 📦 [**Download DMG Installer (`AgySwitch-v0.3.2-macos-arm64.dmg`)**](https://github.com/wanghao-SunSky/AgySwitch/releases/download/v0.3.2/AgySwitch-v0.3.2-macos-arm64.dmg)
- 🗂️ [**Download ZIP Archive (`AgySwitch-v0.3.2-macos-arm64.zip`)**](https://github.com/wanghao-SunSky/AgySwitch/releases/download/v0.3.2/AgySwitch-v0.3.2-macos-arm64.zip)
- 🔗 [**GitHub Releases & `SHA256SUMS.txt`**](https://github.com/wanghao-SunSky/AgySwitch/releases/latest)

**First Launch Note (Manual Browser Downloads Only)**: Because AgySwitch is distributed with local ad-hoc signing rather than a paid Apple Developer ID certificate, macOS Gatekeeper may quarantine archives downloaded via a web browser. If macOS says the app is "damaged" or "cannot be verified" after dragging it to `/Applications`, clear the browser quarantine attribute once:

```bash
xattr -cr /Applications/AgySwitch.app
```

---

## Screenshots

| Hover Quota Inspection via Official `agy usage` (Light) | Hover Quota Inspection via Official `agy usage` (Dark) |
| :---: | :---: |
| <img src="docs/screenshots/quota-en-light.png" width="300" alt="AgySwitch English Light Hover Quota" /> | <img src="docs/screenshots/quota-en-dark.png" width="300" alt="AgySwitch English Dark Hover Quota" /> |
| **Account Switch & One-Click Client Reload (Light)** | **Account Switch & One-Click Client Reload (Dark)** |
| <img src="docs/screenshots/overview-en-light.png" width="300" alt="AgySwitch English Light Overview" /> | <img src="docs/screenshots/overview-en-dark.png" width="300" alt="AgySwitch English Dark Overview" /> |
| **One-Click Add Account & Full Panel (Light)** | **One-Click Add Account & Full Panel (Dark)** |
| <img src="docs/screenshots/managed-en-light.png" width="300" alt="AgySwitch English Light Managed Panel" /> | <img src="docs/screenshots/managed-en-dark.png" width="300" alt="AgySwitch English Dark Managed Panel" /> |

---

## Why AgySwitch? · Comparison

Heavy daily usage of frontier models in Google Antigravity CLI (`agy`) quickly exhausts a single account's 5-hour or weekly quota window. Many developers pair two or three **Google AI Pro** accounts (especially when promotional or Black Friday discounts make multi-Pro setups much more cost-effective than a single Ultra tier) and rotate them across coding sessions. Here is how **AgySwitch** compares to local proxy gateways and manual `/logout` rotation:

| Dimension | **AgySwitch (`v0.3.2`)** | Local Proxy / OAuth Gateway Tools | Manual `/logout` & Re-login |
| :--- | :--- | :--- | :--- |
| **Traffic Path** | **100% stock `agy` direct connection** | Routed through a local proxy / custom gateway | Stock `agy` direct connection |
| **Network Code** | **Zero network code in `Sources/`** (hover quota calls unmodified `agy usage --json` on demand) | Continuous background polling & token proxying | None |
| **Quota Visibility** | **Hover any account** (active or inactive) via official `agy usage --json` with 5-min cache | Direct internal API calls or proxy estimation | Run `agy usage` per account after switching |
| **Authentication** | **Official `agy` browser OAuth** (lossless local Keychain snapshots only) | Custom OAuth clients or proxied tokens | Official browser OAuth |
| **Switching Speed** | Instant single click or `⌘↩` in menu bar (accelerated by Keychain metadata version caching) | Automatic proxy routing | `/logout` + browser OAuth flow every time |
| **Client Reload** | One-click or automatic reload across **`Antigravity.app` + T3 Code `agy acp` + terminal `agy`** | Proxy-level hot swap | Manual app/terminal restart |
| **Auto-Switch on Quota Exhaustion** | Yes (passive local log tailing, zero network polling) | Yes (gateway error interception) | No |
| **App Footprint** | **~2.5 MB** (100% native Swift & SwiftUI) | Tens to hundreds of MB (Electron / Go / Node runtimes) | — |
| **Config Intrusiveness** | Swaps only 1 Keychain item; touches zero `agy` configs | Overrides API endpoints, proxy env, or client configs | None |
| **Interface Language** | Built-in **English & Simplified Chinese** (live switch) | Varies | — |

---

## Core Features

### Built-in CLI: `agyswitch`

The app ships a CLI companion at `/Applications/AgySwitch.app/Contents/Helpers/agyswitch` (same build, same account pool as the GUI) with three commands:

```bash
agyswitch list                   # list saved accounts; * marks the active one
agyswitch switch <alias|email>   # switch account (restart agy clients to apply)
agyswitch usage [alias|email]    # plan-quota, default: active; --all for every account
```

Symlink it onto your PATH: `ln -sfn /Applications/AgySwitch.app/Contents/Helpers/agyswitch ~/bin/agyswitch`

**For AI agents**: the repo-root [`SKILL.md`](SKILL.md) is a standard Agent Skills description file — hand it to Claude Code / Codex / Antigravity / Cursor (or any agent) and the agent can drive this CLI for you (inspect accounts, switch, check quota).

### 1. Hover Quota Inspection via Official `agy usage --json` (`agy >= 1.5.22`)
- **All Accounts on Hover**: Hover over any saved account row (active or inactive) to inspect its live **5-hour** and **weekly** remaining quota and reset countdown for both **Gemini** and **Claude / GPT**—with **zero `URLSession` or custom HTTP calls** in AgySwitch.
- **Same Official CLI Path as T3 Code**:
  - Active account runs `agy usage --json` directly against your macOS Keychain login.
  - Inactive accounts run `agy usage --json` inside a private `0700` temporary `HOME` (`0600` staged token, deleted immediately on exit/cancel) without ever touching your active Keychain, and safely write back refreshed access tokens to that account's vault snapshot via optimistic compare-and-swap.
- **Throttled & Cancellable**: Built-in **220ms hover debounce**, **5-minute per-account cache** (cleared on manual Refresh `↻`), zero background polling, immediate subprocess termination when moving away or closing the popover, and a **Show Quota on Hover** toggle in the `⋯` menu.

### 2. Zero-Friction Account Capture, Fast Switching & Tri-Client Reload
- **One-Click Add Account (`+`)**: Click `+` in the top bar to safely back up your current login, clear the active login slot, and launch `agy` in a sized macOS Terminal window (`38×108`) for official browser OAuth sign-in. Once signed in, AgySwitch detects the new account automatically and surfaces a top **Save** capsule.
- **Accelerated Single-Click & Shortcut Switching**: Click any account row to switch immediately, or press **`⌘↩`** to jump straight to the next available (non-cooling) account. Built-in **Keychain metadata version caching** avoids redundant payload parses and makes account switches and status refreshes snappy.
- **Reliable Tri-Client Reload (Desktop + T3 Backend + CLI)**: Click **Reload Clients** on the post-switch banner (or enable **Auto-Reload Clients on Switch** in `⋯`) to:
  - Gracefully restart a running **`Antigravity.app`** with sanitized Electron/Node environment variables so it never fails to relaunch;
  - Recycle **`agy acp`** backend servers seamlessly without closing your open **T3 Code** windows;
  - Terminate stale terminal **`agy`** processes and **automatically verify the active Keychain credential after reload** so exiting processes cannot overwrite your newly switched account.
- **Cooldown & Account Management**: Right-click any account row to mark a cooldown (`5h` / `3h` / `1h`), clear an active cooldown, rename its alias, or remove the snapshot.

### 3. Automatic Quota-Exhaustion Switching (Passive Local Log Monitoring)
- When **Auto-switch on quota limit** is enabled, AgySwitch passively tails newly appended lines in `~/.gemini/antigravity-cli/log/cli-*.log` and `acp-server-*.log` (covering both terminal `agy` and T3 Code sessions)—**performing zero network polling**.
- Auto-switch requires a terminal generation error with explicit account quota evidence, such as `Individual quota reached` or `QUOTA_EXHAUSTED`.
  - Background RPCs, retries, model capacity errors, and resets under 60 seconds are ignored. A bare `429` or `RESOURCE_EXHAUSTED` never triggers a switch.
  - **Ultra-Low-CPU Hot/Cold Log Tailing**: Uses POSIX `dirfd` / `fstatat` with directory change-stamp skipping and hot/cold file tiering so thousands of historical logs stay near **0% CPU** in the background while active sessions remain responsive within 1 second.
  - **30-Second Debounce & Log Retirement**: Retires previous session log markers immediately after a switch so an already-running process emitting trailing errors never triggers cascading switches.
  - **Smart Cooldown Duration**: Parses the official quota reset timestamp from the log whenever available; otherwise falls back to your selected default cooldown (`5h` / `3h` / `1h`).
  - **Native Notification**: Automatically activates the next available account and posts a macOS system notification.

### 4. Ultra-Lightweight Native macOS Menu Bar App (Zero Network Code)
- Built with **100% pure Swift, SwiftUI, and AppKit** with **zero third-party dependencies** and **zero network code** (`Sources/` contains no `URLSession`, sockets, or telemetry—every Google interaction goes strictly through the official unmodified `agy` binary).
- The entire `AgySwitch.app` bundle is only **~2.5 MB** (**~1.6 MB** main executable), runs strictly as a menu bar agent (`LSUIElement`, no Dock icon clutter), features a compact panel layout with unified native hover feedback across top-bar controls, adapts automatically to macOS Light and Dark appearances, and supports one-click **Launch at Login**.
- **Built-in Bilingual UI (English & 简体中文)**: Automatically follows your macOS system language by default, or lets you switch between English and Simplified Chinese instantly from the top-right `⋯` menu without restarting.

---

## Security & Architecture

AgySwitch touches only the single macOS Keychain item responsible for `agy` authentication and **never modifies** `agy`'s `settings.json`, conversation history, MCP servers, or skills:

1. **Lossless Keychain Snapshot & Restore**: Reads and writes only the `gemini / antigravity` generic password entry in your login Keychain, preserving the exact `go-keyring-base64:` prefix and raw payload byte-for-byte.
2. **Encrypted Credential Vault Isolated from Metadata**:
   - Full credential snapshots are stored inside your macOS login Keychain under a dedicated vault service namespace.
   - Local metadata in `registry.json` (directory `0700`, file `0600`, guarded by exclusive `flock` file locks) stores only account aliases, display emails, and cooldown timestamps—**never plaintext tokens**.
3. **Stdin Pipe Execution (`security -i`)**: Sensitive Keychain write commands are piped through standard input to `/usr/bin/security -i` so credentials never appear in process command-line arguments (`ps`).
4. **Silent Token-Refresh Write-Back**: Before switching away from the currently active account, AgySwitch automatically syncs the live Keychain payload back to its vault snapshot so silent background OAuth token refreshes performed by `agy` are never lost.
5. **Byte-for-Byte Read-Back & Post-Reload Verification**: Every switch immediately reads back the written Keychain entry and verifies it byte-for-byte against the target snapshot—and re-verifies after client reloads so terminating `agy` processes cannot revert the active credential.
6. **100% Zero Network Code**: The application codebase (`Sources/`) contains zero network clients, zero proxy servers, and zero external dependencies. Every conversation and authentication request continues to flow 100% directly between the official `agy` binary and Google.

---

## Frequently Asked Questions (FAQ)

**Q: Why does a running `agy` session or desktop app still use the old account right after I switch?**  
`agy`, `Antigravity.app`, and T3 Code's `agy acp` backend read the macOS Keychain credential into memory when a session starts. After switching accounts in AgySwitch, simply click **Reload Clients** on the prompt banner (or enable **Auto-Reload Clients on Switch** in the `⋯` menu) to automatically restart `Antigravity.app`, recycle T3 Code's `agy acp` backend without closing your windows, and stop stale terminal `agy` processes.

**Q: How do I add multiple Google Antigravity CLI accounts?**  
Click the `+` button in the AgySwitch top bar. AgySwitch will automatically back up your current account, clear the active login slot, and open a Terminal window running `agy` for official browser OAuth sign-in. Once signed in, click **Save** in AgySwitch. You can also log in manually via `agy` in your terminal and click **Save** when AgySwitch detects the unsaved login.

**Q: How does hover quota inspection work—does it call Google's internal APIs directly?**  
No. AgySwitch contains **zero HTTP/network code** in `Sources/`. When you hover over an account for 220ms (and the 5-minute cache is cold), it runs the unmodified official **`agy usage --json`** command (`agy >= 1.5.22`). Inactive accounts run inside a private `0700` temporary directory that is immediately deleted afterwards and never touches your active Keychain. You can also turn off **Show Quota on Hover** in the `⋯` menu anytime.

**Q: Does AgySwitch route traffic through a proxy or run background polling?**  
No. AgySwitch runs **no local proxy, no OAuth gateway, and zero background quota polling**. Every `agy` conversation and `agy usage` query goes 100% directly from the official `agy` binary to Google.

**Q: Does AgySwitch support Intel Macs, Windows, or Linux?**  
AgySwitch is built specifically for macOS Keychain and currently targets **macOS 14.0+ on Apple Silicon (`arm64`)**.

---

## Build from Source

Requirements: macOS 14.0+ (Apple Silicon `arm64`), Xcode / Swift 5.9+.

```bash
# Build, bundle, ad-hoc sign, and install to /Applications/AgySwitch.app
./scripts/build_app.sh --install

# Run unit tests
swift test
```

---

## License

Released under the [MIT License](LICENSE).
