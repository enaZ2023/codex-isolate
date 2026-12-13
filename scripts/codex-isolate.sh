#!/usr/bin/env bash
set -euo pipefail

# codex-isolate: Physical isolation for ChatGPT Desktop, Codex CLI (Sub + API), and Background Runners (Raft)
# Isolates:
#   1. ChatGPT.app (macOS Desktop)      -> ~/.codex
#   2. Terminal Subscription (`codex`)  -> ~/.codex-cli/sub
#   3. Terminal API (`codex-api`)       -> ~/.codex-cli/api
#   4. Raft Background Runner (optional)-> ~/.codex-cli/raft

ISOLATE_ROOT="${CODEX_ISOLATE_ROOT:-$HOME/.codex-cli}"
SUB_HOME="$ISOLATE_ROOT/sub"
API_HOME="$ISOLATE_ROOT/api"
RAFT_HOME="$ISOLATE_ROOT/raft"
DESKTOP_HOME="$HOME/.codex"

MARKER_START="# >>> codex-isolate >>>"
MARKER_END="# <<< codex-isolate <<<"

detect_rc_file() {
  if [[ -n "${CODEX_ISOLATE_RC:-}" ]]; then
    printf '%s' "$CODEX_ISOLATE_RC"
    return
  fi
  local shell_name
  shell_name="$(basename "${SHELL:-zsh}")"
  case "$shell_name" in
    zsh)  printf '%s' "$HOME/.zshrc" ;;
    bash)
      if [[ "$(uname -s)" == "Darwin" && -f "$HOME/.bash_profile" ]]; then
        printf '%s' "$HOME/.bash_profile"
      else
        printf '%s' "$HOME/.bashrc"
      fi
      ;;
    *)    printf '%s' "$HOME/.zshrc" ;;
  esac
}

resolve_codex_bin() {
  if [[ -n "${CODEX_BIN:-}" && -x "${CODEX_BIN}" ]]; then
    printf '%s' "$CODEX_BIN"
    return 0
  fi

  local candidate
  # Prefer standalone user-installed binaries, explicitly skipping ChatGPT.app's internal bundle
  local IFS=':'
  for dir in $PATH /opt/homebrew/bin /usr/local/bin "$HOME/.local/bin"; do
    [[ -z "$dir" ]] && continue
    candidate="$dir/codex"
    if [[ -x "$candidate" && "$candidate" != *"/ChatGPT.app/"* ]]; then
      printf '%s' "$candidate"
      return 0
    fi
  done

  echo "Error: standalone 'codex' CLI binary not found in PATH." >&2
  echo "Install it first via: npm install -g @openai/codex" >&2
  return 1
}

ensure_file_store_config() {
  local dir="$1"
  local label="$2"
  local cfg="$dir/config.toml"
  mkdir -p -m 700 "$dir"

  if [[ ! -f "$cfg" ]]; then
    cat > "$cfg" <<EOF
# Managed by codex-isolate ($label)
cli_auth_credentials_store = "file"
EOF
  elif ! grep -qE '^[[:space:]]*cli_auth_credentials_store[[:space:]]*=' "$cfg"; then
    local tmp
    tmp="$(mktemp "$dir/config.toml.XXXXXX")"
    {
      echo 'cli_auth_credentials_store = "file"'
      cat "$cfg"
    } > "$tmp"
    mv "$tmp" "$cfg"
  fi
  chmod 600 "$cfg"
}

remove_rc_block() {
  local rc_file="$1"
  [[ -f "$rc_file" ]] || return 0

  if grep -qF "$MARKER_START" "$rc_file"; then
    local tmp
    tmp="$(mktemp "${rc_file}.XXXXXX")"
    awk -v start="$MARKER_START" -v end="$MARKER_END" '
      $0 == start { skip = 1; next }
      $0 == end   { skip = 0; next }
      !skip       { print }
    ' "$rc_file" > "$tmp"
    mv "$tmp" "$rc_file"
  fi
}

has_raft_computer() {
  command -v raft-computer >/dev/null 2>&1 || [[ -x "$HOME/.local/bin/raft-computer" ]]
}

