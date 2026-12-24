# CI Platform (giai đoạn 1) Implementation Plan

> **For agentic workers:** REQUIRED SUB-SKILL: Use superpowers:subagent-driven-development (recommended) or superpowers:executing-plans to implement this plan task-by-task. Steps use checkbox (`- [ ]`) syntax for tracking.

**Goal:** Mỗi commit vào `master` của 4 repo ứng dụng Digital Banking tạo ra image đã test, quét, ký trên GHCR.

**Architecture:** Repo `bank-training-platform` chứa reusable workflow. Mỗi repo ứng dụng có `ci.yml` gọi `build-<stack>`, `code-scan`, `image` theo commit SHA. Build một lần trên runner, truyền kết quả qua artifact `apps`, Dockerfile chỉ copy.

**Tech Stack:** GitHub Actions, GHCR, Trivy 0.58.1, Syft v1.57.1, cosign v2.6.1, CodeQL; Java 25/Maven, .NET 10, Angular 19/Node 22.

**Spec:** `docs/superpowers/specs/2026-12-24-ci-platform-design.md`

> **Trạng thái 2026-12-24:** Task 1–7 đã làm xong, chờ user push và nghiệm thu (Task 8). Sau review độc lập, `build-java.yml`, `build-angular.yml`, `image.yml`, `verify-images.sh` và `angular.json` đã được sửa thêm. **File trong repo là bản chuẩn**, khối code dưới đây là bản trước review.

---

## Quy ước chung

- `ROOT` = `D:/workspace/banking_training_new`. Lệnh chạy trong Git Bash. `$SCRATCH` = thư mục scratchpad của phiên, đặt biến này trước khi chạy.
- **HARD RULE — không xoá gì.** Đọc `D:/workspace/learning/principal-engineer-java-learning/.claude/rules/no-delete.md` trước khi bắt đầu. File tạm để lại trong scratchpad. Cần xoá thì đưa lệnh cho user. (`docker run --rm` nằm trong workflow chạy trên runner của GitHub thì được.)
- **Claude không commit, không push.** Mỗi task kết thúc bằng bước *Bàn giao*: lệnh để user tự chạy.
- **Không đọc hoặc sửa file có `credential` hay `secret` trong đường dẫn** (rule của user). Ảnh hưởng: `src/app/features/reset-credentials/` của MFE, xem Task 6.
- Nếu hook chặn ghi `.github/**`, `Dockerfile` hoặc `pom.xml`: dừng và báo user, không ghi bằng đường khác. Hook hiện chỉ có ngoại lệ cho `backend-core-banking`.
- Khối `diff`: lưu ra file trong scratchpad rồi `git apply --ignore-whitespace <file>`. Các diff đã được kiểm là áp dụng sạch vào repo ngày 2026-12-24.
- File và lệnh trong plan đã chạy thử trên bản clone, trừ những bước ghi khác. Phần chạy trên GitHub (Task 8) chưa thể thử trước.

## Bản đồ file

| Repo | Tạo | Sửa |
|---|---|---|
| `bank-training-platform` | 6 workflow, 2 script, `README.md`, `docs/01-ci-pipeline.md`, `.github/dependabot.yml` | – |
| `backend-core-banking` | `Dockerfile`, `.github/dependabot.yml` | `pom.xml`, `.github/workflows/ci.yml` |
| `backend-iam-service` | `Dockerfile`, `.github/workflows/ci.yml`, `.github/dependabot.yml` | 3 csproj, `IntegrationTestBase.cs` |
| `backend-kyc-service` | `.github/workflows/ci.yml`, `.github/dependabot.yml` | `Dockerfile`, `Directory.Packages.props` |
| `frontend-identity-mfe` | `Dockerfile`, `docker/nginx.conf`, `eslint.config.mjs`, `ci.yml`, `dependabot.yml` | config, 4 file `src`, 6 file test |
| `banking_training_new` | – | `.gitignore` |

---

### Task 1: Workflow dùng chung

**Files:** Create 6 file trong `ROOT/bank-training-platform/.github/workflows/`

- [ ] **Step 1: Tạo `build-java.yml`**

```yaml
# Build + test một repo Maven nhiều module. Artifact "apps" chứa <service>/app.jar cho mỗi service.
name: build-java

on:
  workflow_call:
    inputs:
      services:
        description: 'JSON array tên module chạy được, vd ["ledger-service"]'
        type: string
        required: true
    outputs:
      changed:
        description: "JSON array service cần đóng image"
        value: ${{ jobs.changes.outputs.changed }}

permissions:
  contents: read

jobs:
  changes:
    runs-on: ubuntu-24.04
    timeout-minutes: 5
    outputs:
      changed: ${{ steps.detect.outputs.changed }}
    steps:
      - uses: actions/checkout@fbc6f3992d24b796d5a048ff273f7fcc4a7b6c09 # v5
        with:
          fetch-depth: 0
      - id: detect
        env:
          SERVICES: ${{ inputs.services }}
          BASE: ${{ github.event.pull_request.base.sha || github.event.before }}
        run: |
          changed='[]'
          if [[ -z "$BASE" ]] || ! git cat-file -e "$BASE^{commit}" 2>/dev/null; then
            changed="$(jq -c . <<<"$SERVICES")"   # workflow_dispatch, branch mới hoặc force-push
          else
            while IFS= read -r file; do
              top="${file%%/*}"
              case "$file" in
                *.md|docker/*|system-tests/*) continue ;;   # không đi vào image
              esac
              if jq -e --arg s "$top" 'index($s) != null' <<<"$SERVICES" >/dev/null; then
                changed="$(jq -c --arg s "$top" '. + [$s] | unique' <<<"$changed")"
              else
                changed="$(jq -c . <<<"$SERVICES")"; break   # code dùng chung → mọi service
              fi
            done < <(git diff --name-only "$BASE...HEAD")
          fi
          echo "changed=$changed" | tee -a "$GITHUB_OUTPUT"

  verify:
    runs-on: ubuntu-24.04
    timeout-minutes: 45
    steps:
      - uses: actions/checkout@fbc6f3992d24b796d5a048ff273f7fcc4a7b6c09 # v5
      - uses: actions/setup-java@b6effb05e454b25005698d916606bdc6ffcbf961 # v5
        with:
          distribution: temurin
          java-version: '25'
          cache: maven
      - name: Build + toàn bộ test (Testcontainers dùng Docker của runner)
        run: ./mvnw -B verify
      - name: Gom jar đã test
        env:
          SERVICES: ${{ inputs.services }}
        run: |
          for service in $(jq -r '.[]' <<<"$SERVICES"); do
            mkdir -p "apps/$service"
            cp "$service"/target/"$service"-*.jar "apps/$service/app.jar"
          done
      - uses: actions/upload-artifact@ea165f8d65b6e75b540449e92b4886f43607fa02 # v4
        with:
          name: apps
          path: apps/
          if-no-files-found: error
          retention-days: 3
```

- [ ] **Step 2: Tạo `build-dotnet.yml`**

```yaml
# Build + test một solution .NET. Artifact "apps" chứa <service>/ là kết quả dotnet publish.
name: build-dotnet

on:
  workflow_call:
    inputs:
      service:
        type: string
        required: true
      solution:
        description: "vd IamService.slnx"
        type: string
        required: true
      project:
        description: "Project chạy được, vd src/IamService.Api/IamService.Api.csproj"
        type: string
        required: true

permissions:
  contents: read

jobs:
  verify:
    runs-on: ubuntu-24.04
    timeout-minutes: 20
    env:
      SOLUTION: ${{ inputs.solution }}
      PROJECT: ${{ inputs.project }}
      SERVICE: ${{ inputs.service }}
    steps:
      - uses: actions/checkout@fbc6f3992d24b796d5a048ff273f7fcc4a7b6c09 # v5
      - uses: actions/setup-dotnet@26b0ec14cb23fa6904739307f278c14f94c95bf1 # v5
        with:
          dotnet-version: '10.0.x'
      - name: Restore (fail nếu package có lỗ hổng High/Critical)
        run: dotnet restore "$SOLUTION" -p:NuGetAuditMode=all "-warnaserror:NU1903;NU1904"
      - name: Build
        run: dotnet build "$SOLUTION" -c Release --no-restore
      - name: Test (Testcontainers dùng Docker của runner)
        run: dotnet test "$SOLUTION" -c Release --no-build
      - name: Publish
        run: dotnet publish "$PROJECT" -c Release --no-build -o "apps/$SERVICE"
      - uses: actions/upload-artifact@ea165f8d65b6e75b540449e92b4886f43607fa02 # v4
        with:
          name: apps
          path: apps/
          if-no-files-found: error
          retention-days: 3
```

- [ ] **Step 3: Tạo `build-angular.yml`**

```yaml
# Audit + lint + test + build một app Angular. Artifact "apps" chứa <service>/ là bundle production.
name: build-angular

on:
  workflow_call:
    inputs:
      service:
        type: string
        required: true
      dist-path:
        description: "vd dist/identity-mfe/browser"
        type: string
        required: true
      audit-blocking:
        description: "false = lỗ hổng High chỉ cảnh báo. Chỉ dùng tạm, kèm lý do trong ci.yml của caller"
        type: boolean
        default: true

permissions:
  contents: read

jobs:
  verify:
    runs-on: ubuntu-24.04
    timeout-minutes: 20
    env:
      SERVICE: ${{ inputs.service }}
      DIST: ${{ inputs.dist-path }}
      AUDIT_BLOCKING: ${{ inputs.audit-blocking }}
    steps:
      - uses: actions/checkout@fbc6f3992d24b796d5a048ff273f7fcc4a7b6c09 # v5
      - uses: actions/setup-node@a0853c24544627f65ddf259abe73b1d18a591444 # v5
        with:
          node-version: '22'
          cache: npm
      - run: npm ci
      - name: Audit dependency production
        run: |
          npm audit --omit=dev --audit-level=high && exit 0
          [[ "$AUDIT_BLOCKING" == true ]] && exit 1
          echo "::warning title=npm audit::$SERVICE có lỗ hổng High trong dependency production (audit-blocking: false)"
      - run: npm run lint
      - run: npm run test:ci
      - run: npm run build:prod
      - name: Gom bundle
        run: |
          mkdir -p "apps/$SERVICE"
          cp -r "$DIST"/. "apps/$SERVICE/"
      - uses: actions/upload-artifact@ea165f8d65b6e75b540449e92b4886f43607fa02 # v4
        with:
          name: apps
          path: apps/
          if-no-files-found: error
          retention-days: 3
```

