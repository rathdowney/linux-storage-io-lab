#!/usr/bin/env bash
set -euo pipefail
root=$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")/.." && pwd)
script=$root/scripts/linux-io-lab.sh
bash -n "$script"
bash "$script" --help >/dev/null
if bash "$script" --observe-only --seconds 0 >/dev/null 2>&1; then
  echo 'Expected invalid duration to fail' >&2; exit 1
fi
if bash "$script" / --size-mib 8 --no-fio --no-strace >/dev/null 2>&1; then
  echo 'Expected root filesystem target to fail' >&2; exit 1
fi
work=$(mktemp -d)
trap 'rm -rf -- "$work"' EXIT
bash "$script" --observe-only --seconds 1 --report-dir "$work"
shopt -s nullglob
reports=("$work"/linux-io-lab.*)
[[ ${#reports[@]} == 1 ]]
for f in README.txt timeline.log status.tsv kernel-samples.log; do
  [[ -s ${reports[0]}/$f ]]
done
grep -q 'no test-file writes' "${reports[0]}/timeline.log"
grep -q 'workload failures=0' "${reports[0]}/timeline.log"
echo 'Smoke checks passed.'
