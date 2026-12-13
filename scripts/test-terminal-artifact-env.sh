#!/usr/bin/env bash

set -euo pipefail

# Fixtures supply their own custody values; never inherit the operator's credentials.
unset OP_SERVICE_ACCOUNT_TOKEN MOLTY_OP_SERVICE_ACCOUNT_TOKEN \
  PEEKABOO_OP_SERVICE_TOKEN_FILE PEEKABOO_MOLTY_OP_SERVICE_TOKEN_FILE

ROOT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
# shellcheck source=scripts/terminal-artifact-env.sh
source "$ROOT_DIR/scripts/terminal-artifact-env.sh"

TEST_DIR="$(mktemp -d "${TMPDIR:-/tmp}/peekaboo-terminal-env-test.XXXXXX")"
trap 'rm -rf -- "$TEST_DIR"' EXIT

fail() {
  printf 'test-terminal-artifact-env: %s\n' "$*" >&2
  exit 1
}

cat > "$TEST_DIR/probe" <<'EOF'
#!/usr/bin/env bash
set -euo pipefail
source "$1"
printf 'entered\n' > "$2/child-entered"
assertion=protected-variables
trap 'printf "terminal-env-probe: assertion=%s tool=%s exit=%s\n" "$assertion" "${tool:-none}" "$?" >&2' ERR
terminal_artifact_assert_build_env_is_clean
for name in CDPATH GLOBIGNORE BASH_FUNC_terminal_fixture; do
  assertion="unset-$name"
  [[ -z "${!name+x}" ]]
