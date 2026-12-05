
#!/usr/bin/env bash

set -Eeuo pipefail

# ============================================================
# CONFIGURATION
# ============================================================

ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"

REPORT_DIR="$ROOT/.iac-reports"
LOG_DIR="$REPORT_DIR/logs"
WORK_DIR="$ROOT/checkov-work"
HELM_RENDER_DIR="$WORK_DIR/helm"

cd "$ROOT"

# ============================================================
# FUNCTIONS
# ============================================================

log() {
  printf '%s\n' "$*" >&2
}

fail() {
  log "ERROR: $*"
  exit 1
}

check_dependencies() {
  local dependency

  for dependency in python3 jq helm checkov; do
    if ! command -v "$dependency" >/dev/null 2>&1; then
      fail "Dependency not installed: $dependency"
    fi
  done

  local checkov_version
  checkov_version="$(checkov --version 2>&1 | tail -n 1 | tr -d '[:space:]')"

  if [[ "$checkov_version" != "3.4.14" ]]; then
    fail "Expected Checkov 3.4.14, found: $checkov_version"
  fi
}

# ------------------------------------------------------------
# Generic Checkov scan
#
# Arguments:
#   $1 = target path
#   $2 = framework
#   $3 = report name
#   $4 = target type: directory | file
#
# stdout: ONLY numeric failed count
# stderr: logs
# ------------------------------------------------------------

scan() {
  local target="$1"
  local framework="$2"
  local report="$3"
  local target_type="${4:-directory}"

  local output_dir="$REPORT_DIR/$report"
  local log_file="$LOG_DIR/$report.log"
  local json_file="$output_dir/results_json.json"

  mkdir -p "$output_dir" "$LOG_DIR"

  if [[ "$target_type" == "file" ]]; then
    [[ -s "$target" ]] || fail "Scan file does not exist or is empty: $target"
  else
    [[ -d "$target" ]] || fail "Scan directory does not exist: $target"
  fi

  log ""
  log "============================================================"
  log "Scanning: $target"
  log "Framework: $framework"
  log "Target type: $target_type"
  log "Report: $report"
  log "============================================================"

  local args=(
    --framework "$framework"
    --soft-fail
    --compact
    -o cli
    -o json
    -o sarif
    --output-file-path "$output_dir"
  )

  if [[ "$target_type" == "file" ]]; then
    args+=(--file "$target")
  else
    args+=(--directory "$target")
  fi

  if ! checkov "${args[@]}" > "$log_file" 2>&1; then
    cat "$log_file" >&2
    fail "Checkov execution failed: $report"
  fi

  cat "$log_file" >&2

  if [[ ! -s "$json_file" ]]; then
    fail "JSON report missing or empty: $json_file"
  fi

  local summary
  summary="$(jq -c '
    if type == "array" then
      [ .[] | {
        passed: (.summary.passed // 0),
        failed: (.summary.failed // 0),
        skipped: (.summary.skipped // 0),
        parsing_errors: (.summary.parsing_errors // 0),
        resource_count: (.summary.resource_count // 0)
      } ]
    else
      {
        passed: (.summary.passed // 0),
        failed: (.summary.failed // 0),
        skipped: (.summary.skipped // 0),
        parsing_errors: (.summary.parsing_errors // 0),
        resource_count: (.summary.resource_count // 0)
      }
    end
  ' "$json_file")"

  log "Checkov summary: $summary"

  local resource_count
  resource_count="$(jq -r '
    if type == "array" then
      [ .[].summary.resource_count // 0 ] | add // 0
    else
      .summary.resource_count // 0
    end
  ' "$json_file")"

  if (( resource_count == 0 )); then
    log "Checkov did not identify resources."
    log "Target: $target"
    log "Framework: $framework"
    log "Checkov log: $log_file"
    log "Checkov JSON: $json_file"

    fail "No resources scanned by Checkov: $report"
  fi

  local failed
  failed="$(jq -r '
    if type == "array" then
      [ .[].summary.failed // 0 ] | add // 0
    else
      .summary.failed // 0
    end
  ' "$json_file")"

  printf '%s\n' "$failed"
}

# ============================================================
# INITIALIZATION
# ============================================================

log "=================================="
log " Local DevSecOps - Checkov"
log "=================================="

check_dependencies

log "Checkov: $(checkov --version 2>&1 | tail -n 1)"
log "Helm: $(helm version --short)"

rm -rf "$REPORT_DIR" "$WORK_DIR"

mkdir -p \
  "$REPORT_DIR" \
  "$LOG_DIR" \
  "$HELM_RENDER_DIR"

# ============================================================
# TERRAFORM SCAN
# ============================================================

terraform_failed="$(scan "$ROOT/infra" terraform terraform)"

# ============================================================
# DOCKERFILE SCAN
# ============================================================

dockerfile_failed="$(scan "$ROOT" dockerfile dockerfile)"

# ============================================================
# HELM RENDER
# ============================================================

log ""
log "============================================================"
log "Rendering Helm chart"
log "============================================================"

HELM_CHART="$ROOT/deploy/helm/mbco-app"
HELM_VALUES="$HELM_CHART/ci/scan-values.yaml"
HELM_MANIFEST="$HELM_RENDER_DIR/manifests.yaml"

[[ -d "$HELM_CHART" ]] || fail "Helm chart not found: $HELM_CHART"
[[ -f "$HELM_VALUES" ]] || fail "Helm values not found: $HELM_VALUES"

helm lint "$HELM_CHART" -f "$HELM_VALUES"

helm template ci "$HELM_CHART" \
  --namespace iac-scan \
  -f "$HELM_VALUES" \
  > "$HELM_MANIFEST"

[[ -s "$HELM_MANIFEST" ]] || fail "Helm generated an empty manifest."

K8S_RESOURCE_COUNT="$(
  grep -cE '^kind:[[:space:]]*[^[:space:]]+' "$HELM_MANIFEST" || true
)"

log "Rendered Kubernetes resources: $K8S_RESOURCE_COUNT"

if (( K8S_RESOURCE_COUNT == 0 )); then
  log "First lines of generated manifest:"
  sed -n '1,100p' "$HELM_MANIFEST" >&2

  fail "No Kubernetes resources found in Helm output."
fi

log "Rendered manifests: $HELM_MANIFEST"

# ============================================================
# KUBERNETES / HELM SCAN
# ============================================================

helm_failed="$(scan "$HELM_MANIFEST" kubernetes checkov-helm file)"

# ============================================================
# RESULTS
# ============================================================

TOTAL_FAILED=$((terraform_failed + dockerfile_failed + helm_failed))

log ""
log "=================================="
log " RESULTS"
log "=================================="

log "Terraform:  $terraform_failed"
log "Dockerfile: $dockerfile_failed"
log "Helm:       $helm_failed"
log "TOTAL:      $TOTAL_FAILED"

log ""
log "Generated reports:"
find "$REPORT_DIR" -type f -print >&2

printf '%s\n' "$TOTAL_FAILED" > "$REPORT_DIR/failed.txt"

# ============================================================
# SECURITY GATE
# ============================================================

if (( TOTAL_FAILED > 0 )); then
  log "Checkov gate: FAILED"
  exit 1
fi

log "Checkov gate: PASSED"
