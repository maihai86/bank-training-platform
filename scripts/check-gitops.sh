#!/usr/bin/env bash
# Render mọi overlay và kiểm schema. CRD không có schema sẵn thì kubeconform bỏ qua.
set -euo pipefail
cd "$(dirname "$0")/.."
KUBECONFORM=ghcr.io/yannh/kubeconform@sha256:0925177fb05b44ce18574076141b5c3d83235e1904d3f952182ac99ddc45762c # v0.6.7
out="$(mktemp -d)"
render() { kustomize build "$1" > "$out/$(echo "$1" | tr / _).yaml"; echo "render $1"; }

render gitops/platform
for dir in gitops/data/overlays/* gitops/apps/*/overlays/*; do render "$dir"; done
if grep -rlE 'sha256:0{64}' "$out"; then echo "Còn digest giữ chỗ" >&2; exit 1; fi
# Schema nằm sẵn trong repo và container không có mạng: tải từ raw.githubusercontent.com hay bị giới hạn
# tần suất trên runner của GitHub, làm CI đỏ ngẫu nhiên. Resource của operator không có schema thì bỏ qua.
schemas="$PWD/schemas"
if command -v cygpath > /dev/null; then schemas="$(cygpath -m "$schemas")"; fi
MSYS_NO_PATHCONV=1 docker run --rm -i --network none -v "$schemas:/schemas:ro" "$KUBECONFORM" \
  -strict -summary -ignore-missing-schemas -kubernetes-version 1.35.0 \
  -schema-location '/schemas/{{.NormalizedKubernetesVersion}}/{{.ResourceKind}}{{.KindSuffix}}.json' \
  < <(for f in "$out"/*.yaml; do echo ---; cat "$f"; done)