- [ ] **Step 4: Tạo `code-scan.yml`**

```yaml
# SAST (CodeQL) và kiểm tra dependency mới thêm trong PR.
name: code-scan

on:
  workflow_call:
    inputs:
      language:
        description: "java-kotlin | csharp | javascript-typescript"
        type: string
        required: true

permissions:
  contents: read

jobs:
  codeql:
    runs-on: ubuntu-24.04
    timeout-minutes: 20
    permissions:
      contents: read
      security-events: write
    steps:
      - uses: actions/checkout@fbc6f3992d24b796d5a048ff273f7fcc4a7b6c09 # v5
      - uses: github/codeql-action/init@536ab0cf61cdc964bbc218ac93b5274e7c297b2c # v4
        with:
          languages: ${{ inputs.language }}
          build-mode: none
      - uses: github/codeql-action/analyze@536ab0cf61cdc964bbc218ac93b5274e7c297b2c # v4

  dependency-review:
    if: github.event_name == 'pull_request'
    runs-on: ubuntu-24.04
    timeout-minutes: 5
    steps:
      - uses: actions/checkout@fbc6f3992d24b796d5a048ff273f7fcc4a7b6c09 # v5
      - uses: actions/dependency-review-action@2031cfc080254a8a887f58cffee85186f0e49e48 # v4.9.0
        with:
          fail-on-severity: high
```

- [ ] **Step 5: Tạo `image.yml`**

```yaml
# Đóng image từ artifact đã test → quét → push GHCR → SBOM → ký. Dùng chung cho mọi stack.
# Quy ước với repo gọi: Dockerfile ở gốc repo, build context là artifact apps/<service>,
# build context phụ "src" là gốc repo.
name: image

on:
  workflow_call:
    inputs:
      service:
        type: string
        required: true

permissions:
  contents: read

jobs:
  image:
    runs-on: ubuntu-24.04
    timeout-minutes: 20
    permissions:
      contents: read
      packages: write          # push GHCR
      id-token: write          # cosign keyless (chứng chỉ Fulcio cấp từ OIDC của GitHub)
      security-events: write   # upload SARIF của Trivy
    env:
      SERVICE: ${{ inputs.service }}
      PUSH: ${{ github.event_name != 'pull_request' && github.ref == 'refs/heads/master' }}
      TRIVY_IMAGE: aquasec/trivy:0.58.1
      SYFT_IMAGE: anchore/syft:v1.57.1
    steps:
      - uses: actions/checkout@fbc6f3992d24b796d5a048ff273f7fcc4a7b6c09 # v5
      - uses: actions/download-artifact@634f93cb2916e3fdff6788551b99b062d0335ce0 # v5
        with:
          name: apps
          path: apps
      - name: Tên image
        run: |
          repo="ghcr.io/${GITHUB_REPOSITORY_OWNER,,}/bank-training-${SERVICE}"
          echo "REPO=$repo" >> "$GITHUB_ENV"
          echo "REF=$repo:sha-${GITHUB_SHA::7}" >> "$GITHUB_ENV"
      - name: Build
        run: >
          docker build -t "$REF" -f Dockerfile --build-context src=.
          --label "org.opencontainers.image.source=$GITHUB_SERVER_URL/$GITHUB_REPOSITORY"
          --label "org.opencontainers.image.revision=$GITHUB_SHA"
          "apps/$SERVICE"
      - name: Trivy report (mọi severity)
        run: >
          docker run --rm
          -v /var/run/docker.sock:/var/run/docker.sock
          -v trivy-cache:/root/.cache/trivy
          -v "$PWD":/out
          "$TRIVY_IMAGE" image --format sarif --output /out/trivy.sarif "$REF"
      - uses: github/codeql-action/upload-sarif@536ab0cf61cdc964bbc218ac93b5274e7c297b2c # v4
        with:
          sarif_file: trivy.sarif
          category: trivy-${{ inputs.service }}
      - name: Trivy gate (CRITICAL/HIGH đã có bản vá)
        run: >
          docker run --rm
          -v /var/run/docker.sock:/var/run/docker.sock
          -v trivy-cache:/root/.cache/trivy
          "$TRIVY_IMAGE" image --severity CRITICAL,HIGH --ignore-unfixed --exit-code 1 "$REF"
      - name: Push + lấy digest
        if: env.PUSH == 'true'
        env:
          GH_TOKEN: ${{ github.token }}
        run: |
          echo "$GH_TOKEN" | docker login ghcr.io -u "$GITHUB_ACTOR" --password-stdin
          docker push "$REF"
          docker tag "$REF" "$REPO:master"   # tag động, chỉ để tìm bản mới nhất; deploy luôn dùng digest
          docker push "$REPO:master"
          digest="$(docker buildx imagetools inspect "$REF" --format '{{.Manifest.Digest}}')"
          [[ "$digest" == sha256:* ]] || { echo "Không lấy được digest" >&2; exit 1; }
          echo "IMAGE=$REPO@$digest" >> "$GITHUB_ENV"
          echo "### \`$REPO@$digest\`" >> "$GITHUB_STEP_SUMMARY"
      - name: SBOM (Syft, SPDX JSON)
        if: env.PUSH == 'true'
        run: >
          docker run --rm
          -v /var/run/docker.sock:/var/run/docker.sock
          -v "$PWD":/out
          "$SYFT_IMAGE" "docker:$REF" -o spdx-json=/out/sbom.spdx.json
      - uses: sigstore/cosign-installer@398d4b0eeef1380460a10c8013a76f728fb906ac # v3
        if: env.PUSH == 'true'
        with:
          cosign-release: v2.6.1
      - name: Ký image + attest SBOM (keyless)
        if: env.PUSH == 'true'
        run: |
          cosign sign --yes "$IMAGE"
          cosign attest --yes --type spdxjson --predicate sbom.spdx.json "$IMAGE"
```

- [ ] **Step 6: Tạo `verify-images.yml`**

```yaml
# Chạy tay: xác nhận 9 image trên GHCR đều do image.yml của repo này ký và có SBOM.
name: verify-images

on:
  workflow_dispatch:

permissions:
  contents: read

jobs:
  verify:
    runs-on: ubuntu-24.04
    timeout-minutes: 10
    steps:
      - uses: actions/checkout@fbc6f3992d24b796d5a048ff273f7fcc4a7b6c09 # v5
      - uses: sigstore/cosign-installer@398d4b0eeef1380460a10c8013a76f728fb906ac # v3
        with:
          cosign-release: v2.6.1
      - run: bash scripts/verify-images.sh "$GITHUB_REPOSITORY_OWNER"
```

- [ ] **Step 7: Lint**

```bash
cd /d/workspace/banking_training_new/bank-training-platform
MSYS_NO_PATHCONV=1 docker run --user 0 -v "$(pwd -W)/.github/workflows:/repo/.github/workflows:ro" -w /repo --entrypoint sh rhysd/actionlint:1.7.7 -c 'mkdir -p .git && actionlint -no-color'; echo "exit $?"
```

Expected: `exit 0`, không có dòng lỗi.

### Task 2: Kiểm chứng logic chọn service

**Files:** chỉ dùng scratchpad.

- [ ] **Step 1: Trích script `detect` từ workflow và chạy các kịch bản**

```bash
WF=/d/workspace/banking_training_new/bank-training-platform/.github/workflows/build-java.yml
python - "$(cygpath -m $WF)" "$(cygpath -m $SCRATCH)/detect.sh" <<'E'
import sys, yaml
steps = yaml.safe_load(open(sys.argv[1], encoding='utf-8'))['jobs']['changes']['steps']
open(sys.argv[2], 'w', encoding='utf-8', newline='\n').write(next(s['run'] for s in steps if s.get('id') == 'detect'))
E
R=$SCRATCH/sim-$RANDOM; mkdir -p $R && cd $R && git init -q -b master && git config user.name t && git config user.email t@t && git config core.autocrlf false
mkdir -p account-service ledger-service platform/money system-tests
for f in account-service/a ledger-service/a platform/money/a system-tests/a README.md pom.xml; do echo 1 > $f; done; git add -A; git commit -qm init
export SERVICES='["account-service","ledger-service"]' GITHUB_OUTPUT=$R.out
t() { printf '%-20s' "$1"; b=$(git rev-parse HEAD); for f in $2; do echo $RANDOM >> $f; done; git add -A; git commit -qm x; BASE=$b bash -eo pipefail $SCRATCH/detect.sh; }
t account account-service/a; t hai-service "account-service/a ledger-service/a"; t platform platform/money/a; t pom pom.xml; t system-tests system-tests/a; t readme README.md
printf '%-20s' dispatch; BASE= bash -eo pipefail $SCRATCH/detect.sh
printf '%-20s' force-push; BASE=0000000000000000000000000000000000000000 bash -eo pipefail $SCRATCH/detect.sh
```

Expected:

```
account             changed=["account-service"]
hai-service         changed=["account-service","ledger-service"]
platform            changed=["account-service","ledger-service"]
pom                 changed=["account-service","ledger-service"]
system-tests        changed=[]
readme              changed=[]
dispatch            changed=["account-service","ledger-service"]
force-push          changed=["account-service","ledger-service"]
```