write_rc_block() {
  local rc_file="$1"
  local codex_bin="$2"
  local enable_raft="${3:-0}"

  touch "$rc_file"
  remove_rc_block "$rc_file"

  {
    echo ""
    echo "$MARKER_START"
    echo "# Do NOT export CODEX_HOME globally: ChatGPT.app probes interactive shell env on startup"
    echo "# and merges exported variables into its own process.env."
    echo "unset CODEX_HOME"
    echo "unalias codex codex-api 2>/dev/null || true"
    echo "codex() {"
    echo "  CODEX_HOME=\"$SUB_HOME\" command \"$codex_bin\" \"\$@\""
    echo "}"
    echo "codex-api() {"
    echo "  CODEX_HOME=\"$API_HOME\" command \"$codex_bin\" \"\$@\""
    echo "}"
    if [[ "$enable_raft" == "1" ]]; then
      echo "# Scoped strictly to Raft Computer's __print-env startup probe (invisible to ChatGPT.app):"
      echo "if [[ \${ZSH_EXECUTION_STRING:-} == *\"/raft-computer' __print-env --nonce \"* ]]; then"
      echo "  export CODEX_HOME=\"$RAFT_HOME\""
      echo "  export CODEX_BIN=\"$codex_bin\""
      echo "fi"
    fi
    echo "$MARKER_END"
  } >> "$rc_file"
}

check_desktop_hijack() {
  if [[ "$(uname -s)" != "Darwin" ]]; then
    return 0
  fi
  local bad_proc
  bad_proc="$(ps -axo pid,command | grep '/Applications/ChatGPT.app/' | grep 'app-server' | grep -v "$DESKTOP_HOME" | grep -v grep || true)"
  if [[ -n "$bad_proc" ]]; then
    echo "Warning: ChatGPT.app is currently mounted on a non-default directory:" >&2
    echo "  $bad_proc" >&2
    echo "Restart ChatGPT.app after removing global 'export CODEX_HOME' so it returns to ~/.codex." >&2
  fi
}

cmd_init() {
  local codex_bin rc_file raft_mode="auto" enable_raft="0"
  while [[ $# -gt 0 ]]; do
    case "$1" in
      --with-raft) raft_mode="yes"; shift ;;
      --no-raft)   raft_mode="no"; shift ;;
      *)
        echo "Unknown option for init: $1" >&2
        echo "Usage: codex-isolate.sh init [--with-raft | --no-raft]" >&2
        return 1
        ;;
    esac
  done

  codex_bin="$(resolve_codex_bin)"
  rc_file="$(detect_rc_file)"

  if [[ "$raft_mode" == "yes" ]] || { [[ "$raft_mode" == "auto" ]] && has_raft_computer; }; then
    enable_raft="1"
  fi

  mkdir -p -m 700 "$ISOLATE_ROOT"
  ensure_file_store_config "$SUB_HOME" "Terminal Subscription"
  ensure_file_store_config "$API_HOME" "Terminal API"
  if [[ "$enable_raft" == "1" ]]; then
    ensure_file_store_config "$RAFT_HOME" "Raft Background Runner"
    if [[ ! -f "$RAFT_HOME/auth.json" && -f "$SUB_HOME/auth.json" ]]; then
      cp "$SUB_HOME/auth.json" "$RAFT_HOME/auth.json"
      chmod 600 "$RAFT_HOME/auth.json"
    fi
  fi
  write_rc_block "$rc_file" "$codex_bin" "$enable_raft"

  echo "Initialized Codex isolation:"
  echo "  Codex CLI binary : $codex_bin"
  echo "  Shell rc updated : $rc_file"
  echo "  1. Desktop App   : $DESKTOP_HOME (untouched)"
  echo "  2. CLI Sub       : $SUB_HOME   -> run 'codex'"
  echo "  3. CLI API       : $API_HOME   -> run 'codex-api'"
  if [[ "$enable_raft" == "1" ]]; then
    echo "  4. Raft Runner   : $RAFT_HOME  -> scoped via raft-computer __print-env"
  fi
  echo ""
  check_desktop_hijack
  echo "Next steps:"
  echo "  1. Reload your shell : source $rc_file"
  echo "  2. Login subscription: codex login"
  echo "  3. Set API key       : ./scripts/codex-isolate.sh set-api"
  if [[ "$enable_raft" == "1" ]]; then
    echo "  4. Sync Raft auth    : ./scripts/codex-isolate.sh sync-raft-auth && raft-computer restart"
  fi
}

