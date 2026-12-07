#!/usr/bin/env bash
# compute-node: set up THIS machine (macOS or Linux) as a control node.
# Normally run through install.sh:  curl -fsSL https://raw.githubusercontent.com/lemonadesaltbagel/cnode/main/install.sh | bash -s -- control [options]
#
#   --host H --user U [--port 2222]   register a compute node right away (optional; later: cnode add)
#   --name NAME          its name (default: wsl - also keeps the alias of the original single-node setup)
#                        The first login asks for U's password once (or reads env CN_PASSWORD) and
#                        installs this machine's SSH key, so later rx/wsync calls never prompt.
#   --fingerprint FP     pin the node's host key (SHA256:... from its join line); default: trust on first use
#   Fleet (one SSH CA for all nodes: new compute and control nodes show up everywhere by themselves):
#   --fleet-init STORE   create a fleet with this machine as its admin; STORE is owner/repo (a private
#                        GitHub repository, created through gh if missing) or dir:/path
#   --fleet STORE        join an existing fleet as a control node (then the admin runs cnode fleet approve)
#   --fleet-ca FP        the fleet CA fingerprint (SHA256:..., from cnode fleet info) to pin when joining
#   --fleet-name NAME    this control node's name in the fleet (default: the hostname)
#   --no-passphrase      --fleet-init: create the CA key without a passphrase (not recommended)
#   The agent rules block (how coding agents should use rx/wsync/rx nodes) is written by default to
#   ~/.claude/CLAUDE.md, and to ~/.codex/AGENTS.md if ~/.codex exists, between BEGIN/END markers
#   (~/.codex is $CODEX_HOME when that is set).
#   --agent-rules FILE   also write it to FILE (repeatable), e.g. a project's AGENTS.md
#   --agent-rules-only FILE  write it only to FILE (repeatable), not to ~/.claude/CLAUDE.md or
#                        ~/.codex/AGENTS.md, and remove it from those; remembered for later re-runs
#   --agent-rules-scope DIR  the rules only apply under DIR (repeatable; nested git repos too):
#                        Claude Code gets DIR/CLAUDE.md (read from every parent directory); Codex
#                        only reads AGENTS.md up to the git root, so ~/.codex/AGENTS.md keeps the
#                        block with a line limiting it to DIR; remembered for later re-runs
#   --agent-rules-hook   with --agent-rules-scope: give Codex the rules through a SessionStart hook
#                        (`cnode agent-rules-hook`, in ~/.codex/hooks.json, trusted in config.toml)
#                        that prints them only inside the scope, instead of ~/.codex/AGENTS.md;
#                        needs python3; remembered (--no-agent-rules-hook turns it off)
#   --agent-rules-default  forget --agent-rules-only/-scope/-hook: back to the defaults
#   --no-agent-rules     do not write the rules block anywhere (this run)
#   --lang en|zh-CN      language of the rules block (default en)
#   --no-install         do not install mutagen or the docker CLI (use what is on PATH)
#   --no-docker          skip everything Docker (CLI install and docker contexts)
#   --keep-docker-context  create the docker context but do not make it the default
# Safe to re-run: files are only rewritten when their content changes.
set -euo pipefail

