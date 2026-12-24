# Shared helpers: one OpenClaw Gateway as a real systemd user service on a throwaway runner.
# The token variable MY_GW_TOKEN reaches the service through a systemd drop-in only.
set -uo pipefail
export XDG_RUNTIME_DIR="/run/user/$(id -u)" DBUS_SESSION_BUS_ADDRESS="unix:path=/run/user/$(id -u)/bus"
export npm_config_prefix="$HOME/npm" npm_config_update_notifier=false npm_config_fund=false npm_config_audit=false NO_COLOR=1
export PATH="$HOME/npm/bin:$PATH"
STATE="$HOME/.openclaw"; UNIT=openclaw-gateway.service; PORT=18789
UNIT_FILE="$HOME/.config/systemd/user/$UNIT"; WORK="${RUNNER_TEMP:-/tmp}/proof"; mkdir -p "$WORK"
TOKEN="$(openssl rand -hex 16)"; echo "::add-mask::$TOKEN"
OC=(openclaw)

say() { printf '\n=== %s\n' "$*"; }
clean() { sed -E "s#$TOKEN#<token>#g; s#$HOME#~#g; s#${RUNNER_TEMP:-/nowhere}#<tmp>#g"; }
oc() { env -u MY_GW_TOKEN "${OC[@]}" "$@"; }
oct() { MY_GW_TOKEN="$TOKEN" "${OC[@]}" "$@"; }
pid() { systemctl --user show "$UNIT" -p MainPID --value; }

user_manager() {
  sudo loginctl enable-linger "$(id -un)"
  sudo systemctl start "user@$(id -u).service"
  systemctl --user show-environment > /dev/null && echo "systemd $(systemctl --version | awk 'NR==1{print $2}') user manager is up"
}

wait_ready() {
  for _ in $(seq 1 480); do
    [ "$(curl -s -m 2 -o /dev/null -w '%{http_code}' "http://127.0.0.1:$PORT/readyz")" = 200 ] && return 0
    sleep 0.5
  done
  echo "the Gateway did not become ready"; journalctl --user -u "$UNIT" -n 60 --no-pager | clean; return 1
}

start_service() {
  mkdir -p "$STATE" "$UNIT_FILE.d"
  cat > "$STATE/openclaw.json" <<JSON
{
  "gateway": {
    "mode": "local",
    "bind": "loopback",
    "port": $PORT,
    "controlUi": { "enabled": false },
    "auth": { "mode": "token", "token": "\${MY_GW_TOKEN}" }
  },
  "update": { "checkOnStart": false }
}
JSON
  printf '[Service]\nEnvironment=MY_GW_TOKEN=%s\n' "$TOKEN" > "$UNIT_FILE.d/token.conf"; chmod 600 "$UNIT_FILE.d/token.conf"
  oct gateway install > "$WORK/install.log" 2>&1; local code=$?
  echo "openclaw gateway install: exit $code"; [ "$code" = 0 ] || clean < "$WORK/install.log"
  wait_ready || exit 1
}

seed() {
  mkdir -p "$STATE/workspace"; echo "kept across updates" > "$STATE/workspace/proof-note.md"
  oct cron add --name survivor --every 24h --system-event "still here" --disabled --json > "$WORK/cron.log" 2>&1; echo "seeded a cron job (exit $?) and a workspace note"
}

state() {
  echo "-- state"
  echo "command line: $(oc --version 2>/dev/null)"
  echo "service: $(systemctl --user show "$UNIT" -p ActiveState -p SubState -p MainPID -p NRestarts | paste -sd' ')"
  echo "running Gateway: $(oct gateway status --json 2>/dev/null | node -e 'let s="";process.stdin.on("data",d=>s+=d).on("end",()=>{try{const j=JSON.parse(s.slice(s.indexOf("{")));console.log(JSON.stringify({version:j.gateway?.version,rpc:j.rpc?.ok}))}catch(e){console.log("unreadable")}})')"
  echo "health: $(curl -s -m 5 -o /dev/null -w '%{http_code}' "http://127.0.0.1:$PORT/healthz"), ready: $(curl -s -m 5 -o /dev/null -w '%{http_code}' "http://127.0.0.1:$PORT/readyz")"
  local trial; trial="$(find "$STATE" -maxdepth 4 -name .trial 2>/dev/null | head -1)"
  if [ -n "$trial" ]; then echo "trial: $(jq -c '{phase, version, outcome: (.outcome // {} | {status, buildId, reason} | with_entries(select(.value != null)))}' "$trial")"; else echo "trial: none"; fi
  local releases; releases="$(find "$STATE" -maxdepth 3 -type d -name releases | head -1)"
  echo "release folders: $( [ -n "$releases" ] && find "$releases" -mindepth 1 -maxdepth 1 -type d | wc -l || echo 0)"
  echo "saved update config: $(jq -c .update "$STATE/openclaw.json")"
  echo "state database: user_version $(sqlite3 "file:$STATE/state/openclaw.sqlite?mode=ro" 'PRAGMA user_version'), quick_check $(sqlite3 "file:$STATE/state/openclaw.sqlite?mode=ro" 'PRAGMA quick_check')"
  echo "cron job: $(oct cron list --all --json 2>/dev/null | node -e 'let s="";process.stdin.on("data",d=>s+=d).on("end",()=>{try{const j=JSON.parse(s.slice(s.indexOf("{")));const x=(j.jobs??[]).find(x=>x.name==="survivor");console.log(x?x.name+", "+(x.payload?.text??x.payload?.message)+", "+(x.enabled?"on":"off"):"missing")}catch(e){console.log("unreadable")}})')"
  echo "workspace note: $(sha256sum < "$STATE/workspace/proof-note.md" 2>/dev/null | cut -c1-16)"
  echo "service unit: $(sha256sum < "$UNIT_FILE" | cut -c1-16), token drop-in: $(sha256sum < "$UNIT_FILE.d/token.conf" | cut -c1-16)"
}

update() {
  local mode=$1 before pid_before started code; shift
  echo; [ "$mode" = set ] && echo "MY_GW_TOKEN: set in this shell" || echo "MY_GW_TOKEN: not set in this shell"
  echo "\$ openclaw update $*" | clean
  before="$(sha256sum < "$STATE/openclaw.json")"; pid_before="$(pid)"; started="$(date +%s)"
  if [ "$mode" = set ]; then oct update "$@" > "$WORK/update.log" 2>&1; else oc update "$@" > "$WORK/update.log" 2>&1; fi
  code=$?; clean < "$WORK/update.log"; echo "exit code: $code ($(($(date +%s) - started)) s)"
  [ "$before" = "$(sha256sum < "$STATE/openclaw.json")" ] && echo "openclaw.json: unchanged" || echo "openclaw.json: changed"
  [ "$pid_before" = "$(pid)" ] && echo "service process: same" || echo "service process: replaced"
}
