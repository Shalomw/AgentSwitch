#!/usr/bin/env bash
# install.sh's update, each step after the switch made to fail (review #1069, #1298): `current` and the unit go back to
# what they were and the runtime before is started again. Offline and in a throw-away folder: install.sh is copied
# beside a build-runtime.sh that makes a stand-in runtime, and systemctl, systemd-run and curl are stand-ins that
# write down what they were asked. Nothing of this machine's own service or runtimes is touched.
#
#   packages/linux/scripts/test-install.sh
#
# On a Mac (no GNU mv -T, head -n -2, flock) small stand-ins for those come first on PATH.
set -euo pipefail

SRC="$(cd "$(dirname "$0")" && pwd)/install.sh"
ROOT="$(mktemp -d "${TMPDIR:-/tmp}/agentswitch-test-install.XXXXXX")"
trap 'rm -rf "$ROOT"' EXIT
failures=0
mark=0

# A fresh world: $W/repo/packages/linux/scripts/install.sh, a home, stand-ins on PATH.
world() {
  W="$ROOT/$1"
  mkdir -p "$W/repo/packages/linux/scripts" "$W/home" "$W/stubs" "$W/state"
  cp "$SRC" "$W/repo/packages/linux/scripts/install.sh"
  echo 0 > "$W/state/generation"

  # Each build is the next generation; its node says which one it is (by the folder it runs from).
  cat > "$W/repo/packages/linux/scripts/build-runtime.sh" <<'SH'
#!/usr/bin/env bash
set -euo pipefail
mkdir -p "$1/node/bin" "$1/daemon/dist"
cat "$STATE/generation" > "$1/generation"
cat > "$1/node/bin/node" <<'NODE'
#!/usr/bin/env bash
gen="$(cat "$(dirname "$0")/../../generation")"
if [ "$1" = "-e" ]; then echo 4711; exit 0; fi
shift 2   # --no-warnings=… cli.js
case "$1 ${2:-}" in
  "service install")
    mkdir -p "$(dirname "$UNIT_FILE")"
    echo "unit written by generation $gen" > "$UNIT_FILE"
    if [ "$FAIL" = install ] && [ "$gen" = "$FAIL_GEN" ]; then exit 21; fi
    # enable --now: started on what `current` is.
    echo "$gen" > "$STATE/running"; exit 0 ;;
  "gate ") exit 0 ;;
esac
exit 0
NODE
chmod 755 "$1/node/bin/node"
SH
  chmod 755 "$W/repo/packages/linux/scripts/build-runtime.sh"

  cat > "$W/stubs/date" <<'SH'
#!/usr/bin/env bash
n=$(( $(cat "$STATE/generation") + 1 )); echo "$n" > "$STATE/generation"
printf '20260101-0000%02d\n' "$n"
SH
  cat > "$W/stubs/systemctl" <<'SH'
#!/usr/bin/env bash
echo "systemctl $*" >> "$STATE/calls"
current_gen() { cat "$RUNTIMES/current/generation"; }
case "$2" in
  cat) [ -f "$UNIT_FILE" ] ;;
  restart)
    if [ "$FAIL" = restart ] && [ "$(current_gen)" = "$FAIL_GEN" ]; then exit 22; fi
    current_gen > "$STATE/running" ;;
  *) exit 0 ;;
esac
SH
  cat > "$W/stubs/systemd-run" <<'SH'
#!/usr/bin/env bash
echo "systemd-run $*" >> "$STATE/calls"
[ "$FAIL" != run ] || exit 23
SH
  # The daemon answers unless what runs is the generation told not to.
  cat > "$W/stubs/curl" <<'SH'
#!/usr/bin/env bash
[ -f "$STATE/running" ] || exit 7
if [ "$FAIL" = health ] && [ "$(cat "$STATE/running")" = "$FAIL_GEN" ]; then exit 7; fi
echo '{"ok":true}'
SH
  printf '#!/bin/sh\nexit 0\n' > "$W/stubs/sleep"
  printf '#!/bin/sh\nexit 1\n' > "$W/stubs/pgrep"
  printf '#!/bin/sh\nexit 1\n' > "$W/stubs/git"
  if [ "$(uname)" = Darwin ]; then
    printf '#!/bin/sh\nexit 0\n' > "$W/stubs/flock"
    cat > "$W/stubs/mv" <<'SH'