### Task 3: Script, tài liệu, bàn giao repo platform

**Files:** Create `scripts/verify-images.sh`, `scripts/pin-actions.sh`, `README.md`, `docs/01-ci-pipeline.md`, `.github/dependabot.yml` trong `bank-training-platform`; Modify `ROOT/.gitignore`.

- [ ] **Step 1: Tạo `scripts/verify-images.sh`**

```bash
#!/usr/bin/env bash
# Kiểm chữ ký + SBOM của 9 image (tag master) trên GHCR. Cần cosign trong PATH.
# Usage: verify-images.sh <github-owner>
set -uo pipefail
OWNER="${1:?cần GitHub owner, vd maihai86}"
SERVICES=(party-service account-service ledger-service payment-service eod-recon-service rail-simulator
          iam-service kyc-service identity-mfe)
# Chỉ tin image do image.yml ký, và chỉ khi repo gọi đã ghim nó theo commit SHA
IDENTITY="^https://github.com/${OWNER}/bank-training-platform/\.github/workflows/image\.yml@[0-9a-f]{40}\$"
ISSUER=https://token.actions.githubusercontent.com
failed=0

check() { # check <mô tả> <lệnh...>
  local name="$1"; shift
  if "$@" >/dev/null 2>&1; then echo "PASS  $name"; else echo "FAIL  $name"; failed=$((failed + 1)); fi
}

for service in "${SERVICES[@]}"; do
  image="ghcr.io/${OWNER,,}/bank-training-${service}:master"
  check "$service: chữ ký" cosign verify "$image" \
    --certificate-identity-regexp "$IDENTITY" --certificate-oidc-issuer "$ISSUER"
  check "$service: SBOM" cosign verify-attestation "$image" --type spdxjson \
    --certificate-identity-regexp "$IDENTITY" --certificate-oidc-issuer "$ISSUER"
done

echo "$((${#SERVICES[@]} * 2 - failed)) passed, $failed failed"
[[ "$failed" -eq 0 ]]
```

- [ ] **Step 2: Copy `pin-actions.sh` từ POC cũ**

```bash
cp /d/workspace/learning/devops-learning/poc/cicd-platform/bootstrap/pin-actions.sh /d/workspace/banking_training_new/bank-training-platform/scripts/
cd /d/workspace/banking_training_new/bank-training-platform && bash -n scripts/pin-actions.sh && bash -n scripts/verify-images.sh && bash scripts/pin-actions.sh .github/workflows; echo "exit $?"
```

Expected: `exit 0`, không in dòng thay thế nào (mọi action đã ghim SHA).

- [ ] **Step 3: Tạo `README.md`**

````markdown
# bank-training-platform

Pipeline dùng chung cho hệ thống Digital Banking. Một commit vào `master` của repo ứng dụng tạo ra image đã test, quét lỗ hổng, ký và đẩy lên GHCR.

```mermaid
flowchart LR
  app[ci.yml ở repo ứng dụng] --> b[build-java / build-dotnet / build-angular]
  app --> c[code-scan]
  b -->|artifact apps| i[image]
  i --> g[(GHCR)]
```

| Workflow | Việc làm |
|---|---|
| `build-java.yml` | Maven verify; xác định service có thay đổi |
| `build-dotnet.yml` | Restore (chặn lỗ hổng High), build, test, publish |
| `build-angular.yml` | Audit, lint, test, build |
| `code-scan.yml` | CodeQL; dependency-review ở PR |
| `image.yml` | Đóng image, Trivy, push, SBOM, ký cosign |
| `verify-images.yml` | Chạy tay: kiểm chữ ký và SBOM của 9 image |

Image: `ghcr.io/maihai86/bank-training-<service>`. Deploy bằng **digest**; tag `master` chỉ để tìm bản mới nhất.

Giải thích: [docs/01-ci-pipeline.md](docs/01-ci-pipeline.md).

## Thêm một service

1. Thêm `Dockerfile` ở gốc repo. Build context là thư mục kết quả build, không phải source.
2. Thêm `.github/workflows/ci.yml` gọi `build-<stack>`, `code-scan` và `image`, ghim theo commit SHA của repo này.
3. Thêm tên service vào `scripts/verify-images.sh`.

## Đổi pipeline

Sửa workflow → `bash scripts/pin-actions.sh .github/workflows` nếu có action mới → push → cập nhật SHA trong `ci.yml` của từng repo ứng dụng. Repo nào chưa cập nhật SHA thì vẫn chạy bản cũ.
````

- [ ] **Step 4: Tạo `docs/01-ci-pipeline.md`**

````markdown
# 01 — Pipeline CI

> Quay lại: [README](../README.md)

## Ý chính

**Thứ được test phải chính là thứ được ship.** Runner build và test một lần, Dockerfile chỉ `COPY` kết quả. Image được định danh bằng digest; digest không đổi được, tag thì đổi được.

## Vì sao thiết kế như vậy

| Câu hỏi | Trả lời |
|---|---|
| Vì sao không build trong Dockerfile? | jOOQ sinh code bằng Testcontainers nên cần Docker lúc build. Build hai lần cũng có thể ra hai kết quả khác nhau |
| Vì sao gọi workflow theo SHA? | Repo gọi trao cho workflow quyền push image và ký. Nếu gọi theo branch, ai push được vào repo này là điều khiển được mọi build |
| Vì sao quét trước khi push? | Image lỗi không bao giờ có mặt trên registry |
| Vì sao chỉ chặn lỗ hổng đã có bản vá? | Dev luôn có việc cụ thể để làm. Lỗ hổng chưa có bản vá vẫn hiện ở tab Security |
| Vì sao ký không cần key? | GitHub cấp token OIDC cho job, Fulcio đổi nó lấy chứng chỉ sống khoảng 10 phút. Không có private key để lộ |
| Kiểm chữ ký thì kiểm cái gì? | Image do **đúng** `image.yml` của repo này ký. Chữ ký hợp lệ của một workflow khác vẫn bị từ chối |

## Chỉ đóng image service có thay đổi

`backend-core-banking` ra 6 image. Pipeline luôn chạy toàn bộ test, nhưng chỉ đóng image cho service có file đổi. File dùng chung (`platform/`, `pom.xml`, `Dockerfile`, `.github/`) đổi thì đóng cả 6. Không chắc thì build thừa, không bỏ sót.

**Bẫy `concurrency`:** GitHub chỉ giữ một run đang chờ trong mỗi group. Nếu mọi push vào `master` chung group, run sửa `account` có thể bị run sửa `ledger` thay thế, và `account` không bao giờ được đóng image. Vì vậy trên `master` mỗi run có group riêng.

## Khi CI đỏ mà không ai đổi code

Có CVE mới. Nếu nằm ở package OS: bấm **Run workflow** để build lại. Nếu nằm ở thư viện: nâng version.

## Nợ kỹ thuật

`identity-mfe` dùng Angular 19, không còn bản vá cho các lỗ hổng High. `ci.yml` của nó đặt `audit-blocking: false`. Không mở app này ra internet trước khi nâng Angular.
````

- [ ] **Step 5: Tạo `.github/dependabot.yml`**

```yaml
version: 2
updates:
  - package-ecosystem: github-actions
    directory: /
    schedule:
      interval: weekly
```

- [ ] **Step 6: Thêm một dòng vào `ROOT/.gitignore`**, ngay sau dòng `backend-core-banking/`:

```
bank-training-platform/
```

Kiểm: `git -C /d/workspace/banking_training_new status --short` không còn liệt kê `bank-training-platform/`.

- [ ] **Step 7: Bàn giao — USER chạy** (sau khi tạo repo public, trống trên GitHub)

```bash
cd /d/workspace/banking_training_new/bank-training-platform
git add -A && git add --chmod=+x scripts/*.sh
git commit -m "feat: Add shared CI workflows"
git tag v1.0.0
git remote add origin https://github.com/maihai86/bank-training-platform.git
git push -u origin master v1.0.0
```

- [ ] **Step 8: Lấy SHA cho các task sau**

```bash
git -C /d/workspace/banking_training_new/bank-training-platform fetch -q origin
git -C /d/workspace/banking_training_new/bank-training-platform rev-parse origin/master
```

Expected: 40 ký tự hex. Thay mọi `__PLATFORM_SHA__` ở Task 4–6 bằng giá trị này. Có thể làm Task 4–6 trước khi có SHA, nhưng **không bàn giao** khi còn placeholder.

### Task 4: `backend-core-banking`

**Files:** Create `Dockerfile`, `.github/dependabot.yml`; Modify `pom.xml`, `.github/workflows/ci.yml`

- [ ] **Step 1: Vá Tomcat, lz4, snappy trong `pom.xml`** (Trivy chặn 1 CVE Critical và 3 CVE High)

```diff
diff --git a/pom.xml b/pom.xml
index a8f7aa7..f21808b 100644
--- a/pom.xml
+++ b/pom.xml
@@ -35,12 +35,25 @@
         <!-- Align runtime jOOQ with jooq-codegen 3.21.10 bundled in testcontainers-jooq-codegen-maven-plugin 0.0.5
              (Spring Boot 4.2.0 manages 3.21.9). -->
         <jooq.version>3.21.10</jooq.version>
+        <!-- Vá CVE-2026-118028; bỏ khi Spring Boot quản lý bản >= 11.0.29 -->
+        <tomcat.version>11.0.29</tomcat.version>
         <archunit.version>1.5.1</archunit.version>
         <testcontainers-jooq-codegen-maven-plugin.version>0.0.5</testcontainers-jooq-codegen-maven-plugin.version>
     </properties>
 
     <dependencyManagement>
         <dependencies>
+            <!-- Đi theo kafka-clients. Vá CVE-2026-106451 (lz4), CVE-2026-108106 và CVE-2026-93451 (snappy); bỏ khi Kafka kéo về bản đã vá -->
+            <dependency>
+                <groupId>at.yawk.lz4</groupId>
+                <artifactId>lz4-java</artifactId>
+                <version>1.11.4</version>
+            </dependency>
+            <dependency>
+                <groupId>org.xerial.snappy</groupId>
+                <artifactId>snappy-java</artifactId>
+                <version>1.1.10.9</version>
+            </dependency>
             <dependency>
                 <groupId>com.cbpoc</groupId>
                 <artifactId>money</artifactId>
```

