#!/bin/bash
# 青岑·萃志：把已编译好的 HAP 装到手机（默认不重新编译）
#
# 用法：
#   双击                                  安装现有的 entry-default-signed.hap
#   ./安装到手机.command --build          先编译再安装
#   ./安装到手机.command 192.168.10.247:40141   先连无线调试再安装
#   ./安装到手机.command --build 192.168.10.247:40141

set -u
ROOT="$(cd "$(dirname "$0")" && pwd)"
cd "$ROOT" || exit 1

# 同时留一份日志，快捷指令/自动化里看不到终端时也能查
exec > >(tee /tmp/cuizhi-install.log) 2>&1

DEVECO="/Applications/DevEco-Studio.app/Contents"
export DEVECO_SDK_HOME="$DEVECO/sdk"
export JAVA_HOME="$DEVECO/jbr/Contents/Home"
export PATH="$DEVECO/tools/node/bin:$PATH"
HDC="$DEVECO/sdk/default/openharmony/toolchains/hdc"
HVIGOR="$DEVECO/tools/hvigor/bin/hvigorw"
HAP="$ROOT/entry/build/default/outputs/default/entry-default-signed.hap"
BUNDLE="com.disx.coffeelog"

BUILD=0
ADDR=""
while [ $# -gt 0 ]; do
  case "$1" in
    --build|-b) BUILD=1 ;;
    --wireless|-w) shift; ADDR="${1:-}" ;;
    *) ADDR="$1" ;;
  esac
  shift
done

pause() {
  if [ -t 0 ]; then
    read -n 1 -p "按任意键关闭" || true
    echo
  fi
}

# 给可能卡住的 hdc 调用加超时：run_timeout 秒数 命令...
run_timeout() {
  local secs="$1"; shift
  "$@" &
  local pid=$! i=0
  while kill -0 "$pid" 2>/dev/null; do
    if [ "$i" -ge "$secs" ]; then
      kill "$pid" 2>/dev/null
      wait "$pid" 2>/dev/null
      return 124
    fi
    sleep 1
    i=$((i + 1))
  done
  wait "$pid"
}

echo "==> 1/3 安装包"
if [ "$BUILD" = 1 ]; then
  echo "    编译中…"
  "$HVIGOR" assembleHap --mode module -p product=default -p buildMode=debug --no-daemon > /tmp/cuizhi-build.log 2>&1
  if ! grep -q "BUILD SUCCESSFUL" /tmp/cuizhi-build.log; then
    echo "编译失败，最后几行："
    tail -20 /tmp/cuizhi-build.log
    pause
    exit 1
  fi
fi
if [ ! -f "$HAP" ]; then
  echo "没有找到 $HAP"
  echo "请先执行一次：./安装到手机.command --build"
  pause
  exit 1
fi
VER="$(sed -n 's/.*"versionName": *"\([^"]*\)".*/\1/p' AppScope/app.json5 | head -1)"
echo "    $VER  $(date -r "$HAP" "+%m-%d %H:%M")  $(ls -lh "$HAP" | awk '{print $5}')"

echo "==> 2/3 查找手机"
if [ -n "$ADDR" ]; then
  run_timeout 8 "$HDC" tconn "$ADDR" > /dev/null 2>&1
fi
TARGET="$(run_timeout 10 "$HDC" list targets 2>/dev/null | grep -v 'Empty' | head -1 | tr -d '\r')"
if [ -z "$TARGET" ]; then
  # hdc 服务卡住时重启一次再找
  run_timeout 5 "$HDC" kill > /dev/null 2>&1
  sleep 1
  run_timeout 5 "$HDC" start > /dev/null 2>&1
  TARGET="$(run_timeout 10 "$HDC" list targets 2>/dev/null | grep -v 'Empty' | head -1 | tr -d '\r')"
fi
if [ -z "$TARGET" ]; then
  echo "没找到已连接的设备。请任选一种："
  echo "  A. USB 线连接手机，手机上允许调试"
  echo "  B. 手机开「无线调试」，把显示的 IP:端口 作为参数重跑"
  pause
  exit 1
fi
echo "    目标: $TARGET"

echo "==> 3/3 安装并启动"
OUT="$(run_timeout 60 "$HDC" -t "$TARGET" install -r "$HAP" 2>&1)"
if ! echo "$OUT" | grep -qi "successfully"; then
  echo "$OUT" | grep -v '^\[Info\]' | tail -4
  echo "安装失败。常见原因：手机没连上、签名不一致、或已装版本更高。"
  pause
  exit 1
fi
echo "    安装成功"
START="$(run_timeout 15 "$HDC" -t "$TARGET" shell "aa start -a EntryAbility -b $BUNDLE" 2>&1)"
if echo "$START" | grep -qi "successfully"; then
  echo "    已启动"
else
  echo "    手机锁屏，解锁后在桌面点「萃志」即可"
fi

echo
echo "完成：$(/usr/bin/shasum -a 256 "$HAP" | cut -c1-16)…"
pause
