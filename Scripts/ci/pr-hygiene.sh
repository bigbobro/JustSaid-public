#!/usr/bin/env bash
# PR hygiene steps. `.github/workflows/pr-validation.yml` runs one step per
# workflow step; a local runner reads those `run:` lines and runs the same
# steps, so the two cannot drift.
#
# Usage: bash Scripts/ci/pr-hygiene.sh <step>
#
# Inputs (environment):
#   GITHUB_BASE_REF        base branch for the whitespace diff (default main)
#   JUSTSAID_DIFF_BASE     optional exact base for the whitespace diff; when
#                          unset the diff uses origin/<GITHUB_BASE_REF>
#   JUSTSAID_REPOSITORY_ID, JUSTSAID_EVENT_NAME, JUSTSAID_PR_BASE_SHA,
#   JUSTSAID_PR_HEAD_SHA, GITHUB_SHA
#                          synthetic fixture gate and commit attribution inputs
#   JUSTSAID_REQUIRE_CANONICAL_REPOSITORY=1
#                          a non-canonical repository id fails instead of
#                          printing SKIP and exiting 0 (local runs)
#   JUSTSAID_REQUIRE_SWIFT=1
#                          require swift for the manifest and swiftc for the
#                          compiler probe (local runs)
set -euo pipefail

readonly CANONICAL_REPOSITORY_ID="1347255780"

step_whitespace() {
  local base_ref="${GITHUB_BASE_REF:-main}"
  local diff_base="${JUSTSAID_DIFF_BASE:-origin/${base_ref}}"
  git diff --check "${diff_base}...HEAD"
}

step_merge_markers() {
  local rc output
  # An unreadable tracked file can also make git grep exit 1, with a diagnostic.
  if output=$(git grep -n -E '^(<<<<<<<|>>>>>>>)' -- . 2>&1); then
    printf '%s\n' "$output"
    echo "Unresolved merge markers found." >&2
    exit 1
  else
    rc=$?
    if [[ "$rc" != 1 || -n "$output" ]]; then
      [[ -z "$output" ]] || printf '%s\n' "$output" >&2
      echo "MERGE_MARKERS_ERROR: git grep failed (exit $rc)" >&2
      exit "$rc"
    fi
  fi
}

# Private-only steps: in the sanitized public repository (other id) print a
# skip and exit 0 before touching any private-only file.
canonical_or_skip() {
  local label="$1"
  if [[ -z "${JUSTSAID_REPOSITORY_ID:-}" ]]; then
    echo "${label}_ERROR: github.repository_id is empty" >&2
    exit 1
  fi

  if [[ "$JUSTSAID_REPOSITORY_ID" != "$CANONICAL_REPOSITORY_ID" ]]; then
    if [[ "${JUSTSAID_REQUIRE_CANONICAL_REPOSITORY:-0}" == "1" ]]; then
      echo "${label}_ERROR: repository id=$JUSTSAID_REPOSITORY_ID is not canonical and this run requires the canonical gate" >&2
      exit 1
    fi
    echo "${label}_SKIP: non-canonical repository id=$JUSTSAID_REPOSITORY_ID"
    exit 0
  fi
}

step_synthetic_fixtures() {
  canonical_or_skip SYNTHETIC_FIXTURE_GATE

  local script="Scripts/verify-synthetic-fixtures.py"
  local registry="Verification/SyntheticFixtureRegistry.json"
  [[ -f "$script" ]] || {
    echo "SYNTHETIC_FIXTURE_GATE_ERROR: required script is missing: $script" >&2
    exit 1
  }
  [[ -f "$registry" ]] || {
    echo "SYNTHETIC_FIXTURE_GATE_ERROR: required registry is missing: $registry" >&2
    exit 1
  }

  python3 "$script" --self-test

  case "${JUSTSAID_EVENT_NAME:-}" in
    pull_request)
      [[ "${JUSTSAID_PR_BASE_SHA:-}" =~ ^[0-9a-f]{40}$ ]] || {
        echo "SYNTHETIC_FIXTURE_GATE_ERROR: pull_request base.sha is missing or invalid" >&2
        exit 1
      }
      [[ "${JUSTSAID_PR_HEAD_SHA:-}" =~ ^[0-9a-f]{40}$ ]] || {
        echo "SYNTHETIC_FIXTURE_GATE_ERROR: pull_request head.sha is missing or invalid" >&2
        exit 1
      }
      python3 "$script" \
        --base "$JUSTSAID_PR_BASE_SHA" \
        --head "$JUSTSAID_PR_HEAD_SHA"
      ;;
    workflow_dispatch)
      [[ "${GITHUB_SHA:-}" =~ ^[0-9a-f]{40}$ ]] || {
        echo "SYNTHETIC_FIXTURE_GATE_ERROR: selected ref SHA is missing or invalid" >&2
        exit 1
      }
      python3 "$script" --current-tree "$GITHUB_SHA"
      ;;
    *)
      echo "SYNTHETIC_FIXTURE_GATE_ERROR: unsupported event: ${JUSTSAID_EVENT_NAME:-}" >&2
      exit 1
      ;;
  esac
}

