#!/usr/bin/env bash

set -euo pipefail

readonly REPO_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
readonly DEPLOY_SCRIPT="$REPO_DIR/deploy.sh"
readonly REAL_CP="$(command -v cp)"

fail() {
    printf 'FAIL: %s\n' "$*" >&2
    exit 1
}

assert_contains() {
    [[ "$1" == *"$2"* ]] || fail "Expected '$2' in output: $1"
}

assert_no_temporary_wars() {
    [[ -z "$(find "$1" -maxdepth 1 -name '.sample-app.war.*' -print -quit)" ]] \
        || fail "Temporary WAR remains in $1"
}

create_sandbox() {
    sandbox="$(mktemp -d "${TMPDIR:-/tmp}/deploy-test.XXXXXX")"
    mkdir -p "$sandbox/bin" "$sandbox/sample-app/target" "$sandbox/webapps"
    cp "$DEPLOY_SCRIPT" "$sandbox/deploy.sh"
    chmod +x "$sandbox/deploy.sh"

    cat > "$sandbox/bin/java" <<'EOF'
#!/usr/bin/env bash
exit 0
EOF
    cat > "$sandbox/bin/mvn" <<'EOF'
#!/usr/bin/env bash
if [[ "${MOCK_MVN_EXIT:-0}" != "0" ]]; then
    exit "$MOCK_MVN_EXIT"
fi
mkdir -p "$MOCK_PROJECT_DIR/target"
printf 'mock WAR content\n' > "$MOCK_PROJECT_DIR/target/sample-app.war"
EOF
    cat > "$sandbox/bin/jar" <<'EOF'
#!/usr/bin/env bash
if [[ "${MOCK_JAR_EXIT:-0}" != "0" ]]; then
    printf 'invalid archive\n' >&2
    exit "$MOCK_JAR_EXIT"
fi
exit 0
EOF
    cat > "$sandbox/bin/cp" <<'EOF'
#!/usr/bin/env bash
if [[ "${MOCK_CP_EXIT:-0}" != "0" ]]; then
    exit "$MOCK_CP_EXIT"
fi
exec "$REAL_CP" "$@"
EOF
    chmod +x "$sandbox/bin"/*
}

remove_sandbox() {
    rm -rf "$sandbox"
}

run_deploy() {
    PATH="$sandbox/bin:$PATH" \
        REAL_CP="$REAL_CP" \
        MOCK_PROJECT_DIR="$sandbox/sample-app" \
        "$sandbox/deploy.sh" "$1"
}

test_help() {
    local output
    output="$("$DEPLOY_SCRIPT" --help)"
    assert_contains "$output" 'Usage: ./deploy.sh [TOMCAT_WEBAPPS_DIR]'
}

test_missing_deployment_directory() {
    local output missing_dir
    create_sandbox
    missing_dir="$sandbox/missing-webapps"
    if output="$(run_deploy "$missing_dir" 2>&1)"; then
        fail 'Deployment unexpectedly succeeded with a missing directory'
    fi
    assert_contains "$output" "Tomcat webapps directory does not exist: $missing_dir"
    remove_sandbox
}

test_successful_deployment() {
    create_sandbox
    run_deploy "$sandbox/webapps"
    [[ -f "$sandbox/webapps/sample-app.war" ]] || fail 'Expected deployed WAR was not created'
    assert_no_temporary_wars "$sandbox/webapps"
    remove_sandbox
}

test_build_failure_preserves_existing_war() {
    create_sandbox
    printf 'previous deployment\n' > "$sandbox/webapps/sample-app.war"
    if MOCK_MVN_EXIT=1 run_deploy "$sandbox/webapps" >/dev/null 2>&1; then
        fail 'Deployment unexpectedly succeeded after a Maven failure'
    fi
    [[ "$(<"$sandbox/webapps/sample-app.war")" == 'previous deployment' ]] \
        || fail 'Maven failure replaced the existing WAR'
    assert_no_temporary_wars "$sandbox/webapps"
    remove_sandbox
}

test_invalid_war_preserves_existing_war() {
    create_sandbox
    printf 'previous deployment\n' > "$sandbox/webapps/sample-app.war"
    if MOCK_JAR_EXIT=1 run_deploy "$sandbox/webapps" >/dev/null 2>&1; then
        fail 'Deployment unexpectedly succeeded with an invalid WAR'
    fi
    [[ "$(<"$sandbox/webapps/sample-app.war")" == 'previous deployment' ]] \
        || fail 'Invalid WAR replaced the existing deployment'
    assert_no_temporary_wars "$sandbox/webapps"
    remove_sandbox
}

test_copy_failure_cleans_temporary_war() {
    create_sandbox
    printf 'previous deployment\n' > "$sandbox/webapps/sample-app.war"
    if MOCK_CP_EXIT=1 run_deploy "$sandbox/webapps" >/dev/null 2>&1; then
        fail 'Deployment unexpectedly succeeded after a copy failure'
    fi
    [[ "$(<"$sandbox/webapps/sample-app.war")" == 'previous deployment' ]] \
        || fail 'Copy failure replaced the existing deployment'
    assert_no_temporary_wars "$sandbox/webapps"
    remove_sandbox
}

test_help
test_missing_deployment_directory
test_successful_deployment
test_build_failure_preserves_existing_war
test_invalid_war_preserves_existing_war
test_copy_failure_cleans_temporary_war
printf 'All deploy tests passed.\n'

