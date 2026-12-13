---
name: codex-isolate
description: Physically isolate standalone Codex CLI and background agent runners (such as Raft Computer) from the macOS ChatGPT desktop app (com.openai.codex), and split Codex CLI into separate Subscription (`codex`), API (`codex-api`), and background runner (`raft`) environments. Use when a user wants to prevent ChatGPT.app, Codex CLI, and headless agents from sharing `~/.codex`, switch between ChatGPT subscription and OpenAI/third-party API keys without logging out, or debug why ChatGPT.app or background agents polluted `Recents` / hijacked `CODEX_HOME`.
---

# Codex 3-Way Isolation (`codex-isolate`)

Use this skill from a **non-Codex agent** (such as Antigravity, Claude Code, or Cursor) to separate `ChatGPT.app`, terminal Codex Subscription, and terminal Codex API into three independent directories with zero state, daemon, or credential bleed.

## Critical Facts & Guardrails (Read Before Acting)

1. **Never put `export CODEX_HOME=...` in `~/.zshrc`, `~/.zprofile`, `~/.zshenv`, or `launchctl setenv`.**
   - On macOS, `ChatGPT.app` (`CFBundleIdentifier = com.openai.codex`) spawns an interactive login shell (`interactive: true`) on startup and runs `Object.assign(process.env, userEnv)`.
   - Any exported `CODEX_HOME` in shell rc files gets absorbed into `ChatGPT.app`'s `process.env` on the next app launch or update, causing `ChatGPT.app` to move into the CLI directory and overwrite `config.toml` and `auth.json`.
   - **Fix**: Explicitly `unset CODEX_HOME` in `~/.zshrc` and inject `CODEX_HOME` **per invocation** using shell wrapper functions (`codex()` and `codex-api()`). Shell functions are never exported into `env`.

2. **Always `unalias codex codex-api 2>/dev/null || true` before defining shell functions.**
   - In `zsh`, if an existing terminal session already defines `alias codex-api=...`, sourcing `codex-api() { ... }` expands the alias inside the function header and fails with `parse error near '()'`, leaving the old alias active.

3. **Pin `cli_auth_credentials_store = "file"` in every isolated `config.toml`.**
   - Prevents fallback to macOS Keychain (`keyring`), where different `CODEX_HOME` directories would still collide on the same Keychain item.

4. **Avoid deprecated or broken Codex CLI settings (verified on `codex-cli >= 0.175.0`).**
   - `preferred_auth_method = "apikey"` is deprecated and ignored.
   - Passing `OPENAI_API_KEY=... codex` while `auth.json` holds ChatGPT OAuth tokens still routes through ChatGPT subscription on the default `openai` provider.
   - Custom providers in `config.toml` must set `wire_api = "responses"` (`wire_api = "chat"` is removed).

5. **Isolate headless background agent runners (e.g., Raft Computer) via startup-probe guards, never global `export`.**
   - Background daemons like `raft-computer` invoke the standalone `codex` binary directly rather than interactive shell functions. With `CODEX_HOME` globally unset, they fall back to `~/.codex` and dump automated agent sessions into `ChatGPT.app`'s `Recents` sidebar.
   - Because `raft-computer` captures environment variables using `ZSH_EXECUTION_STRING=".../raft-computer' __print-env --nonce ..."`, export `CODEX_HOME="$HOME/.codex-cli/raft"` and `CODEX_BIN` **only inside that `ZSH_EXECUTION_STRING` guard** (placed *after* `unset CODEX_HOME`). `ChatGPT.app` never matches that guard, while `raft-computer` gets its own isolated `~/.codex-cli/raft` directory.

6. **Never touch `~/.codex` destructively.**
   - Leave `~/.codex` exclusively to `ChatGPT.app`. Never run `codex logout` against `~/.codex`.

## Target Directory Layout

- `ChatGPT.app` (Desktop): `~/.codex`
- Terminal Subscription (`codex`): `~/.codex-cli/sub`
- Terminal API (`codex-api`): `~/.codex-cli/api`
- Background Agent Runner (`raft-computer`, optional): `~/.codex-cli/raft`

## Execution Procedure

### 1. Inspect Current State First

Check where `codex` is installed, whether `CODEX_HOME` is currently exported, and whether `ChatGPT.app` is mounted on the wrong directory:

