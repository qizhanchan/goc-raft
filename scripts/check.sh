#!/bin/bash
# Everything CI runs: formatting, vet and the tests.
set -eu
cd "$(dirname "$0")/.."
if [ -z "${GOC:-}" ]; then
  if command -v goc >/dev/null; then GOC=goc; else GOC=../goc/bin/goc; fi
fi
test -z "$($GOC fmt -l . | tee /dev/stderr)"
$GOC vet .
$GOC test .
