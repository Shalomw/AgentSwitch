#!/usr/bin/env bash
# Installs (or updates) AgentSwitch on this Linux machine for the current user, no root needed (docs/mesh-v0.md §4.1–4.2):
#
#   ~/.local/share/agentswitch/runtime/<stamp>/   a runtime built by build-runtime.sh; `current` points at the one in use
#   ~/.local/bin/agentswitch                      the command, through `current`
#   ~/.config/systemd/user/agentswitch.service    the keeper, started at boot (agentswitch service install)
#
# State stays where the services keep it: ~/.agentswitch (the daemon) and ~/.secret-gate (the gate's keys).
#
# The gate runs as you until it is given an account of its own (docs/gate-simple-v0.md §5): one `sudo …/secret-gate
# system install …`, which this script never runs. At the end it prints where the gate runs and that exact command
# (`agentswitch gate`); with the gate service installed, it prints `system update` when this runtime's gate is newer.
# An update builds the new runtime beside the old one, switches `current`, restarts the service and waits for the
# daemon to answer. Any step after the switch that fails — the unit written again, the restart, the restart started as
# a unit of its own, or the daemon not answering — puts `current` back, and the unit as it was, and starts the old one
# again (review #1069, #1298); `scripts/test-install.sh` makes each fail. The two newest runtimes are kept, and any
# older one a terminal still runs on (its holder).
#
# The terminals outlive the restart (docs/terminal-v0.md §10: each program is held outside the service), so the
# update waits for nothing. (It waited for Dispatch's tasks, asked through `agentswitch tasks`; Dispatch and that
# command are gone since fb6d83e0, review #1069.)
#
#   scripts/install.sh               build, switch, (re)start
#   scripts/install.sh --now         the same (kept for older instructions: there is nothing to wait for)
#   scripts/install.sh --no-service  build and switch only
#
# Run from a terminal that is not held (one opened before terminals were, or with node.json "holdTerminals": false),
# the script is in the service's cgroup: restarting the service would end it with that terminal, before it checked the
# new runtime or went back. Then the restart and what follows run as a unit of their own, AGENTSWITCH_UPDATE_DELAY
# seconds later (default 10), and that terminal ends with the restart.
set -euo pipefail

HERE="$(cd "$(dirname "$0")/.." && pwd)"
REPO="$(cd "$HERE/../.." && pwd)"
SHARE="${XDG_DATA_HOME:-$HOME/.local/share}/agentswitch"
RUNTIMES="$SHARE/runtime"
BIN="$HOME/.local/bin"
# Where `agentswitch service install` writes the unit (daemon/src/keeper/systemd.ts unitPath).
UNIT_FILE="${XDG_CONFIG_HOME:-$HOME/.config}/systemd/user/agentswitch.service"
# Whose cgroup this script is in (scripts/test-install.sh gives another file).
CGROUP="${AGENTSWITCH_INSTALL_CGROUP:-/proc/self/cgroup}"
SERVICE=1
case "${1:-}" in
  --no-service) SERVICE=0 ;;
  --now) ;;
esac

log() { printf '\n==> %s\n' "$*"; }
die() { printf 'error: %s\n' "$*" >&2; exit 1; }
switch() { ln -sfn "$1" "$RUNTIMES/current.new" && mv -T "$RUNTIMES/current.new" "$RUNTIMES/current"; }

# The local port the daemon answers on (node.json may move it).
port() {
  "$RUNTIMES/current/node/bin/node" -e 'try { const s = JSON.parse(require("fs").readFileSync(process.argv[1], "utf8")); console.log(s.ports?.local ?? 4711) } catch { console.log(4711) }' \
    "${AGENTSWITCH_HOME:-$HOME/.agentswitch}/node.json"
}
healthy() {
  local p; p="$(port)"; p="${p:-4711}"
  for _ in $(seq 1 60); do
    curl -fsS -m 2 --noproxy "*" "http://127.0.0.1:$p/healthz" 2>/dev/null | grep -q '"ok":true' && return 0
    sleep 1
  done
  return 1
}

# Once `current` was switched, a step that fails comes here: `current` back to $1 (the runtime before), the unit as it
# was before this update wrote it (when there was one, $2 = 1; one written now for the first time stays, it runs
# whatever `current` is), the service started again on it, and the install ends with an error. A first install has
# nothing to go back to.
back() {
  local previous="$1" had_unit="$2" why="$3"
  [ -n "$previous" ] || die "$why: agentswitch service logs"
  set +e
  log "$why; back to $previous"
  switch "$previous" || { printf 'error: current could not be put back to %s\n' "$previous" >&2; exit 1; }
  if [ "$had_unit" = 1 ]; then
    cp -p "$RUNTIMES/.unit.before" "$UNIT_FILE" || echo "the unit could not be put back: $UNIT_FILE is the new runtime's"
  fi
  rm -f "$RUNTIMES/.unit.before"
  systemctl --user daemon-reload
  if systemctl --user cat agentswitch.service >/dev/null 2>&1; then
    systemctl --user restart agentswitch.service
    healthy && echo "the previous runtime answers again" || echo "the previous runtime does not answer either: agentswitch service logs"
  fi
  exit 1
}

