#!/usr/bin/env bash
# Kiểm chữ ký + SBOM của 9 image (tag master) trên GHCR. Cần cosign trong PATH.
# Usage: verify-images.sh <github-owner>
set -uo pipefail
OWNER="${1:?cần GitHub owner, vd maihai86}"
# <service>:<repo được phép tạo ra image đó>
SERVICES=(
  party-service:backend-core-banking
  account-service:backend-core-banking
  ledger-service:backend-core-banking
  payment-service:backend-core-banking
  eod-recon-service:backend-core-banking
  rail-simulator:backend-core-banking
  iam-service:bank-training-iam-service
  kyc-service:bank-training-kyc-service
  identity-mfe:bank-training-identity-mfe
)
# Image phải do image.yml trên nhánh master ký. Repo này public nên ai cũng gọi được image.yml,
# vì vậy còn phải kiểm đúng repo gọi và đúng nhánh master.
IDENTITY="^https://github.com/${OWNER}/bank-training-platform/\.github/workflows/image\.yml@refs/heads/master\$"
ISSUER=https://token.actions.githubusercontent.com
failed=0

check() { # check <mô tả> <lệnh...>
  local name="$1"; shift
  if "$@" >/dev/null 2>&1; then echo "PASS  $name"; else echo "FAIL  $name"; failed=$((failed + 1)); fi
}

for entry in "${SERVICES[@]}"; do
  service="${entry%%:*}"
  trust=(--certificate-identity-regexp "$IDENTITY" --certificate-oidc-issuer "$ISSUER"
         --certificate-github-workflow-repository "$OWNER/${entry#*:}"
         --certificate-github-workflow-ref refs/heads/master)
  image="ghcr.io/${OWNER,,}/bank-training-${service}:master"
  check "$service: chữ ký" cosign verify "$image" "${trust[@]}"
  check "$service: SBOM" cosign verify-attestation "$image" --type spdxjson "${trust[@]}"
done

echo "$((${#SERVICES[@]} * 2 - failed)) passed, $failed failed"
[[ "$failed" -eq 0 ]]
