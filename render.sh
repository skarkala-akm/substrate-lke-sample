#!/usr/bin/env bash
# Vendors Substrate v1.0.1's install manifests into upstream/, images pinned by digest.
# Usage: render.sh <substrate checkout at v1.0.1>
set -euo pipefail
SRC=$1/manifests/ate-install; OUT=$(cd "$(dirname "$0")" && pwd)/upstream
R=ghcr.io/agent-substrate/substrate; V=v1.0.1
declare -A DIGEST=(
  [ateapi]=sha256:5d9f6da2e1446766a48908764891cc3c66cc6ff657279415c0d3839d5e9476ee
  [atecontroller]=sha256:b63519a821f4c702a689caf5b1ff549a8d6134ac3da94def30c71f914a70d614
  [ate-idp-server]=sha256:5d9302255998a3f376cbea8d8860488d20b6c030417c0c3ea7fba53a67f2c9f7
  [atelet]=sha256:f6707957b470d8a8529e65a4ec3eb1ad5182a607b313b6b1628c7fe6c0e5a9e6
  [atenet]=sha256:ccfa3265be2f45d5ffa7d86ffbe32fa0976426eb1fe1bb28dffbce451c1ea5d7
  [objectstore-plugin]=sha256:311cc9cfb9ee8c344f3ebc3e4d5cafb88468840023b62d1c47c6338ed32b0352
  [podcertcontroller]=sha256:46aa01a624053c23080da41ea37937afc5b544cecf77088ab2196b4ffb734b4f
  [envoy-dataplane]=sha256:6f59332e4e45da4b1600cf1f0c2104c595d875b661be86b4b8c5b16603ad8191
)
FILES=(generated/ate.dev_csidriverconfigs.yaml generated/ate.dev_sandboxconfigs.yaml
  generated/ate.dev_workerpools.yaml generated/role.yaml sandboxconfig-validation.yaml sandboxconfig-gvisor.yaml
  pod-certificate-controller.yaml ate-otel-config.yaml postgres/postgres.yaml ate-api-server.yaml
  ate-idp-server.yaml ate-controller.yaml atelet.yaml atenet-router.yaml ate-system-networkpolicies.yaml
  atenet-egress.yaml)
mkdir -p "$OUT"
for f in "${FILES[@]}"; do
  args=()
  for name in "${!DIGEST[@]}"; do
    args+=(-e "s|ko://go.ate.dev/substrate/cmd/$name\$|$R/$name:$V@${DIGEST[$name]}|")
  done
  sed "${args[@]}" -e "s|\${ENVOY_DATAPLANE_IMAGE}|$R/envoy-dataplane:$V@${DIGEST[envoy-dataplane]}|" \
      -e '/#ATE_EGRESS_INJECT_FLAGS/d' "$SRC/$f" > "$OUT/$(basename "$f")"
done
cp "$1/pkg/postgressetup/setup.sql" "$OUT/setup.sql"
! grep -n 'image: *\(ko://\|\${\)' "$OUT"/*.yaml
