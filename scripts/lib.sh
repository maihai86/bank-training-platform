# Dùng chung cho verify-images.sh và update-dev.sh. File gọi phải đặt sẵn OWNER.
# Image phải do image.yml trên nhánh master ký. Repo platform public nên ai cũng gọi được image.yml,
# vì vậy còn phải kiểm đúng repo gọi và đúng nhánh master.
ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
services() { sed 's/\r$//; /^#/d; /^$/d' "$ROOT/scripts/services.txt"; }
image_of() { echo "ghcr.io/${OWNER,,}/bank-training-$1"; }
trust_args() { # trust_args <repo>: mỗi dòng một tham số cho cosign
  printf '%s\n' \
    --certificate-identity "https://github.com/$OWNER/bank-training-platform/.github/workflows/image.yml@refs/heads/master" \
    --certificate-oidc-issuer https://token.actions.githubusercontent.com \
    --certificate-github-workflow-repository "$OWNER/$1" \
    --certificate-github-workflow-ref refs/heads/master
}
