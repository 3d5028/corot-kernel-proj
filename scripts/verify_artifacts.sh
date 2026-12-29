#!/bin/bash
# corot 产物校验：sha256 + 关键 config + 版本串 + 计数
# 用法: bash verify_artifacts.sh <ladder_dir>
# 例:  bash verify_artifacts.sh /root/build/ladder
set -u
ROOT=${1:-/root/build/ladder}
fail=0
for d in "$ROOT"/V*/; do
  [ -d "$d" ] || continue
  name=$(basename "$d")
  echo "=== $name"
  # 1) sha256 自校验
  if [ -f "$d/SHA256SUMS.txt" ]; then
    ( cd "$d" && sha256sum -c --quiet SHA256SUMS.txt ) && echo "  sha256 OK" || { echo "  sha256 FAIL"; fail=1; }
  else
    echo "  no SHA256SUMS.txt"; fail=1
  fi
  # 2) 关键 config
  [ -f "$d/config-key.txt" ] && sed 's/^/  /' "$d/config-key.txt"
  # 3) 版本串 / error 计数
  grep -m1 'Linux version' "$d/build.log" 2>/dev/null | sed 's/^/  /'
  local_e=$(grep -c 'error:' "$d/build.log" 2>/dev/null || echo 0)
  echo "  error count: $local_e"
  [ "$local_e" = 0 ] || fail=1
done
[ "$fail" = 0 ] && echo "ALL VARIANTS OK" || { echo "SOME VARIANTS FAILED"; exit 1; }
