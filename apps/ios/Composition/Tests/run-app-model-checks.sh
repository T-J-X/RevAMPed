#!/bin/sh
# Compile only by default. The assigned native driver must explicitly request execution.
set -eu
here="$(CDPATH= cd -P "$(dirname "$0")" && pwd)"
exec python3 -I -B "$here/model_driver.py" "$@"
