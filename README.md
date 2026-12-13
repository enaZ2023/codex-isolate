# codex-isolate

English | [简体中文](./README.zh-CN.md)

Keep `ChatGPT.app`, Codex CLI (ChatGPT Subscription), and Codex CLI (API Key) in three separate directories on macOS—without `ChatGPT.app` hijacking your `CODEX_HOME`.

## The Problem

On macOS, the ChatGPT desktop app (`CFBundleIdentifier = com.openai.codex`) ships an embedded Codex runtime and stores its credentials, SQLite databases, background `app-server` daemon, and desktop-only MCP plugins (`node_repl`, `computer-use`) in `~/.codex`.

When you install the standalone `@openai/codex` CLI in your terminal, it defaults to the exact same `~/.codex` directory:

- Running `codex logout` or `codex login --with-api-key` in the terminal overwrites `~/.codex/auth.json` and logs out `ChatGPT.app`.
- Running `codex` in the terminal loads desktop-only MCP entries from `~/.codex/config.toml` and prints missing environment variable warnings.
- Running `OPENAI_API_KEY=sk-... codex` does **not** switch to API billing when `~/.codex/auth.json` already holds ChatGPT OAuth tokens (`preferred_auth_method` is also deprecated and ignored in `codex-cli >= 0.175.0`).

### Why `export CODEX_HOME` in `~/.zshrc` Breaks on macOS

The usual workaround—adding `export CODEX_HOME="$HOME/.codex-cli"` to `~/.zshrc`—fails the next time `ChatGPT.app` restarts or updates.

Inspecting `/Applications/ChatGPT.app/Contents/Resources/app.asar` shows why:

```js
// ChatGPT.app spawns an interactive login shell on startup to read userEnv:
({ interactive: !0, ... }).then(e => ({ status: "loaded", userEnv: e }))
"loaded" === n.status && Object.assign(process.env, n.userEnv)
```

Because `ChatGPT.app` launches an interactive shell (`interactive: true`) and merges `userEnv` into its own `process.env`, any exported `CODEX_HOME` in `~/.zshrc` is absorbed by the desktop app. `ChatGPT.app` then migrates itself into your CLI directory and overwrites your `auth.json` and `config.toml`.

## How `codex-isolate` Fixes It

1. **No global `export CODEX_HOME`**: Explicitly runs `unset CODEX_HOME` in `~/.zshrc` so `ChatGPT.app` sees nothing in `env` and stays locked to `~/.codex`.
2. **Per-invocation shell functions**: Wraps `codex` and `codex-api` as shell functions that pass `CODEX_HOME` only to the standalone `/opt/homebrew/bin/codex` (or `/usr/local/bin/codex`) child process. Shell functions are never exported into `env`.
3. **3-way physical split**: Separates Desktop, CLI Subscription, and CLI API so credentials, thread histories (`state_5.sqlite`), configs, and `app-server-daemon` sockets never mix.
4. **File-locked credential store**: Pins `cli_auth_credentials_store = "file"` in each isolated `config.toml` so credentials never collide inside macOS Keychain.
5. **Alias collision guard**: Clears existing `codex` / `codex-api` aliases via `unalias` before defining functions, avoiding `zsh` alias-expansion parse errors on `source ~/.zshrc`.

```text
~
├── .codex/             # 1. ChatGPT.app (Desktop only — untouched)
└── .codex-cli/
    ├── sub/            # 2. `codex`     (Terminal ChatGPT Subscription)
    ├── api/            # 3. `codex-api` (Terminal OpenAI API / Custom Proxy)
    └── raft/           # 4. Background Agent Runner (e.g. Raft Computer, optional)
```

## Quick Start (Script)

Prerequisite: standalone Codex CLI installed (`npm install -g @openai/codex`).

```bash
git clone https://github.com/enaZ2023/codex-isolate.git
cd codex-isolate

# 1. Create ~/.codex-cli/{sub,api} and install shell functions into ~/.zshrc
./scripts/codex-isolate.sh init

# 2. Reload shell
source ~/.zshrc

# 3. Log in to ChatGPT Subscription for `codex` (stored in ~/.codex-cli/sub/auth.json)
codex login

# 4. Configure API key for `codex-api` (hidden prompt, stored in ~/.codex-cli/api/auth.json)
./scripts/codex-isolate.sh set-api
```

### Using a Third-Party Responses-Compatible Proxy

Codex CLI `0.175.0+` requires `wire_api = "responses"` (`wire_api = "chat"` is no longer supported). Pass `--base-url` and `--model`:

```bash
./scripts/codex-isolate.sh set-api \
  --base-url "https://your-proxy.example.com/v1" \
  --model "gpt-5-codex"
```

### Isolating Background Agent Runners (Raft Computer)

Headless agent daemons (such as `raft-computer`) invoke the `codex` binary directly rather than running interactive shell functions. When `CODEX_HOME` is unset globally, those background runs fall back to `~/.codex` and flood `ChatGPT.app`'s `Recents` sidebar with automated agent threads.

If `raft-computer` is installed on your Mac, `./scripts/codex-isolate.sh init` automatically adds a startup-probe guard to `~/.zshrc`:

```zsh
if [[ ${ZSH_EXECUTION_STRING:-} == *"/raft-computer' __print-env --nonce "* ]]; then
  export CODEX_HOME="$HOME/.codex-cli/raft"
  export CODEX_BIN="/opt/homebrew/bin/codex"
fi
```

`ChatGPT.app` never triggers that guard, while `raft-computer` gets its own isolated `~/.codex-cli/raft` directory. After logging in via `codex login`, sync your subscription token to Raft and restart the daemon:

```bash
./scripts/codex-isolate.sh sync-raft-auth
raft-computer restart
```

## Quick Start (AI Agent Skill)

Because isolating `CODEX_HOME` may require checking running `ChatGPT.app` processes, migrating existing `auth.json` files, or configuring custom proxy TOML blocks, running this from a **non-Codex coding agent** (Claude Code, Antigravity, Cursor) works well.

Install the skill:

```bash
npx skills add enaZ2023/codex-isolate
```

Then ask your agent:

> "Use `codex-isolate` to separate my terminal Codex CLI from ChatGPT.app, with `codex` for subscription and `codex-api` for my API key."

## Daily Usage

| Target | Command | Isolated Directory |
| :--- | :--- | :--- |
| **ChatGPT Desktop** | Open `ChatGPT.app` | `~/.codex` |
| **Terminal (Subscription)** | `codex` | `~/.codex-cli/sub` |
| **Terminal (API Key)** | `codex-api` | `~/.codex-cli/api` |
| **Resume Subscription thread** | `codex resume` | `~/.codex-cli/sub` |
| **Resume API thread** | `codex-api resume` | `~/.codex-cli/api` |
| **One-shot non-interactive** | `codex exec "..."` / `codex-api exec "..."` | Respective dir |
| **Verify all 3 environments** | `./scripts/codex-isolate.sh status` | Read-only check |

Verify auth separation anytime:

```bash
codex login status
# -> Logged in using ChatGPT

codex-api login status
# -> API key configured - sk-proj-***...
```

## Uninstall

```bash
./scripts/codex-isolate.sh uninstall
source ~/.zshrc
```

This removes the `# >>> codex-isolate >>>` block from `~/.zshrc`. Your data in `~/.codex-cli` and `~/.codex` is left intact on disk.

## License

[MIT](./LICENSE)