step_commit_attribution() {
  canonical_or_skip COMMIT_ATTRIBUTION

  local rule="Scripts/ci/commit_attribution.py"
  [[ -f "$rule" ]] || {
    echo "COMMIT_ATTRIBUTION_ERROR: required script is missing: $rule" >&2
    exit 1
  }

  case "${JUSTSAID_EVENT_NAME:-}" in
    pull_request)
      [[ "${JUSTSAID_PR_BASE_SHA:-}" =~ ^[0-9a-f]{40}$ && "${JUSTSAID_PR_HEAD_SHA:-}" =~ ^[0-9a-f]{40}$ ]] || {
        echo "COMMIT_ATTRIBUTION_ERROR: pull_request base.sha or head.sha is missing or invalid" >&2
        exit 1
      }
      python3 "$rule" --range "$JUSTSAID_PR_BASE_SHA" "$JUSTSAID_PR_HEAD_SHA"
      ;;
    workflow_dispatch)
      echo "COMMIT_ATTRIBUTION_SKIP: workflow_dispatch has no PR commit range"
      ;;
    *)
      echo "COMMIT_ATTRIBUTION_ERROR: unsupported event: ${JUSTSAID_EVENT_NAME:-}" >&2
      exit 1
      ;;
  esac
}

step_manifest() {
  if command -v swift >/dev/null 2>&1; then
    Scripts/lib/swift-tool.py swift package dump-package >/dev/null
  elif [[ "${JUSTSAID_REQUIRE_SWIFT:-0}" == "1" ]]; then
    echo "MANIFEST_ERROR: swift is not on PATH and this run requires it" >&2
    exit 1
  else
    echo "Swift is not installed on this Linux image; manifest parsing skipped."
  fi
}

step_check_map() {
  canonical_or_skip CHECK_MAP
  python3 Scripts/affected-checks.py --self-check
}

step_verification_args() {
  canonical_or_skip VERIFICATION_ARGS
  python3 Scripts/verify-verification-args.py
}

step_core_gate_retry() {
  canonical_or_skip CORE_GATE_RETRY
  python3 Scripts/verify-core-retry-selftest.py --ci
}

step_swift_tool() {
  canonical_or_skip SWIFT_TOOL
  python3 Scripts/swift-tool-selftest.py
}

step_core_gate_counts() {
  canonical_or_skip CORE_GATE_COUNTS
  python3 Scripts/verify-core-counts.py static
}

step_shell_syntax() {
  local script
  # pipefail propagates find errors, including after partial output.
  find Scripts -type f -name '*.sh' -print0 |
  while IFS= read -r -d '' script; do
    echo "checking $script"
    bash -n "$script"
  done
}

step_shellcheck() {
  if ! command -v shellcheck >/dev/null 2>&1; then
    echo "SHELLCHECK_ERROR: shellcheck is not on PATH. Install ShellCheck (https://www.shellcheck.net/) and rerun." >&2
    exit 1
  fi
  shellcheck --version
  git ls-files -z -- 'Scripts/*.sh' 'Verification/*.sh' '.githooks/*' |
    xargs -0 shellcheck -S error --
}

step_concurrency_policy() {
  python3 Scripts/verify-concurrency-policy.py
}

step_ci_cost_policy() {
  python3 Scripts/verify-ci-cost-policy.py
}

case "${1:-}" in
  whitespace) step_whitespace ;;
  merge-markers) step_merge_markers ;;
  synthetic-fixtures) step_synthetic_fixtures ;;
  commit-attribution) step_commit_attribution ;;
  manifest) step_manifest ;;
  check-map) step_check_map ;;
  verification-args) step_verification_args ;;
  core-gate-retry) step_core_gate_retry ;;
  swift-tool) step_swift_tool ;;
  core-gate-counts) step_core_gate_counts ;;
  shell-syntax) step_shell_syntax ;;
  shellcheck) step_shellcheck ;;
  concurrency-policy) step_concurrency_policy ;;
  ci-cost-policy) step_ci_cost_policy ;;
  *)
    echo "usage: $0 whitespace|merge-markers|synthetic-fixtures|commit-attribution|manifest|check-map|verification-args|core-gate-retry|swift-tool|core-gate-counts|shell-syntax|shellcheck|concurrency-policy|ci-cost-policy" >&2
    exit 2
    ;;
esac