- [ ] **Step 2: Tạo `Dockerfile`** (dùng chung cho 6 service)

```dockerfile
# syntax=docker/dockerfile:1
# Context = artifact của CI (app.jar đã test), không build lại trong image.
FROM eclipse-temurin:25-jre-alpine AS layers
WORKDIR /work
COPY app.jar .
RUN java -Djarmode=tools -jar app.jar extract --layers --destination out

FROM eclipse-temurin:25-jre-alpine
RUN apk upgrade --no-cache \
 && addgroup -S -g 10001 app && adduser -S -u 10001 -G app app
WORKDIR /app
COPY --from=layers /work/out/dependencies/ ./
COPY --from=layers /work/out/spring-boot-loader/ ./
COPY --from=layers /work/out/snapshot-dependencies/ ./
COPY --from=layers /work/out/application/ ./
USER 10001:10001
ENTRYPOINT ["java", "-XX:MaxRAMPercentage=75.0", "-XX:+ExitOnOutOfMemoryError", "-jar", "app.jar"]
```

- [ ] **Step 3: Chạy toàn bộ test** (chạy nền, mất nhiều phút)

Chạy ở **clone mới**, không chạy trong repo: `target/` của repo còn jar cũ, Maven thấy source không đổi nên giữ nguyên jar chứa thư viện cũ, và kết quả quét sẽ sai.

```bash
git clone -q /d/workspace/banking_training_new/backend-core-banking $SCRATCH/core-build && cd $SCRATCH/core-build
git -C /d/workspace/banking_training_new/backend-core-banking diff -- pom.xml > ../core-pom.diff && git apply --ignore-whitespace ../core-pom.diff
./mvnw -B verify
```

Expected: `BUILD SUCCESS`, 191 test, 0 fail (khoảng 7 phút). Không đặt `MSYS_NO_PATHCONV` ở bước này (làm hỏng classpath của `mvnw`).

- [ ] **Step 4: Đóng thử và quét 6 image**

```bash
cd $SCRATCH/core-build; export MSYS_NO_PATHCONV=1; T=aquasec/trivy:0.58.1; D=D:/workspace/banking_training_new/backend-core-banking/Dockerfile
docker run -v cicd-poc-trivy:/root/.cache/trivy $T image --download-db-only -q
docker run -v cicd-poc-trivy:/root/.cache/trivy $T image --download-java-db-only -q
for s in party-service account-service ledger-service payment-service eod-recon-service rail-simulator; do (
  mkdir -p $SCRATCH/apps/$s && cp $s/target/$s-*.jar $SCRATCH/apps/$s/app.jar
  docker build -q -t bt-$s:try -f $D "$(cygpath -m $SCRATCH/apps/$s)" >/dev/null
  docker run -v /var/run/docker.sock:/var/run/docker.sock -v cicd-poc-trivy:/root/.cache/trivy $T image --cache-backend memory --skip-db-update --skip-java-db-update --severity CRITICAL,HIGH --ignore-unfixed --exit-code 1 -q bt-$s:try >$SCRATCH/trivy-$s.log 2>&1
  echo "$s trivy=$? user=$(docker inspect bt-$s:try --format '{{.Config.User}}')" ) & done; wait
```

Expected: cả 6 dòng `trivy=0 user=10001:10001`.

- [ ] **Step 5: Thay `.github/workflows/ci.yml`**

```yaml
# Pipeline dùng chung ở maihai86/bank-training-platform, ghim theo commit SHA.
name: ci

on:
  push:
    branches: [master]
  pull_request:
  workflow_dispatch:   # build lại image để lấy bản vá CVE mà không cần đổi code

# PR: huỷ run cũ. master: mỗi run một group để không run nào bị thay thế khi đang chờ
concurrency:
  group: ci-${{ github.event_name == 'pull_request' && github.ref || github.run_id }}
  cancel-in-progress: ${{ github.event_name == 'pull_request' }}

permissions:
  contents: read

jobs:
  build:
    uses: maihai86/bank-training-platform/.github/workflows/build-java.yml@__PLATFORM_SHA__
    with:
      services: '["party-service","account-service","ledger-service","payment-service","eod-recon-service","rail-simulator"]'

  code-scan:
    uses: maihai86/bank-training-platform/.github/workflows/code-scan.yml@__PLATFORM_SHA__
    permissions:
      contents: read
      security-events: write
    with:
      language: java-kotlin

  image:
    needs: build
    if: needs.build.outputs.changed != '[]'
    strategy:
      fail-fast: false
      matrix:
        service: ${{ fromJSON(needs.build.outputs.changed) }}
    uses: maihai86/bank-training-platform/.github/workflows/image.yml@__PLATFORM_SHA__
    permissions:
      contents: read
      packages: write
      id-token: write
      security-events: write
    with:
      service: ${{ matrix.service }}
```

- [ ] **Step 6: Tạo `.github/dependabot.yml`**

```yaml
version: 2
updates:
  - package-ecosystem: github-actions
    directory: /
    schedule:
      interval: weekly
  - package-ecosystem: docker
    directory: /
    schedule:
      interval: weekly
  - package-ecosystem: maven
    directory: /
    schedule:
      interval: weekly
    open-pull-requests-limit: 5
```

- [ ] **Step 7: Bàn giao — USER chạy**

```bash
cd /d/workspace/banking_training_new/backend-core-banking
grep -c __PLATFORM_SHA__ .github/workflows/ci.yml   # phải là 0
git add Dockerfile pom.xml .github && git commit -m "ci: Build, scan and sign service images" && git push
```

### Task 5: `backend-iam-service` và `backend-kyc-service`

**Files:** IAM: Create `Dockerfile`, `.github/workflows/ci.yml`, `.github/dependabot.yml`; Modify 3 csproj, `IntegrationTestBase.cs`. KYC: Modify `Dockerfile`, `Directory.Packages.props`; Create `ci.yml`, `dependabot.yml`.

- [ ] **Step 1: Xác nhận lỗi hiện tại**

```bash
cd /d/workspace/banking_training_new/backend-iam-service && dotnet restore IamService.slnx -p:NuGetAuditMode=all "-warnaserror:NU1903;NU1904" >/dev/null; echo "iam restore $?"
cd ../backend-kyc-service && dotnet restore KycService.slnx >/dev/null; echo "kyc restore $?"
```

Expected: cả hai khác 0.

- [ ] **Step 2: Sửa IAM** — nâng package tối thiểu; test dùng authority HTTPS giả, không nới cấu hình production

```diff
diff --git a/src/IamService.Api/IamService.Api.csproj b/src/IamService.Api/IamService.Api.csproj
index abd761b..5b53e6a 100644
--- a/src/IamService.Api/IamService.Api.csproj
+++ b/src/IamService.Api/IamService.Api.csproj
@@ -7,6 +7,7 @@
     <PackageReference Include="Microsoft.EntityFrameworkCore.Design" Version="10.0.5" />
     <PackageReference Include="Microsoft.AspNetCore.OpenApi" Version="10.0.5" />
     <PackageReference Include="Swashbuckle.AspNetCore" Version="10.1.7" />
+    <PackageReference Include="Microsoft.OpenApi" Version="2.7.5" />
   </ItemGroup>
   <ItemGroup>
     <ProjectReference Include="..\IamService.Application\IamService.Application.csproj" />
diff --git a/src/IamService.Infrastructure/IamService.Infrastructure.csproj b/src/IamService.Infrastructure/IamService.Infrastructure.csproj
index fb39bee..a1fbbb0 100644
--- a/src/IamService.Infrastructure/IamService.Infrastructure.csproj
+++ b/src/IamService.Infrastructure/IamService.Infrastructure.csproj
@@ -15,10 +15,10 @@
     <PackageReference Include="MassTransit.Kafka" Version="8.4.1" />
     <PackageReference Include="Microsoft.Extensions.Caching.Hybrid" Version="10.1.0" />
     <PackageReference Include="Microsoft.Extensions.Caching.StackExchangeRedis" Version="10.0.5" />
-    <PackageReference Include="OpenTelemetry.Extensions.Hosting" Version="1.11.2" />
-    <PackageReference Include="OpenTelemetry.Instrumentation.AspNetCore" Version="1.11.1" />
-    <PackageReference Include="OpenTelemetry.Instrumentation.Http" Version="1.11.1" />
-    <PackageReference Include="OpenTelemetry.Exporter.OpenTelemetryProtocol" Version="1.11.2" />
+    <PackageReference Include="OpenTelemetry.Extensions.Hosting" Version="1.15.3" />
+    <PackageReference Include="OpenTelemetry.Instrumentation.AspNetCore" Version="1.15.2" />
+    <PackageReference Include="OpenTelemetry.Instrumentation.Http" Version="1.15.1" />
+    <PackageReference Include="OpenTelemetry.Exporter.OpenTelemetryProtocol" Version="1.15.3" />
     <PackageReference Include="AspNetCore.HealthChecks.NpgSql" Version="9.0.0" />
     <PackageReference Include="AspNetCore.HealthChecks.Redis" Version="9.0.0" />
     <PackageReference Include="AspNetCore.HealthChecks.Uris" Version="9.0.0" />
diff --git a/tests/IamService.IntegrationTests/IamService.IntegrationTests.csproj b/tests/IamService.IntegrationTests/IamService.IntegrationTests.csproj
index f5affd9..20f3b80 100644
--- a/tests/IamService.IntegrationTests/IamService.IntegrationTests.csproj
+++ b/tests/IamService.IntegrationTests/IamService.IntegrationTests.csproj
@@ -11,8 +11,8 @@
     <PackageReference Include="FluentAssertions" Version="7.2.0" />
     <PackageReference Include="Microsoft.AspNetCore.Mvc.Testing" Version="10.0.5" />
     <PackageReference Include="Microsoft.NET.Test.Sdk" Version="17.12.0" />
-    <PackageReference Include="Testcontainers.PostgreSql" Version="4.0.0" />
-    <PackageReference Include="Testcontainers.Redis" Version="4.0.0" />
+    <PackageReference Include="Testcontainers.PostgreSql" Version="4.17.0" />
+    <PackageReference Include="Testcontainers.Redis" Version="4.17.0" />
     <PackageReference Include="Microsoft.EntityFrameworkCore" Version="10.0.5" />
     <PackageReference Include="Npgsql.EntityFrameworkCore.PostgreSQL" Version="10.0.1" />
     <PackageReference Include="coverlet.collector" Version="6.0.4">
diff --git a/tests/IamService.IntegrationTests/IntegrationTestBase.cs b/tests/IamService.IntegrationTests/IntegrationTestBase.cs
index 0784bee..bfc0904 100644
--- a/tests/IamService.IntegrationTests/IntegrationTestBase.cs
+++ b/tests/IamService.IntegrationTests/IntegrationTestBase.cs
@@ -33,6 +33,8 @@ public abstract class IntegrationTestBase : IAsyncLifetime
             .WithWebHostBuilder(builder =>
             {
                 builder.UseEnvironment("IntegrationTest");
+                // Outside Development the JWT handler requires an HTTPS authority; no test calls it.
+                builder.UseSetting("Keycloak:Authority", "https://keycloak.test/realms/banking");
 
                 builder.ConfigureServices(services =>
                 {
```