# (Re)start the service on the runtime `current` points at; back to $1 (the one before) when any of it fails or the
# daemon does not answer. Then keep the two newest runtimes, and any other a terminal's holder still runs on.
finish() {
  local previous="$1" had_unit=0
  # The unit as it is, to put back with the runtime before.
  if [ -f "$UNIT_FILE" ]; then cp -p "$UNIT_FILE" "$RUNTIMES/.unit.before" && had_unit=1; fi
  if systemctl --user cat agentswitch.service >/dev/null 2>&1; then
    # The unit is written again first: a newer runtime may write it differently (OOMPolicy, 2026-10-14).
    "$BIN/agentswitch" service install >/dev/null || back "$previous" "$had_unit" "writing the service's unit failed"
    log "restarting the service"
    systemctl --user restart agentswitch.service || back "$previous" "$had_unit" "restarting the service failed"
  else
    log "installing the service"
    "$BIN/agentswitch" service install || back "$previous" "$had_unit" "installing the service failed"
  fi
  if healthy; then
    log "the daemon answers"
  else
    back "$previous" "$had_unit" "the new runtime did not answer within a minute"
  fi
  rm -f "$RUNTIMES/.unit.before"
  # Only the stamped folders (not `current`, not an unfinished `.partial`); oldest first.
  find "$RUNTIMES" -mindepth 1 -maxdepth 1 -type d -regex '.*/[0-9]\{8\}-[0-9]\{6\}-[^/.]*' | sort | head -n -2 | while read -r old; do
    [ "$(basename "$old")" = "$(readlink "$RUNTIMES/current")" ] && continue
    # A terminal opened on it is still held by its holder there (docs/terminal-v0.md §10).
    if pgrep -f -- "$old/" >/dev/null 2>&1; then echo "kept old runtime $(basename "$old"): a terminal still runs on it"; continue; fi
    rm -rf "$old" && echo "removed old runtime $(basename "$old")"
  done
  log "the gate"
  "$BIN/agentswitch" gate || true
  log "done. Next: agentswitch doctor; agentswitch pair"
}

# The second half, as its own unit (see the top).
if [ "${1:-}" = "--finish" ]; then finish "${2:-}"; exit 0; fi

STAMP="$(date -u +%Y%m%d-%H%M%S)-$(git -C "$REPO" rev-parse --short HEAD 2>/dev/null || echo local)"
mkdir -p "$RUNTIMES" "$BIN"
# One install at a time; then what an earlier one left unfinished (a build that was stopped) can go, about a gigabyte
# each. A build that fails now takes its own unfinished folder with it.
exec 9>"$RUNTIMES/.install.lock"
flock -n 9 || die "another install.sh is building in $RUNTIMES"
for left in "$RUNTIMES"/*.partial; do
  [ -e "$left" ] || continue
  rm -rf "$left" && echo "removed an unfinished runtime: $(basename "$left")"
done
trap 'rm -rf "$RUNTIMES/$STAMP.partial"' EXIT
"$HERE/scripts/build-runtime.sh" "$RUNTIMES/$STAMP.partial"
mv "$RUNTIMES/$STAMP.partial" "$RUNTIMES/$STAMP"
trap - EXIT

# The command, the same for every runtime (through `current`): written before the switch, so that after it nothing
# but the steps finish() goes back from can fail.
cat > "$BIN/agentswitch.new" <<'SH'
#!/bin/sh
# AgentSwitch's command (packages/linux/scripts/install.sh): the runtime in use.
R="${AGENTSWITCH_RUNTIME:-${XDG_DATA_HOME:-$HOME/.local/share}/agentswitch/runtime/current}"
exec "$R/node/bin/node" --no-warnings=ExperimentalWarning "$R/daemon/dist/cli.js" "$@"
SH
chmod 755 "$BIN/agentswitch.new"
mv "$BIN/agentswitch.new" "$BIN/agentswitch"
echo "command: $BIN/agentswitch"
case ":$PATH:" in *":$BIN:"*) ;; *) echo "note: $BIN is not on your PATH" ;; esac

PREVIOUS="$(readlink "$RUNTIMES/current" 2>/dev/null || true)"
switch "$STAMP"
log "runtime $RUNTIMES/$STAMP is current${PREVIOUS:+ (was $PREVIOUS)}"

[ "$SERVICE" = 1 ] || { log "done (the service was not restarted)"; exit 0; }
if grep -q '/agentswitch\.service$' "$CGROUP" 2>/dev/null; then
  delay="${AGENTSWITCH_UPDATE_DELAY:-10}"
  unit="agentswitch-update-$STAMP"
  systemd-run --user --quiet --collect --unit "$unit" --on-active="${delay}s" \
    ${AGENTSWITCH_HOME:+--setenv=AGENTSWITCH_HOME="$AGENTSWITCH_HOME"} ${XDG_DATA_HOME:+--setenv=XDG_DATA_HOME="$XDG_DATA_HOME"} \
    "$HERE/scripts/install.sh" --finish "$PREVIOUS" || {
    # Nothing of the service was touched yet: only `current` goes back.
    [ -z "$PREVIOUS" ] || switch "$PREVIOUS"
    die "the restart could not be started as a unit of its own (systemd-run)${PREVIOUS:+; current is $PREVIOUS again}"
  }
  log "run from one of this node's terminals: in ${delay}s the service restarts as $unit, and this terminal ends"
  echo "afterwards: journalctl --user -u $unit; resume the agent's conversation from the Sessions list"
  exit 0
fi
finish "$PREVIOUS"
