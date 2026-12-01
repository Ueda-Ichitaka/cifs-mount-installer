# lib.sh - shared helpers for the bash test files in tests/.
# Exists so every test file counts and reports results the same way: source
# it, call check/has_line for each assertion, end with "finish".
# Assertions never abort the test file; finish exits non-zero if any failed.

PASS=0
FAIL=0
REPO="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"

check() { # check <name> <exit-code-of-condition>
    if [ "$2" -eq 0 ]; then
        PASS=$((PASS + 1)); echo "ok   - $1"
    else
        FAIL=$((FAIL + 1)); echo "FAIL - $1"
        if [ -n "${CALLS:-}" ] && [ -s "$CALLS" ]; then
            echo "      calls:"; sed 's/^/        /' "$CALLS"
        fi
    fi
}

has_line() { # has_line <file> <exact line>
    grep -qxF -- "$2" "$1"
}

finish() {
    echo
    echo "passed: $PASS  failed: $FAIL"
    [ "$FAIL" -eq 0 ]
}