cmd_sync_raft_auth() {
  ensure_file_store_config "$RAFT_HOME" "Raft Background Runner"
  if [[ -f "$SUB_HOME/auth.json" ]]; then
    cp "$SUB_HOME/auth.json" "$RAFT_HOME/auth.json"
    chmod 600 "$RAFT_HOME/auth.json"
    echo "Copied subscription credentials from $SUB_HOME/auth.json -> $RAFT_HOME/auth.json"
  elif [[ -f "$DESKTOP_HOME/auth.json" ]]; then
    cp "$DESKTOP_HOME/auth.json" "$RAFT_HOME/auth.json"
    chmod 600 "$RAFT_HOME/auth.json"
    echo "Copied subscription credentials from $DESKTOP_HOME/auth.json -> $RAFT_HOME/auth.json"
  else
    echo "Error: no auth.json found in $SUB_HOME or $DESKTOP_HOME. Run 'codex login' first." >&2
    return 1
  fi
}

cmd_set_api() {
  local codex_bin base_url="" model="" api_key=""
  codex_bin="$(resolve_codex_bin)"

  while [[ $# -gt 0 ]]; do
    case "$1" in
      --base-url)
        base_url="${2:-}"
        shift 2
        ;;
      --model)
        model="${2:-}"
        shift 2
        ;;
      *)
        echo "Unknown option for set-api: $1" >&2
        echo "Usage: codex-isolate.sh set-api [--base-url https://.../v1] [--model model-id]" >&2
        return 1
        ;;
    esac
  done

  mkdir -p -m 700 "$API_HOME"

  if [[ -t 0 ]]; then
    printf "Enter API key (input hidden): " >&2
    IFS= read -r -s api_key
    printf "\n" >&2
  else
    IFS= read -r api_key || true
  fi
  api_key="$(printf '%s' "$api_key" | tr -d '\r\n')"

  if [[ -z "$api_key" ]]; then
    echo "Error: empty API key." >&2
    return 1
  fi

  if [[ -z "$base_url" ]]; then
    # Official OpenAI API: use native login --with-api-key inside isolated API_HOME
    cat > "$API_HOME/config.toml" <<EOF
# Managed by codex-isolate (Official OpenAI API mode)
cli_auth_credentials_store = "file"
EOF
    if [[ -n "$model" ]]; then
      printf 'model = "%s"\n' "$model" >> "$API_HOME/config.toml"
    fi
    chmod 600 "$API_HOME/config.toml"
    printf '%s' "$api_key" | CODEX_HOME="$API_HOME" "$codex_bin" login --with-api-key
    [[ -f "$API_HOME/auth.json" ]] && chmod 600 "$API_HOME/auth.json"
    echo "Configured official OpenAI API key in $API_HOME/auth.json"
  else
    # Custom / third-party OpenAI Responses-compatible endpoint
    printf '%s' "$api_key" > "$API_HOME/api-key.txt"
    chmod 600 "$API_HOME/api-key.txt"
    rm -f "$API_HOME/auth.json"

    {
      echo '# Managed by codex-isolate (Custom Responses-compatible API provider)'
      echo 'cli_auth_credentials_store = "file"'
      echo 'model_provider = "custom-api"'
      if [[ -n "$model" ]]; then
        printf 'model = "%s"\n' "$model"
      fi
      echo ''
      echo '[model_providers.custom-api]'
      echo 'name = "Custom API"'
      printf 'base_url = "%s"\n' "$base_url"
      echo 'wire_api = "responses"'
      echo ''
      echo '[model_providers.custom-api.auth]'
      echo 'command = "/bin/sh"'
      printf 'args = ["-c", "tr -d '\''\\\\r\\\\n'\'' < '\''%s/api-key.txt'\''"]\n' "$API_HOME"
    } > "$API_HOME/config.toml"
    chmod 600 "$API_HOME/config.toml"
    echo "Configured custom API provider ($base_url) in $API_HOME/config.toml"
  fi
}