#!/bin/sh
if [ "$1" = "-T" ]; then exec perl -e 'rename($ARGV[0], $ARGV[1]) or die "mv: $!\n"' "$2" "$3"; fi
exec /bin/mv "$@"
SH
    cat > "$W/stubs/head" <<'SH'
#!/bin/sh
if [ "$1" = "-n" ] && [ "${2#-}" != "$2" ]; then exec perl -e 'my @l = <STDIN>; print @l[0 .. $#l - '"${2#-}"']'; fi
exec /usr/bin/head "$@"
SH
  fi
  chmod 755 "$W/stubs/"*
}

# install.sh in the world, with FAIL=<step> for generation FAIL_GEN; its exit status in $status.
run() {
  local fail="$1" gen="$2"; shift 2
  set +e
  env -i HOME="$W/home" PATH="$W/stubs:/usr/bin:/bin" XDG_DATA_HOME="$W/home/.local/share" XDG_CONFIG_HOME="$W/home/.config" \
    STATE="$W/state" RUNTIMES="$W/home/.local/share/agentswitch/runtime" UNIT_FILE="$W/home/.config/systemd/user/agentswitch.service" \
    FAIL="$fail" FAIL_GEN="$gen" AGENTSWITCH_INSTALL_CGROUP="$W/state/cgroup" \
    bash "$W/repo/packages/linux/scripts/install.sh" "$@" > "$W/state/out" 2>&1
  status=$?
  set -e
}

current() { cat "$W/home/.local/share/agentswitch/runtime/current/generation"; }
unit() { cat "$W/home/.config/systemd/user/agentswitch.service"; }
running() { cat "$W/state/running"; }
expect() {   # what, got, wanted
  if [ "$2" = "$3" ]; then echo "  ok   $1"; else echo "  FAIL $1: got '$2', wanted '$3'"; failures=$((failures + 1)); fi
}
show() { [ "$failures" = "$mark" ] || sed 's/^/    | /' "$W/state/out"; }

# Generation 1 installed and answering; then generation 2 with `$1` failing.
update_failing() {
  mark=$failures
  world "$1"
  run none 0
  expect "first install" "$status/$(current)/$(running)/$(unit)" "0/1/1/unit written by generation 1"
  [ "$1" != run ] || echo "0::/user.slice/user@1000.service/app.slice/agentswitch.service" > "$W/state/cgroup"
  : > "$W/state/calls"
  run "$1" 2
}

echo "an update whose new unit cannot be written"
update_failing install
expect "fails" "$status" 1
expect "current is the runtime before" "$(current)" 1
expect "the unit is the one before" "$(unit)" "unit written by generation 1"
expect "the runtime before runs" "$(running)" 1
show

echo "an update whose restart fails"
update_failing restart
expect "fails" "$status" 1
expect "current is the runtime before" "$(current)" 1
expect "the unit is the one before" "$(unit)" "unit written by generation 1"
expect "the runtime before runs" "$(running)" 1
show

echo "an update from one of the node's terminals whose systemd-run fails"
update_failing run
expect "fails" "$status" 1
expect "current is the runtime before" "$(current)" 1
expect "the unit is untouched" "$(unit)" "unit written by generation 1"
expect "the service was not restarted" "$(grep -c 'restart' "$W/state/calls" || true)" 0
show

echo "an update whose daemon does not answer"
update_failing health
expect "fails" "$status" 1
expect "current is the runtime before" "$(current)" 1
expect "the unit is the one before" "$(unit)" "unit written by generation 1"
expect "the runtime before runs" "$(running)" 1
show

echo "an update that goes through"
update_failing none
expect "succeeds" "$status" 0
expect "current is the new runtime" "$(current)" 2
expect "the unit is the new one" "$(unit)" "unit written by generation 2"
expect "the new runtime runs" "$(running)" 2
expect "nothing kept to put back" "$(ls -A "$W/home/.local/share/agentswitch/runtime" | grep -c unit.before || true)" 0
show

echo "a first install whose service cannot be installed"
mark=$failures
world first
run install 1
expect "fails" "$status" 1
expect "says why" "$(grep -c 'installing the service failed' "$W/state/out" || true)" 1
show

[ "$failures" = 0 ] && echo "all passed" || { echo "$failures failed"; exit 1; }
