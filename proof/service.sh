#!/usr/bin/env bash
# usage: service.sh <before|hops|no-restart|plugin> <packed fix>
source "$(dirname "$0")/common.sh"
CASE=$1; TGZ=$2; NEXT="${NEXT_VERSION:?}"; BASE=2026.12.20
FIX_VERSION="$(tar -xOf "$TGZ" package/package.json | jq -r .version)"
echo "packed fix: $(tar -xOf "$TGZ" package/dist/build-info.json | jq -c .)"
echo "sha256: $(sha256sum < "$TGZ" | cut -d' ' -f1)"; echo "node $(node --version), npm $(npm --version), $(. /etc/os-release; echo "$PRETTY_NAME")"
user_manager
install() { npm install -g "$1" > "$WORK/npm.log" 2>&1; echo "npm install -g $1: exit $?" | clean; }

case "$CASE" in
  before)
    say "openclaw@$BASE as published, serving under systemd"
    install "openclaw@$BASE"; start_service; seed; state
    say "the published updater, with the variable missing from this shell"
    update unset --tag "$NEXT" --yes; state
    ;;
  hops)
    say "T: openclaw@$BASE as published, serving under systemd"
    install "openclaw@$BASE"; start_service; seed; state
    say "T to T+1: the published updater installs the packed fix"
    update set --tag "file:$TGZ" --yes; wait_ready; state
    say "the fixed updater, with the variable missing from this shell"
    update unset --tag "$NEXT" --yes
    update unset --channel beta --yes
    update unset --tag "$FIX_VERSION" --yes
    update unset --tag "file:$TGZ" --yes
    echo; echo "MY_GW_TOKEN: not set in this shell"; echo "\$ openclaw update --tag $NEXT   (in a terminal, without --yes)"
    timeout 120 script -qec "env -u MY_GW_TOKEN openclaw update --tag $NEXT" /dev/null < <(sleep 60) | tr -d '\r' | clean; echo "exit code: ${PIPESTATUS[0]}"
    state
    say "T+1 to T+2: the fixed updater installs $NEXT"
    update set --tag "$NEXT" --yes; wait_ready; state
    ;;
  no-restart)
    say "the packed fix, serving under systemd"
    install "$TGZ"; start_service; seed; state
    say "prepare $NEXT without a restart, with the variable missing from this shell"
    update unset --tag "$NEXT" --yes --no-restart; state
    say "the next start of the service activates it"
    systemctl --user restart "$UNIT"; sleep 5; wait_ready
    for _ in $(seq 1 240); do [ "$(jq -r .phase "$(find "$STATE" -maxdepth 4 -name .trial | head -1)" 2>/dev/null)" = committed ] && break; sleep 0.5; done
    state; oct update status 2>&1 | clean | head -30
    ;;
  plugin)
    say "the packed fix, serving under systemd, with a plugin from npm"
    install "$TGZ"
    for v in 1.0.0 1.0.1; do
      d="$WORK/plugin-$v/package"; mkdir -p "$d"
      printf '{"name":"openclaw-proof-notes","version":"%s","type":"module","files":["index.js","openclaw.plugin.json"],"openclaw":{"extensions":["./index.js"],"compat":{"pluginApi":">=2026.3.24-beta.2","minGatewayVersion":"2026.3.24-beta.2"}}}\n' "$v" > "$d/package.json"
      printf '{"id":"proof-notes","name":"Proof Notes","version":"%s","description":"Logs its version. Used to test plugin updates.","configSchema":{"type":"object","additionalProperties":false,"properties":{}}}\n' "$v" > "$d/openclaw.plugin.json"
      printf 'export default { id: "proof-notes", name: "Proof Notes", register(api) { api.logger.info("proof-notes %s loaded"); } };\n' "$v" > "$d/index.js"
      tar -czf "$WORK/openclaw-proof-notes-$v.tgz" -C "$WORK/plugin-$v" package
    done
    registry() {
      [ -n "${REGISTRY_PID:-}" ] && { kill "$REGISTRY_PID"; wait "$REGISTRY_PID" 2>/dev/null; }
      OPENCLAW_NPM_REGISTRY_PORT=4873 OPENCLAW_NPM_REGISTRY_UPSTREAM=https://registry.npmjs.org \
        node source/scripts/e2e/lib/plugins/npm-registry-server.mjs "$WORK/registry-port" "$@" > "$WORK/registry.log" 2>&1 & REGISTRY_PID=$!
      for _ in $(seq 1 50); do curl -fs -m 1 http://127.0.0.1:4873/openclaw-proof-notes > /dev/null && return 0; sleep 0.2; done
      echo "the registry did not start"; cat "$WORK/registry.log"; exit 1
    }
    trap 'kill "${REGISTRY_PID:-0}" 2>/dev/null' EXIT
    loaded() { journalctl --user -u "$UNIT" --no-pager -o cat | grep -oE "proof-notes [0-9.]+ loaded" | tail -1; }
    export npm_config_registry=http://127.0.0.1:4873/
    one=(openclaw-proof-notes 1.0.0 "$WORK/openclaw-proof-notes-1.0.0.tgz")
    registry "${one[@]}"; start_service; seed
    echo "\$ openclaw plugins install npm:openclaw-proof-notes --force --accept-capabilities"
    oct plugins install npm:openclaw-proof-notes --force --accept-capabilities 2>&1 | clean | tail -3
    sleep 5; wait_ready; echo "last load in the service log: $(loaded)"
    registry "${one[@]}" openclaw-proof-notes 1.0.1 "$WORK/openclaw-proof-notes-1.0.1.tgz"; echo "the registry now also has openclaw-proof-notes 1.0.1"
    state
    say "already current, but a plugin has an update, with the variable missing from this shell"
    update unset --tag "$FIX_VERSION" --yes; echo "last load in the service log: $(loaded)"; state
    say "the restart the message asks for"
    oct gateway restart 2>&1 | clean | tail -3; wait_ready; echo "last load in the service log: $(loaded)"; state
    ;;
  *) echo "unknown case: $CASE"; exit 2 ;;
esac
