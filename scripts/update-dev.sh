#!/usr/bin/env bash
# Ghi digest mới nhất (tag master) của từng service vào overlay dev, sau khi kiểm chữ ký.
# Một image không hợp lệ thì dừng hẳn, không ghi gì. Cần cosign, docker buildx, kustomize.
# Usage: update-dev.sh <github-owner>
set -euo pipefail
OWNER="${1:?cần GitHub owner, vd maihai86}"
source "$(dirname "$0")/lib.sh"
pending=()

while read -r service repo; do
  overlay="$ROOT/gitops/apps/$service/overlays/dev"
  if grep -qxF "$service" <(tr -d '\r' < "$ROOT/gitops/hold.txt"); then echo "HOLD  $service"; continue; fi
  image="$(image_of "$service")"
  digest="$(docker buildx imagetools inspect "$image:master" --format '{{.Manifest.Digest}}' < /dev/null)"
  [[ "$digest" =~ ^sha256:[0-9a-f]{64}$ ]] || { echo "Không đọc được digest của $service" >&2; exit 1; }
  if grep -qF "$digest" "$overlay/kustomization.yaml"; then echo "SAME  $service"; continue; fi
  mapfile -t trust < <(trust_args "$repo")
  cosign verify "$image@$digest" "${trust[@]}" < /dev/null > /dev/null || { echo "Chữ ký không hợp lệ: $service" >&2; exit 1; }
  echo "NEW   $service $digest"
  pending+=("$overlay|$image@$digest")
done < <(services)

# Chỉ ghi sau khi mọi image đều đã qua kiểm tra
for p in ${pending[@]+"${pending[@]}"}; do (cd "${p%%|*}" && kustomize edit set image "app=${p#*|}"); done