- [ ] **Step 3: Sửa KYC**

```diff
diff --git a/Directory.Packages.props b/Directory.Packages.props
index 460797e..5c5a3c1 100644
--- a/Directory.Packages.props
+++ b/Directory.Packages.props
@@ -40,10 +40,10 @@
   </ItemGroup>
   <!-- Observability -->
   <ItemGroup>
-    <PackageVersion Include="OpenTelemetry.Extensions.Hosting" Version="1.11.2" />
-    <PackageVersion Include="OpenTelemetry.Instrumentation.AspNetCore" Version="1.11.1" />
-    <PackageVersion Include="OpenTelemetry.Instrumentation.Http" Version="1.11.1" />
-    <PackageVersion Include="OpenTelemetry.Exporter.OpenTelemetryProtocol" Version="1.11.2" />
+    <PackageVersion Include="OpenTelemetry.Extensions.Hosting" Version="1.15.3" />
+    <PackageVersion Include="OpenTelemetry.Instrumentation.AspNetCore" Version="1.15.2" />
+    <PackageVersion Include="OpenTelemetry.Instrumentation.Http" Version="1.15.1" />
+    <PackageVersion Include="OpenTelemetry.Exporter.OpenTelemetryProtocol" Version="1.15.3" />
     <PackageVersion Include="Serilog.AspNetCore" Version="9.0.0" />
     <PackageVersion Include="Serilog.Sinks.Console" Version="6.0.0" />
     <PackageVersion Include="Serilog.Enrichers.Environment" Version="3.0.1" />
@@ -57,7 +57,7 @@
     <PackageVersion Include="NSubstitute" Version="5.3.0" />
     <PackageVersion Include="NSubstitute.Analyzers.CSharp" Version="1.0.17" />
     <PackageVersion Include="Microsoft.AspNetCore.Mvc.Testing" Version="9.0.3" />
-    <PackageVersion Include="Testcontainers.PostgreSql" Version="4.4.0" />
+    <PackageVersion Include="Testcontainers.PostgreSql" Version="4.17.0" />
     <PackageVersion Include="NetArchTest.Rules" Version="1.3.2" />
     <PackageVersion Include="coverlet.collector" Version="6.0.4" />
   </ItemGroup>
```

- [ ] **Step 4: Test cả hai bằng đúng lệnh của CI**

```bash
ci() { cd /d/workspace/banking_training_new/$1 && dotnet restore $2.slnx -p:NuGetAuditMode=all "-warnaserror:NU1903;NU1904" && dotnet build $2.slnx -c Release --no-restore && dotnet test $2.slnx -c Release --no-build && dotnet publish src/$2.Api/$2.Api.csproj -c Release --no-build -o $SCRATCH/apps/$3; }
ci backend-iam-service IamService iam-service; ci backend-kyc-service KycService kyc-service
```

Expected: IAM 66 pass (51 unit, 10 architecture, 5 integration); KYC 29 pass (23 unit, 6 architecture). Project integration của KYC chưa có test nào: ghi nhận, không tính là đã kiểm.

- [ ] **Step 5: Tạo `backend-iam-service/Dockerfile`**

```dockerfile
# syntax=docker/dockerfile:1
# Context = thư mục `dotnet publish` của CI (đã test), không build lại trong image.
FROM mcr.microsoft.com/dotnet/aspnet:10.0-noble-chiseled
WORKDIR /app
COPY . .
EXPOSE 8080
ENTRYPOINT ["dotnet", "IamService.Api.dll"]
```

- [ ] **Step 6: Thay toàn bộ `backend-kyc-service/Dockerfile`**

```dockerfile
# syntax=docker/dockerfile:1
# Context = thư mục `dotnet publish` của CI (đã test), không build lại trong image.
FROM mcr.microsoft.com/dotnet/aspnet:10.0-noble-chiseled
WORKDIR /app
COPY . .
EXPOSE 8080
ENTRYPOINT ["dotnet", "KycService.Api.dll"]
```

- [ ] **Step 7: Đóng thử và quét**

```bash
export MSYS_NO_PATHCONV=1; T=aquasec/trivy:0.58.1; B=D:/workspace/banking_training_new
for s in iam kyc; do docker build -q -t bt-$s:try -f $B/backend-$s-service/Dockerfile "$(cygpath -m $SCRATCH/apps/$s-service)" >/dev/null
docker run -v /var/run/docker.sock:/var/run/docker.sock -v cicd-poc-trivy:/root/.cache/trivy $T image --cache-backend memory --skip-db-update --skip-java-db-update --severity CRITICAL,HIGH --ignore-unfixed --exit-code 1 -q bt-$s:try >/dev/null 2>&1; echo "$s trivy=$? user=$(docker inspect bt-$s:try --format '{{.Config.User}}')"; done
```

Expected: `iam trivy=0 user=1654`, `kyc trivy=0 user=1654`.

- [ ] **Step 8: Tạo `backend-iam-service/.github/workflows/ci.yml`**

```yaml
# Pipeline dùng chung ở maihai86/bank-training-platform, ghim theo commit SHA.
name: ci

on:
  push:
    branches: [master]
  pull_request:
  workflow_dispatch:   # build lại image để lấy bản vá CVE mà không cần đổi code

# PR: huỷ run cũ. master: mỗi run một group để không run nào bị thay thế khi đang chờ
concurrency:
  group: ci-${{ github.event_name == 'pull_request' && github.ref || github.run_id }}
  cancel-in-progress: ${{ github.event_name == 'pull_request' }}

permissions:
  contents: read

jobs:
  build:
    uses: maihai86/bank-training-platform/.github/workflows/build-dotnet.yml@__PLATFORM_SHA__
    with:
      service: iam-service
      solution: IamService.slnx
      project: src/IamService.Api/IamService.Api.csproj

  code-scan:
    uses: maihai86/bank-training-platform/.github/workflows/code-scan.yml@__PLATFORM_SHA__
    permissions:
      contents: read
      security-events: write
    with:
      language: csharp

  image:
    needs: build
    uses: maihai86/bank-training-platform/.github/workflows/image.yml@__PLATFORM_SHA__
    permissions:
      contents: read
      packages: write
      id-token: write
      security-events: write
    with:
      service: iam-service
```

- [ ] **Step 9: Tạo `backend-kyc-service/.github/workflows/ci.yml`**

```yaml
# Pipeline dùng chung ở maihai86/bank-training-platform, ghim theo commit SHA.
name: ci

on:
  push:
    branches: [master]
  pull_request:
  workflow_dispatch:   # build lại image để lấy bản vá CVE mà không cần đổi code

# PR: huỷ run cũ. master: mỗi run một group để không run nào bị thay thế khi đang chờ
concurrency:
  group: ci-${{ github.event_name == 'pull_request' && github.ref || github.run_id }}
  cancel-in-progress: ${{ github.event_name == 'pull_request' }}

permissions:
  contents: read

jobs:
  build:
    uses: maihai86/bank-training-platform/.github/workflows/build-dotnet.yml@__PLATFORM_SHA__
    with:
      service: kyc-service
      solution: KycService.slnx
      project: src/KycService.Api/KycService.Api.csproj

  code-scan:
    uses: maihai86/bank-training-platform/.github/workflows/code-scan.yml@__PLATFORM_SHA__
    permissions:
      contents: read
      security-events: write
    with:
      language: csharp

  image:
    needs: build
    uses: maihai86/bank-training-platform/.github/workflows/image.yml@__PLATFORM_SHA__
    permissions:
      contents: read
      packages: write
      id-token: write
      security-events: write
    with:
      service: kyc-service
```

- [ ] **Step 10: Tạo `.github/dependabot.yml` ở cả hai repo**

```yaml
version: 2
updates:
  - package-ecosystem: github-actions
    directory: /
    schedule:
      interval: weekly
  - package-ecosystem: docker
    directory: /
    schedule:
      interval: weekly
  - package-ecosystem: nuget
    directory: /
    schedule:
      interval: weekly
    open-pull-requests-limit: 5
```

