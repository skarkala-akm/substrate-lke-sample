#!/usr/bin/env bash
# Creates the probe actor through Substrate's API (kubectl ate), then calls it through atenet-router
# from the sample client, which presents its pod certificate. Needs KUBECONFIG and kubectl-ate v1.0.1.
set -euo pipefail
cd "$(dirname "$0")"
kubectl ate get atespace demo >/dev/null 2>&1 || kubectl ate create atespace demo
kubectl ate get actor-template probe -a demo >/dev/null 2>&1 || kubectl ate create actor-template -f template.yaml
echo "waiting for the golden snapshot"
until [ -n "$(kubectl ate get actor-template probe -a demo -o json | jq -r '.status.goldenSnapshotStatus.goldenTag.name // empty')" ]; do sleep 5; done
kubectl ate get actor probe-1 -a demo >/dev/null 2>&1 || {
  kubectl ate create actor probe-1 --template probe -a demo
  kubectl ate create egress-policy probe-1 -a demo -f egress.yaml
}
call() {
  kubectl -n sample-client exec deploy/router-client -- curl -sS -m 60 -w " [%{http_code}, %{time_total}s]\n" \
    --cacert /var/run/ate/ca.crt --cert /var/run/ate/credential-bundle.pem --key /var/run/ate/credential-bundle.pem \
    -H "ate-target-actor: demo/probe-1" "https://atenet-router.ate-system.svc$1"
}
kubectl ate suspend actor probe-1 -a demo >/dev/null 2>&1 || true
echo "cold (resumes the suspended actor):"; call /
echo "warm:"; call /
