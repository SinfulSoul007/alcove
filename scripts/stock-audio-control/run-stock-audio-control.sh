#!/bin/bash
set -euo pipefail
control_directory="$(cd "$(dirname "$0")" && pwd)"
exec python3 "$control_directory/runner.py" "$@"
