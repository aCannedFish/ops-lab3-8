#!/usr/bin/env bash
# On lab host in isolated directory with kind, kubectl, metrics.yaml, and bin/.
set -euo pipefail
export KUBECONFIG=$PWD/kubeconfig
k=./kubectl
name=lab3-o4
out=$PWD/runs/o4-hpa
[[ ! -e $out ]]
mkdir -p "$out"
cleanup() {
  if [[ ${sampler:-} ]]; then kill "$sampler" 2>/dev/null || :; wait "$sampler" 2>/dev/null || :; fi
  ./kind delete cluster --name "$name" >"$out/cleanup.log" 2>&1
}
trap cleanup EXIT
trap 'exit 130' INT TERM
cp deploy/o4-kubernetes.yml "$out/"
./kind version >"$out/versions.txt"
$k version >>"$out/versions.txt"
$k get nodes -o wide >"$out/nodes.txt"
docker build --provenance=false --sbom=false -t lab3-enrolld:o4 -f deploy/o4.Dockerfile .
docker save --platform linux/amd64 lab3-enrolld:o4 registry.k8s.io/metrics-server/metrics-server:v0.8.0 |
  docker exec -i "$name-control-plane" ctr --namespace=k8s.io images import --platform linux/amd64 -
# The isolated kind kubelet uses a serving cert not signed by the metrics-server trust root.
awk '/- --metric-resolution=/{print "        - --kubelet-insecure-tls"} {print}' metrics.yaml >"$out/metrics-config.yml"
$k apply -f "$out/metrics-config.yml"
$k -n kube-system rollout status deploy/metrics-server --timeout=120s
$k create namespace "$name"
$k -n "$name" apply -f deploy/o4-kubernetes.yml
$k -n "$name" rollout status deploy/enrolld --timeout=150s
for i in {1..24}; do
  if $k -n "$name" get hpa enrolld -o jsonpath='{.status.currentMetrics[0].resource.current.averageUtilization}' 2>/dev/null | grep -q '^[0-9]'; then break; fi
  sleep 5
done
$k -n "$name" get hpa enrolld -o json >"$out/hpa-initial.json"
python3 - "$out/hpa-initial.json" <<'PY'
import json,sys
assert json.load(open(sys.argv[1]))['status']['currentMetrics'][0]['resource']['current']['averageUtilization'] >= 0
PY
ip=$(docker inspect -f '{{range .NetworkSettings.Networks}}{{.IPAddress}}{{end}}' "$name-control-plane")
url="http://$ip:30080/api/courses/1"
curl -fsS -m 5 "$url" >"$out/ready-response.txt"
plan='32@120s,32~320@30s,320@300s,320~32@60s,32@120s'
printf 'started=%s\nurl=%s\nplan=%s\nseed=1\nkeepalive=off\n' "$(date -Is)" "$url" "$plan" >"$out/meta.txt"
(
  printf 'unix_ms\tcurrent\tdesired\tcpu_pct\tready_pods\n'
  while sleep 5; do
    ts=$(date +%s%3N)
    h=$($k -n "$name" get hpa enrolld -o jsonpath='{.status.currentReplicas}{"\t"}{.status.desiredReplicas}{"\t"}{.status.currentMetrics[0].resource.current.averageUtilization}')
    r=$($k -n "$name" get deployment enrolld -o jsonpath='{.status.readyReplicas}')
    printf '%s\t%s\t%s\n' "$ts" "$h" "$r"
  done
) >"$out/hpa-timeline.tsv" & sampler=$!
taskset -c 0 bin/loadgen -url "$url" -plan "$plan" -no-keepalive -seed 1 -stop-below 0 -slo 200ms -out "$out/steps.csv" -timeline "$out/timeline.csv" 2>&1 | tee "$out/loadgen.log"
$k -n "$name" get events -o json >"$out/events.json"
$k -n "$name" get pods -o json >"$out/pods.json"
$k -n "$name" get hpa enrolld -o json >"$out/hpa-final.json"
$k -n "$name" describe hpa enrolld >"$out/hpa-describe.txt"
bin/lab3sum -dir "$out" >"$out/summary.md"