done
assertion=exact-trusted-path
[[ "$PATH" == /opt/homebrew/bin:/usr/local/bin:/usr/bin:/bin ]]
assertion=allowed-values
[[ "$HOME" == "$2/home" && "$TMPDIR" == "$2/tmp" ]]
[[ "$DEVELOPER_DIR" == "$2/developer" ]]
[[ "$MAC_RELEASE_CODESIGN_KEYCHAIN" == "$2/keychain" && "$CODESIGN_KEYCHAIN" == "$2/keychain" ]]
[[ "$CODESIGN_IDENTITY" == fixture-identity ]]
[[ "$SWIFTPM_MIRROR_CONFIG" == "$2/verified-source-mapping.json" ]]
[[ "$PEEKABOO_USE_RESOLVED_VERSIONS" == 1 && "$TERMINAL_FIXTURE_ALLOWED" == $'allowed value\nsecond line' ]]
assertion=tool-resolution
for tool in node pnpm npm python3 git codesign bash "peekaboo-rejected-${2##*.}" "peekaboo-absent-${2##*.}"; do
  # This checks the environment boundary, not the host's build-tool readiness.
  if resolved="$(command -v "$tool")"; then
    case "$resolved" in
      /opt/homebrew/bin/*|/usr/local/bin/*|/usr/bin/*|/bin/*) ;;
      *) printf 'terminal-env-probe: tool=%s unsafe-resolution\n' "$tool" >&2; exit 94 ;;
    esac
    [[ "$tool" != peekaboo-rejected-* && "$tool" != peekaboo-absent-* ]]
    printf 'tool=%s resolution=trusted\n' "$tool"
  else
    lookup_exit=$?
    [[ "$lookup_exit" == 1 && "$tool" != bash ]]
    printf 'tool=%s resolution=unavailable safe-refusal=true\n' "$tool"
  fi
done
assertion=custody
if [[ "$3" == build ]]; then
  [[ -z "${PEEKABOO_OP_SERVICE_TOKEN_FILE+x}" && -z "${PEEKABOO_MOLTY_OP_SERVICE_TOKEN_FILE+x}" ]]
else
  [[ "$PEEKABOO_OP_SERVICE_TOKEN_FILE" == "$2/primary-custody" ]]
  [[ "$PEEKABOO_MOLTY_OP_SERVICE_TOKEN_FILE" == "$2/legacy-custody" ]]
fi
assertion=arguments
[[ "$5" == 'argument one' && "$6" == 'argument=two' ]]
printf 'child-clean=true allowed-values-preserved=true arguments-preserved=true\n'
exit "$4"
EOF
chmod 755 "$TEST_DIR/probe"
mkdir -p "$TEST_DIR/hostile-bin"
cat > "$TEST_DIR/hostile-bin/env" <<'EOF'
#!/bin/sh
printf 'invoked\n' > "${HOSTILE_ENV_MARKER:?}"
exit 97
EOF
chmod 755 "$TEST_DIR/hostile-bin/env"
for tool in codesign node pnpm npm python3 git bash "peekaboo-rejected-${TEST_DIR##*.}"; do
  cp "$TEST_DIR/hostile-bin/env" "$TEST_DIR/hostile-bin/$tool"
done

startup_marker="$TEST_DIR/startup-marker"
printf 'printf "startup" > %q\n' "$startup_marker" > "$TEST_DIR/hostile-bash-env"
# Prove the harmless hook is effective before testing that it is stripped.
BASH_ENV="$TEST_DIR/hostile-bash-env" /bin/bash --noprofile --norc -c ':'
[[ -f "$startup_marker" && "$(<"$startup_marker")" == startup ]] || fail 'startup-hook control did not execute'
rm "$startup_marker"

hostile_path="$TEST_DIR/hostile-bin:$PATH"
run_dirty_fixture() (
  local lane="$1" child_exit="$2" secret_name
  for secret_name in "${TERMINAL_ARTIFACT_SECRET_NAMES[@]}"; do
    printf -v "$secret_name" sentinel
    export "${secret_name?}"
  done
  export BASH_ENV="$TEST_DIR/hostile-bash-env" ENV="$TEST_DIR/hostile-bash-env"
  export CDPATH=sentinel GLOBIGNORE=sentinel BASH_FUNC_terminal_fixture=sentinel
  export PEEKABOO_OP_SERVICE_TOKEN_FILE="$TEST_DIR/primary-custody"
  export PEEKABOO_MOLTY_OP_SERVICE_TOKEN_FILE="$TEST_DIR/legacy-custody"
  export HOME="$TEST_DIR/home" TMPDIR="$TEST_DIR/tmp" DEVELOPER_DIR="$TEST_DIR/developer"
  export MAC_RELEASE_CODESIGN_KEYCHAIN="$TEST_DIR/keychain" CODESIGN_KEYCHAIN="$TEST_DIR/keychain"
  export CODESIGN_IDENTITY=fixture-identity SWIFTPM_MIRROR_CONFIG="$TEST_DIR/verified-source-mapping.json"
  export PEEKABOO_USE_RESOLVED_VERSIONS=1 TERMINAL_FIXTURE_ALLOWED=$'allowed value\nsecond line'
  export HOSTILE_ENV_MARKER="$TEST_DIR/hostile-env-marker"
  PATH="$hostile_path"
  [[ "$(command -v codesign)" == "$TEST_DIR/hostile-bin/codesign" ]] || return 94
  [[ "$(command -v "peekaboo-rejected-${TEST_DIR##*.}")" == "$TEST_DIR/hostile-bin/peekaboo-rejected-${TEST_DIR##*.}" ]] || return 94
  if command -v "peekaboo-absent-${TEST_DIR##*.}" >/dev/null; then return 94; fi

  # Observe shell state before the native loader can strip DYLD variables for us.
  # Forward to the real executable so the child environment is also verified.
  # shellcheck disable=SC2329 # Called indirectly by the sourced sanitizer.
  /usr/bin/env() {
    local name
    printf 'entered\n' > "$TEST_DIR/env-entered"
    for name in "${TERMINAL_ARTIFACT_SECRET_NAMES[@]}" CDPATH GLOBIGNORE BASH_FUNC_terminal_fixture; do
      [[ -z "${!name+x}" ]] || { printf 'pre-exec variable remains: %s\n' "$name" >&2; return 91; }
    done
    if [[ "$lane" == build ]]; then
      [[ -z "${PEEKABOO_OP_SERVICE_TOKEN_FILE+x}" && -z "${PEEKABOO_MOLTY_OP_SERVICE_TOKEN_FILE+x}" ]] || return 92
    else
      [[ "$PEEKABOO_OP_SERVICE_TOKEN_FILE" == "$TEST_DIR/primary-custody" &&
         "$PEEKABOO_MOLTY_OP_SERVICE_TOKEN_FILE" == "$TEST_DIR/legacy-custody" ]] || return 92
    fi
    command /usr/bin/env "$@"
  }

  local result=0
  "terminal_artifact_run_$lane" "$TEST_DIR/probe" "$ROOT_DIR/scripts/terminal-artifact-env.sh" \
    "$TEST_DIR" "$lane" "$child_exit" 'argument one' 'argument=two' || result=$?
  # Sanitizing a child must not mutate its caller, even after a failed command.
  for secret_name in "${TERMINAL_ARTIFACT_SECRET_NAMES[@]}"; do
    case "$secret_name" in
      BASH_ENV|ENV) [[ "${!secret_name}" == "$TEST_DIR/hostile-bash-env" ]] || return 93 ;;
      *) [[ "${!secret_name}" == sentinel ]] || return 93 ;;
    esac
  done
  [[ "$PEEKABOO_OP_SERVICE_TOKEN_FILE" == "$TEST_DIR/primary-custody" &&
     "$PEEKABOO_MOLTY_OP_SERVICE_TOKEN_FILE" == "$TEST_DIR/legacy-custody" ]] || return 93
  [[ "$PATH" == "$hostile_path" && "$(command -v codesign)" == "$TEST_DIR/hostile-bin/codesign" &&
     "$MAC_RELEASE_CODESIGN_KEYCHAIN" == "$TEST_DIR/keychain" && "$CODESIGN_KEYCHAIN" == "$TEST_DIR/keychain" &&
     "$CODESIGN_IDENTITY" == fixture-identity &&
     "$SWIFTPM_MIRROR_CONFIG" == "$TEST_DIR/verified-source-mapping.json" ]] || return 93
  return "$result"
)

for lane in build orchestrator; do
  for child_exit in 0 37; do
    rm -f "$TEST_DIR/env-entered" "$TEST_DIR/child-entered"
    fixture_exit=0
    run_dirty_fixture "$lane" "$child_exit" > "$TEST_DIR/probe-output" || fixture_exit=$?
    cat "$TEST_DIR/probe-output"
    [[ -e "$TEST_DIR/env-entered" ]] || fail "$lane did not reach the pre-exec boundary (exit $fixture_exit)"
    [[ -e "$TEST_DIR/child-entered" ]] || fail "$lane did not reach the child assertion (exit $fixture_exit)"
    [[ "$fixture_exit" == "$child_exit" ]] || fail "$lane changed child exit $child_exit to $fixture_exit"
    [[ "$(<"$TEST_DIR/probe-output")" == *$'\nchild-clean=true allowed-values-preserved=true arguments-preserved=true' ]] || \
      fail "$lane child environment assertion failed"
    [[ ! -e "$TEST_DIR/hostile-env-marker" ]] || fail "$lane resolved env through hostile PATH"
    [[ ! -e "$startup_marker" ]] || fail "$lane processed a startup hook"
    # This runs outside the poisoned subshell, including after the exit-37 case.
    mkdir "$TEST_DIR/cleanup-probe"
    rm -rf "$TEST_DIR/cleanup-probe"
    [[ ! -e "$TEST_DIR/cleanup-probe" ]] || fail "$lane left cleanup poisoned"
    printf 'test-terminal-artifact-env: %s exit=%s pre-exec-clean=true child-clean=true cleanup-clean=true\n' \
      "$lane" "$fixture_exit"
  done
done

# Safe lookup refusal must still fail when a caller actually needs the command.
for lane in build orchestrator; do
  for availability in rejected absent; do
    missing_tool="peekaboo-$availability-${TEST_DIR##*.}"
    command_exit=0
    PATH="$hostile_path" "terminal_artifact_run_$lane" "$missing_tool" \
      > "$TEST_DIR/missing-output" 2>&1 || command_exit=$?
    [[ "$command_exit" == 127 ]] || fail "$lane $availability command exit=$command_exit (expected 127)"
    [[ ! -e "$TEST_DIR/hostile-env-marker" ]] || fail "$lane invoked the rejected command"
    printf 'test-terminal-artifact-env: %s tool-case=%s actual-command-exit=127 safe-refusal=true\n' "$lane" "$availability"
  done
done

# Check every name independently, including forbidden variables set to empty.
for secret_name in "${TERMINAL_ARTIFACT_SECRET_NAMES[@]}"; do
  for marker_value in sentinel ''; do
    assertion_exit=0
    (
      for protected_name in "${TERMINAL_ARTIFACT_SECRET_NAMES[@]}"; do
        builtin unset "$protected_name"
      done
      printf -v "$secret_name" '%s' "$marker_value"
      terminal_artifact_assert_build_env_is_clean
    ) > "$TEST_DIR/assertion-output" 2>&1 || assertion_exit=$?
    [[ "$assertion_exit" == 1 ]] || fail "dirty $secret_name was not detected (exit $assertion_exit)"
    [[ "$(<"$TEST_DIR/assertion-output")" == "Build environment contains forbidden credential variable: $secret_name" ]] || \
      fail "dirty $secret_name did not reach the intended assertion"
  done
done

release="$ROOT_DIR/scripts/swift-release-build.sh"
rg -Fq 'PEEKABOO_USE_RESOLVED_VERSIONS' "$release" || fail 'missing CLI dependency graph switch'
rg -Fq 'SWIFT_RESOLUTION_ARGS=(--only-use-versions-from-resolved-file)' "$release" || \
  fail 'missing fail-closed Swift dependency resolution'
for build_script in "$ROOT_DIR"/scripts/build-swift-{arm,universal}.sh; do
  rg -Fq 'source "$PROJECT_ROOT/scripts/swift-release-build.sh"' "$build_script" || \
    fail "$build_script cannot enforce the canonical CLI dependency graph"
done
for build_script in "$release" "$ROOT_DIR"/scripts/build-swift-{arm,universal}.sh; do
  if rg -Fq -- '--skip-update' "$build_script"; then
    fail "$build_script uses deprecated Swift dependency resolution flags"
  fi
done

/bin/bash "$ROOT_DIR/scripts/test-swift-build-target.sh"

printf 'test-terminal-artifact-env: ok\n'