cmd_status() {
  local codex_bin
  codex_bin="$(resolve_codex_bin)"

  echo "=== codex-isolate status ==="
  echo "Standalone CLI binary : $codex_bin ($("$codex_bin" --version 2>/dev/null || echo 'unknown'))"
  if [[ -n "${CODEX_HOME:-}" ]]; then
    echo "Global \$CODEX_HOME    : $CODEX_HOME  [WARNING: exported in env! Run 'unset CODEX_HOME']"
  else
    echo "Global \$CODEX_HOME    : <unset> (safe from ChatGPT.app env capture)"
  fi
  echo ""

  echo "[1] ChatGPT Desktop ($DESKTOP_HOME)"
  if [[ -d "$DESKTOP_HOME" ]]; then
    printf "    Auth status : "
    CODEX_HOME="$DESKTOP_HOME" "$codex_bin" login status 2>&1 || true
  else
    echo "    Directory not created yet"
  fi

  echo "[2] Terminal Subscription — 'codex' ($SUB_HOME)"
  if [[ -d "$SUB_HOME" ]]; then
    printf "    Auth status : "
    CODEX_HOME="$SUB_HOME" "$codex_bin" login status 2>&1 || true
  else
    echo "    Not initialized (run: codex-isolate.sh init)"
  fi

  echo "[3] Terminal API — 'codex-api' ($API_HOME)"
  if [[ -d "$API_HOME" ]]; then
    printf "    Auth status : "
    CODEX_HOME="$API_HOME" "$codex_bin" login status 2>&1 || true
    if grep -qE '^[[:space:]]*model_provider[[:space:]]*=' "$API_HOME/config.toml" 2>/dev/null; then
      echo "    Provider    : $(grep -E '^[[:space:]]*(model_provider|base_url)[[:space:]]*=' "$API_HOME/config.toml" | tr '\n' ' ')"
    fi
  else
    echo "    Not initialized (run: codex-isolate.sh init)"
  fi
  if [[ -d "$RAFT_HOME" ]] || has_raft_computer; then
    echo "[4] Raft Background Runner ($RAFT_HOME)"
    if [[ -d "$RAFT_HOME" ]]; then
      printf "    Auth status : "
      CODEX_HOME="$RAFT_HOME" "$codex_bin" login status 2>&1 || true
    else
      echo "    Detected raft-computer, not initialized yet (run: codex-isolate.sh init --with-raft)"
    fi
  fi
  check_desktop_hijack
}

cmd_doctor() {
  local codex_bin
  codex_bin="$(resolve_codex_bin)"
  echo "=== Doctor: Terminal Subscription ($SUB_HOME) ==="
  CODEX_HOME="$SUB_HOME" "$codex_bin" --strict-config doctor --summary || true
  echo ""
  echo "=== Doctor: Terminal API ($API_HOME) ==="
  CODEX_HOME="$API_HOME" "$codex_bin" --strict-config doctor --summary || true
  if [[ -d "$RAFT_HOME" ]]; then
    echo ""
    echo "=== Doctor: Raft Background Runner ($RAFT_HOME) ==="
    CODEX_HOME="$RAFT_HOME" "$codex_bin" --strict-config doctor --summary || true
  fi
}

cmd_uninstall() {
  local rc_file
  rc_file="$(detect_rc_file)"
  remove_rc_block "$rc_file"
  echo "Removed codex-isolate shell functions from $rc_file."
  echo "Data directories were preserved at $ISOLATE_ROOT (delete manually if no longer needed)."
}

usage() {
  cat <<EOF
Usage: $(basename "$0") <command> [options]

Commands:
  init [--with-raft|--no-raft]                  Set up physical isolation in shell rc and ~/.codex-cli/{sub,api[,raft]}
  status                                        Show isolation health and login status across all environments
  set-api [--base-url URL] [--model MODEL_ID]   Configure official OpenAI API key or a custom Responses-compatible endpoint
  sync-raft-auth                                Copy subscription auth.json into ~/.codex-cli/raft for Raft Computer agents
  doctor                                        Run 'codex --strict-config doctor' across isolated CLI environments
  uninstall                                     Remove shell wrapper functions from shell rc (preserves data files)
EOF
}

main() {
  local cmd="${1:-status}"
  shift || true
  case "$cmd" in
    init)           cmd_init "$@" ;;
    status)         cmd_status "$@" ;;
    set-api)        cmd_set_api "$@" ;;
    sync-raft-auth) cmd_sync_raft_auth "$@" ;;
    doctor)         cmd_doctor "$@" ;;
    uninstall)      cmd_uninstall "$@" ;;
    -h|--help|help) usage ;;
    *)
      echo "Unknown command: $cmd" >&2
      usage >&2
      exit 1
      ;;
  esac
}

main "$@"
