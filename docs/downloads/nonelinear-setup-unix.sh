#!/bin/bash
# NoneLinear standalone setup. Requires only system shell/download utilities.
set -euo pipefail
setup_version='0.3.0'
setup_base='https://nonelinear.readthedocs.io/downloads/native/0.3.0'
fail() { printf '配置未开始：%s\n' "$*" >&2; exit 1; }
case "$(uname -s)" in
  Darwin) setup_os=darwin ;;
  Linux) setup_os=linux ;;
  *) fail '此命令仅适用于 macOS / Linux。Windows 请使用 PowerShell 配置命令。' ;;
esac
case "$(uname -m)" in
  arm64|aarch64) setup_arch=arm64 ;;
  x86_64|amd64) setup_arch=amd64 ;;
  *) fail '暂不支持当前处理器架构。' ;;
esac
if [ "$setup_os" = darwin ]; then
  setup_macos_version=$(sw_vers -productVersion)
  [ "${setup_macos_version%%.*}" -ge 12 ] || fail '此配置工具需要 macOS 12 或更高版本。'
fi
case "$setup_os-$setup_arch" in
  darwin-arm64) setup_sha='0efb693f3412c284d032707f58e9d2fb6b473ce899fd0c2cc63f48e964bc083f' ;;
  darwin-amd64) setup_sha='0bca61cd174f2bc7629b5ac2f2303ddf9989a095efe246ca59080ae163ad8646' ;;
  linux-arm64) setup_sha='6cc0d989b2b239f54290df5f5c3042753c3ba32d7200fd380d6c78a6e4552618' ;;
  linux-amd64) setup_sha='2ce5c37ebf08ba2ebbc8f8ec50aa239ff68412067aa702e1e62c401b2e69d1a8' ;;
esac
for setup_command in curl gzip mktemp chmod; do
  command -v "$setup_command" >/dev/null 2>&1 || fail "缺少系统命令：$setup_command。"
done
if command -v shasum >/dev/null 2>&1; then
  setup_hash_tool=shasum
elif command -v sha256sum >/dev/null 2>&1; then
  setup_hash_tool=sha256sum
else
  fail '缺少系统 SHA-256 校验工具（shasum 或 sha256sum）。'
fi
umask 077
setup_tmp=$(mktemp -d "${TMPDIR:-/tmp}/nonelinear-setup.XXXXXXXX")
trap 'rm -rf -- "$setup_tmp"' EXIT
trap 'exit 130' INT
trap 'exit 143' TERM
printf '正在下载 NoneLinear 配置工具 %s（%s / %s）…\n' "$setup_version" "$setup_os" "$setup_arch"
curl --fail --location --silent --show-error --proto '=https' --proto-redir '=https' \
  --connect-timeout 15 --max-time 180 --retry 2 \
  "$setup_base/nonelinear-setup-$setup_os-$setup_arch.gz" -o "$setup_tmp/program.gz" || fail '下载失败，请检查网络后重试；未修改客户端配置。'
if [ "$setup_hash_tool" = shasum ]; then
  setup_actual=$(LC_ALL=C shasum -a 256 "$setup_tmp/program.gz")
else
  setup_actual=$(sha256sum "$setup_tmp/program.gz")
fi
setup_actual=${setup_actual%% *}
[ "$setup_actual" = "$setup_sha" ] || fail '下载文件校验失败，已停止运行；请重新获取配置命令。'
gzip -dc "$setup_tmp/program.gz" > "$setup_tmp/nonelinear-setup" || fail '配置工具解压失败。'
chmod 700 "$setup_tmp/nonelinear-setup"
"$setup_tmp/nonelinear-setup" "$@"
