#!/bin/bash
# 用 sdk + web 两份 profile dump 重新生成引擎文件清单（scripts/engine-ship-files.txt）。
#
# 用法（在 WSL 内，依赖树已经装好）：
#   bash scripts/engine-prune/regenerate-ship-list.sh <sdk-dump.yml> <web-dump.yml>
#
# 环境变量：
#   NATIVE_ROOT  引擎依赖树根（默认 /var/tmp/deepseek-harmony-native）
#   NM           node_modules（默认 $NATIVE_ROOT/official-engine/node_modules）
#   NODE         用来跑生成器的 node（默认 $NATIVE_ROOT/host-node/bin/node，退到 PATH）
#   OUT          输出清单（默认仓库的 scripts/engine-ship-files.txt）
#
# 换引擎版本后必须重跑：清单是静态快照，依赖树升级不会自动反映进来，漏掉的文件
# 只会在设备上加载到那个包时报 ERR_MODULE_NOT_FOUND（rc.5 的 pi-ai 1.7.0 就是）。
set -eu
HERE="$(cd "$(dirname "$0")" && pwd)"
PROJECT="$(cd "$HERE/../.." && pwd)"
NATIVE_ROOT="${NATIVE_ROOT:-/var/tmp/deepseek-harmony-native}"
NM="${NM:-$NATIVE_ROOT/official-engine/node_modules}"
NODE="${NODE:-$NATIVE_ROOT/host-node/bin/node}"
[ -x "$NODE" ] || NODE=node
OUT="${OUT:-$PROJECT/scripts/engine-ship-files.txt}"


if [ "$#" -ge 2 ]; then
  DUMP=$(mktemp)
  trap 'rm -f "$DUMP"' EXIT
  cat "$1" "$2" > "$DUMP"
elif [ -f /tmp/dump-all.yml ]; then
  DUMP=/tmp/dump-all.yml
else
  echo "用法：$0 <sdk-dump.yml> <web-dump.yml>" >&2
  echo "（没有参数时回退到 /tmp/dump-all.yml）" >&2
  exit 2
fi

echo "依赖树：$NM"
echo "dump：  $DUMP（$(grep -c "name: '" "$DUMP") 个插件）"
"$NODE" "$HERE/ship-from-dump.mjs" "$DUMP" "$NM" "$OUT"
echo "清单：  $OUT（$(wc -l < "$OUT") 个文件）"
echo "yaml doc: $(grep -c 'yaml/dist/doc/' "$OUT")"
echo "packages: $(awk -F/ '{ if ($0 ~ /^@/) print $1"/"$2; else print $1 }' "$OUT" | sort -u | wc -l)"
# 生成完立刻按「已登记的包必须完整」自检；跨平台可选包（整包不在清单里）不参与。
"$NODE" "$HERE/check-ship-list.mjs" "$NM" "$OUT"