- [ ] **Step 11: Bàn giao — USER chạy**

```bash
for r in backend-iam-service backend-kyc-service; do cd /d/workspace/banking_training_new/$r
  grep -c __PLATFORM_SHA__ .github/workflows/ci.yml   # phải là 0
  git add -A && git status --short && git commit -m "ci: Build, scan and sign image" && git push; done
```

### Task 6: `frontend-identity-mfe`

**Files:** theo bản đồ file. Bối cảnh: `federation.config.js` và `package-lock.json` đang bị `.gitignore` nên clone sạch không build được; Karma trỏ sai chỗ nên chạy 0 test.

- [ ] **Step 1: Xác nhận lỗi**

```bash
cd /d/workspace/banking_training_new/frontend-identity-mfe && git check-ignore federation.config.js package-lock.json; npm run test:ci 2>&1 | tail -2
```

Expected: in ra cả hai tên file; `Unknown argument: coverage`.

- [ ] **Step 2: Áp dụng bản sửa.** Gồm một bug thật: `RegistrationStore` đọc `HttpErrorResponse` như `ApiError`, nên khi email trùng, người dùng thấy chuỗi lỗi kỹ thuật. Phần còn lại là test lệch với code và biến không dùng.

```diff
diff --git a/.gitignore b/.gitignore
index b93f7d6..56ac03f 100644
--- a/.gitignore
+++ b/.gitignore
@@ -6,13 +6,13 @@ out-tsc/
 *.d.ts
 *.js.map
 *.js
+!federation.config.js
 
 # Node
 node_modules/
 npm-debug.log
 yarn-error.log
 pnpm-debug.log
-package-lock.json
 yarn.lock
 pnpm-lock.yaml
 
diff --git a/angular.json b/angular.json
index ab996ec..6b51030 100644
--- a/angular.json
+++ b/angular.json
@@ -97,7 +97,8 @@
         "test": {
           "builder": "@angular-devkit/build-angular:karma",
           "options": {
-            "polyfills": [],
+            "polyfills": ["zone.js", "zone.js/testing"],
+            "include": ["../tests/unit/**/*.spec.ts"],
             "tsConfig": "tsconfig.spec.json",
             "assets": [
               { "glob": "**/*", "input": "src/assets", "output": "/assets" }
diff --git a/package.json b/package.json
index 5590889..c610c28 100644
--- a/package.json
+++ b/package.json
@@ -6,8 +6,8 @@
     "start": "ng serve",
     "build": "ng build",
     "build:prod": "ng build --configuration production",
-    "test": "ng test --coverage",
-    "test:ci": "ng test --watch=false --coverage --browsers ChromeHeadless",
+    "test": "ng test --code-coverage",
+    "test:ci": "ng test --watch=false --code-coverage --browsers ChromeHeadless",
     "lint": "ng lint",
     "e2e": "playwright test"
   },
@@ -37,12 +37,15 @@
     "@playwright/test": "^1.44.0",
     "@testing-library/angular": "^17.0.0",
     "@types/jasmine": "~5.1.0",
+    "angular-eslint": "^19.8.1",
+    "eslint": "^9.39.5",
     "jasmine-core": "~5.3.0",
     "karma": "~6.4.0",
     "karma-chrome-launcher": "~3.2.0",
     "karma-coverage": "~2.2.0",
     "karma-jasmine": "~5.1.0",
     "karma-jasmine-html-reporter": "~2.1.0",
-    "typescript": "~5.6.0"
+    "typescript": "~5.6.0",
+    "typescript-eslint": "^8.77.0"
   }
 }
diff --git a/src/app/core/auth/auth.guard.ts b/src/app/core/auth/auth.guard.ts
index 5282703..8e45c1d 100644
--- a/src/app/core/auth/auth.guard.ts
+++ b/src/app/core/auth/auth.guard.ts
@@ -2,7 +2,7 @@ import { inject } from '@angular/core';
 import { CanActivateFn, Router } from '@angular/router';
 import { TokenStore } from './token.store';
 
-export const authGuard: CanActivateFn = (route) => {
+export const authGuard: CanActivateFn = () => {
   const tokenStore = inject(TokenStore);
   const router = inject(Router);
 
diff --git a/src/app/features/ekyc/services/liveness-sdk.service.ts b/src/app/features/ekyc/services/liveness-sdk.service.ts
index 8ccb03d..ab3fe95 100644
--- a/src/app/features/ekyc/services/liveness-sdk.service.ts
+++ b/src/app/features/ekyc/services/liveness-sdk.service.ts
@@ -11,10 +11,10 @@ export class LivenessSdkService {
    * Starts an interactive liveness check session.
    * Resolves with a result token to send to the backend.
    */
-  async startSession(sessionToken: string): Promise<string> {
+  async startSession(_sessionToken: string): Promise<string> {
     // TODO: Replace with actual Azure AI Face SDK call
     // Example: return await AzureFaceLiveness.start({ sessionToken });
-    return new Promise((resolve, reject) => {
+    return new Promise((resolve) => {
       // Stub — will be replaced with vendor SDK integration
       console.warn('[LivenessSdkService] Liveness SDK not yet integrated. Using stub.');
       setTimeout(() => resolve(`stub-result-token-${Date.now()}`), 2000);
diff --git a/src/app/features/ekyc/store/ekyc.store.ts b/src/app/features/ekyc/store/ekyc.store.ts
index e00a835..26ae1ba 100644
--- a/src/app/features/ekyc/store/ekyc.store.ts
+++ b/src/app/features/ekyc/store/ekyc.store.ts
@@ -5,7 +5,6 @@ import { pipe, switchMap, tap } from 'rxjs';
 import { tapResponse } from '@ngrx/operators';
 import { Router } from '@angular/router';
 import { KycApiService } from '../services/kyc.api.service';
-import { LivenessSdkService } from '../services/liveness-sdk.service';
 
 type KycStep = 'document_upload' | 'liveness' | 'review' | 'pending' | 'approved' | 'rejected';
 
@@ -47,7 +46,6 @@ export const EkycStore = signalStore(
   withMethods((
     store,
     kycApi      = inject(KycApiService),
-    livenessSDK = inject(LivenessSdkService),
     router      = inject(Router),
   ) => ({
 
diff --git a/src/app/features/registration/store/registration.store.ts b/src/app/features/registration/store/registration.store.ts
index be8b701..0ce953a 100644
--- a/src/app/features/registration/store/registration.store.ts
+++ b/src/app/features/registration/store/registration.store.ts
@@ -1,4 +1,5 @@
 import { signalStore, withState, withMethods, withComputed, patchState } from '@ngrx/signals';
+import { HttpErrorResponse } from '@angular/common/http';
 import { computed, inject } from '@angular/core';
 import { rxMethod } from '@ngrx/signals/rxjs-interop';
 import { pipe, switchMap, tap } from 'rxjs';
@@ -6,7 +7,7 @@ import { tapResponse } from '@ngrx/operators';
 import { Router } from '@angular/router';
 import { RegistrationApiService } from '../services/registration.api.service';
 import { TokenStore } from '../../../core/auth/token.store';
-import { ApiError } from '../../../core/errors/api-error.model';
+import { ErrorHandlerService } from '../../../core/errors/error-handler.service';
 
 export interface RegistrationFormData {
   // Step 1
@@ -46,6 +47,7 @@ export const RegistrationStore = signalStore(
     registrationApi = inject(RegistrationApiService),
     tokenStore      = inject(TokenStore),
     router          = inject(Router),
+    errorHandler    = inject(ErrorHandlerService),
   ) => ({
 
     saveStep(step: number, data: Partial<RegistrationFormData>): void {
@@ -67,13 +69,14 @@ export const RegistrationStore = signalStore(
                 patchState(store, { isSubmitting: false });
                 router.navigate(['/auth/kyc']);
               },
-              error: (err: ApiError) => {
+              error: (err: HttpErrorResponse) => {
+                const errorCode = errorHandler.extractCode(err);
                 patchState(store, {
                   isSubmitting: false,
-                  errorCode: err.code,
-                  errorMessage: err.code === 'EMAIL_EXISTS'
+                  errorCode,
+                  errorMessage: errorCode === 'EMAIL_EXISTS'
                     ? 'Email này đã được sử dụng. Vui lòng đăng nhập hoặc dùng email khác.'
-                    : (err.message ?? 'Đăng ký thất bại. Vui lòng thử lại.'),
+                    : errorHandler.extractMessage(err),
                 });
               },
             })
diff --git a/tests/unit/core/auth/auth.guard.spec.ts b/tests/unit/core/auth/auth.guard.spec.ts
index 3c43524..a6585f1 100644
--- a/tests/unit/core/auth/auth.guard.spec.ts
+++ b/tests/unit/core/auth/auth.guard.spec.ts
@@ -38,20 +38,18 @@ describe('authGuard', () => {
     expect(result).toBe(true);
   });
 
-  it('should redirect to /auth/login when no token is present', () => {
+  it('should redirect to /login when no token is present', () => {
     const result = runGuard();
     expect(result).not.toBe(true);
 
-    const urlTree = router.createUrlTree(['/auth/login']);
-    // Result should be a UrlTree pointing to login
-    expect(result.toString()).toContain('auth/login');
+    expect(result.toString()).toBe('/login?returnUrl=%2F');
   });
 
-  it('should redirect to /auth/login after tokens are cleared', () => {
+  it('should redirect to /login after tokens are cleared', () => {
     tokenStore.setTokens({ accessToken: 'at', refreshToken: 'rt', expiresIn: 300 });
     tokenStore.clearTokens();
 
     const result = runGuard();
-    expect(result.toString()).toContain('auth/login');
+    expect(result.toString()).toBe('/login?returnUrl=%2F');
   });
 });
diff --git a/tests/unit/core/auth/kyc-status.guard.spec.ts b/tests/unit/core/auth/kyc-status.guard.spec.ts
index 86b8d18..693092b 100644
--- a/tests/unit/core/auth/kyc-status.guard.spec.ts
+++ b/tests/unit/core/auth/kyc-status.guard.spec.ts
@@ -1,14 +1,15 @@
 import { TestBed, fakeAsync, tick } from '@angular/core/testing';
 import { provideHttpClient } from '@angular/common/http';
 import { HttpTestingController, provideHttpClientTesting } from '@angular/common/http/testing';
-import { provideRouter, ActivatedRouteSnapshot, RouterStateSnapshot } from '@angular/router';
+import { provideRouter, ActivatedRouteSnapshot, GuardResult, RouterStateSnapshot } from '@angular/router';
+import { Observable } from 'rxjs';
 import { kycStatusGuard } from '../../../../src/app/core/auth/kyc-status.guard';
 import { environment } from '../../../../src/environments/environment';
 
 function runGuard() {
   return TestBed.runInInjectionContext(() =>
     kycStatusGuard({} as ActivatedRouteSnapshot, {} as RouterStateSnapshot)
-  );
+  ) as Observable<GuardResult>;
 }
 
 describe('kycStatusGuard', () => {
@@ -38,27 +39,27 @@ describe('kycStatusGuard', () => {
     expect(result).toBe(true);
   }));
 
-  it('should redirect to /auth/kyc when KYC status is PENDING', fakeAsync(() => {
+  it('should redirect to /kyc when KYC status is PENDING', fakeAsync(() => {
     let result: unknown;
     runGuard().subscribe((r) => (result = r));
 
     http.expectOne(`${environment.apiBaseUrl}/kyc/status`).flush({ status: 'PENDING' });
     tick();
 
-    expect((result as { toString(): string }).toString()).toContain('auth/kyc');
+    expect((result as { toString(): string }).toString()).toBe('/kyc');
   }));
 
-  it('should redirect to /auth/kyc when KYC status is NOT_STARTED', fakeAsync(() => {
+  it('should redirect to /kyc when KYC status is NOT_STARTED', fakeAsync(() => {
     let result: unknown;
     runGuard().subscribe((r) => (result = r));
 
     http.expectOne(`${environment.apiBaseUrl}/kyc/status`).flush({ status: 'NOT_STARTED' });
     tick();
 
-    expect((result as { toString(): string }).toString()).toContain('auth/kyc');
+    expect((result as { toString(): string }).toString()).toBe('/kyc');
   }));
 
-  it('should redirect to /auth/login when the API call fails', fakeAsync(() => {
+  it('should redirect to /login when the API call fails', fakeAsync(() => {
     let result: unknown;
     runGuard().subscribe((r) => (result = r));
 
@@ -68,6 +69,6 @@ describe('kycStatusGuard', () => {
     );
     tick();
 
-    expect((result as { toString(): string }).toString()).toContain('auth/login');
+    expect((result as { toString(): string }).toString()).toBe('/login');
   }));
 });
diff --git a/tests/unit/features/login/login.store.spec.ts b/tests/unit/features/login/login.store.spec.ts
index ebd98da..cf6551a 100644
--- a/tests/unit/features/login/login.store.spec.ts
+++ b/tests/unit/features/login/login.store.spec.ts
@@ -4,8 +4,35 @@ import { HttpTestingController, provideHttpClientTesting } from '@angular/common
 import { provideRouter } from '@angular/router';
 import { LoginStore } from '../../../../src/app/features/login/store/login.store';
 import { TokenStore } from '../../../../src/app/core/auth/token.store';
+import { LoginRequest, LoginResponse } from '../../../../src/app/features/login/services/login.api.service';
 import { environment } from '../../../../src/environments/environment';
 
+// rememberDevice: true keeps the store on the trust-device prompt. Without it a successful login assigns
+// window.location.href, which reloads the Karma page and aborts the run.
+const REQUEST: LoginRequest = {
+  email: 'user@test.com',
+  password: 'Test@1234',
+  codeChallenge: 'abc',
+  codeChallengeMethod: 'S256',
+  rememberDevice: true,
+};
+
+const SUCCESS: LoginResponse = {
+  requiresMfa: false,
+  mfaToken: null,
+  accessToken: 'at',
+  refreshToken: 'rt',
+  expiresIn: 300,
+  sessionId: 'sess-1',
+};
+
+const MFA_REQUIRED: LoginResponse = {
+  ...SUCCESS,
+  requiresMfa: true,
+  mfaToken: 'mfa-tok',
+  accessToken: null,
+};
+
 describe('LoginStore', () => {
   let store: InstanceType<typeof LoginStore>;
   let tokenStore: InstanceType<typeof TokenStore>;
@@ -36,33 +63,33 @@ describe('LoginStore', () => {
   });
 
   it('should set loading state on login', fakeAsync(() => {
-    store.login({ email: 'user@test.com', password: 'Test@1234', codeChallenge: 'abc' });
+    store.login(REQUEST);
 
     expect(store.isLoading()).toBe(true);
 
     const req = http.expectOne(`${environment.apiBaseUrl}/auth/login`);
-    req.flush({ status: 'SUCCESS', tokens: { accessToken: 'at', refreshToken: 'rt', expiresIn: 300 } });
+    req.flush(SUCCESS);
     tick();
 
     expect(store.isLoading()).toBe(false);
   }));
 
-  it('should transition to success phase on successful login without MFA', fakeAsync(() => {
-    store.login({ email: 'user@test.com', password: 'Test@1234', codeChallenge: 'abc' });
+  it('should store tokens and prompt to trust the device on login without MFA', fakeAsync(() => {
+    store.login(REQUEST);
 
     const req = http.expectOne(`${environment.apiBaseUrl}/auth/login`);
-    req.flush({ status: 'SUCCESS', tokens: { accessToken: 'at', refreshToken: 'rt', expiresIn: 300 } });
+    req.flush(SUCCESS);
     tick();
 
-    expect(store.phase()).toBe('success');
+    expect(store.phase()).toBe('trust_device_prompt');
     expect(tokenStore.accessToken()).toBe('at');
   }));
 
   it('should transition to mfa_pending phase when MFA is required', fakeAsync(() => {
-    store.login({ email: 'user@test.com', password: 'Test@1234', codeChallenge: 'abc' });
+    store.login(REQUEST);
 
     const req = http.expectOne(`${environment.apiBaseUrl}/auth/login`);
-    req.flush({ status: 'MFA_REQUIRED', mfaSessionToken: 'mfa-tok', mfaType: 'TOTP' });
+    req.flush(MFA_REQUIRED);
     tick();
 
     expect(store.phase()).toBe('mfa_pending');
@@ -71,7 +98,7 @@ describe('LoginStore', () => {
   }));
 
   it('should set errorMessage on login failure', fakeAsync(() => {
-    store.login({ email: 'user@test.com', password: 'wrong', codeChallenge: 'abc' });
+    store.login({ ...REQUEST, password: 'wrong' });
 
     const req = http.expectOne(`${environment.apiBaseUrl}/auth/login`);
     req.flush({ code: 'INVALID_CREDENTIALS', message: 'Invalid' }, { status: 401, statusText: 'Unauthorized' });
@@ -82,9 +109,9 @@ describe('LoginStore', () => {
   }));
 
   it('should reset to idle phase on reset()', fakeAsync(() => {
-    store.login({ email: 'u@t.com', password: 'p', codeChallenge: 'c' });
+    store.login(REQUEST);
     const req = http.expectOne(`${environment.apiBaseUrl}/auth/login`);
-    req.flush({ status: 'MFA_REQUIRED', mfaSessionToken: 't', mfaType: 'TOTP' });
+    req.flush(MFA_REQUIRED);
     tick();
 
     store.reset();
diff --git a/tests/unit/features/registration/registration.store.spec.ts b/tests/unit/features/registration/registration.store.spec.ts
index 2b04969..16ce171 100644
--- a/tests/unit/features/registration/registration.store.spec.ts
+++ b/tests/unit/features/registration/registration.store.spec.ts
@@ -22,7 +22,7 @@ describe('RegistrationStore', () => {
         TokenStore,
         provideHttpClient(),
         provideHttpClientTesting(),
-        provideRouter([]),
+        provideRouter([{ path: '**', children: [] }]),
       ],
     });
 
diff --git a/tests/unit/features/sessions/sessions.store.spec.ts b/tests/unit/features/sessions/sessions.store.spec.ts
index 48ef490..0e8963b 100644
--- a/tests/unit/features/sessions/sessions.store.spec.ts
+++ b/tests/unit/features/sessions/sessions.store.spec.ts
@@ -9,17 +9,21 @@ const MOCK_SESSIONS: ActiveSession[] = [
   {
     id: 'sess-1',
     deviceName: 'Chrome on Windows',
+    browserInfo: 'Chrome 120',
+    startedAt: '2026-04-07T08:00:00Z',
     ipAddress: '192.168.1.1',
     location: 'Ho Chi Minh City, VN',
-    lastActivity: '2026-04-07T09:00:00Z',
+    lastActivityAt: '2026-04-07T09:00:00Z',
     isCurrent: true,
   },
   {
     id: 'sess-2',
     deviceName: 'Safari on iPhone',
+    browserInfo: 'Safari 17',
+    startedAt: '2026-04-06T17:00:00Z',
     ipAddress: '10.0.0.5',
     location: 'Hanoi, VN',
-    lastActivity: '2026-04-06T18:00:00Z',
+    lastActivityAt: '2026-04-06T18:00:00Z',
     isCurrent: false,
   },
 ];
diff --git a/tests/unit/features/trusted-devices/trusted-devices.store.spec.ts b/tests/unit/features/trusted-devices/trusted-devices.store.spec.ts
index 57dd4fc..aaba39b 100644
--- a/tests/unit/features/trusted-devices/trusted-devices.store.spec.ts
+++ b/tests/unit/features/trusted-devices/trusted-devices.store.spec.ts
@@ -9,17 +9,17 @@ const MOCK_DEVICES: TrustedDevice[] = [
   {
     id: 'dev-1',
     name: 'Chrome on Windows',
-    browser: 'Chrome',
-    os: 'Windows 10',
-    lastSeen: '2026-04-06T10:00:00Z',
+    browserInfo: 'Chrome on Windows 10',
+    ipAddress: '192.168.1.1',
+    lastUsedAt: '2026-04-06T10:00:00Z',
     isCurrent: true,
   },
   {
     id: 'dev-2',
     name: 'Safari on iPhone',
-    browser: 'Safari',
-    os: 'iOS 17',
-    lastSeen: '2026-04-05T08:30:00Z',
+    browserInfo: 'Safari on iOS 17',
+    ipAddress: '10.0.0.5',
+    lastUsedAt: '2026-04-05T08:30:00Z',
     isCurrent: false,
   },
 ];
```

