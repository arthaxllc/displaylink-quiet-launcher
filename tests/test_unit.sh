#!/usr/bin/env bash
set -euo pipefail

PROD_BIN="${1:?usage: test_unit.sh <prod_bin> <test_bin>}"
TEST_BIN="${2:?usage: test_unit.sh <prod_bin> <test_bin>}"

TMP_DIR="$(mktemp -d /tmp/dlql-unit.XXXXXX)"
cleanup() {
    rm -rf "$TMP_DIR"
}
trap cleanup EXIT

pass() {
    echo "PASS: $1"
}

fail() {
    echo "FAIL: $1" >&2
    exit 1
}

echo "==> Running unit tests..."

# 1. --version
VER_OUT="$("$PROD_BIN" --version)"
[[ "$VER_OUT" == "displaylink-quiet-launcher "* ]] || fail "--version output unexpected: $VER_OUT"
pass "--version prints version"

# 2. --help does not expose test-only flags in production binary
HELP_OUT="$("$PROD_BIN" --help)"
[[ "$HELP_OUT" == *"Usage: displaylink-quiet-launcher"* ]] || fail "--help missing Usage"
if [[ "$HELP_OUT" == *"--test-target"* ]] || [[ "$HELP_OUT" == *"--verify-target"* ]]; then
    fail "production binary --help exposes test-only flags"
fi
pass "production --help hides test-only flags"

# 3. Production binary rejects --test-target
set +e
"$PROD_BIN" --test-target /bin/echo hi >/dev/null 2>&1
RC=$?
set -e
[[ "$RC" -eq 64 ]] || fail "production binary did not reject --test-target with 64 (got $RC)"
pass "production binary rejects --test-target"

# 4. Production binary rejects unknown flag
set +e
"$PROD_BIN" --not-a-real-flag >/dev/null 2>&1
RC=$?
set -e
[[ "$RC" -eq 64 ]] || fail "production binary did not reject unknown flag with 64 (got $RC)"
pass "production binary rejects unknown flag"

# 5. Production binary is code-signed
codesign --verify --strict "$PROD_BIN" || fail "codesign --verify failed on $PROD_BIN"
pass "production binary passes codesign --verify"

# 6. Signature validator rejects /bin/echo (wrong identifier/OU)
set +e
OUT="$("$TEST_BIN" --verify-target /bin/echo 2>&1)"
RC=$?
set -e
[[ "$RC" -eq 3 ]] || fail "validator did not reject /bin/echo with 3 (got $RC: $OUT)"
pass "signature validator rejects /bin/echo"

# 7. Signature validator rejects unsigned temporary binary
cat > "$TMP_DIR/unsigned.c" <<'EOF'
int main(void) { return 0; }
EOF
clang "$TMP_DIR/unsigned.c" -o "$TMP_DIR/unsigned_bin"
codesign --remove-signature "$TMP_DIR/unsigned_bin" 2>/dev/null || true
set +e
OUT="$("$TEST_BIN" --verify-target "$TMP_DIR/unsigned_bin" 2>&1)"
RC=$?
set -e
[[ "$RC" -eq 3 ]] || fail "validator did not reject unsigned binary with 3 (got $RC: $OUT)"
pass "signature validator rejects unsigned binary"

# 8. Signature validator rejects symlink
ln -s /bin/echo "$TMP_DIR/echo_link"
set +e
OUT="$("$TEST_BIN" --verify-target "$TMP_DIR/echo_link" 2>&1)"
RC=$?
set -e
[[ "$RC" -eq 3 ]] || fail "validator did not reject symlink with 3 (got $RC: $OUT)"
[[ "$OUT" == *"must not be a symlink"* ]] || fail "symlink error message unexpected: $OUT"
pass "signature validator rejects symlinks"

# 9. Signature validator rejects missing path
set +e
OUT="$("$TEST_BIN" --verify-target "$TMP_DIR/does-not-exist" 2>&1)"
RC=$?
set -e
[[ "$RC" -eq 3 ]] || fail "validator did not reject missing file with 3 (got $RC: $OUT)"
pass "signature validator rejects missing path"

# 10. Exit code propagation
"$TEST_BIN" --test-target /usr/bin/true || fail "expected exit 0 for /usr/bin/true"
set +e
"$TEST_BIN" --test-target /usr/bin/false
RC=$?
set -e
[[ "$RC" -eq 1 ]] || fail "expected exit 1 for /usr/bin/false (got $RC)"
pass "exit status propagation works"

# 11. Signal forwarding (SIGTERM)
"$TEST_BIN" --test-target /bin/sleep 30 &
LAUNCHER_PID=$!
sleep 0.5
kill -TERM "$LAUNCHER_PID"
set +e
wait "$LAUNCHER_PID"
RC=$?
set -e
# Child killed by SIGTERM (15) -> 128 + 15 = 143
[[ "$RC" -eq 143 ]] || fail "expected exit 143 on SIGTERM forwarding (got $RC)"
pass "SIGTERM forwarding terminates child cleanly"

echo "==> All unit tests passed."
