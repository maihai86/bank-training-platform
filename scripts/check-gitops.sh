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
docker run --rm -i "$KUBECONFORM" -strict -summary -ignore-missing-schemas -kubernetes-version 1.35.0 \
  < <(for f in "$out"/*.yaml; do echo ---; cat "$f"; done)