- [ ] **Step 3: Tạo `eslint.config.mjs`**

```js
import angular from 'angular-eslint';
import tseslint from 'typescript-eslint';

export default tseslint.config(
  {
    files: ['**/*.ts'],
    extends: [...tseslint.configs.recommended, ...angular.configs.tsRecommended],
    processor: angular.processInlineTemplates,
    rules: {
      '@typescript-eslint/no-unused-vars': ['error', { argsIgnorePattern: '^_' }],
    },
  },
  {
    files: ['**/*.html'],
    extends: [...angular.configs.templateRecommended],
  },
);
```

- [ ] **Step 4: Cài dependency và cập nhật lock file**

Run: `npm install && npm ci`
Expected: exit 0.

- [ ] **Step 5: USER sửa một dòng lint.** Claude không được đọc file này. Trong `src/app/features/reset-credentials/components/reset-complete/reset-complete.component.ts`, dòng 1: bỏ `inject` khỏi câu import (ESLint báo không dùng tới).

- [ ] **Step 6: Chạy như CI**

Run: `npm run lint && npm run test:ci && npm run build:prod`
Expected: lint 0 error (1 warning `use-lifecycle-interface`); `TOTAL: 87 SUCCESS`; có `dist/identity-mfe/browser/remoteEntry.json`. Nếu số test là 0 thì coi là FAIL dù exit code thế nào.

