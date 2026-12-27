#!/usr/bin/env bash
# Run the tests against the built database. They read the real tables; nothing is mocked. Name tests to run only those.
cd "$(dirname "$0")"; status=0
[ $# -eq 0 ] && set -- functions accounting against_source contents publisher_totals
for t in "$@"; do echo "== $t"; psql -qAt -v ON_ERROR_STOP=1 -f "test_$t.sql" 2>&1 || status=1; done
exit $status
