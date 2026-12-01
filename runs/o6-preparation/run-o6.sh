#!/usr/bin/env bash
# Run from the repository root. Uses only the two lab hosts, their private IPv4s,
# and disposable user-level systemd services. Does not change security groups.
set -euo pipefail
app=${O6_APP_HOST:-se-devops}
client=${O6_CLIENT_HOST:-se-devops2}
app_ip=${O6_APP_IP:-192.168.0.134}
client_ip=${O6_CLIENT_IP:-192.168.0.142}
pre=runs/o6-preparation
runid=lab3-o6-$(date +%Y%m%d-%H%M%S)
plan=32@15s,80@15s,100@15s
unit=$runid-enrolld
work=$(mktemp -d)
cleanup() {
  for h in "$app" "$client"; do
    ssh -o BatchMode=yes -o ConnectTimeout=5 "$h" "systemctl --user stop '$unit.service' '$runid-lbd.service' 2>/dev/null; systemctl --user list-units --all --plain --no-pager '$runid-*'; ss -lntH '( sport = :8080 or sport = :18080 or sport = :18090 )'" || true
  done >"$pre/cleanup.txt" 2>&1
  rm -rf -- "$work"
}
trap cleanup EXIT
for case in o6-local-1 o6-remote-1 o6-remote-2 o6-local-2; do
  [[ ! -e runs/$case ]] || { echo "runs/$case already exists" >&2; exit 1; }
done
for h in "$app" "$client"; do
  ssh -o BatchMode=yes "$h" "mkdir -p '$runid/bin' '$runid/scripts' '$runid/data'"
done
git archive HEAD | tar -xf - -C "$work"
python3 "$pre/build-enrolld.py" "$work/cmd/enrolld/main.go"
(cd "$work" && gofmt -w cmd/enrolld/main.go && make build test) >"$pre/build-test.log" 2>&1
sha256sum "$work"/bin/{enrolld,lbd,loadgen,lab3sum} | awk '{sub(/.*\//,"",$2); print}' >"$pre/binary-sha256.txt"
git rev-parse HEAD >"$pre/source-commit.txt"
for h in "$app" "$client"; do
  rsync -a "$work/bin/" "$h:$runid/bin/"
  rsync -a scripts/run3.sh "$h:$runid/scripts/"
  ssh -o BatchMode=yes "$h" "hostname; uname -srmo; nproc; uptime; timedatectl show -p NTPSynchronized; findmnt -no FSTYPE -T '$runid'" >"$pre/$h-environment.txt"
done
ssh -o BatchMode=yes "$client" "ping -c 6 -n -i 0.2 -W 1 '$app_ip'" >"$pre/lan-ping.txt"
ssh -o BatchMode=yes "$app" bash -s -- "$runid" "$app_ip" "$client_ip" <<'REMOTE'
set -euo pipefail
runid=$1; addr=$2; peer=$3
cd "$HOME/$runid"
systemd-run --user --quiet --collect --unit="$runid-enrolld" -p RuntimeMaxSec=600 -p CPUQuota=25% -p MemoryMax=128M --working-directory="$PWD" \
  /usr/bin/taskset -c 1 "$PWD/bin/enrolld" -addr "$addr:8080" -allow-peers "$addr,$peer" -data "$PWD/data/server" -work 1000000
REMOTE
for n in {1..20}; do
  if ssh -o BatchMode=yes "$app" "curl -fsS -m 2 'http://$app_ip:8080/readyz'"; then break; fi
  sleep 0.3
done
ssh -o BatchMode=yes "$client" "curl -fsS -m 3 'http://$app_ip:8080/readyz'" >"$pre/remote-ready.txt"
ssh -o BatchMode=yes "$app" "curl -fsS -m 3 'http://$app_ip:8080/config'" >"$pre/enrolld-config.json"
ssh -o BatchMode=yes "$app" bash -s -- "$unit" >"$pre/enrolld-cgroup.txt" <<'REMOTE'
set -eu
systemctl --user show "$1" -p ControlGroup -p MainPID -p ActiveState -p CPUQuotaPerSecUSec -p MemoryMax
p=$(systemctl --user show "$1" -p ControlGroup --value)
grep -H . "/sys/fs/cgroup${p}/cpu.max" "/sys/fs/cgroup${p}/memory.max"
pid=$(systemctl --user show "$1" -p MainPID --value)
grep Cpus_allowed_list "/proc/$pid/status"
REMOTE
measure() {
  h=$1; trial=$2
  echo "[$(date -Is)] $trial on $h"
  ssh -o BatchMode=yes "$app" "curl -fsS -m 3 'http://$app_ip:8080/metrics'" >"$pre/$trial-server-before.prom"
  ssh -o BatchMode=yes "$h" bash -s -- "$runid" "$app_ip" "$trial" "$plan" <<'REMOTE'
set -euo pipefail
runid=$1; addr=$2; trial=$3; plan=$4
cd "$HOME/$runid"
mkdir -p "data/$trial"
unit=$runid-lbd
trap 'systemctl --user stop "$unit.service"' EXIT
systemd-run --user --quiet --collect --unit="$unit" -p RuntimeMaxSec=80 --working-directory="$PWD" \
  /usr/bin/taskset -c 0 "$PWD/bin/lbd" -addr 127.0.0.1:18080 -admin 127.0.0.1:18090 -events "data/$trial/lbd-events.csv"
for n in {1..20}; do
  if curl -fsS -m 1 http://127.0.0.1:18090/config >/dev/null 2>&1; then break; fi
  sleep 0.25
done
curl -fsS -m 3 -X POST "http://127.0.0.1:18090/backends?addr=$addr:8080&init=down" >/dev/null
for n in {1..20}; do
  if curl -fsS -m 1 http://127.0.0.1:18080/api/courses/1 >/dev/null 2>&1; then break; fi
  sleep 0.25
done
curl -fsS -m 2 http://127.0.0.1:18080/api/courses/1 >/dev/null
LB=http://127.0.0.1:18090 DATA="data/$trial" scripts/run3.sh "$trial" -url http://127.0.0.1:18080/api/courses/1 -plan "$plan" -arrival poisson -seed 1
REMOTE
  rsync -a "$h:$runid/runs/$trial/" "runs/$trial/"
  ssh -o BatchMode=yes "$app" "curl -fsS -m 3 'http://$app_ip:8080/metrics'" >"$pre/$trial-server-after.prom"
}
measure "$app" o6-local-1
measure "$client" o6-remote-1
measure "$client" o6-remote-2
measure "$app" o6-local-2
printf '%s\n' "$runid" >"$pre/remote-run-directory.txt"
