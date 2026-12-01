#!/usr/bin/env bash
# O5: run on an isolated lab host. HAProxy may be extracted from a .deb.
set -euo pipefail
proxy=${1:?lbd|haproxy|outlier}; fault=${2:?c1|c3}; name=o5-$proxy-$fault
[[ $proxy == lbd || $proxy == haproxy || $proxy == outlier ]]
[[ $fault == c1 || $fault == c3 ]]
[[ ! -e runs/$name && ! -e data/$name ]]
mkdir -p "runs/$name" "data/$name"
out=$PWD/runs/$name; data=$PWD/data/$name
prefix=lab3-$name
pids=()
cleanup() {
  if ((${#pids[@]})); then kill "${pids[@]}" 2>/dev/null || :; wait "${pids[@]}" 2>/dev/null || :; fi
  for i in {18401..18403}; do
    systemctl --user kill --kill-whom=main -s CONT "$prefix-$i.service" 2>/dev/null || :
    systemctl --user stop "$prefix-$i.service" 2>/dev/null || :
    systemctl --user reset-failed "$prefix-$i.service" 2>/dev/null || :
  done
}
trap cleanup EXIT
trap 'exit 130' INT TERM
start() {
  systemd-run --user --quiet --collect --unit="$prefix-$1" -p CPUQuota=25% -p MemoryMax=128M -p RuntimeMaxSec=160 \
    /usr/bin/taskset -c 1 "$PWD/bin/enrolld" -addr "127.0.0.1:$1" -data "$data/$1" -work 1000000 -drain-delay 0s
}
for i in {18401..18403}; do start "$i"; done
if [[ $proxy == haproxy ]]; then
  hp=${HAPROXY:-haproxy}
  tee "$out/haproxy.cfg" >/dev/null <<'CFG'
global
    log stdout format raw local0
defaults
    log global
    mode http
    timeout connect 500ms
    timeout client 2s
    timeout server 2s
    timeout check 500ms
frontend traffic
    bind 127.0.0.1:18480
    default_backend apps
frontend observation
    bind 127.0.0.1:18490
    stats enable
    stats uri /stats
backend apps
    balance roundrobin
    option log-health-checks
    option httpchk GET /readyz
    http-check expect status 200
    default-server inter 1s fall 3 rise 2
    server s1 127.0.0.1:18401 check
    server s2 127.0.0.1:18402 check
    server s3 127.0.0.1:18403 check
CFG
  "$hp" -v >"$out/proxy-version.txt"
  "$hp" -c -f "$out/haproxy.cfg" >"$out/config-check.txt"
  taskset -c 0 "$hp" -db -f "$out/haproxy.cfg" >"$out/proxy.log" 2>&1 & pids+=("$!")
else
  flags=(); [[ $proxy != outlier ]] || flags=(-outlier)
  taskset -c 0 bin/lbd -addr 127.0.0.1:18480 -admin 127.0.0.1:18490 -events "$out/lbd-events.csv" \
    -backends 127.0.0.1:18401,127.0.0.1:18402,127.0.0.1:18403 "${flags[@]}" >"$out/proxy.log" 2>&1 & pids+=("$!")
fi
for i in {18401..18403}; do
  for j in {1..20}; do curl -fsS -m 1 "http://127.0.0.1:$i/readyz" >/dev/null 2>&1 && break; sleep .25; done
  curl -fsS -m 1 "http://127.0.0.1:$i/config" >"$out/backend-$i.json"
done
sleep 2
curl -fsS -m 2 http://127.0.0.1:18480/api/courses/1 >/dev/null
if [[ $proxy != haproxy ]]; then curl -fsS http://127.0.0.1:18490/config >"$out/lbd-config.json"; fi
plan=160@90s
printf 'date=%s\nproxy=%s\nfault=%s\nplan=%s\n' "$(date -Is)" "$proxy" "$fault" "$plan" >"$out/meta.txt"
printf 'unix_ms,time,action,target\n' >"$out/marks.csv"
mark() { printf '%s,%s,%s,127.0.0.1:%s\n' "$(date +%s%3N)" "$(date +%H:%M:%S.%3N)" "$1" "$2" >>"$out/marks.csv"; }
metrics() {
  for i in {18401..18403}; do curl -fsS -m 1 "http://127.0.0.1:$i/metrics" >"$out/$1-$i.prom"; done
}
if [[ $proxy == haproxy ]]; then
  (
    while :; do
      ts=$(date +%s%3N)
      curl -fsS -m 1 'http://127.0.0.1:18490/stats;csv' | awk -F, -v ts="$ts" '$1=="apps" && $2~/^s[123]$/ {print ts "," $2 "," $18 "," $37 "," $38}'
      sleep .25
    done
  ) >"$out/haproxy-state.csv" & pids+=("$!")
fi
(
  sleep 15
  if [[ $fault == c1 ]]; then
    mark kill 18401; systemctl --user kill --kill-whom=main -s KILL "$prefix-18401.service"
    sleep 12
    mark restart 18401; start 18401
    sleep 14
    mark pause 18402; systemctl --user kill --kill-whom=main -s STOP "$prefix-18402.service"
    sleep 20
    mark resume 18402; systemctl --user kill --kill-whom=main -s CONT "$prefix-18402.service"
  else
    metrics before
    mark slow 18401; systemctl --user set-property --runtime "$prefix-18401.service" CPUQuota=13%
    sleep 50
    metrics slow
    mark restore 18401; systemctl --user set-property --runtime "$prefix-18401.service" CPUQuota=25%
  fi
) >"$out/injection.log" 2>&1 & injection=$!; pids+=("$injection")
taskset -c 0 bin/loadgen -url http://127.0.0.1:18480/api/courses/1 -plan "$plan" -seed 1 -stop-below 0 -slo 200ms -out "$out/steps.csv" -timeline "$out/timeline.csv" 2>&1 | tee "$out/loadgen.log"
wait "$injection"
bin/lab3sum -dir "$out" >"$out/summary.md"
