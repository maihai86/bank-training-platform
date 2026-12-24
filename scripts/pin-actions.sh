#!/usr/bin/env bash
# Đổi mọi `uses: owner/repo[/path]@vX...` thành `@<commit-sha> # vX...` (supply chain: tag có thể bị move, SHA thì không).
# Usage: pin-actions.sh <file-hoặc-thư-mục>...
# Resolve qua `git ls-remote` (không cần token, không tính rate limit API).
set -euo pipefail
[[ $# -ge 1 ]] || { echo "Usage: $0 <path>..." >&2; exit 2; }

resolve() { # resolve <owner/repo> <tag> -> commit sha (ưu tiên peeled ^{} của annotated tag)
  local repo="$1" tag="$2" out
  out="$(git ls-remote "https://github.com/$repo" "refs/tags/$tag" "refs/tags/$tag^{}")"
  grep -F "refs/tags/$tag^{}" <<<"$out" | cut -f1 | grep . && return 0
  grep -F "refs/tags/$tag" <<<"$out" | cut -f1 | head -1 | grep .
}

mapfile -t files < <(grep -rlE --include='*.yml' --include='*.yaml' 'uses: [A-Za-z0-9_.-]+/[^ ]+@v[0-9]' "$@" || true)
for f in "${files[@]}"; do
  mapfile -t refs < <(grep -oE 'uses: [A-Za-z0-9_.-]+/[A-Za-z0-9_./-]+@v[0-9][^ ]*' "$f" | awk '{print $2}' | sort -u)
  for ref in "${refs[@]}"; do
    action="${ref%@*}"; tag="${ref#*@}"
    repo="$(cut -d/ -f1-2 <<<"$action")"
    sha="$(resolve "$repo" "$tag")" || { echo "FAIL: không resolve được $ref" >&2; exit 1; }
    sed -i "s#uses: ${action}@${tag}\$#uses: ${action}@${sha} \# ${tag}#" "$f"
    grep -qF "${action}@${sha}" "$f" || { echo "FAIL: không thay được $ref trong $f" >&2; exit 1; }
    echo "$f: $action@$tag -> $sha"
  done
done
