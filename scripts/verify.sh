#!/usr/bin/env bash
# End-to-end check of the deployment, used for the evidence in docs/evidence.
set -euo pipefail
NS=${1:-grpc-mesh}
hr() { printf '\n=== %s ===\n' "$*"; }

hr "Argo CD applications"
kubectl -n argocd get applications.argoproj.io \
  -o custom-columns=NAME:.metadata.name,SYNC:.status.sync.status,HEALTH:.status.health.status,REVISION:.status.sync.revision

hr "Workloads in ${NS}"
kubectl -n "$NS" get deploy,pods,svc,httproute,pdb,networkpolicy -o wide

hr "Fleet / Cloud Service Mesh state"
gcloud alpha container fleet mesh describe --format='yaml(membershipSpecs,membershipStates)' 2>/dev/null || true

hr "Server: xDS serving mode (from logs)"
grep -m3 'serving mode' <<<"$(kubectl -n "$NS" logs deploy/greeter-server --tail=200)" || true

hr "xDS config received by a server pod (CSDS, via admin port)"
kubectl -n "$NS" port-forward deploy/greeter-server 18080:8080 >/dev/null 2>&1 &
PF=$!
trap 'kill $PF 2>/dev/null' EXIT
sleep 3
grpcurl -plaintext localhost:18080 envoy.service.status.v3.ClientStatusDiscoveryService/FetchClientStatus \
  | grep -E '"(typeUrl|name|clientStatus|version)"' | sort | uniq -c | head -30 || true

hr "Client: last 60 calls, grouped by server pod"
kubectl -n "$NS" logs deploy/greeter-client --tail=60 \
  | grep -o '"served_by":"[^"]*"' | sort | uniq -c

hr "Client: errors in the last 500 lines"
kubectl -n "$NS" logs deploy/greeter-client --tail=500 | grep -c '"level":"ERROR"' || true
