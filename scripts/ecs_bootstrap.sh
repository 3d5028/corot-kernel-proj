#!/bin/bash
# 兼容入口：旧版（会 clone clang / 拉 LFS、硬编码 googlesource）已废弃。
# 所有流程统一到 one_shot_build.sh。
#   bash scripts/ecs_bootstrap.sh            == LTO=thin bash scripts/one_shot_build.sh
#   bash scripts/ecs_bootstrap.sh preflight  == 只做环境与预检
set -euo pipefail
HERE=$(cd "$(dirname "$0")" && pwd)
case "${1:-}" in
  --skip-lfs|--preflight-only) set -- preflight ;;
  --skip-lfs-preflight|-*) set -- ;;
esac
exec bash "$HERE/one_shot_build.sh" "$@"