- [ ] **Step 7: Tạo `docker/nginx.conf`**

```nginx
server {
    listen 8080;
    root /usr/share/nginx/html;

    # Shell luôn phải lấy bản mới nhất của hai file này, nếu không sẽ trỏ tới chunk đã đổi hash
    location ~ ^/(index\.html|remoteEntry\.json|importmap\.json)$ {
        add_header Cache-Control "no-store";
    }

    location / {
        try_files $uri /index.html;
    }
}
```

- [ ] **Step 8: Tạo `Dockerfile`**

```dockerfile
# syntax=docker/dockerfile:1
# Context = bundle production của CI; `src` = gốc repo (build context phụ) để lấy cấu hình nginx.
FROM nginxinc/nginx-unprivileged:1.31-alpine
USER root
RUN apk upgrade --no-cache
COPY --from=src docker/nginx.conf /etc/nginx/conf.d/default.conf
COPY . /usr/share/nginx/html
USER 101
EXPOSE 8080
```

- [ ] **Step 9: Đóng thử, quét, chạy**

```bash
export MSYS_NO_PATHCONV=1; T=aquasec/trivy:0.58.1
docker build -q -t bt-mfe:try -f Dockerfile --build-context src=. dist/identity-mfe/browser
docker run -v /var/run/docker.sock:/var/run/docker.sock -v cicd-poc-trivy:/root/.cache/trivy $T image --cache-backend memory --skip-db-update --skip-java-db-update --severity CRITICAL,HIGH --ignore-unfixed --exit-code 1 -q bt-mfe:try >/dev/null 2>&1; echo "trivy=$?"
C=$(docker run -d --read-only --tmpfs /tmp --cap-drop ALL -p 127.0.0.1:28090:8080 bt-mfe:try); sleep 3
python -c "
import urllib.request
for p in ['/', '/remoteEntry.json', '/some/spa/route']:
    r = urllib.request.urlopen('http://127.0.0.1:28090' + p); print(p, r.status, r.headers.get('Cache-Control'))"
docker stop $C
```

Expected: `trivy=0`; cả ba đường dẫn trả `200 no-store`.

- [ ] **Step 10: Tạo `.github/workflows/ci.yml`**

```yaml
# Pipeline dùng chung ở maihai86/bank-training-platform, ghim theo commit SHA.
name: ci

on:
  push:
    branches: [master]
  pull_request:
  workflow_dispatch:   # build lại image để lấy bản vá CVE mà không cần đổi code

# PR: huỷ run cũ. master: mỗi run một group để không run nào bị thay thế khi đang chờ
concurrency:
  group: ci-${{ github.event_name == 'pull_request' && github.ref || github.run_id }}
  cancel-in-progress: ${{ github.event_name == 'pull_request' }}

permissions:
  contents: read

jobs:
  build:
    uses: maihai86/bank-training-platform/.github/workflows/build-angular.yml@__PLATFORM_SHA__
    with:
      service: identity-mfe
      dist-path: dist/identity-mfe/browser
      # Tạm thời: Angular 19 không còn bản vá cho các lỗ hổng High. Xoá dòng dưới khi đã nâng lên 21.
      audit-blocking: false

  code-scan:
    uses: maihai86/bank-training-platform/.github/workflows/code-scan.yml@__PLATFORM_SHA__
    permissions:
      contents: read
      security-events: write
    with:
      language: javascript-typescript

  image:
    needs: build
    uses: maihai86/bank-training-platform/.github/workflows/image.yml@__PLATFORM_SHA__
    permissions:
      contents: read
      packages: write
      id-token: write
      security-events: write
    with:
      service: identity-mfe
```

- [ ] **Step 11: Tạo `.github/dependabot.yml`** (chặn major vì đang hoãn nâng Angular)

```yaml
version: 2
updates:
  - package-ecosystem: github-actions
    directory: /
    schedule:
      interval: weekly
  - package-ecosystem: docker
    directory: /
    schedule:
      interval: weekly
  - package-ecosystem: npm
    directory: /
    schedule:
      interval: weekly
    open-pull-requests-limit: 5
    ignore:
      - dependency-name: "*"
        update-types: ["version-update:semver-major"]
```

- [ ] **Step 12: Bàn giao — USER chạy**

```bash
cd /d/workspace/banking_training_new/frontend-identity-mfe
grep -c __PLATFORM_SHA__ .github/workflows/ci.yml   # phải là 0
git add -A && git status --short                     # phải thấy federation.config.js và package-lock.json
git commit -m "ci: Make the app buildable from a clean clone and publish a signed image" && git push
```

### Task 7: Review trước khi bàn giao

- [ ] **Step 1: Lint platform cùng 4 caller**

```bash
L=$SCRATCH/lint-all; B=/d/workspace/banking_training_new; mkdir -p $L
cp $B/bank-training-platform/.github/workflows/*.yml $L/
for r in backend-core-banking backend-iam-service backend-kyc-service frontend-identity-mfe; do cp $B/$r/.github/workflows/ci.yml $L/ci-$r.yml; done
MSYS_NO_PATHCONV=1 docker run --user 0 -v "$(cygpath -m $L):/repo/.github/workflows:ro" -w /repo --entrypoint sh rhysd/actionlint:1.7.7 -c 'mkdir -p .git && actionlint -no-color'; echo "exit $?"
```

Expected: `exit 0`.

- [ ] **Step 2: Quét placeholder**

```bash
cd /d/workspace/banking_training_new && grep -rnE 'TBD|__PLATFORM_SHA__' bank-training-platform/.github bank-training-platform/scripts bank-training-platform/README.md backend-*/.github backend-*/Dockerfile frontend-identity-mfe/.github frontend-identity-mfe/Dockerfile
```

Expected: không có kết quả.

- [ ] **Step 3: Reviewer độc lập** đối chiếu thay đổi với spec: quyền của từng job, input khớp giữa caller và workflow, không test nào bị skip.

### Task 8: Nghiệm thu trên GitHub (USER làm, Claude hỗ trợ đọc log)

- [ ] **Step 1:** CI xanh ở cả 4 repo: `https://github.com/maihai86/<repo>/actions`. Lần đầu kiểm luôn hai điều chưa chắc trong spec: CodeQL có chạy được với Java 25 và .NET 10 không, `npm ci` trên Linux có dùng được lock file tạo từ Windows không.
- [ ] **Step 2:** Chuyển 9 package `bank-training-*` sang Public nếu chưa phải (Your profile → Packages → package → Package settings).
- [ ] **Step 3:** Ở `bank-training-platform`, chạy tay workflow `verify-images`. Expected: `18 passed, 0 failed`.
- [ ] **Step 4: Chứng minh gate chặn thật.** Trong `backend-core-banking`, tạo branch `try/cve-gate`, sửa stage cuối của `Dockerfile`: đổi `FROM eclipse-temurin:25-jre-alpine` thành `FROM nginx:1.21-alpine` (base cũ, nhiều CVE đã có bản vá) và bỏ `apk upgrade --no-cache \` cùng `&&` theo sau. Push branch, mở PR tiêu đề `experiment: CVE gate (DO NOT MERGE)`. Expected: các job `image` đỏ ở bước `Trivy gate`, không package nào có version mới. Sau đó đóng PR, không merge.
- [ ] **Step 5: Chỉ đóng image có thay đổi.** Sửa một comment trong `account-service/src/main/java`, push `master`. Expected: đúng một job `image` cho `account-service`.
- [ ] **Step 6:** Ghi kết quả (ngày, link run, số image) vào cuối `docs/01-ci-pipeline.md`.
