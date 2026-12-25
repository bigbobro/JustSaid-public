#!/usr/bin/env bash
# Public export policy steps. `.github/workflows/public-policy.yml` runs one
# step per workflow step; a local runner reads those `run:` lines and runs the
# same steps.
#
# Usage: bash Scripts/ci/public-policy.sh <step>
#
# Inputs (environment):
#   RUNNER_TEMP   scratch directory for the disposable public candidate
#   JUSTSAID_REQUIRE_SWIFT=1
#                 a missing swift fails the manifest step instead of printing
#                 "skipped" (local runs)
set -euo pipefail

candidate_dir() {
  if [[ -z "${RUNNER_TEMP:-}" ]]; then
    echo "PUBLIC_POLICY_ERROR: RUNNER_TEMP is not set" >&2
    exit 1
  fi
  printf '%s/justsaid-public-candidate\n' "$RUNNER_TEMP"
}

step_shell_syntax() {
  bash -n Scripts/export-public-repo.sh
}

step_python_syntax() {
  python3 -m py_compile Scripts/verify-public-tree.py
}

step_scanner_self_test() {
  python3 Scripts/verify-public-tree.py --self-test
}

step_export_candidate() {
  local candidate
  candidate="$(candidate_dir)"
  bash Scripts/export-public-repo.sh --dry-run --require-clean "$candidate"
}

step_candidate_manifest() {
  local candidate
  candidate="$(candidate_dir)"
  if command -v swift >/dev/null 2>&1; then
    Scripts/lib/swift-tool.py swift package --package-path "$candidate" dump-package >/dev/null
  elif [[ "${JUSTSAID_REQUIRE_SWIFT:-0}" == "1" ]]; then
    echo "MANIFEST_ERROR: swift is not on PATH and this run requires it" >&2
    exit 1
  else
    echo "Swift is not installed on this Linux image; manifest parsing skipped."
  fi
}

case "${1:-}" in
  shell-syntax) step_shell_syntax ;;
  python-syntax) step_python_syntax ;;
  scanner-self-test) step_scanner_self_test ;;
  export-candidate) step_export_candidate ;;
  candidate-manifest) step_candidate_manifest ;;
  *)
    echo "usage: $0 shell-syntax|python-syntax|scanner-self-test|export-candidate|candidate-manifest" >&2
    exit 2
    ;;
esac
