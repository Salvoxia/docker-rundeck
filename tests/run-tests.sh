#!/usr/bin/env bash
# Smoke test for the Rundeck image:
#  - starts Rundeck with a local PostgreSQL database
#  - waits for the Rundeck container to become healthy
#  - verifies Rundeck created its schema in PostgreSQL
#  - verifies Python, pip, JMESPath and Ansible are available
#
# Usage: RUNDECK_IMAGE=<image:tag> tests/run-tests.sh
set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
export RUNDECK_IMAGE="${RUNDECK_IMAGE:-rundeck-test:local}"
WAIT_TIMEOUT="${WAIT_TIMEOUT:-600}"
# Python version installed in the image, taken from the Dockerfile
PYVER="$(sed -n 's/.*PYVER=\([0-9.]*\).*/\1/p' "$SCRIPT_DIR/../Dockerfile" | head -n1)"

compose() {
  docker compose -f "$SCRIPT_DIR/docker-compose.yml" "$@"
}

cleanup() {
  local rc=$?
  if [[ $rc -ne 0 ]]; then
    echo "::group::Container logs"
    compose ps -a || true
    compose logs --no-color || true
    echo "::endgroup::"
  fi
  compose down -v --remove-orphans >/dev/null 2>&1 || true
  exit $rc
}
trap cleanup EXIT

failures=0
check() {
  local name="$1"; shift
  if output="$("$@" 2>&1)"; then
    echo "PASS: $name"
    sed 's/^/    /' <<<"$output"
  else
    echo "FAIL: $name"
    sed 's/^/    /' <<<"$output"
    failures=$((failures + 1))
  fi
}

in_rundeck() {
  compose exec -T rundeck bash -c "$1"
}

echo "=> Starting test stack with image $RUNDECK_IMAGE (waiting up to ${WAIT_TIMEOUT}s for healthy containers)"
compose up -d --wait --wait-timeout "$WAIT_TIMEOUT"

health="$(docker inspect --format '{{.State.Health.Status}}' "$(compose ps -q rundeck)")"
check "Rundeck container is healthy" test "$health" = "healthy"

check "Rundeck web UI responds" in_rundeck "curl -sSf -o /dev/null -w '%{http_code}\n' http://localhost:4440/user/login"

check "Rundeck schema created in PostgreSQL" \
  compose exec -T postgres psql -U rundeck -d rundeck -tA -v ON_ERROR_STOP=1 \
    -c "SELECT 'tables: ' || count(*) FROM information_schema.tables WHERE table_schema = 'public' HAVING count(*) > 0"

check "Python $PYVER available" in_rundeck "python$PYVER --version"
check "pip available" in_rundeck "pip$PYVER --version"
check "JMESPath importable" in_rundeck "python$PYVER -c 'import jmespath; print(jmespath.__version__)'"
check "Ansible available" in_rundeck "ansible --version"
check "Ansible can run a module" in_rundeck \
  "ansible localhost -c local -m ansible.builtin.ping -e ansible_python_interpreter=\$(command -v python$PYVER)"

if [[ $failures -gt 0 ]]; then
  echo "=> $failures check(s) failed"
  exit 1
fi
echo "=> All checks passed"