```bash
which -a codex
ps -axo pid,command | grep '/Applications/ChatGPT.app/' | grep 'app-server' | grep -v grep || true
grep -n 'CODEX' ~/.zshrc ~/.zprofile ~/.zshenv 2>/dev/null || true
```

If this skill is bundled with `scripts/codex-isolate.sh` (two levels up at `../../scripts/codex-isolate.sh`), prefer running it directly:

```bash
bash "<repo-root>/scripts/codex-isolate.sh" status
```

### 2. Apply 3-Way Isolation

Run `scripts/codex-isolate.sh init` (or apply the exact equivalent if running standalone):

1. Create `~/.codex-cli/sub` and `~/.codex-cli/api` with mode `700`.
2. Write `cli_auth_credentials_store = "file"` into both `config.toml` files with mode `600`.
3. Remove any global `export CODEX_HOME=...` from shell startup files and add the fenced function block to `~/.zshrc`:
   ```zsh
   # >>> codex-isolate >>>
   unset CODEX_HOME
   unalias codex codex-api 2>/dev/null || true
   codex() {
     CODEX_HOME="$HOME/.codex-cli/sub" command /opt/homebrew/bin/codex "$@"
   }
   codex-api() {
     CODEX_HOME="$HOME/.codex-cli/api" command /opt/homebrew/bin/codex "$@"
   }
   # Optional: when raft-computer is installed, isolate its headless Codex sessions too
   if [[ ${ZSH_EXECUTION_STRING:-} == *"/raft-computer' __print-env --nonce "* ]]; then
     export CODEX_HOME="$HOME/.codex-cli/raft"
     export CODEX_BIN="/opt/homebrew/bin/codex"
   fi
   # <<< codex-isolate <<<
   ```
   *(Replace `/opt/homebrew/bin/codex` with the actual standalone `codex` binary path on the user's machine. If `raft-computer` is present, copy `~/.codex-cli/sub/auth.json` to `~/.codex-cli/raft/auth.json` with mode `600` and run `raft-computer restart`.)*

4. **If `ChatGPT.app` was previously hijacked into another directory** by an old `export CODEX_HOME`:
   - Confirm the user has no active unsaved desktop generation, gracefully quit `ChatGPT.app`, clean desktop-injected artifacts (`computer-use`, `node_repl` blocks) from the CLI directory, and relaunch `ChatGPT.app` so it reattaches to `~/.codex`.

### 3. Configure Credentials Without Leaking Secrets

Never ask the user to paste raw API keys into chat, and never pass API keys as command-line flags.

- **Subscription (`codex`)**:
  Ask the user to run `source ~/.zshrc && codex login` in their terminal (or migrate an existing CLI-only `auth.json` into `~/.codex-cli/sub/auth.json` if one was already created outside `~/.codex`).
- **Official OpenAI API (`codex-api`)**:
  Instruct the user to pipe their key from a file or stdin:
  ```bash
  printf '%s' 'sk-proj-...' | codex-api login --with-api-key
  ```
- **Third-Party Responses-Compatible Proxy (`codex-api`)**:
  Configure `~/.codex-cli/api/config.toml` with a named provider (`wire_api = "responses"`) reading `~/.codex-cli/api/api-key.txt` (`chmod 600`):
  ```toml
  cli_auth_credentials_store = "file"
  model_provider = "custom-api"
  model = "<provider-model-id>"

  [model_providers.custom-api]
  name = "Custom API"
  base_url = "https://<proxy-host>/v1"
  wire_api = "responses"

  [model_providers.custom-api.auth]
  command = "/bin/sh"
  args = ["-c", "tr -d '\\r\\n' < \"$HOME/.codex-cli/api/api-key.txt\""]
  ```

### 4. Verify Isolation

Verify all three environments before finishing:

1. `zsh -ic 'echo "${CODEX_HOME:-<unset>}"'` outputs `<unset>`.
2. If `ChatGPT.app` is running, its `app-server` process argument points to `$HOME/.codex`.
3. `CODEX_HOME="$HOME/.codex-cli/sub" codex --strict-config doctor --summary` parses `config.toml` with zero errors and points `auth.json` and `app-server-daemon` to `~/.codex-cli/sub`.
4. `CODEX_HOME="$HOME/.codex-cli/api" codex --strict-config doctor --summary` parses `config.toml` with zero errors and points `auth.json` and `app-server-daemon` to `~/.codex-cli/api`.
