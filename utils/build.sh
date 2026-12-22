#!/usr/bin/env bash
set -Eeuo pipefail
root="$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")/.." && pwd -P)"
cd -- "$root"
# Keep the launch path deterministic even when CARGO_TARGET_DIR is set.
exec cargo build --release --locked --bin jvide-daemon --target-dir "$root/target"
