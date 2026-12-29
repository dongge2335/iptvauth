#!/bin/sh
# luci-app-iptvauth · 一键安装 / 升级（自带 python3 依赖安装）
#
# 用法（OpenWrt / iStoreOS / QWRT 上 root 执行）：
#   uclient-fetch -q -O - https://raw.githubusercontent.com/dongge2335/iptvauth/main/upd/install.sh | sh
#
# 可选：
#   IPTVAUTH_BASE=http://别的地址/upd   覆盖更新源（默认 GitHub raw）
#   IPTVAUTH_VER=1.4.51                 不读远端 VERSION，直接装指定版本
#
# 流程：没 python3（或缺 urllib/ssl）就先装 → 没 rtp2httpd 就补装 → 按本机包管理器取 apk / ipk → 装包
#       → enable + restart 常驻服务 → 打印后台地址。
# GitHub raw 直连不通时，自动依次换 gh-proxy、jsdelivr 镜像。

DEFAULT_BASE="https://raw.githubusercontent.com/dongge2335/iptvauth/main/upd"

BASE="${IPTVAUTH_BASE:-}"
if [ -z "$BASE" ] && [ -f /etc/iptvauth/config.json ]; then
  BASE=$(sed -n 's/.*"update_url"[[:space:]]*:[[:space:]]*"\([^"]*\)".*/\1/p' /etc/iptvauth/config.json 2>/dev/null | head -n1)
  case "$BASE" in
    *192.168.50.1/upd|*192.168.5.1/upd) BASE="" ;;   # 老的自托管默认地址，换 GitHub
  esac
fi
[ -n "$BASE" ] || BASE="$DEFAULT_BASE"
BASE=$(echo "$BASE" | sed 's:/*$::')

say() { printf '%s\n' "$*"; }
die() { say "!! $*"; exit 1; }

# 同一个更新源的备用地址：GitHub raw → gh-proxy → jsdelivr
bases() {
  echo "$BASE"
  case "$BASE" in
    https://raw.githubusercontent.com/*)
      U=$(echo "$BASE" | sed 's#^https://raw\.githubusercontent\.com/##')
      USER=$(echo "$U" | cut -d/ -f1)
      REPO=$(echo "$U" | cut -d/ -f2)
      BR=$(echo "$U" | cut -d/ -f3)
      PTH=$(echo "$U" | cut -d/ -f4-)
      echo "https://gh-proxy.org/$BASE"
      echo "https://cdn.jsdelivr.net/gh/$USER/$REPO@$BR/$PTH"
      ;;
    https://gh-proxy.org/https://raw.githubusercontent.com/*)
      INNER=$(echo "$BASE" | sed 's#^https://gh-proxy\.org/##')
      echo "$INNER"
      U=$(echo "$INNER" | sed 's#^https://raw\.githubusercontent\.com/##')
      USER=$(echo "$U" | cut -d/ -f1)
      REPO=$(echo "$U" | cut -d/ -f2)
      BR=$(echo "$U" | cut -d/ -f3)
      PTH=$(echo "$U" | cut -d/ -f4-)
      echo "https://cdn.jsdelivr.net/gh/$USER/$REPO@$BR/$PTH"
      ;;
  esac
}

say "== IPTV 模拟鉴权 · 安装/升级 =="
say "更新源：$BASE"

# ---------- 1. python3 ----------
py_ok() {
  command -v python3 >/dev/null 2>&1 || return 1
  python3 -c 'import json,sys,urllib.request,ssl,tarfile,hashlib' >/dev/null 2>&1
}

install_py() {
  if command -v apk >/dev/null 2>&1; then
    apk update >/dev/null 2>&1
    for _p in python3-light python3; do
      apk add "$_p" >/dev/null 2>&1 && py_ok && return 0
    done
    apk add python3-urllib python3-ssl python3-openssl python3-codecs >/dev/null 2>&1
    py_ok && return 0
    apk add python3 >/dev/null 2>&1
    py_ok && return 0
  else
    opkg update >/dev/null 2>&1
    for _p in python3-light python3; do
      opkg install "$_p" >/dev/null 2>&1 && py_ok && return 0
    done
    opkg install python3-urllib python3-ssl python3-openssl python3-codecs >/dev/null 2>&1
    py_ok && return 0
    opkg install python3 >/dev/null 2>&1
    py_ok && return 0
  fi
  return 1
}

if py_ok; then
  say "python3 已就绪：$(python3 -V 2>&1)"
else
  FREE=$(df -k /overlay 2>/dev/null | awk 'NR==2{print int($4/1024)}')
  [ -n "$FREE" ] && say "系统剩余空间约 ${FREE}MB"
  say "没检测到可用的 python3（或缺 urllib/ssl），开始联网安装（几十 MB，慢一点）…"
  if install_py; then
    say "python3 装好了：$(python3 -V 2>&1)"
  else
    say "!! python3 自动安装没成功：可能是软件源不通或空间不够"
    say "!! 手动装：apk add python3  或  opkg install python3-light python3-urllib python3-ssl"
    say "!! 插件照样会装上，但常驻服务起不来，补装 python3 后 /etc/init.d/iptvauth restart 即可"
  fi
fi

# ---------- 1.5 rtp2httpd ----------
rtp_ok() {
  if command -v apk >/dev/null 2>&1; then
    apk info -e rtp2httpd >/dev/null 2>&1
  else
    opkg list-installed 2>/dev/null | grep -q '^rtp2httpd '
  fi
}

