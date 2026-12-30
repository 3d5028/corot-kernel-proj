#!/bin/bash
# ECS 环境探针 —— 在 ECS 上跑，实测每个下载源是否可达、速度多少，
# 然后直接把结果（选中的 URL）写成 $WORK/env.cache，供 one_shot_build.sh 复用。
#
# 用法： bash scripts/probe_env.sh          # 探针 + 写 cache
#         bash scripts/probe_env.sh --show    # 只看结果
#
# 只做 HTTP 探测（HEAD/小范围 GET），不克隆、不写入任何远程仓库；
# 不绕过任何认证/限制，只访问公开仓库与公共镜像，遵守各站点 ToS。
set -Eeuo pipefail
WORK=${WORK:-/root/build}
CACHE=$WORK/env.cache
LOGS=$WORK/logs
mkdir -p "$LOGS"

log() { echo "[probe $(date '+%T')] $*"; }

# 探测列表：<key>|<官方URL>|<镜像URL>
# 每个都是一个实际会用到的下载点。
SOURCES=(
  "KERNEL_TARBALL|https://android.googlesource.com/kernel/common/+archive/refs/heads/android13-5.15-lts.tar.gz|https://codeload.github.com/TapasKitchen/kernel_common-android13-5.15-lts/tar.gz/refs/heads/17"
  "KERNEL_BUILD|https://android.googlesource.com/kernel/prebuilts/build|https://github.com/aosp-mirror-neo/kernel_build"
  "BUILD_TOOLS|https://android.googlesource.com/kernel/prebuilts/build-tools|https://github.com/aosp-mirror-neo/kernel_prebuilts_build-tools"
  "KSU_BUILTIN|https://github.com/SukiSU-Nova/SukiSU-Nova|https://git.nya.shirkneko.top:20003/shirkneko/SukiSU"
  "SUSFS4KSU|https://gitlab.com/simonpunk/susfs4ksu|-|"
  "KERNEL_PATCHES|https://github.com/WildKernels/kernel_patches|https://github.com/WildKernels/kernel_patches"
  "BBG|https://github.com/vc-teahouse/Baseband-guard|https://github.com/vc-teahouse/Baseband-guard"
  "REKERNEL|https://github.com/Sakion-Team/Re-Kernel|https://github.com/Sakion-Team/Re-Kernel"
  "NOMOUNT|https://github.com/maxsteeel/nomount|https://github.com/maxsteeel/nomount"
)

# 可达性探针：先 HEAD 看状态码（不下载正文，对不支持 Range 的源也准）；
# 再（仅当服务端支持 Range）用 256KB 区间估算速率，供选边用。
# 打印：<http码> <HEAD耗时s> <KB/s>  （速率未测到记 0）
probe_one() {
  local url=$1 body=/tmp/probe.$$.part
  local code t tmp ar
  # 1) HEAD：codeload 这种不支持 Range 的源也能正确判断
  tmp=$(timeout 25 curl -sS -I --connect-timeout 8 --max-time 20 \
        -o /dev/null -w '%{http_code} %{time_total}' "$url" 2>/dev/null) || tmp="000 0"
  code=${tmp%% *}; t=${tmp##* }
  # 2) 只有支持 Range 才测速率；不支持就直接用 HEAD 结果，速率记 0
  ar=$(timeout 25 curl -sS -I --connect-timeout 8 --max-time 20 "$url" 2>/dev/null \
        | tr -d '\r' | awk 'tolower($1)=="accept-ranges:"{print $2}' | head -1)
  local kbps=0
  if [ "$ar" = "bytes" ]; then
    local out bytes tm
    out=$(timeout 25 curl -sSL --connect-timeout 8 --max-time 20 \
          -r 0-262143 -o "$body" -w '%{size_download} %{time_total}' "$url" 2>/dev/null) || out=""
    bytes=${out%% *}; tm=${out##* }
    rm -f "$body"
    [ -n "$bytes" ] && [ -n "$tm" ] && \
      kbps=$(awk -v b="$bytes" -v m="$tm" 'BEGIN{ if (m+0>0) printf "%.0f", (b/1024)/(m+0); else printf "0" }')
  fi
  echo "$code $t $kbps"
}

main() {
  local key o m choose_o choose_m
  : > "$CACHE"
  echo "# 由 scripts/probe_env.sh 生成（$(date -Is)）" >> "$CACHE"
  log "探测 $(hostname)  网络环境..."
  for entry in "${SOURCES[@]}"; do
    key=${entry%%|*}; entry=${entry#*|}; o=${entry%%|*}; m=${entry#*|}
    local po pm
    [ "$o" = "-" ] && po="000 0 0" || po=$(probe_one "$o")
    [ "$m" = "-" ] && pm="000 0 0" || pm=$(probe_one "$m")
    [ "$o" = "$m" ] && pm="$po"
    printf '%-14s 官方 [%s] %s  镜像 [%s] %s\n' "$key" "${po%% *}" "${po}" "${pm%% *}" "$pm" \
      | tee -a "$LOGS/probe.log"
    # 选：http 200/206 且 速率>50KB/s → 计入
    choose_o=""; choose_m=""
    case "${po%% *}" in 200|206) choose_o=$o;; esac
    case "${pm%% *}" in 200|206) choose_m=$m;; esac
    if [ -z "$choose_o" ] && [ -z "$choose_m" ]; then
      echo "$key: 两条都不可达" | tee -a "$LOGS/probe.log"
    elif [ -z "$choose_o" ]; then
      echo "${key}_URL=$choose_m" >> "$CACHE"
    elif [ -z "$choose_m" ]; then
      echo "${key}_URL=$choose_o" >> "$CACHE"
    else
      # 两边都通：选快的一边（速率大）
      local so sm
      so=$(echo "$po" | awk '{print $3+0}'); sm=$(echo "$pm" | awk '{print $3+0}')
      so=${so:-0}; sm=${sm:-0}
      if [ "$so" -ge "$sm" ]; then echo "${key}_URL=$choose_o" >> "$CACHE"
      else echo "${key}_URL=$choose_m" >> "$CACHE"; fi
    fi
  done
  log "结果已写 $CACHE"; cat "$CACHE"
}

[ "${1:-}" = "--show" ] && { cat "$CACHE" 2>/dev/null || echo "no cache"; exit 0; }
main
