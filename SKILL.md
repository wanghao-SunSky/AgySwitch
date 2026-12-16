---
name: agyswitch
description: Manage agy (Antigravity CLI) accounts from the terminal — list saved accounts, switch the active account, and check plan-quota usage. Use whenever the user asks about their agy/Antigravity accounts, wants to switch to another Google account, or check Gemini/Claude/GPT quota limits.
---

# agyswitch — AgySwitch CLI

CLI companion to the [AgySwitch](https://github.com/lululau/AgySwitch) menu bar app for macOS. It manages the same account pool (login Keychain snapshots + `~/.config/agy-acct/registry.json`) as the GUI — there is no separate state.

## Location

```
/Applications/AgySwitch.app/Contents/Helpers/agyswitch
```

If `agyswitch` is not on `PATH`, invoke it by absolute path, or suggest the user add a symlink: `ln -sfn /Applications/AgySwitch.app/Contents/Helpers/agyswitch ~/bin/agyswitch`.

## Commands

```bash
agyswitch list                      # list saved accounts; * marks the active one
agyswitch switch <alias|email>      # switch the active account
agyswitch usage [alias|email]       # plan-quota for one account (default: active)
agyswitch usage --all               # plan-quota for every saved account
agyswitch help                      # usage text
```

Account selectors accept an alias (e.g. `liuxiang921`), a full email, or a unique prefix of either.

## Behavior notes

- **`list`** prints MARK / ALIAS / EMAIL / AUTH / LAST-USED / STATUS columns. If the currently signed-in account is not in the saved pool, a trailing note names it — that account needs to be saved via the GUI's `+` (add-account) flow first; the CLI deliberately has no `add` command.
- **`switch`** rewrites the login Keychain credential slot and prints a reminder: the change takes effect only after the running `agy` / Antigravity.app / T3 Code (`agy acp`) clients are **restarted** — the CLI does not restart them. If an agent-driven switch seems ineffective, check whether an old `agy` process is still running: `pgrep -fl agy`.
- **`usage`** shells out to the official `agy -p /usage --output-format json` (requires `agy >= 1.5.22`). For a non-active account it runs in an isolated 0700 temp home with a 0600 credential copy that is destroyed immediately after. Output shows per-group buckets (e.g. "Gemini Models", "Claude and GPT models") with 5-hour and weekly remaining fractions and reset times.
- Exit code 0 = success; 1 = operation failed (message on stderr, bilingual CN/EN); 2 = usage error.

## Typical agent flows

- "Which agy account am I on?" → `agyswitch list` (and cross-check with `agy login --status` — the two should agree; a mismatch means the Keychain slot and the CLI disagree, worth reporting to the user).
- "Switch to my other account" → `agyswitch list` to find the alias, `agyswitch switch <alias>`, then verify with `agy login --status` and restart agy clients.
- "How much quota do I have left?" → `agyswitch usage` (active account) or `agyswitch usage --all` before a long run to pick the account with headroom.
- "Quota exhausted mid-task" → `agyswitch usage --all`, pick a non-cooldown account, `agyswitch switch <alias>`, restart clients, retry.

## Safety boundaries

- The CLI never adds or removes accounts, never modifies `agy` settings/MCP/skills, and never sends network traffic of its own (usage queries run the unmodified official `agy` binary).
- Switching affects the machine-wide login for both `agy` CLI and Antigravity Desktop (shared Keychain slot). Confirm with the user before switching when background agent sessions may be mid-run on the current account.