HOST=""; USER_="" ; PORT=2222; NAME=wsl; FP=""; RULES=(); ONLY=(); SCOPE=(); ONLY_SET=0; HOOK="";  NORULES=0; LANG_=en
INSTALL=1; DOCKER=1; DOCKER_DEFAULT=1; SRC=""
FLEET_INIT=""; FLEET_JOIN=""; FLEET_CA=""; FLEET_NAME=""; FLEET_NOPASS=0
MUTAGEN_VERSION="${MUTAGEN_VERSION:-0.18.1}"
while [ $# -gt 0 ]; do
  case "$1" in
    --host) HOST="${2:?}"; shift 2 ;;
    --user) USER_="${2:?}"; shift 2 ;;
    --port) PORT="${2:?}"; shift 2 ;;
    --name) NAME="${2:?}"; shift 2 ;;
    --fingerprint) FP="${2:?}"; shift 2 ;;
    --fleet-init) FLEET_INIT="${2:?}"; shift 2 ;;
    --fleet) FLEET_JOIN="${2:?}"; shift 2 ;;
    --fleet-ca) FLEET_CA="${2:?}"; shift 2 ;;
    --fleet-name) FLEET_NAME="${2:?}"; shift 2 ;;
    --no-passphrase) FLEET_NOPASS=1; shift ;;
    --accept-new|--copy-id) shift ;;   # (now the default behaviour)
    --agent-rules) RULES+=("${2:?}"); shift 2 ;;
    --agent-rules-only) f="${2:?}"; case "$f" in /*) ;; *) f="$PWD/$f" ;; esac; ONLY+=("$f"); ONLY_SET=1; shift 2 ;;
    --agent-rules-scope) d="${2:?}"; [ -d "$d" ] || { echo "control-setup: --agent-rules-scope: no directory $d" >&2; exit 2; }
      SCOPE+=("$(cd "$d" && pwd)"); ONLY_SET=1; shift 2 ;;
    --agent-rules-hook) HOOK=1; shift ;;
    --no-agent-rules-hook) HOOK=0; shift ;;
    --agent-rules-default) ONLY=(); SCOPE=(); ONLY_SET=1; HOOK=0; shift ;;
    --no-agent-rules) NORULES=1; shift ;;
    --lang) LANG_="${2:?}"; shift 2 ;;
    --no-install) INSTALL=0; shift ;;
    --no-docker) DOCKER=0; shift ;;
    --keep-docker-context) DOCKER_DEFAULT=0; shift ;;
    --src) SRC="${2:?}"; shift 2 ;;
    -h|--help) sed -n '2,/^set -euo/p' "$0" | sed '$d' | sed 's/^# \{0,1\}//'; exit 0 ;;
    *) echo "control-setup: unknown option $1" >&2; exit 2 ;;
  esac
done
[ -n "$SRC" ] || SRC="$(cd "$(dirname "$0")/.." && pwd)"
{ [ -n "$HOST" ] && [ -z "$USER_" ]; } && { echo "control-setup: --host needs --user" >&2; exit 2; }
case "$LANG_" in en|zh-CN) ;; *) echo "control-setup: --lang must be en or zh-CN" >&2; exit 2 ;; esac
{ [ "$NORULES" = 1 ] && [ "$ONLY_SET" = 1 ]; } && { echo "control-setup: --no-agent-rules excludes --agent-rules-only/-scope/-default" >&2; exit 2; }
{ [ ${#ONLY[@]} -gt 0 ] && [ ${#SCOPE[@]} -gt 0 ]; } && { echo "control-setup: --agent-rules-only and --agent-rules-scope exclude each other" >&2; exit 2; }
if [ "$HOOK" = 1 ]; then
  cf="${CN_CONFIG_DIR:-${XDG_CONFIG_HOME:-$HOME/.config}/compute-node}/config"
  { [ ${#SCOPE[@]} -gt 0 ] || { [ "$ONLY_SET" = 0 ] && grep -q '^agent_rules_scope=' "$cf" 2>/dev/null; }; } ||
    { echo "control-setup: --agent-rules-hook needs --agent-rules-scope DIR" >&2; exit 2; }
  command -v python3 >/dev/null 2>&1 || { echo "control-setup: --agent-rules-hook needs python3" >&2; exit 2; }
fi
{ [ -n "$FLEET_INIT" ] && [ -n "$FLEET_JOIN" ]; } && { echo "control-setup: --fleet-init and --fleet exclude each other" >&2; exit 2; }

say() { printf '\n==> %s\n' "$*"; }
note() { printf '    %s\n' "$*"; }
warn() { printf '!!  %s\n' "$*" >&2; }
have() { command -v "$1" >/dev/null 2>&1; }
OS="$(uname -s)"
BIN="$HOME/.local/bin"
SHARE="${XDG_DATA_HOME:-$HOME/.local/share}/compute-node"
KEY="$HOME/.ssh/id_ed25519"
[ "$(id -u)" -ne 0 ] || warn "running as root: this sets up root's HOME as a control node"
mkdir -p "$BIN" "$SHARE" "$HOME/.ssh/cm"; chmod 700 "$HOME/.ssh"
export PATH="$BIN:$PATH"

copy_if_changed() { # copy_if_changed SRC DST MODE
  if [ -f "$2" ] && [ ! -L "$2" ] && cmp -s "$1" "$2"; then note "unchanged: $2"; return 0; fi
  rm -f "$2"; cp "$1" "$2"; chmod "$3" "$2"; note "installed: $2"
}

say "Mutagen (file sync)"
if have mutagen; then note "found $(command -v mutagen) ($(mutagen version 2>/dev/null || echo '?'))"
elif [ "$INSTALL" = 0 ]; then warn "mutagen not found and --no-install given; wsync/rx need it"
elif [ "$OS" = Darwin ] && have brew; then brew install mutagen-io/mutagen/mutagen
else
  case "$(uname -m)" in x86_64|amd64) arch=amd64 ;; arm64|aarch64) arch=arm64 ;; armv7l) arch=arm ;; *) arch="" ;; esac
  os="$(echo "$OS" | tr '[:upper:]' '[:lower:]')"
  [ -n "$arch" ] || { echo "control-setup: unsupported CPU $(uname -m) for the mutagen binary" >&2; exit 1; }
  url="https://github.com/mutagen-io/mutagen/releases/download/v${MUTAGEN_VERSION}/mutagen_${os}_${arch}_v${MUTAGEN_VERSION}.tar.gz"
  tmp="$(mktemp -d)"; note "downloading $url"
  curl -fsSL "$url" -o "$tmp/m.tgz"
  # mutagen looks for mutagen-agents.tar.gz next to its own executable
  tar -xzf "$tmp/m.tgz" -C "$BIN" mutagen mutagen-agents.tar.gz
  rm -rf "$tmp"; note "installed mutagen $MUTAGEN_VERSION to $BIN"
fi
if have mutagen; then
  # macOS: registered with launchd so syncing resumes at login; elsewhere just start it
  mutagen daemon register >/dev/null 2>&1 || true
  mutagen daemon start >/dev/null 2>&1 || true
fi

if [ "$DOCKER" = 1 ]; then
  say "Docker CLI (runs against the compute node through a docker context)"
  if have docker; then note "found $(command -v docker)"
  elif [ "$INSTALL" = 1 ] && [ "$OS" = Darwin ] && have brew; then brew install docker
  else warn "no docker CLI; install one to use 'docker --context <node>' (macOS: brew install docker)"; fi
fi

say "SSH key"
if [ -f "$KEY" ]; then note "using $KEY"
else ssh-keygen -q -t ed25519 -N '' -f "$KEY" -C "$(id -un)@$(hostname -s 2>/dev/null || hostname)-compute-node"; note "created $KEY"; fi
if ! ssh-keygen -y -P '' -f "$KEY" >/dev/null 2>&1; then
  if [ "$OS" = Darwin ]; then note "the key has a passphrase: storing it in the macOS keychain"; ssh-add --apple-use-keychain "$KEY" </dev/tty || true
  else note "the key has a passphrase: keep an ssh-agent running (ssh-add $KEY)"; fi
fi

say "Commands cnode, rx, wsync -> $BIN"
copy_if_changed "$SRC/bin/cnode" "$BIN/cnode" 755
copy_if_changed "$SRC/node/cn-status" "$SHARE/cn-status" 644
for l in rx wsync; do
  if [ "$(readlink "$BIN/$l" 2>/dev/null || true)" = cnode ]; then note "unchanged: $BIN/$l -> cnode"
  else rm -f "$BIN/$l"; ln -s cnode "$BIN/$l"; note "linked: $BIN/$l -> cnode"; fi
done
rc=""
case "$(basename "${SHELL:-/bin/bash}")" in
  zsh) rc="$HOME/.zshrc" ;;
  bash) if [ "$OS" = Darwin ]; then rc="$HOME/.bash_profile"; else rc="$HOME/.bashrc"; fi ;;
  *) rc="$HOME/.profile" ;;
esac
# shellcheck disable=SC2016
if grep -qF '.local/bin' "$rc" 2>/dev/null; then note "PATH: $rc already mentions ~/.local/bin"
else printf '\n# added by compute-node\nexport PATH="$HOME/.local/bin:$PATH"\n' >>"$rc"; note "PATH: added ~/.local/bin to $rc (open a new terminal)"; fi

[ "$DOCKER" = 1 ] || export CN_NO_DOCKER=1   # cnode add: no docker contexts
# remembered for the fleet's background sync, which creates docker contexts for new nodes
CN_CONF="${CN_CONFIG_DIR:-${XDG_CONFIG_HOME:-$HOME/.config}/compute-node}/config"
mkdir -p "$(dirname "$CN_CONF")"; touch "$CN_CONF"
{ grep -v '^docker=' "$CN_CONF" || true; [ "$DOCKER" = 1 ] || echo docker=0; } >"$CN_CONF.new" && mv "$CN_CONF.new" "$CN_CONF"

say "SSH config: Include of the generated per-node aliases"
# Migrate the original single-node setup: reuse its HostName/User/Port if none were given.
if [ -z "$HOST" ] && [ -f "$HOME/.ssh/config" ] && grep -q '^# BEGIN wsl-compute$' "$HOME/.ssh/config"; then
  blk="$(sed -n '/^# BEGIN wsl-compute$/,/^# END wsl-compute$/p' "$HOME/.ssh/config")"
  HOST="$(echo "$blk" | awk '$1=="HostName"{print $2; exit}')"
  USER_="$(echo "$blk" | awk '$1=="User"{print $2; exit}')"
  PORT="$(echo "$blk" | awk '$1=="Port"{print $2; exit}')"; PORT="${PORT:-2222}"
  NAME=wsl
  note "migrating the existing 'Host wsl' block ($USER_@$HOST:$PORT) to node 'wsl'"
fi
cnode init
note "$HOME/.ssh/config now starts with: Include ${XDG_CONFIG_HOME:-$HOME/.config}/compute-node/ssh_config"

ADD_RC=0
if [ -n "$HOST" ]; then
  say "Compute node '$NAME' -> $USER_@$HOST:$PORT"
  args=(add "$NAME" --host "$HOST" --user "$USER_" --port "$PORT" --default)
  [ -n "$FP" ] && args+=(--fingerprint "$FP")
  [ "$DOCKER" = 1 ] && [ "$DOCKER_DEFAULT" = 1 ] && args+=(--docker-default)
  cnode "${args[@]}" || ADD_RC=$?
  [ "$ADD_RC" = 0 ] && cnode status "$NAME" || true
fi

FLEET_RC=0
if [ -n "$FLEET_INIT" ]; then
  say "Fleet: create it, with this machine as the admin (holds the CA)"
  fargs=(fleet init "$FLEET_INIT"); [ -n "$FLEET_NAME" ] && fargs+=(--name "$FLEET_NAME"); [ "$FLEET_NOPASS" = 1 ] && fargs+=(--no-passphrase)
  cnode "${fargs[@]}" || FLEET_RC=$?
elif [ -n "$FLEET_JOIN" ]; then
  say "Fleet: join as a control node"
  fargs=(fleet join "$FLEET_JOIN"); [ -n "$FLEET_CA" ] && fargs+=(--ca "$FLEET_CA"); [ -n "$FLEET_NAME" ] && fargs+=(--name "$FLEET_NAME")
  cnode "${fargs[@]}" || FLEET_RC=$?
fi

if [ "$NORULES" = 0 ]; then
  CODEX_DIR="${CODEX_HOME:-$HOME/.codex}"   # Codex reads AGENTS.md, hooks.json and config.toml from here
  HOME_RULES=("$HOME/.claude/CLAUDE.md" "$CODEX_DIR/AGENTS.md")
  is_home_rules() { [ "$1" = "${HOME_RULES[0]}" ] || [ "$1" = "${HOME_RULES[1]}" ]; }
  # the file without the rules block; the pre-0.1 marker name only counts in the default files
  strip_rules() {
    local p=compute-node; is_home_rules "$1" && p='compute-node|wsl-compute'
    awk -v p="$p" '$0 ~ "^<!-- BEGIN (" p ") -->$"{s=1;next} $0 ~ "^<!-- END (" p ") -->$"{s=0;next} !s' "$1"
  }
  if [ "$ONLY_SET" = 1 ]; then
    { grep -vE '^agent_rules(_scope)?=' "$CN_CONF" || true
      for f in ${ONLY[@]+"${ONLY[@]}"}; do echo "agent_rules=$f"; done
      for d in ${SCOPE[@]+"${SCOPE[@]}"}; do echo "agent_rules_scope=$d"; done; } >"$CN_CONF.new" && mv "$CN_CONF.new" "$CN_CONF"
  fi
  ONLY=(); while IFS= read -r f; do [ -n "$f" ] && ONLY+=("$f"); done < <(sed -n 's/^agent_rules=//p' "$CN_CONF")
  SCOPE=(); while IFS= read -r d; do [ -n "$d" ] && SCOPE+=("$d"); done < <(sed -n 's/^agent_rules_scope=//p' "$CN_CONF")
  if [ -n "$HOOK" ]; then
    { grep -v '^agent_rules_hook=' "$CN_CONF" || true; if [ "$HOOK" = 1 ]; then echo agent_rules_hook=1; fi; } >"$CN_CONF.new" && mv "$CN_CONF.new" "$CN_CONF"
  fi
  HOOK=0; [ ${#SCOPE[@]} -gt 0 ] && grep -qx 'agent_rules_hook=1' "$CN_CONF" && HOOK=1
  [ "$HOOK" = 1 ] && [ ! -d "$CODEX_DIR" ] && { note "no $CODEX_DIR: no Codex hook"; HOOK=0; }
  say "Agent rules block (skip with --no-agent-rules)"
  tpl="$SRC/templates/agent-rules.$LANG_.md"
  [ -f "$tpl" ] || { echo "control-setup: missing $tpl" >&2; exit 1; }
  # TARGETS[i] gets the block from TPLS[i]
  TARGETS=(); TPLS=()
  if [ ${#ONLY[@]} -gt 0 ]; then
    for f in "${ONLY[@]}"; do TARGETS+=("$f"); TPLS+=("$tpl"); done
  elif [ ${#SCOPE[@]} -gt 0 ]; then
    for d in "${SCOPE[@]}"; do TARGETS+=("$d/CLAUDE.md"); TPLS+=("$tpl"); done
    if [ -d "$CODEX_DIR" ] && [ "$HOOK" = 0 ]; then
      dirs=""; for d in "${SCOPE[@]}"; do dirs="${dirs:+$dirs, }\`$d\`"; done
      if [ "$LANG_" = zh-CN ]; then line="- 适用范围：仅当工作目录在 $dirs 之内（含子目录）时适用，其他目录下忽略本节。"
      else line="- Scope: these rules apply only when the working directory is inside $dirs (or below); ignore this section everywhere else."; fi
      scoped="$(mktemp)"; awk -v l="$line" '{print} NR==2{print l}' "$tpl" >"$scoped"
      TARGETS+=("${HOME_RULES[1]}"); TPLS+=("$scoped")
    fi
  else
    TARGETS+=("${HOME_RULES[0]}"); TPLS+=("$tpl")
    [ -d "$CODEX_DIR" ] && { TARGETS+=("${HOME_RULES[1]}"); TPLS+=("$tpl"); }
  fi
  for f in ${RULES[@]+"${RULES[@]}"}; do TARGETS+=("$f"); TPLS+=("$tpl"); done
  i=0
  for f in "${TARGETS[@]}"; do
    mkdir -p "$(dirname "$f")"; [ -f "$f" ] || : >"$f"
    body="$(strip_rules "$f")"
    new="$(mktemp)"
    { [ -n "$body" ] && printf '%s\n\n' "$body"; cat "${TPLS[$i]}"; } >"$new"
    if cmp -s "$new" "$f"; then note "unchanged: $f"; else cat "$new" >"$f"; note "updated: $f"; fi
    rm -f "$new"; i=$((i + 1))
  done
  [ -n "${scoped:-}" ] && rm -f "$scoped"
  # --agent-rules-only/-scope: take the block out of the default files it no longer goes to
  if [ $((${#ONLY[@]} + ${#SCOPE[@]})) -gt 0 ]; then
    for f in "${HOME_RULES[@]}"; do
      printf '%s\n' "${TARGETS[@]}" | grep -qxF "$f" && continue
      [ -f "$f" ] && grep -qE '^<!-- BEGIN (compute-node|wsl-compute) -->$' "$f" || continue
      body="$(strip_rules "$f")"
      if [ -n "$body" ]; then printf '%s\n' "$body" >"$f"; else : >"$f"; fi
      note "removed the block from: $f"
    done
  fi
  # Codex hook: added with --agent-rules-hook, removed again when it is off
  hook_cmd="\"$BIN/cnode\" agent-rules-hook"
  if [ "$HOOK" = 1 ]; then
    say "Codex SessionStart hook (rules only inside the scope)"
    mkdir -p "$SHARE"; copy_if_changed "$tpl" "$SHARE/agent-rules.md" 644
    python3 "$SRC/scripts/codex-hook.py" on "$CODEX_DIR" "$hook_cmd" || { warn "Codex hook not installed"; exit 1; }
  elif grep -qF "$hook_cmd" "$CODEX_DIR/hooks.json" 2>/dev/null || grep -qx '# BEGIN compute-node' "$CODEX_DIR/config.toml" 2>/dev/null; then
    say "Codex SessionStart hook: removing"
    if have python3; then python3 "$SRC/scripts/codex-hook.py" off "$CODEX_DIR" "$hook_cmd"
    else warn "python3 missing: remove the cnode agent-rules-hook entry from ~/.codex/hooks.json and the compute-node block from ~/.codex/config.toml by hand"; fi
    rm -f "$SHARE/agent-rules.md"
  fi
fi

echo
echo "Control node ready. Next:"
[ "$FLEET_RC" != 0 ] && echo "  !! the fleet step failed (see above); retry with: cnode fleet ${FLEET_INIT:+init $FLEET_INIT}${FLEET_JOIN:+join $FLEET_JOIN}"
if [ -n "$FLEET_INIT$FLEET_JOIN" ] && [ "$FLEET_RC" = 0 ]; then
  echo "  Fleet: cnode fleet status   (fleet nodes appear by themselves; cnode fleet info prints the join commands)"
elif [ -z "$HOST" ]; then
  echo "  cnode add <name> --host <host> --user <user> --port 2222   (values from the node's join line)"
fi
[ "$ADD_RC" = 3 ] && echo "  the key is not on '$NAME' yet: on the node run  $(cnode key)  then check: cnode status $NAME"
echo "  More nodes:  cnode add <name> --host <host> --user <user>   (asks for the password once)"
echo "  Then, in a project:  wsync && rx nproc && rx nodes"
exit 0
