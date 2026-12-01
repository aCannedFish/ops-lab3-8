#!/usr/bin/env bash
# Run in an isolated copy of the repository on a lab host with systemd --user.
# Requires bin/{prometheus,scaler,lbd,enrolld,loadgen,lab3sum}.
set -euo pipefail
case ${1:-} in
  o2-room) slots=4 ;;
  o2-no-room) slots=2 ;;
  *) echo 'o2-room | o2-no-room' >&2; exit 2 ;;
esac
name=$1
[[ ! -e runs/$name && ! -e data/$name ]]
data=$PWD/data/$name
mkdir -p "$data"
touch "$data/targets.json"
if systemctl --user list-units --all --no-legend 'lab3-user-inst-*' | grep -q .; then
  echo 'Another user-unit scaler appears to be running' >&2; exit 1
fi
pids=()
cleanup() {
  if ((${#pids[@]})); then kill "${pids[@]}" 2>/dev/null || :; wait "${pids[@]}" 2>/dev/null || :; fi
  for i in {18301..18304}; do
    systemctl --user stop "lab3-user-inst-$i.service" 2>/dev/null || :
    systemctl --user reset-failed "lab3-user-inst-$i.service" 2>/dev/null || :
  done
}
trap cleanup EXIT
trap 'exit 130' INT TERM
printf '[]\n' >"$data/targets.json"
printf '%s\n' 'global: {scrape_interval: 5s}' 'scrape_configs:' '  - job_name: instances' "    file_sd_configs: [{files: ['$data/targets.json']}]" '  - job_name: lbd' '    scrape_interval: 1s' '    static_configs: [{targets: ["127.0.0.1:18190"]}]' >"$data/prom.yml"
taskset -c 0 bin/prometheus --web.listen-address=127.0.0.1:18191 --config.file="$data/prom.yml" --storage.tsdb.path="$data/tsdb" >"$data/prom.log" 2>&1 & pids+=("$!")
taskset -c 0 bin/lbd -addr 127.0.0.1:18180 -admin 127.0.0.1:18190 -events "$data/lbd-events.csv" >"$data/lbd.log" 2>&1 & pids+=("$!")
for i in {1..40}; do curl -fsS http://127.0.0.1:18190/config >/dev/null 2>&1 && break; sleep .25; done
common=(-user-units -base-port 18301 -data "$data" -admin 127.0.0.1:18192 -lb http://127.0.0.1:18190 -prom http://127.0.0.1:18191)
scaler=(-mode reactive -min 2 -max 4 -target .7 -node-slots "$slots" -node-delay 240s -signal 'avg(rate(cgroup_cpu_usage_seconds_total{job="instances"}[15s])) / ${quota}')
plan=(-url http://127.0.0.1:18180/api/courses/1 -plan '32@120s,32~320@30s,320@300s,320~32@60s,32@120s'); initial=2
taskset -c 0 bin/scaler "${common[@]}" "${scaler[@]}" >"$data/scaler.log" 2>&1 & pids+=("$!")
wait_ready() { curl -fsS --max-time 2 http://127.0.0.1:18192/instances 2>/dev/null | python3 -c 'import json,sys; sys.exit(sum(x["state"] == "ready" for x in json.load(sys.stdin)) < int(sys.argv[1]))' "$initial" 2>/dev/null; }
for i in {1..125}; do wait_ready && break; sleep 1; done
wait_ready || { tail -40 "$data/scaler.log"; exit 1; }
DATA=$data LB=http://127.0.0.1:18190 SCALER=http://127.0.0.1:18192 scripts/run3.sh "$name" "${plan[@]}" -seed 1
for f in scaler.log lbd.log prom.yml iostat.log; do [[ ! -f $data/$f ]] || cp "$data/$f" "runs/$name/$f"; done
findmnt -no SOURCE,FSTYPE -T "$data" >"runs/$name/storage.txt"
for port in {18301..18304}; do
  curl -fsS -m 2 "http://127.0.0.1:$port/metrics" >"$data/metrics-$port.prom" 2>/dev/null && cp "$data/metrics-$port.prom" "runs/$name/" || :
done
