#!/usr/bin/env bash
# Kiểm chữ ký + SBOM của 9 image (tag master) trên GHCR. Cần cosign trong PATH.
# Usage: verify-images.sh <github-owner>
set -uo pipefail
OWNER="${1:?cần GitHub owner, vd maihai86}"
source "$(dirname "$0")/lib.sh"
failed=0; total=0

check() { # check <mô tả> <lệnh...>
  local name="$1"; shift
  total=$((total + 1))
  if "$@" >/dev/null 2>&1; then echo "PASS  $name"; else echo "FAIL  $name"; failed=$((failed + 1)); fi
}

while read -r service repo; do
  mapfile -t trust < <(trust_args "$repo")
  image="$(image_of "$service"):master"
  check "$service: chữ ký" cosign verify "$image" "${trust[@]}"
  check "$service: SBOM" cosign verify-attestation "$image" --type spdxjson "${trust[@]}"
done < <(services)

echo "$((total - failed)) passed, $failed failed"
[[ "$total" -gt 0 && "$failed" -eq 0 ]]