install_rtp2httpd() {
  # 上游脚本是交互式（选镜像 / 选版本），这里下载后把 /dev/tty 读入改成 stdin 并自动应答，
  # 走最新稳定版、gh-proxy.com 镜像（GitHub 官方直连在国内常下不动 release 包）；
  # 应答：2=gh-proxy.com 镜像，回车=最新版本，回车=已安装时确认继续。
  if ! command -v jsonfilter >/dev/null 2>&1; then
    say "补装 jsonfilter …"
    if command -v apk >/dev/null 2>&1; then
      apk add jsonfilter >/dev/null 2>&1 || apk add jshn >/dev/null 2>&1
    else
      opkg install jsonfilter >/dev/null 2>&1 || opkg install jshn >/dev/null 2>&1
    fi
  fi
  local T=/tmp/rtp2httpd-up.sh
  local R="https://raw.githubusercontent.com/stackia/rtp2httpd/main/scripts/install-openwrt.sh"
  local OK=""
  for _u in "$R" "https://gh-proxy.com/$R" \
            "https://cdn.jsdelivr.net/gh/stackia/rtp2httpd@main/scripts/install-openwrt.sh"; do
    if uclient-fetch -q -O "$T" "$_u" 2>/dev/null && [ -s "$T" ]; then OK="$_u"; break; fi
  done
  [ -n "$OK" ] || { say "!! rtp2httpd 安装脚本下载失败（三个地址都没取到）"; return 1; }
  sed 's#< /dev/tty#< /dev/stdin#g' "$T" > "$T.patched" && mv "$T.patched" "$T"
  local rc
  printf '2\n\n\n' | sh "$T" --lang zh
  rc=$?
  rm -f "$T"
  return $rc
}

if rtp_ok; then
  say "rtp2httpd 已就绪"
else
  say "没检测到 rtp2httpd，开始联网安装（主程序 + LuCI 面板）…"
  if install_rtp2httpd; then
    say "rtp2httpd 安装完成"
  else
    say "!! rtp2httpd 自动安装没成功：组播转单播会用不到它，单播不受影响；"
    say "!! 也可手动跑上游命令：uclient-fetch -q -O - https://raw.githubusercontent.com/stackia/rtp2httpd/main/scripts/install-openwrt.sh | sh"
  fi
fi

# ---------- 2. 版本 ----------
VER="$IPTVAUTH_VER"
SRCN=""
if [ -z "$VER" ]; then
  for _b in $(bases); do
    VER=$(uclient-fetch -q -O - "$_b/VERSION?t=$(date +%s)" 2>/dev/null | head -n1 | tr -d ' \t\r\n')
    [ -n "$VER" ] && { SRCN="$_b"; break; }
  done
fi
[ -n "$VER" ] || die "三个地址都读不到版本号（检查网络/DNS，或加 IPTVAUTH_VER=版本 参数）"
say "目标版本：$VER${SRCN:+（来源 $SRCN）}"

if command -v apk >/dev/null 2>&1; then
  KIND=apk
  PKG="luci-app-iptvauth_${VER}-r0_noarch.apk"
else
  KIND=ipk
  PKG="luci-app-iptvauth_${VER}_all.ipk"
fi
say "本机包管理器：$KIND"

# ---------- 3. 下载包 ----------
TMP="/tmp/$PKG"
DL=""
say "下载 $PKG …"
for _b in $(bases); do
  if uclient-fetch -q -O "$TMP" "$_b/$PKG" 2>/dev/null; then
    SZ=$(wc -c < "$TMP" | tr -d ' ')
    if [ "${SZ:-0}" -gt 20000 ]; then DL="$_b"; break; fi
  fi
done
if [ -z "$DL" ]; then
  rm -f "$TMP"
  die "下载失败：$PKG（三个地址都没取到完整包）"
fi
say "已下载 $SZ 字节（来源 $DL）"

# ---------- 4. 安装 ----------
if [ "$KIND" = apk ]; then
  apk add --allow-untrusted --force-overwrite --clean-protected "$TMP" 2>&1 || {
    say "直接覆盖失败，先卸载再装（/etc/iptvauth 里的档案和设置不动）"
    apk del luci-app-iptvauth >/dev/null 2>&1
    apk add --allow-untrusted --force-overwrite --clean-protected "$TMP" 2>&1 || die "apk 安装失败"
  }
else
  opkg install --force-reinstall --force-overwrite "$TMP" 2>&1 || die "opkg 安装失败"
fi
rm -f "$TMP"

INST=/etc/init.d/iptvauth
if [ -x "$INST" ]; then
  "$INST" enable >/dev/null 2>&1
  "$INST" restart >/dev/null 2>&1
  say "常驻服务已重启"
fi

NEWV=$(cat /usr/lib/iptvauth/VERSION 2>/dev/null | tr -d ' \r\n')
say ""
say "== 完成：装好 v$NEWV =="
py_ok && say "python3：$(python3 -V 2>&1)" || say "python3：仍不可用，服务可能没起来"

KEY=$(sed -n 's/.*"embed_key"[[:space:]]*:[[:space:]]*"\([^"]*\)".*/\1/p' /etc/iptvauth/config.json 2>/dev/null)
IP=$(uci -q get network.lan.ipaddr 2>/dev/null)
[ -n "$IP" ] || IP=$(ip -4 addr show br-lan 2>/dev/null | sed -n 's/.*inet \([0-9.]*\).*/\1/p' | head -n1)
[ -n "$IP" ] || IP=$(ip route get 1.1.1.1 2>/dev/null | sed -n 's/.*src \([0-9.]*\).*/\1/p' | head -n1)
[ -n "$IP" ] || IP="路由器IP"
if [ -n "$KEY" ]; then
  say "后台：http://$IP/cgi-bin/iptvauth?action=page&k=$KEY"
else
  say "后台：http://$IP/cgi-bin/iptvauth?action=page"
fi
