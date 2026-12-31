#!/usr/bin/env bash
# نصب خودکار سرور «سایتور» روی Ubuntu 22.04 / 24.04 (فقط با یک دستور)
#   curl -fsSL https://cdn.jsdelivr.net/gh/OWNER/REPO@main/setup.sh | sudo bash
# هیچ رمز یا کلیدی داخل این فایل نیست. کلیدها همین‌جا روی سرور ساخته می‌شوند و
# رمزهایی مثل کلید پیامک موقع اجرا پرسیده می‌شوند و فقط روی خود سرور می‌مانند.
# بدون Docker و بدون npm کار می‌کند (هر دو از ایران مشکل دارند): Node و همه‌ی
# کتابخانه‌ها داخل بسته‌ی آماده هستند و بقیه از مخزن‌های apt خود اوبونتو می‌آید.
set -euo pipefail
# never exit without saying where (a silent exit is impossible to debug over the phone)
trap 'echo "✗ نصب در خط $LINENO متوقف شد: $BASH_COMMAND" >&2' ERR
export DEBIAN_FRONTEND=noninteractive

REPO="${SAITOR_REPO:-RS01RS/saitor}"
REF="${SAITOR_REF:-}"
# Use the exact latest commit: jsDelivr caches @main for hours, but @<commit> is always fresh.
if [ -z "$REF" ]; then
  REF=$(curl -fs -m 8 -H 'Accept: application/vnd.github.sha' "https://api.github.com/repos/$REPO/commits/main" 2>/dev/null | grep -oE '^[0-9a-f]{40}$' || true)
  if [ -z "$REF" ]; then
    REF=main
    # GitHub not reachable: ask jsDelivr to refresh its copy of @main first (public, harmless)
    for f in dist/manifest.txt dist/saitor.part00 dist/saitor.part01 dist/saitor.part02 dist/saitor.part03 dist/saitor.part04; do curl -fs -m 10 "https://purge.jsdelivr.net/gh/$REPO@main/$f" >/dev/null 2>&1 || true; done
    sleep 10
  fi
fi
MIRRORS=("https://cdn.jsdelivr.net/gh/$REPO@$REF" "https://fastly.jsdelivr.net/gh/$REPO@$REF" "https://raw.githubusercontent.com/$REPO/$REF")
[ -n "${SAITOR_BASE:-}" ] && MIRRORS=("$SAITOR_BASE") # testing / own mirror
APP=/opt/saitor
ENVF=$APP/.env
TTY=/dev/tty

say(){ printf '\n\033[1;36m▶ %s\033[0m\n' "$*"; }
ok(){ printf '\033[1;32m✓ %s\033[0m\n' "$*"; }
warn(){ printf '\033[1;33m! %s\033[0m\n' "$*"; }
die(){ printf '\033[1;31m✗ %s\033[0m\n' "$*"; exit 1; }
# Prompts go straight to the terminal (stdout is captured by $(...) and stdin is the piped script).
ask(){ local v=""; { printf '\033[1m%s:\033[0m ' "$1" > "$TTY"; } 2>/dev/null && { read -r v 2>/dev/null < "$TTY" || true; }; printf '%s' "${v:-${2:-}}"; }
asks(){ local v=""; { printf '\033[1m%s:\033[0m ' "$1" > "$TTY"; } 2>/dev/null && { read -r -s v 2>/dev/null < "$TTY" || true; { echo > "$TTY"; } 2>/dev/null; }; printf '%s' "$v"; }

[ "$(id -u)" = 0 ] || die "با sudo اجرا کنید (یا با کاربر root)."
grep -qi ubuntu /etc/os-release || warn "این اسکریپت برای Ubuntu نوشته شده؛ ادامه می‌دهیم."
[ "$(uname -m)" = x86_64 ] || die "فقط سرورهای 64 بیتی معمولی (x86_64) پشتیبانی می‌شوند."
IP=$(ip -4 route get 1.1.1.1 2>/dev/null | awk '{for(i=1;i<=NF;i++)if($i=="src")print $(i+1)}' | head -1 || true); [ -n "$IP" ] || IP=$(hostname -I 2>/dev/null | awk '{print $1}' || true)
isip(){ printf '%s' "$1" | grep -qE '^[0-9]{1,3}(\.[0-9]{1,3}){3}$'; }
PUBIP="${SAITOR_PUBLIC_IP:-}"
for u in https://api.ipify.org https://icanhazip.com https://ifconfig.me/ip; do isip "$PUBIP" && break; PUBIP=$(curl -fs4 -m 6 "$u" 2>/dev/null | tr -d '[:space:]' || true); done
isip "$PUBIP" || PUBIP=$IP
NAT=0; [ "$PUBIP" != "$IP" ] && NAT=1

echo "=============================================="
if [ "$NAT" = 1 ]; then
echo "   نصب سرور سایتور   ·   IP عمومی: $PUBIP   (داخلی: $IP)"
else
echo "   نصب سرور سایتور   ·   IP این سرور: $IP"
fi
[ "$REF" != main ] && echo "   نسخه‌ی مخزن: ${REF:0:7}"
echo "=============================================="

UPDATE=0
[ -f "$ENVF" ] && UPDATE=1
# The package is locked. The password is asked on every install and update and never kept
# on the server (Reza 2026-12-28); an old saved copy from earlier versions is removed.
PASSF=$APP/.pkgpass
PKGPASS="${SAITOR_PASS:-}"
[ -z "$PKGPASS" ] && PKGPASS=$(asks "رمز بسته‌ی نصب سایتور (موقع تایپ دیده نمی‌شود)")
PKGPASS=$(printf '%s' "$PKGPASS" | tr -d '\r' | sed 's/^[[:space:]]*//; s/[[:space:]]*$//')
[ -n "$PKGPASS" ] || die "بدون رمز بسته نصب نمی‌شود."
if [ "$UPDATE" = 1 ]; then
  warn "سایتور قبلاً نصب شده. فقط برنامه به‌روز می‌شود؛ تنظیمات و اطلاعات دست نمی‌خورد."
else
  echo
  echo "چند سؤال کوتاه (هر جا نمی‌دانید، فقط Enter بزنید):"
  clean(){ printf '%s' "$1" | sed -E 's#https?://##g; s#/[^ ,]*##g; s#,# #g' | tr 'A-Z' 'a-z' | xargs; }
  DOMAIN=$(clean "${SAITOR_API_DOMAIN:-$(ask "آدرس سرور برنامه (پیشنهاد: api.saitor.ir؛ اگر هنوز دامنه ندارید Enter)" "")}")
  SITE_DOMAIN=$(clean "${SAITOR_SITE_DOMAIN:-$(ask "دامنه‌ی سایت معرفی (پیشنهاد: saitor.ir؛ اگر ندارید Enter)" "")}")
  REDIRECT_DOMAINS=""
  if [ -n "$SITE_DOMAIN" ]; then REDIRECT_DOMAINS=$(clean "${SAITOR_REDIRECT_DOMAINS:-$(ask "دامنه‌های دیگری که باید به $SITE_DOMAIN بروند (مثلاً siteor.ir؛ اگر ندارید Enter)" "")}"); fi
  EMAIL=""
  if [ -n "$DOMAIN$SITE_DOMAIN" ]; then EMAIL=$(clean "${SAITOR_CERT_EMAIL:-$(ask "ایمیل برای گواهی SSL (اختیاری)" "")}"); fi
  STAFF=$(ask "شماره‌ی موبایل پشتیبانی/مدیر (مثلاً 09121234567؛ چند شماره را با , جدا کنید)" "")
  echo "پنل پیامک برای کد ورود: 1) کاوه‌نگار  2) sms.ir  3) فعلاً ندارم"
  P=$(ask "شماره‌ی گزینه" "3")
  SMS_PROVIDER=console; SMS_KEY=""; SMS_TPL=""
  case "$P" in
    1) SMS_PROVIDER=kavenegar ;;
    2) SMS_PROVIDER=smsir ;;
  esac
  if [ "$SMS_PROVIDER" != console ]; then
    SMS_KEY=$(asks "کلید API پنل پیامک (موقع تایپ دیده نمی‌شود)")
    SMS_TPL=$(ask "اسم یا شماره‌ی الگوی کد ورود در پنل" "saitor-otp")
  fi
fi

# ---------- 1. packages ----------
say "۱/۷ نصب بسته‌ها از مخزن اوبونتو (چند دقیقه)"
export DEBIAN_FRONTEND=noninteractive
# wait for automatic updates that may hold the package lock
for i in $(seq 1 60); do fuser /var/lib/dpkg/lock-frontend /var/lib/dpkg/lock >/dev/null 2>&1 || break; [ "$i" = 1 ] && echo "منتظر تمام شدن به‌روزرسانی خودکار اوبونتو..."; sleep 5; done
# finish a package install that was cut off earlier (e.g. Ctrl+C)
dpkg --configure -a >/dev/null 2>&1 || true
apt-get -f install -y -qq >/dev/null 2>&1 || true
apt-get update -qq || warn "به‌روزرسانی فهرست بسته‌ها کامل نشد؛ ادامه می‌دهیم."
PKGS="postgresql nginx curl ca-certificates openssl xz-utils ufw cron psmisc"
if ! apt-get install -y -qq -o Dpkg::Options::=--force-confdef -o Dpkg::Options::=--force-confold $PKGS >/tmp/saitor-apt.log 2>&1; then
  dpkg --configure -a >/dev/null 2>&1 || true
  apt-get install -y -qq -o Dpkg::Options::=--force-confdef -o Dpkg::Options::=--force-confold $PKGS >/tmp/saitor-apt.log 2>&1 || { tail -15 /tmp/saitor-apt.log; die "نصب بسته‌ها کامل نشد. همین دستور نصب را دوباره بزنید."; }
fi
apt-get install -y -qq certbot >/dev/null 2>&1 || warn "certbot نصب نشد؛ بعداً دوباره اجرا کنید."
ok "بسته‌ها"

# ---------- 2. download the ready package ----------
say "۲/۷ دریافت بسته‌ی سایتور"
TMP=$(mktemp -d)
trap 'rm -rf "$TMP"' EXIT
fetch(){ # fetch <path> <out>
  local m
  for m in "${MIRRORS[@]}"; do
    if curl -fsSL --retry 3 --connect-timeout 15 -m 600 "$m/$1" -o "$2"; then return 0; fi
  done
  return 1
}
fetch "dist/manifest.txt" "$TMP/manifest.txt" || die "دریافت بسته انجام نشد. اینترنت سرور را بررسی کنید و دوباره اجرا کنید."
VERSION=$(awk '$1=="version"{print $2}' "$TMP/manifest.txt")
[ -n "$VERSION" ] || die "فایل فهرست بسته درست نیست. دوباره اجرا کنید."
# Say which version was found, and never quietly reinstall the same or an older one
OLDV=$(sed -n 's/.*"version": *"\([0-9][0-9.]*\)".*/\1/p' "$APP/server/package.json" 2>/dev/null | head -1 || true)
echo "   نسخه‌ی پیدا شده در مخزن: $VERSION${OLDV:+   ·   نصب‌شده روی این سرور: $OLDV}"
if [ "$UPDATE" = 1 ] && [ -n "$OLDV" ] && [ "${SAITOR_SAME_OK:-0}" != 1 ]; then
  if [ "$VERSION" = "$OLDV" ] || [ "$(printf '%s\n%s\n' "$VERSION" "$OLDV" | sort -V | tail -1)" = "$OLDV" ]; then
    warn "نسخه‌ی تازه‌تری پیدا نشد (روی سرور $OLDV است و در مخزن $VERSION)."
    [ "$REF" = main ] && warn "آخرین نسخه از گیت‌هاب پرسیده نشد و ممکن است حافظه‌ی CDN قدیمی باشد. چند دقیقه بعد دوباره بزنید."
    A=$(ask "همین نسخه دوباره نصب شود؟ (y = بله، Enter = نه)" n)
    case "$A" in y|Y|yes|بله) ;; *) echo "چیزی عوض نشد."; exit 0;; esac
  fi
fi
: > "$TMP/pkg.enc"
while read -r kind name sum; do
  [ "$kind" = part ] || continue
  fetch "dist/$name" "$TMP/$name" || die "دریافت $name انجام نشد. دوباره اجرا کنید."
  echo "$sum  $TMP/$name" | sha256sum -c --status || die "فایل $name خراب رسید. دوباره اجرا کنید."
  cat "$TMP/$name" >> "$TMP/pkg.enc"
  printf '.'
done < "$TMP/manifest.txt"
echo
WANT=$(awk '$1=="sha256"{print $2}' "$TMP/manifest.txt")
echo "$WANT  $TMP/pkg.enc" | sha256sum -c --status || die "بسته کامل نرسید. دوباره اجرا کنید."
unlock(){ PKGPASS="$1" openssl enc -d -aes-256-cbc -pbkdf2 -iter 200000 -in "$TMP/pkg.enc" -out "$TMP/pkg.tar.xz" -pass env:PKGPASS 2>/dev/null && xz -t "$TMP/pkg.tar.xz" 2>/dev/null; }
TRIES=0
until unlock "$PKGPASS"; do
  TRIES=$((TRIES+1)); [ "$TRIES" -le 3 ] || die "رمز بسته درست نیست."
  warn "رمز بسته درست نیست (شاید رمز عوض شده). رمز تازه را وارد کنید."
  PKGPASS=$(asks "رمز بسته‌ی نصب سایتور"); PKGPASS=$(printf '%s' "$PKGPASS" | tr -d '\r' | sed 's/^[[:space:]]*//; s/[[:space:]]*$//')
done
rm -f "$TMP/pkg.enc"
mkdir -p "$APP"; rm -f "$PASSF"; unset PKGPASS
ok "بسته‌ی نسخه‌ی $VERSION دریافت شد"

# ---------- 3. install files ----------
say "۳/۷ نصب برنامه"
id saitor >/dev/null 2>&1 || useradd --system --home "$APP" --shell /usr/sbin/nologin saitor
mkdir -p "$APP"
rm -rf "$APP/new" && mkdir -p "$APP/new"
tar -xJf "$TMP/pkg.tar.xz" -C "$APP/new"
[ -x "$APP/new/node/bin/node" ] && [ -f "$APP/new/server/src/index.js" ] || die "بسته ناقص است."
rm -rf "$APP/old"
[ -d "$APP/server" ] && mv "$APP/server" "$APP/old-server" && mv "$APP/node" "$APP/old-node" || true
mv "$APP/new/server" "$APP/server"; mv "$APP/new/node" "$APP/node"; rm -rf "$APP/new"
NODE="$APP/node/bin/node"
ok "Node $("$NODE" -v)"

# ---------- 4. database + settings (first install only) ----------
if [ "$UPDATE" = 0 ]; then
  say "۴/۷ ساخت پایگاه داده و کلیدهای امنیتی"
  systemctl enable --now postgresql >/dev/null 2>&1 || true
  DBPASS=$(openssl rand -hex 24)
  su postgres -c "psql -qtAc \"SELECT 1 FROM pg_roles WHERE rolname='saitor'\"" | grep -q 1 \
    && su postgres -c "psql -qc \"ALTER ROLE saitor WITH PASSWORD '$DBPASS'\"" \
    || su postgres -c "psql -qc \"CREATE ROLE saitor LOGIN PASSWORD '$DBPASS'\""
  su postgres -c "psql -qtAc \"SELECT 1 FROM pg_database WHERE datname='saitor'\"" | grep -q 1 || su postgres -c "createdb -O saitor saitor"
  KEYS=$(cd "$APP/server" && "$NODE" src/keys.js)
  SIGN=$(printf '%s\n' "$KEYS" | grep '^SIGNING_KEY_PEM=')
  DATA=$(printf '%s\n' "$KEYS" | grep '^DATA_KEY=')
  if [ -n "$DOMAIN" ]; then PUB="https://$DOMAIN"; else PUB="http://$PUBIP"; fi
  umask 077
  cat > "$ENVF" <<EOF
NODE_ENV=production
HOST=127.0.0.1
PORT=8080
DATABASE_URL=postgres://saitor:$DBPASS@127.0.0.1:5432/saitor
$SIGN
$DATA
PUBLIC_URL=$PUB
STAFF_PHONES=$STAFF
SMS_PROVIDER=$SMS_PROVIDER
SMS_API_KEY=$SMS_KEY
SMS_TEMPLATE=$SMS_TPL
MAIL_PROVIDER=console
TRIAL_DAYS=0
UPTIME_EVERY_MIN=5
SITE_DOMAIN=$SITE_DOMAIN
REDIRECT_DOMAINS=$REDIRECT_DOMAINS
CERT_EMAIL=$EMAIL
EOF
  umask 022
  chown saitor:saitor "$ENVF"; chmod 600 "$ENVF"
  ok "کلیدها روی همین سرور ساخته شد (در $ENVF)"
else
  say "۴/۷ تنظیمات قبلی نگه داشته شد"
  DOMAIN=$(grep -E '^PUBLIC_URL=https://' "$ENVF" | sed -E 's#^PUBLIC_URL=https://##') || DOMAIN=""
fi
chown -R saitor:saitor "$APP"
chmod 750 "$APP"

# ---------- 5. service ----------
say "۵/۷ راه‌اندازی سرویس"
# private address of the owner web panel (never in the repo or the package; Reza 2026-12-28)
grep -q '^ADMIN_PATH=' "$ENVF" || printf 'ADMIN_PATH=%s\n' "$(openssl rand -hex 20)" >> "$ENVF"
cat > /etc/systemd/system/saitor.service <<EOF
[Unit]
Description=Saitor server
After=network-online.target postgresql.service
Wants=network-online.target

[Service]
User=saitor
WorkingDirectory=$APP/server
EnvironmentFile=$ENVF
ExecStartPre=$NODE src/migrate.js
ExecStart=$NODE src/index.js
Restart=always
RestartSec=3
LimitNOFILE=65536
NoNewPrivileges=true
ProtectSystem=full
PrivateTmp=true

[Install]
WantedBy=multi-user.target
EOF
systemctl daemon-reload
systemctl enable saitor >/dev/null 2>&1
systemctl restart saitor
for i in $(seq 1 30); do curl -fs http://127.0.0.1:8080/health >/dev/null 2>&1 && break; sleep 1; done
if curl -fs http://127.0.0.1:8080/health >/dev/null 2>&1; then
  ok "سرویس روشن است"
  rm -rf "$APP/old-server" "$APP/old-node"
else
  journalctl -u saitor -n 30 --no-pager || true
  if [ -d "$APP/old-server" ]; then
    warn "نسخه‌ی تازه بالا نیامد؛ نسخه‌ی قبلی برگردانده شد."
    rm -rf "$APP/server" "$APP/node"; mv "$APP/old-server" "$APP/server"; mv "$APP/old-node" "$APP/node"
    systemctl restart saitor
  fi
  die "سرویس روشن نشد. چند خط بالا را برای پشتیبانی بفرستید (رمزی در آن نیست)."
fi

# ---------- 6. web server + SSL ----------
say "۶/۷ تنظیم nginx، دامنه‌ها و گواهی SSL"
# Website: /var/www/saitor/site (the owner panel rebuilds it on publish, so the folder belongs to
# the saitor user), pictures from the panel in /var/www/saitor/uploads (kept across updates).
WEB=/var/www/saitor
mkdir -p /var/www/acme "$WEB/site" "$WEB/uploads" "$APP/data"
if [ -d /var/www/saitor-site ] && [ ! -f "$WEB/site/index.html" ]; then cp -a /var/www/saitor-site/. "$WEB/site/" 2>/dev/null || true; fi
[ -f "$WEB/site/index.html" ] || cat > "$WEB/site/index.html" <<'SAITOR_HTML_END'
<!doctype html><html lang="fa" dir="rtl"><head><meta charset="utf-8"><meta name="viewport" content="width=device-width,initial-scale=1"><title>سایتور</title>
<style>body{margin:0;min-height:100vh;display:grid;place-items:center;font-family:Vazirmatn,Tahoma,sans-serif;background:linear-gradient(135deg,#6338e8,#4d4cf0 50%,#087bff);color:#fff;text-align:center}h1{font-size:44px;margin:0}p{opacity:.9}</style></head>
<body><div><h1>سایتور</h1><p>ویرایش هوشمند، مدیریت حرفه‌ای</p><p>به‌زودی</p></div></body></html>
SAITOR_HTML_END
chown -R saitor:saitor "$WEB" "$APP/data"
chmod 755 "$WEB" "$WEB/uploads"
# Public contact moved to support@ (2026-12-28): fix the saved panel content where it still says info@saitor.ir.
if [ -f "$APP/data/site-content.json" ]; then
  "$NODE" -e 'const fs=require("fs"),f=process.argv[1];const c=JSON.parse(fs.readFileSync(f,"utf8"));if(c.site&&c.site.email==="info@saitor.ir"){c.site.email="support@saitor.ir";fs.writeFileSync(f+".tmp",JSON.stringify(c,null,1));fs.renameSync(f+".tmp",f)}' "$APP/data/site-content.json" 2>/dev/null || true
  chown saitor:saitor "$APP/data/site-content.json" 2>/dev/null || true
fi
su postgres -c "psql -q -d saitor -c \"UPDATE owner_docs SET draft = jsonb_set(draft, '{site,email}', '\\\"support@saitor.ir\\\"') WHERE key = 'site' AND draft->'site'->>'email' = 'info@saitor.ir'; UPDATE owner_docs SET published = jsonb_set(published, '{site,email}', '\\\"support@saitor.ir\\\"') WHERE key = 'site' AND published->'site'->>'email' = 'info@saitor.ir';\"" >/dev/null 2>&1 || true
# website files (public, from the same mirrors as the package). The app file is not published for now.
if fetch "site/manifest.txt" "$TMP/site-manifest.txt"; then
  SITE_OK=1
  while read -r kind name sum; do
    [ "$kind" = file ] || continue
    if ! fetch "site/$name" "$TMP/$name" || ! echo "$sum  $TMP/$name" | sha256sum -c --status; then SITE_OK=0; warn "فایل $name سایت دریافت نشد؛ بعداً sudo saitor-update را بزنید."; fi
  done < "$TMP/site-manifest.txt"
  SITE_V=$(awk '$1=="version"{print $2}' "$TMP/site-manifest.txt")
  RENDERED=0
  if [ "$SITE_OK" = 1 ] && [ -f "$TMP/site-src.zip" ]; then
    rm -rf "$APP/site-src.new" && mkdir -p "$APP/site-src.new"
    if python3 -m zipfile -e "$TMP/site-src.zip" "$APP/site-src.new/" && [ -f "$APP/site-src.new/site-src/render.mjs" ]; then
      rm -rf "$APP/site-src.old"; [ -d "$APP/site-src" ] && mv "$APP/site-src" "$APP/site-src.old"
      mv "$APP/site-src.new/site-src" "$APP/site-src" && rm -rf "$APP/site-src.new" "$APP/site-src.old"
      chown -R root:root "$APP/site-src" && chmod -R a+rX "$APP/site-src"
      # the owner's saved content (if any) over the new defaults, so edits survive updates
      SRC_JSON="$APP/data/site-content.json"; [ -f "$SRC_JSON" ] || SRC_JSON="$APP/site-src/content.json"
      if runuser -u saitor -- "$NODE" "$APP/site-src/render.mjs" "$SRC_JSON" "$WEB/site" >"$TMP/render.log" 2>&1; then
        RENDERED=1; ok "سایت معرفی نسخه‌ی $SITE_V ساخته شد"
      else
        warn "ساخت سایت از محتوای پنل انجام نشد ($(tail -1 "$TMP/render.log")). نسخه‌ی آماده گذاشته می‌شود."
      fi
    fi
  fi
  if [ "$SITE_OK" = 1 ] && [ "$RENDERED" = 0 ] && [ -f "$TMP/saitor-site.zip" ]; then
    rm -rf "$WEB/site.new" && mkdir -p "$WEB/site.new"
    python3 -m zipfile -e "$TMP/saitor-site.zip" "$WEB/site.new/" \
      && rm -rf "$WEB/site.old" && { [ -d "$WEB/site" ] && mv "$WEB/site" "$WEB/site.old" || true; } \
      && mv "$WEB/site.new" "$WEB/site" && rm -rf "$WEB/site.old" \
      && chown -R saitor:saitor "$WEB/site" && chmod -R a+rX "$WEB/site" && ok "سایت معرفی نسخه‌ی $SITE_V گذاشته شد"
  fi
fi
rm -rf /var/www/saitor-site /var/www/saitor-site.old /var/www/saitor-site.new
cat > /usr/local/bin/saitor-web <<'SAITOR_WEB_END'
#!/usr/bin/env bash
# nginx + SSL for the Saitor domains, from /opt/saitor/.env:
#   PUBLIC_URL        app server, e.g. https://api.saitor.ir
#   SITE_DOMAIN       the website, e.g. saitor.ir (www. is added and sent to it)
#   REDIRECT_DOMAINS  more domains sent to the website, e.g. siteor.ir
#   CERT_EMAIL        optional, for Let's Encrypt
# Safe to run again at any time. Each group gets its own certificate, so a domain that
# does not point here yet can't block the others.
set -u
[ "$(id -u)" = 0 ] || { echo "با sudo اجرا کنید"; exit 1; }
F=/opt/saitor/.env
C=/etc/nginx/sites-available/saitor
LE=${SAITOR_LE_DIR:-/etc/letsencrypt/live}
val(){ grep -E "^$1=" "$F" 2>/dev/null | tail -1 | cut -d= -f2-; }
API=$(val PUBLIC_URL | sed -nE 's#^https?://([a-z0-9.-]+\.[a-z]{2,}).*#\1#p')
SITE=$(val SITE_DOMAIN); MORE=$(val REDIRECT_DOMAINS); EMAIL=$(val CERT_EMAIL)
IP=$(ip -4 route get 1.1.1.1 2>/dev/null | awk '{for(i=1;i<=NF;i++)if($i=="src")print $(i+1)}' | head -1)
PUBIP="${SAITOR_PUBLIC_IP:-}"
for u in https://api.ipify.org https://icanhazip.com https://ifconfig.me/ip; do printf '%s' "$PUBIP" | grep -qE '^[0-9]{1,3}(\.[0-9]{1,3}){3}$' && break; PUBIP=$(curl -fs4 -m 6 "$u" 2>/dev/null | tr -d '[:space:]' || true); done

PROBE=saitor-probe-$(od -An -N6 -tx1 /dev/urandom | tr -d ' \n')
direct(){ local a; a=$(getent ahostsv4 "$1" 2>/dev/null | awk '{print $1}' | sort -u); [ -n "$a" ] || return 1; echo "$a" | grep -qx "${IP:-x}" && return 0; [ -n "$PUBIP" ] && echo "$a" | grep -qx "$PUBIP"; }
# Behind a CDN (ArvanCloud cloud icon on) the name shows the CDN's IP; ask for a file through it instead.
via_cdn(){ getent ahostsv4 "$1" >/dev/null 2>&1 || return 1; [ "$(curl -fs -m 10 "http://$1/.well-known/acme-challenge/$PROBE" 2>/dev/null)" = "$PROBE" ]; }
points(){ direct "$1" && return 0; if via_cdn "$1"; then CDN_SEEN="$CDN_SEEN $1"; return 0; fi; return 1; }
CDN_SEEN=""
www(){ for d in "$@"; do echo "$d"; case "$d" in www.*|*.*.*) ;; *) echo "www.$d" ;; esac; done; }
have(){ [ -f "$LE/$1/fullchain.pem" ]; }
cert_names(){ openssl x509 -in "$LE/$1/fullchain.pem" -noout -ext subjectAltName 2>/dev/null | grep -o 'DNS:[^, ]*' | cut -d: -f2 | sort; }

cert(){ # cert NAME domain...
  local n=$1; shift
  local ok="" miss=""
  for d in "$@"; do if points "$d"; then ok="$ok $d"; else miss="$miss $d"; fi; done
  if [ -n "$miss" ]; then
    echo "! این دامنه‌ها هنوز به این سرور نمی‌رسند و فعلاً بدون SSL می‌مانند:$miss"
    echo "  رکورد A آن‌ها باید ${PUBIP:-$IP} باشد."
    [ -n "$PUBIP" ] && [ "$PUBIP" != "$IP" ] && echo "  این سرور پشت NAT است (آدرس داخلی $IP): پورت‌های 80 و 443 را در پنل سرور یا مودم به $IP فوروارد کنید."
  fi
  [ -n "$ok" ] || return 0
  if have "$n" && [ -z "$(comm -13 <(cert_names "$n") <(printf '%s\n' $ok | sort))" ]; then return 0; fi
  local args=()
  for d in $ok; do args+=(-d "$d"); done
  if [ -n "$EMAIL" ]; then args+=(-m "$EMAIL"); else args+=(--register-unsafely-without-email); fi
  if certbot certonly --webroot -w /var/www/acme -n --agree-tos --cert-name "$n" --expand "${args[@]}" >/tmp/saitor-certbot.log 2>&1; then
    echo "✓ گواهی SSL گرفته شد برای:$ok"
  else
    echo "! گرفتن گواهی برای$ok انجام نشد. چند دقیقه بعد sudo saitor-web را دوباره بزنید. (جزئیات: /tmp/saitor-certbot.log)"
  fi
}

ACME='location ^~ /.well-known/acme-challenge/ { root /var/www/acme; default_type text/plain; }'
# X-Forwarded-For is the one real client address (nginx takes it from the CDN only when the
# request comes from a CDN address), so visitors can't fake it and rate limits see real people.
HDR='proxy_set_header Host $host; proxy_set_header X-Forwarded-For $remote_addr; proxy_set_header X-Forwarded-Proto $saitor_proto;'
PROXY="location / { proxy_pass http://127.0.0.1:8080; $HDR proxy_read_timeout 330s; }"
SSLP='ssl_protocols TLSv1.2 TLSv1.3; ssl_session_cache shared:SSL:10m; ssl_session_timeout 1d; add_header Strict-Transport-Security "max-age=31536000" always;'
# The website is plain files; the health-check page, referral links and the API also answer on it.
SITEB="root /var/www/saitor/site; index index.html; absolute_redirect off; error_page 404 /404.html; add_header X-Frame-Options SAMEORIGIN always; add_header X-Content-Type-Options nosniff always; add_header Referrer-Policy strict-origin-when-cross-origin always; gzip on; gzip_types text/css application/javascript application/json image/svg+xml application/xml text/xml text/plain; location = /index.html { if (\$request_uri ~ ^/index\\.html) { return 301 /; } } location ^~ /account { try_files \$uri \$uri/index.html /account/index.html; } location / { try_files \$uri \$uri/ \$uri.html =404; } location ~ ^/(r/|check|v1/|health|app(/|\$)) { proxy_pass http://127.0.0.1:8080; $HDR } location ^~ /uploads/ { alias /var/www/saitor/uploads/; expires 30d; add_header X-Content-Type-Options nosniff always; add_header Content-Security-Policy \"default-src 'none'; style-src 'unsafe-inline'\" always; } location ^~ /download/ { add_header Cache-Control \"no-store\" always; return 404; } location ~* \\.(apk|aab|exe|msi)\$ { add_header Cache-Control \"no-store\" always; return 404; } location ~* \.(css|js|png|jpg|jpeg|webp|avif|svg|woff2?|ico)\$ { expires 30d; access_log off; }"
# CDN addresses we trust for the real client IP: ArvanCloud's published list (fetched when the
# server can reach it), else the built-in copy. Extra ranges: SAITOR_CDN_IPS="1.2.3.0/24 ...".
CDNF=/etc/nginx/conf.d/saitor-cdn.conf
ARVAN_IPS="185.143.232.0/22 185.215.232.0/22 94.101.182.0/27 37.32.16.0/27 37.32.17.0/27 37.32.18.0/27 37.32.19.0/27 188.229.116.16/29 2.144.3.128/28 89.45.48.64/28 83.123.255.56/31 164.138.128.28/31 94.182.182.28/30 2.146.0.0/28"
cdn_conf(){
  local got list r
  got=$(curl -fs -m 10 https://www.arvancloud.ir/fa/ips.txt 2>/dev/null | tr -d '\r' | grep -E '^[0-9]{1,3}(\.[0-9]{1,3}){3}(/[0-9]{1,2})?$' || true)
  list=$(printf '%s\n' $ARVAN_IPS $got ${SAITOR_CDN_IPS:-} | sort -u)
  {
    echo "# made by saitor-web: real client IP behind ArvanCloud (or another CDN in SAITOR_CDN_IPS)"
    for r in $list; do echo "set_real_ip_from $r;"; done
    echo "real_ip_header X-Forwarded-For; real_ip_recursive on;"
    echo "geo \$realip_remote_addr \$saitor_cdn { default 0;"; for r in $list; do echo "  $r 1;"; done; echo "}"
    echo "map \"\$saitor_cdn:\$http_x_forwarded_proto\" \$saitor_proto { default \$scheme; \"1:https\" https; }"
  } > "$CDNF"
}
# Same-host http->https redirect, except for requests coming through the CDN (it may talk to us
# over plain http while the visitor uses https; redirecting those would loop).
TOHTTPS='set $saitor_go $saitor_cdn; if ($uri ~ ^/\.well-known/acme-challenge/) { set $saitor_go 1; }'
ssl(){ echo "ssl_certificate $LE/$1/fullchain.pem; ssl_certificate_key $LE/$1/privkey.pem; $SSLP"; }

write(){
  {
    echo "# made by saitor-web; after changing domains run: sudo saitor-domains"
    echo "server { listen 80 default_server; server_name _; client_max_body_size 4m; $ACME $PROXY }"
    if [ -n "$API" ]; then
      if have api; then
        echo "server { listen 80; server_name $API; client_max_body_size 4m; $TOHTTPS if (\$saitor_go = 0) { return 301 https://\$host\$request_uri; } $ACME $PROXY }"
        echo "server { listen 443 ssl; http2 on; server_name $API; $(ssl api) client_max_body_size 4m; $PROXY }"
      else
        echo "server { listen 80; server_name $API; client_max_body_size 4m; $ACME $PROXY }"
      fi
    fi
    if [ -n "$SITE" ]; then
      local sn others=""
      sn=$(www $SITE | xargs)
      for d in $sn; do [ "$d" = "$SITE" ] || others="$others $d"; done
      if have site; then
        echo "server { listen 80; server_name $SITE; $TOHTTPS if (\$saitor_go = 0) { return 301 https://$SITE\$request_uri; } $ACME $SITEB }"
        [ -n "$others" ] && echo "server { listen 80; server_name$others; $ACME location / { return 301 https://$SITE\$request_uri; } }"
        [ -n "$others" ] && echo "server { listen 443 ssl; http2 on; server_name$others; $(ssl site) return 301 https://$SITE\$request_uri; }"
        echo "server { listen 443 ssl; http2 on; server_name $SITE; $(ssl site) $SITEB }"
      else
        echo "server { listen 80; server_name $sn; $ACME $SITEB }"
      fi
      if [ -n "$MORE" ]; then
        local mn proto=http
        mn=$(www $MORE | xargs)
        have site && proto=https
        echo "server { listen 80; server_name $mn; $ACME location / { return 301 $proto://$SITE\$request_uri; } }"
        have more && echo "server { listen 443 ssl; http2 on; server_name $mn; $(ssl more) return 301 https://$SITE\$request_uri; }"
      fi
    fi
  } > "$C.new"
  # nginx before 1.25 does not know "http2 on"
  if nginx -v 2>&1 | grep -qE 'nginx/1\.([0-9]|1[0-9]|2[0-4])\.'; then sed -i 's/listen 443 ssl; http2 on;/listen 443 ssl http2;/g' "$C.new"; fi
  [ -f "$C" ] && cp -f "$C" "$C.bak"
  mv "$C.new" "$C"
  ln -sf "$C" /etc/nginx/sites-enabled/saitor
  rm -f /etc/nginx/sites-enabled/default
  if nginx -t >/tmp/saitor-nginx.log 2>&1; then
    systemctl reload nginx 2>/dev/null || systemctl restart nginx
  else
    echo "! تنظیم nginx خطا داشت و نسخه‌ی قبلی برگشت:"; cat /tmp/saitor-nginx.log
    [ -f "$C.bak" ] && mv -f "$C.bak" "$C" && systemctl reload nginx
    return 1
  fi
}

mkdir -p /var/www/acme/.well-known/acme-challenge /var/www/saitor/site
cdn_conf
write || exit 1
echo "$PROBE" > "/var/www/acme/.well-known/acme-challenge/$PROBE"
trap 'rm -f "/var/www/acme/.well-known/acme-challenge/$PROBE"' EXIT
if [ "${SAITOR_NO_CERT:-}" != 1 ]; then
  command -v certbot >/dev/null || apt-get install -y -qq certbot >/dev/null 2>&1 || true
  if command -v certbot >/dev/null; then
    [ -n "$API" ] && cert api "$API"
    [ -n "$SITE" ] && cert site $(www $SITE)
    [ -n "$SITE" ] && [ -n "$MORE" ] && cert more $(www $MORE)
    mkdir -p /etc/letsencrypt/renewal-hooks/deploy
    printf '#!/bin/sh\nsystemctl reload nginx\n' > /etc/letsencrypt/renewal-hooks/deploy/saitor-nginx.sh
    chmod 755 /etc/letsencrypt/renewal-hooks/deploy/saitor-nginx.sh
    write
  else
    echo "! certbot نصب نیست؛ سایت فعلاً بدون SSL است."
  fi
fi
if [ -n "$CDN_SEEN" ]; then
  echo "! این دامنه‌ها از پشت CDN (مثل ابر آروان) به این سرور می‌رسند:$(printf ' %s' $CDN_SEEN | tr ' ' '\n' | sort -u | xargs)"
  echo "  IP واقعی بازدیدکننده‌ها از سرصفحه‌ی آروان خوانده می‌شود. در پنل آروان «پروتکل اتصال به سرور اصلی» را HTTP یا HTTPS بگذارید (هر دو کار می‌کند)."
fi
echo "دامنه‌ها:"
[ -n "$API" ] && echo "  سرور برنامه:  $(have api && echo https || echo http)://$API"
[ -n "$SITE" ] && echo "  سایت:         $(have site && echo https || echo http)://$SITE"
[ -n "$MORE" ] && echo "  هدایت به سایت: $MORE"
[ -z "$API$SITE" ] && echo "  هنوز دامنه‌ای تنظیم نشده (سرور با IP کار می‌کند). برای گذاشتن دامنه: sudo saitor-domains"
exit 0
SAITOR_WEB_END
cat > /usr/local/bin/saitor-domains <<'SAITOR_DOM_END'
#!/usr/bin/env bash
# Change the Saitor domains, then rebuild nginx and SSL:  sudo saitor-domains
set -e
[ "$(id -u)" = 0 ] || { echo "با sudo اجرا کنید"; exit 1; }
F=/opt/saitor/.env
val(){ grep -E "^$1=" "$F" | tail -1 | cut -d= -f2-; }
clean(){ printf '%s' "$1" | sed -E 's#https?://##g; s#/[^ ,]*##g; s#,# #g' | tr 'A-Z' 'a-z' | xargs; }
ask(){ local v; read -r -p "$1 [$2]: " v < /dev/tty || true; if [ "$v" = "-" ]; then v=""; elif [ -z "$v" ]; then v="$2"; fi; printf '%s' "$v"; }
echo "هر جا همان قبلی درست است Enter بزنید؛ برای خالی کردن، یک خط تیره (-) بنویسید."
CUR=$(val PUBLIC_URL | sed -nE 's#^https?://([a-z0-9.-]+\.[a-z]{2,}).*#\1#p')
A=$(clean "$(ask 'سرور برنامه (مثلاً api.saitor.ir)' "$CUR")")
S=$(clean "$(ask 'سایت (مثلاً saitor.ir)' "$(val SITE_DOMAIN)")")
R=$(clean "$(ask 'دامنه‌هایی که به سایت بروند (مثلاً siteor.ir)' "$(val REDIRECT_DOMAINS)")")
E=$(clean "$(ask 'ایمیل گواهی SSL (اختیاری)' "$(val CERT_EMAIL)")")
set_kv(){ grep -v "^$1=" "$F" > "$F.tmp" || true; printf '%s=%s\n' "$1" "$2" >> "$F.tmp"; mv "$F.tmp" "$F"; }
if [ -n "$A" ]; then set_kv PUBLIC_URL "https://$A"; fi
set_kv SITE_DOMAIN "$S"
set_kv REDIRECT_DOMAINS "$R"
set_kv CERT_EMAIL "$E"
chown saitor:saitor "$F"; chmod 600 "$F"
systemctl restart saitor
/usr/local/bin/saitor-web
SAITOR_DOM_END
chmod 755 /usr/local/bin/saitor-web /usr/local/bin/saitor-domains
/usr/local/bin/saitor-web || warn "تنظیم دامنه‌ها کامل نشد؛ بعداً sudo saitor-web را بزنید."

# ---------- 7. firewall + helpers ----------
say "۷/۷ دیوار آتش و ابزارهای کمکی"
# Open every port SSH really listens on before turning the firewall on, so the session can't be locked out.
SSHP=$( { sshd -T 2>/dev/null | awk '$1=="port"{print $2}'; \
  ss -Htlnp 2>/dev/null | awk '/"sshd"/{n=split($4,a,":"); print a[n]}'; \
  ss -Htnp state established 2>/dev/null | awk '/"sshd/{n=split($3,a,":"); print a[n]}'; \
  [ -n "${SSH_CONNECTION:-}" ] && echo "$SSH_CONNECTION" | awk '{print $4}'; echo 22; } | grep -E '^[0-9]+$' | sort -un)
for p in $SSHP; do ufw allow "$p"/tcp >/dev/null 2>&1 || true; done
ok "پورت SSH باز ماند: $(echo $SSHP | tr ' ' ',')"
ufw allow 80/tcp >/dev/null 2>&1 || true
ufw allow 443/tcp >/dev/null 2>&1 || true
if [ -d /etc/dovecot ] && command -v postfix >/dev/null 2>&1; then for p in 25 465 587 993; do ufw allow "$p"/tcp >/dev/null 2>&1 || true; done; fi
ufw --force enable >/dev/null 2>&1 || true
cat > /usr/local/bin/saitor-update <<'EOF'
#!/bin/sh
# Update to the newest version. Asks GitHub for the latest commit so a stale CDN cache can't serve an old installer.
REPO=RS01RS/saitor
# sudo saitor-update <commit>  installs exactly that commit (when GitHub itself can't be reached)
SHA=$(printf '%s' "${1:-}" | grep -oE '^[0-9a-f]{40}$' || true)
[ -n "$SHA" ] || SHA=$(curl -fs -m 8 -H 'Accept: application/vnd.github.sha' "https://api.github.com/repos/$REPO/commits/main" 2>/dev/null | grep -oE '^[0-9a-f]{40}$' || true)
[ -n "$SHA" ] || { echo "گیت‌هاب در دسترس نبود؛ نسخه‌ی روی CDN استفاده می‌شود."; for f in setup.sh dist/manifest.txt; do curl -fs -m 10 "https://purge.jsdelivr.net/gh/$REPO@main/$f" >/dev/null 2>&1 || true; done; sleep 15; }
for u in ${SHA:+https://cdn.jsdelivr.net/gh/$REPO@$SHA/setup.sh https://fastly.jsdelivr.net/gh/$REPO@$SHA/setup.sh https://raw.githubusercontent.com/$REPO/$SHA/setup.sh} https://raw.githubusercontent.com/$REPO/main/setup.sh https://cdn.jsdelivr.net/gh/$REPO@main/setup.sh; do
  S=$(curl -fsSL -m 60 "$u" 2>/dev/null) && [ -n "$S" ] && { printf '%s\n' "$S" | sudo SAITOR_REF="${SHA:-}" bash; exit $?; }
done
echo "دریافت نصب‌کننده انجام نشد. اینترنت سرور را بررسی کنید."; exit 1
EOF
cat > /usr/local/bin/saitor-set <<'EOF'
#!/usr/bin/env bash
# یک تنظیم را عوض می‌کند، مثلاً:  sudo saitor-set ZARINPAL_MERCHANT
set -e
[ "$(id -u)" = 0 ] || { echo "با sudo اجرا کنید"; exit 1; }
K="${1:-}"; [[ "$K" =~ ^[A-Z][A-Z0-9_]*$ ]] || { echo "مثال: sudo saitor-set SMS_API_KEY"; exit 1; }
read -r -s -p "مقدار $K (دیده نمی‌شود؛ خالی = حذف): " V < /dev/tty; echo
F=/opt/saitor/.env
grep -v "^$K=" "$F" > "$F.tmp" || true
[ -n "$V" ] && printf '%s=%s\n' "$K" "$V" >> "$F.tmp"
mv "$F.tmp" "$F"; chown saitor:saitor "$F"; chmod 600 "$F"
systemctl restart saitor && echo "ذخیره شد و سرور دوباره روشن شد."
EOF
# Domain email (info@...) on this server: run by hand once, never automatically.
cat > /usr/local/bin/saitor-mail <<'SAITOR_MAIL_END'
#!/usr/bin/env bash
# saitor-mail — ایمیل دامنه روی همین سرور (Postfix + Dovecot + OpenDKIM)
#   sudo saitor-mail              نصب یا تعمیر، و نشان دادن رکوردهای DNS
#   sudo saitor-mail passwd info  گذاشتن یا عوض کردن رمز یک صندوق (دیده نمی‌شود)
#   sudo saitor-mail add NAME     ساختن صندوق تازه، مثلاً support
#   sudo saitor-mail dns          فقط رکوردهای DNS
#   sudo saitor-mail ensure-support  ساختن support@ (اگر صندوق ندارد، به info@ می‌رسد)؛ بی‌سؤال
#   sudo saitor-mail status       وضعیت، صف ارسال و آخرین خطاها
#   sudo saitor-mail test ADDR    فرستادن یک ایمیل آزمایشی
set -u
[ "$(id -u)" = 0 ] || { echo "با sudo اجرا کنید"; exit 1; }
ENVF=/opt/saitor/.env
val(){ grep -E "^$1=" "$ENVF" 2>/dev/null | tail -1 | cut -d= -f2-; }
DOMAIN=${SAITOR_MAIL_DOMAIN:-$(val SITE_DOMAIN)}; DOMAIN=${DOMAIN:-saitor.ir}
HOST=mail.$DOMAIN
SEL=saitor
VMAIL=/var/mail/vhosts
USERS=/etc/dovecot/saitor-users
LE=/etc/letsencrypt/live/mail
PUBIP=${SAITOR_PUBLIC_IP:-}
for u in https://icanhazip.com https://ifconfig.me/ip https://api.ipify.org; do printf '%s' "$PUBIP" | grep -qE '^[0-9]{1,3}(\.[0-9]{1,3}){3}$' && break; PUBIP=$(curl -fs4 -m 6 "$u" 2>/dev/null | tr -d '[:space:]' || true); done
PUBIP=${PUBIP:-46.245.98.78}

ok(){ echo "✓ $*"; }; bad(){ echo "! $*"; }
# ask the domain's own name server, not the local resolver (which also reads /etc/hosts)
adig(){ local ns; ns=$(dig +short NS "$DOMAIN" 2>/dev/null | head -1); dig +short "$@" ${ns:+@$ns} 2>/dev/null | grep -vE '^localhost\.?$'; }

maps(){ # which addresses exist, and who may send as whom
  [ -e "$USERS" ] || touch "$USERS"; [ -e /etc/postfix/saitor-aliases ] || touch /etc/postfix/saitor-aliases
  postmap /etc/postfix/saitor-aliases
  awk -F: 'NF>1{print $1" OK"}' "$USERS" > /etc/postfix/saitor-mailboxes
  awk -F: 'NF>1{print $1" "$1}' "$USERS" > /etc/postfix/saitor-senders
  awk -v d="@$DOMAIN" 'NF>1{print $1" info"d}' /etc/postfix/saitor-aliases >> /etc/postfix/saitor-senders
  postmap /etc/postfix/saitor-mailboxes; postmap /etc/postfix/saitor-senders
}

setpass(){ # setpass user
  local u=$1 p1 p2 h
  [[ "$u" =~ ^[a-z0-9][a-z0-9._-]{0,40}$ ]] || { bad "اسم صندوق فقط حروف کوچک انگلیسی و عدد"; return 1; }
  read -r -s -p "رمز تازه برای $u@$DOMAIN (دیده نمی‌شود، دست‌کم ۱۰ حرف): " p1 < /dev/tty; echo
  read -r -s -p "دوباره همان رمز: " p2 < /dev/tty; echo
  [ "$p1" = "$p2" ] || { bad "دو رمز یکی نبودند. دوباره امتحان کنید."; return 1; }
  [ ${#p1} -ge 10 ] || { bad "رمز کوتاه است."; return 1; }
  h=$(doveadm pw -s SHA512-CRYPT -p "$p1") || return 1
  touch "$USERS"; grep -v "^$u@$DOMAIN:" "$USERS" > "$USERS.tmp" || true
  echo "$u@$DOMAIN:$h:5000:5000::$VMAIL/$DOMAIN/$u::" >> "$USERS.tmp"
  mv "$USERS.tmp" "$USERS"; chown root:dovecot "$USERS"; chmod 640 "$USERS"
  mkdir -p "$VMAIL/$DOMAIN/$u"; chown -R vmail:vmail "$VMAIL"
  if grep -q "^$u@$DOMAIN " /etc/postfix/saitor-aliases 2>/dev/null; then
    sed -i "/^$u@$DOMAIN /d" /etc/postfix/saitor-aliases; postmap /etc/postfix/saitor-aliases
  fi
  doveadm auth cache flush >/dev/null 2>&1 || true
  ok "رمز $u@$DOMAIN ذخیره شد."
}

dns(){
  local dk
  local inip; inip=$(adig A "$HOST" | grep -E '^[0-9.]+$' | head -1); inip=${SAITOR_MAIL_IP:-${inip:-$PUBIP}}
  local spf="ip4:$inip"; [ "$PUBIP" != "$inip" ] && spf="$spf ip4:$PUBIP"
  dk=$(grep -o '"[^"]*"' "/etc/opendkim/keys/$DOMAIN/$SEL.txt" 2>/dev/null | tr -d '"\n')
  cat <<T

──── رکوردهای DNS در ابرآروان (دامنه‌ی $DOMAIN) ────
1) نوع A     نام: mail          مقدار: $inip     ← ابر نارنجی (پروکسی CDN) حتماً خاموش
2) نوع MX    نام: @             مقدار: $HOST      اولویت: 10
3) نوع TXT   نام: @             مقدار: v=spf1 $spf mx ~all
4) نوع TXT   نام: $SEL._domainkey
   مقدار: $dk
5) نوع TXT   نام: _dmarc        مقدار: v=DMARC1; p=none; rua=mailto:info@$DOMAIN
(ایمیل‌ها از $PUBIP بیرون می‌روند؛ PTR همین آی‌پی = $HOST)
────────────────────────────────────────────
T
}

status(){
  for s in postfix dovecot opendkim; do systemctl is-active --quiet $s && ok "$s روشن" || bad "$s خاموش"; done
  ss -ltn | grep -qE ':25 ' && ok "درگاه 25 گوش می‌دهد" || bad "درگاه 25 گوش نمی‌دهد"
  [ -f "$LE/fullchain.pem" ] && ok "گواهی SSL برای $HOST هست" || bad "گواهی SSL برای $HOST هنوز گرفته نشده"
  local a mx ptr
  a=$(adig A "$HOST" | xargs)
  if [ -n "$a" ] && ! echo "$a" | grep -qE '^185\.143\.|^185\.215\.'; then ok "رکورد A $HOST = $a"; else bad "رکورد A $HOST = '${a:-ندارد}' (پروکسی ابرآروان باید خاموش باشد)"; fi
  adig TXT "$DOMAIN" | grep -q "ip4:$PUBIP" && ok "SPF آی‌پی ارسال ($PUBIP) را دارد" || bad "SPF آی‌پی ارسال ($PUBIP) را ندارد"
  mx=$(adig MX "$DOMAIN" | xargs); [ -n "$mx" ] && ok "MX: $mx" || bad "رکورد MX ندارد"
  ptr=$(dig +short -x "$PUBIP" 2>/dev/null | xargs); [ "$ptr" = "$HOST." ] && ok "PTR درست است" || bad "PTR آی‌پی $PUBIP = '${ptr:-ندارد}' (بدون آن جیمیل ممکن است اسپم کند)"
  echo "صف ارسال: $(postqueue -p 2>/dev/null | tail -1)"
  echo "آخرین ارسال‌ها:"; journalctl --since "-24h" --no-pager 2>/dev/null | grep -oE "postfix/(smtp|lmtp)\[[0-9]+\]: [A-F0-9]+: to=<[^>]+>.*status=[a-z]+( \([^)]*)?" | sed -E 's/postfix\/[a-z]+\[[0-9]+\]: [A-F0-9]+: //; s/, (orig_to|relay|delay|delays|dsn)=[^,]*//g' | tail -6
  journalctl -u postfix@- -u dovecot --since "-1h" --no-pager 2>/dev/null | grep -iE "reject|error|warning|bounced|deferred" | grep -viE "pass" | tail -8
}

install(){
  echo "نصب ایمیل برای $DOMAIN (سرور $HOST)…"
  export DEBIAN_FRONTEND=noninteractive
  debconf-set-selections <<< "postfix postfix/mailname string $HOST"
  debconf-set-selections <<< "postfix postfix/main_mailer_type string 'Internet Site'"
  apt-get update -qq >/dev/null 2>&1
  apt-get install -y -qq postfix dovecot-core dovecot-imapd dovecot-lmtpd opendkim opendkim-tools fail2ban dnsutils ssl-cert certbot >/dev/null 2>&1 \
    || { bad "نصب بسته‌ها انجام نشد. اینترنت سرور را بررسی کنید و دوباره بزنید."; exit 1; }
  ok "بسته‌ها نصب شد"

  getent group vmail >/dev/null || groupadd -g 5000 vmail
  id vmail >/dev/null 2>&1 || useradd -u 5000 -g vmail -d "$VMAIL" -s /usr/sbin/nologin vmail
  mkdir -p "$VMAIL/$DOMAIN"; chown -R vmail:vmail "$VMAIL"; chmod 770 "$VMAIL"
  echo "$HOST" > /etc/mailname
  sed -i "/^127\.0\.0\.1[[:space:]]\+$HOST\$/d" /etc/hosts   # older versions added this; not needed

  # --- SSL: same webroot the Saitor nginx already serves on port 80 ---
  CERT=/etc/ssl/certs/ssl-cert-snakeoil.pem; KEY=/etc/ssl/private/ssl-cert-snakeoil.key
  if [ ! -f "$LE/fullchain.pem" ]; then
    mkdir -p /var/www/acme
    local em; em=$(val CERT_EMAIL)
    if certbot certonly --webroot -w /var/www/acme -n --agree-tos --cert-name mail -d "$HOST" \
         $( [ -n "$em" ] && echo "-m $em" || echo --register-unsafely-without-email ) >/tmp/saitor-mail-cert.log 2>&1; then
      ok "گواهی SSL برای $HOST گرفته شد"
    else
      bad "گواهی SSL هنوز گرفته نشد (رکورد A mail باید $PUBIP باشد و پروکسی خاموش). بعد از ساختن رکورد دوباره sudo saitor-mail بزنید."
    fi
  fi
  if [ -f "$LE/fullchain.pem" ]; then CERT=$LE/fullchain.pem; KEY=$LE/privkey.pem; fi
  mkdir -p /etc/letsencrypt/renewal-hooks/deploy
  printf '#!/bin/sh\nsystemctl reload postfix dovecot 2>/dev/null || true\n' > /etc/letsencrypt/renewal-hooks/deploy/saitor-mail
  chmod 755 /etc/letsencrypt/renewal-hooks/deploy/saitor-mail

  # --- OpenDKIM ---
  mkdir -p "/etc/opendkim/keys/$DOMAIN"
  [ -f "/etc/opendkim/keys/$DOMAIN/$SEL.private" ] || opendkim-genkey -b 2048 -d "$DOMAIN" -s "$SEL" -D "/etc/opendkim/keys/$DOMAIN"
  chown -R opendkim:opendkim /etc/opendkim; chmod 700 "/etc/opendkim/keys/$DOMAIN"
  echo "$SEL._domainkey.$DOMAIN $DOMAIN:$SEL:/etc/opendkim/keys/$DOMAIN/$SEL.private" > /etc/opendkim/key.table
  echo "*@$DOMAIN $SEL._domainkey.$DOMAIN" > /etc/opendkim/signing.table
  printf '127.0.0.1\nlocalhost\n%s\n' "$DOMAIN" > /etc/opendkim/trusted.hosts
  cat > /etc/opendkim.conf <<C
Syslog yes
UMask 007
Mode sv
Canonicalization relaxed/simple
OversignHeaders From
KeyTable refile:/etc/opendkim/key.table
SigningTable refile:/etc/opendkim/signing.table
ExternalIgnoreList /etc/opendkim/trusted.hosts
InternalHosts /etc/opendkim/trusted.hosts
Socket inet:8891@127.0.0.1
PidFile /run/opendkim/opendkim.pid
UserID opendkim
C
  systemctl enable -q opendkim; systemctl restart opendkim

  # --- Postfix ---
  touch /etc/postfix/saitor-aliases
  grep -q "^support@$DOMAIN:" "$USERS" 2>/dev/null || grep -q "^support@$DOMAIN " /etc/postfix/saitor-aliases || echo "support@$DOMAIN info@$DOMAIN" >> /etc/postfix/saitor-aliases
  for a in postmaster abuse admin no-reply noreply webmaster hostmaster; do
    grep -q "^$a@$DOMAIN " /etc/postfix/saitor-aliases || echo "$a@$DOMAIN info@$DOMAIN" >> /etc/postfix/saitor-aliases
  done
  postmap /etc/postfix/saitor-aliases
  postconf -e \
    "myhostname = $HOST" "mydomain = $DOMAIN" "myorigin = \$mydomain" "mydestination = localhost" \
    "inet_interfaces = all" "inet_protocols = ipv4" "mynetworks = 127.0.0.0/8" \
    "smtpd_banner = \$myhostname ESMTP" "biff = no" "message_size_limit = 26214400" "mailbox_size_limit = 0" \
    "virtual_mailbox_domains = $DOMAIN" "virtual_mailbox_maps = hash:/etc/postfix/saitor-mailboxes" "virtual_alias_maps = hash:/etc/postfix/saitor-aliases" \
    "virtual_transport = lmtp:unix:private/dovecot-lmtp" \
    "smtpd_tls_cert_file = $CERT" "smtpd_tls_key_file = $KEY" "smtpd_tls_security_level = may" \
    "smtpd_tls_mandatory_protocols = >=TLSv1.2" "smtpd_tls_protocols = >=TLSv1.2" \
    "smtp_tls_security_level = may" "smtp_tls_loglevel = 1" "smtpd_tls_loglevel = 0" \
    "smtpd_sasl_type = dovecot" "smtpd_sasl_path = private/auth" "smtpd_sasl_auth_enable = no" \
    "smtpd_helo_required = yes" \
    "smtpd_helo_restrictions = permit_mynetworks, permit_sasl_authenticated, reject_invalid_helo_hostname, reject_non_fqdn_helo_hostname" \
    "smtpd_sender_restrictions = permit_mynetworks, permit_sasl_authenticated, reject_non_fqdn_sender, reject_unknown_sender_domain" \
    "smtpd_recipient_restrictions = permit_mynetworks, permit_sasl_authenticated, reject_unauth_destination, reject_non_fqdn_recipient, reject_unknown_recipient_domain" \
    "smtpd_relay_restrictions = permit_mynetworks, permit_sasl_authenticated, reject_unauth_destination" \
    "disable_vrfy_command = yes" "smtpd_delay_reject = yes" \
    "milter_default_action = accept" "milter_protocol = 6" "smtpd_milters = inet:127.0.0.1:8891" "non_smtpd_milters = inet:127.0.0.1:8891" \
    "smtpd_sender_login_maps = hash:/etc/postfix/saitor-senders"
  # Logged-in users may send only as their own address (info may also send as the aliases).
  maps
  # submission 587 (STARTTLS) + 465 (SSL) for phones; 2525 on loopback for the Saitor server's own mail
  local MC=/etc/postfix/master.cf
  sed -i '/^# saitor-mail begin/,/^# saitor-mail end/d' "$MC"
  cat >> "$MC" <<M
# saitor-mail begin
submission inet n       -       y       -       -       smtpd
  -o syslog_name=postfix/submission
  -o smtpd_tls_security_level=encrypt
  -o smtpd_sasl_auth_enable=yes
  -o smtpd_tls_auth_only=yes
  -o smtpd_client_restrictions=permit_sasl_authenticated,reject
  -o smtpd_sender_restrictions=reject_sender_login_mismatch,permit_sasl_authenticated,reject
  -o smtpd_relay_restrictions=permit_sasl_authenticated,reject
submissions inet n      -       y       -       -       smtpd
  -o syslog_name=postfix/submissions
  -o smtpd_tls_wrappermode=yes
  -o smtpd_sasl_auth_enable=yes
  -o smtpd_client_restrictions=permit_sasl_authenticated,reject
  -o smtpd_sender_restrictions=reject_sender_login_mismatch,permit_sasl_authenticated,reject
  -o smtpd_relay_restrictions=permit_sasl_authenticated,reject
127.0.0.1:2525 inet n   -       y       -       -       smtpd
  -o syslog_name=postfix/saitor-app
  -o smtpd_tls_security_level=none
  -o smtpd_client_restrictions=permit_mynetworks,reject
  -o smtpd_relay_restrictions=permit_mynetworks,reject
# saitor-mail end
M

  # --- Dovecot ---
  touch "$USERS"; chown root:dovecot "$USERS"; chmod 640 "$USERS"
  cat > /etc/dovecot/conf.d/99-saitor.conf <<D
# made by saitor-mail
protocols = imap lmtp
listen = *
ssl = required
ssl_cert = <$CERT
ssl_key = <$KEY
ssl_min_protocol = TLSv1.2
disable_plaintext_auth = yes
auth_mechanisms = plain login
mail_location = maildir:~/Maildir
mail_privileged_group = vmail
first_valid_uid = 5000
passdb {
  driver = passwd-file
  args = scheme=SHA512-CRYPT username_format=%u $USERS
}
userdb {
  driver = passwd-file
  args = username_format=%u $USERS
  default_fields = uid=vmail gid=vmail home=$VMAIL/%d/%n
}
service imap-login {
  inet_listener imap {
    port = 0
  }
  inet_listener imaps {
    port = 993
    ssl = yes
  }
}
service lmtp {
  unix_listener /var/spool/postfix/private/dovecot-lmtp {
    mode = 0600
    user = postfix
    group = postfix
  }
}
service auth {
  unix_listener /var/spool/postfix/private/auth {
    mode = 0660
    user = postfix
    group = postfix
  }
}
namespace inbox {
  inbox = yes
  mailbox Drafts {
    special_use = \\Drafts
    auto = subscribe
  }
  mailbox Sent {
    special_use = \\Sent
    auto = subscribe
  }
  mailbox Junk {
    special_use = \\Junk
    auto = subscribe
  }
  mailbox Trash {
    special_use = \\Trash
    auto = subscribe
  }
}
D
  # the stock auth-system include would also accept Linux logins; turn it off
  sed -i 's/^!include auth-system.conf.ext/#!include auth-system.conf.ext/' /etc/dovecot/conf.d/10-auth.conf

  # --- fail2ban against password guessing ---
  cat > /etc/fail2ban/jail.d/saitor-mail.conf <<J
[postfix-sasl]
enabled = true
backend = systemd
[dovecot]
enabled = true
backend = systemd
J

  # --- first mailbox: info ---
  if ! grep -q "^info@$DOMAIN:" "$USERS"; then
    echo "صندوق info@$DOMAIN ساخته می‌شود. یک رمز برایش بگذارید (برای ورود از گوشی):"
    until setpass info; do :; done
    maps
  fi

  doveconf -n >/tmp/saitor-dovecot.log 2>&1 || { bad "تنظیم dovecot خطا دارد:"; tail -5 /tmp/saitor-dovecot.log; exit 1; }
  postfix check >/tmp/saitor-postfix.log 2>&1 || { bad "تنظیم postfix خطا دارد:"; tail -5 /tmp/saitor-postfix.log; exit 1; }
  if command -v ufw >/dev/null && ufw status 2>/dev/null | grep -q "Status: active"; then
    for p in 25 465 587 993; do ufw allow "$p/tcp" >/dev/null; done
    ok "درگاه‌های 25، 465، 587 و 993 در فایروال خود سرور (ufw) باز شد"
  fi
  systemctl enable -q postfix dovecot fail2ban
  systemctl restart dovecot postfix fail2ban
  ok "سرور ایمیل روشن شد"

  # --- Saitor server: send through the local postfix (no password needed) ---
  if [ -f "$ENVF" ]; then
    for kv in "MAIL_PROVIDER=smtp" "SMTP_HOST=127.0.0.1" "SMTP_PORT=2525" "SMTP_USER=" "SMTP_PASS=" \
              "MAIL_FROM=سایتور <no-reply@$DOMAIN>" "MAIL_REPLY_TO=support@$DOMAIN"; do
      k=${kv%%=*}; grep -v "^$k=" "$ENVF" > "$ENVF.tmp" || true
      [ -n "${kv#*=}" ] && printf '%s\n' "$kv" >> "$ENVF.tmp"
      mv "$ENVF.tmp" "$ENVF"
    done
    chown saitor:saitor "$ENVF"; chmod 600 "$ENVF"
    systemctl restart saitor 2>/dev/null && ok "ایمیل‌های خودکار سایتور از no-reply@$DOMAIN فرستاده می‌شوند (پاسخ‌ها به support@)"
  fi
  dns
  cat <<G
ورود از گوشی (Gmail یا هر برنامه‌ی ایمیل ← حساب دیگر ← IMAP):
  ایمیل و نام کاربری: info@$DOMAIN    رمز: همان که گذاشتید
  دریافت: $HOST  درگاه 993  SSL
  ارسال:  $HOST  درگاه 465  SSL   (یا 587 با STARTTLS)
G
}

ensure_support(){ # non-interactive, safe on every update
  [ -d /etc/dovecot ] && [ -f "$USERS" ] && command -v postmap >/dev/null && [ -f /etc/postfix/main.cf ] || exit 0
  local changed=0 cur
  if ! grep -q "^support@$DOMAIN:" "$USERS" && ! grep -q "^support@$DOMAIN " /etc/postfix/saitor-aliases 2>/dev/null; then
    echo "support@$DOMAIN info@$DOMAIN" >> /etc/postfix/saitor-aliases
    maps; systemctl reload postfix 2>/dev/null || true
    ok "support@$DOMAIN ساخته شد (به info@ می‌رسد)"
  fi
  if [ -f "$ENVF" ]; then
    cur=$(val MAIL_REPLY_TO)
    if [ "$cur" != "support@$DOMAIN" ]; then
      grep -v "^MAIL_REPLY_TO=" "$ENVF" > "$ENVF.tmp" || true
      echo "MAIL_REPLY_TO=support@$DOMAIN" >> "$ENVF.tmp"
      mv "$ENVF.tmp" "$ENVF"; chown saitor:saitor "$ENVF" 2>/dev/null; chmod 600 "$ENVF"
      changed=1
    fi
  fi
  [ $changed = 1 ] && systemctl restart saitor 2>/dev/null && ok "پاسخ ایمیل‌های خودکار به support@$DOMAIN می‌رسد"
  exit 0
}

case "${1:-install}" in
  install) install ;;
  passwd|add) [ -n "${2:-}" ] || { echo "مثال: sudo saitor-mail $1 info"; exit 1; }
     [ "$1" = add ] && grep -q "^$2@$DOMAIN:" "$USERS" 2>/dev/null && { bad "این صندوق هست؛ برای رمز: sudo saitor-mail passwd $2"; exit 1; }
     setpass "$2" || exit 1
     maps; systemctl reload postfix ;;
  dns) dns ;;
  ensure-support) ensure_support ;;
  status) status ;;
  test) [ -n "${2:-}" ] || { echo "مثال: sudo saitor-mail test you@gmail.com"; exit 1; }
     printf 'Subject: Saitor mail test\nFrom: info@%s\nTo: %s\n\nاین یک ایمیل آزمایشی از سرور سایتور است.\n' "$DOMAIN" "$2" | /usr/sbin/sendmail -f "info@$DOMAIN" "$2" \
       && ok "فرستاده شد. چند ثانیه بعد: sudo saitor-mail status" ;;
  *) sed -n 2,8p "$0" ;;
esac
SAITOR_MAIL_END
chmod 755 /usr/local/bin/saitor-mail
if [ -d /etc/dovecot ] && command -v postfix >/dev/null 2>&1; then /usr/local/bin/saitor-mail ensure-support >/dev/null 2>&1 || true; fi
cat > /usr/local/bin/saitor-sms-template <<'EOF'
#!/bin/sh
# Saves the name of one approved SMS template in the panel (Kavenegar), one kind at a time.
#   sudo saitor-sms-template                    shows what is set
#   sudo saitor-sms-template cart saitor-cart   sets one kind (the others stay)
#   sudo saitor-sms-template cart -             removes one kind
# Kinds: cart  cart_off  tracking  winback  down
[ "$(id -u)" = 0 ] || { echo "با sudo اجرا کنید"; exit 1; }
F=/opt/saitor/.env; NODE=/opt/saitor/node/bin/node
[ -f "$F" ] && [ -x "$NODE" ] || { echo "سایتور نصب نیست."; exit 1; }
K="${1:-}"; V="${2:-}"
if [ -n "$K" ]; then
  case "$K" in cart|cart_off|tracking|winback|down) ;; *) echo "نوع پیامک یکی از این‌هاست: cart cart_off tracking winback down"; exit 1;; esac
  [ -n "$V" ] || { echo "مثال: sudo saitor-sms-template $K saitor-$K"; exit 1; }
  [ "$V" = "-" ] || printf '%s' "$V" | grep -Eq '^[A-Za-z0-9_.-]{1,60}$' || { echo "نام الگو فقط حرف انگلیسی، عدد، - و _ باشد."; exit 1; }
fi
SY_F="$F" SY_K="$K" SY_V="$V" "$NODE" -e '
const fs = require("fs"); const f = process.env.SY_F, k = process.env.SY_K, v = process.env.SY_V;
const lines = fs.readFileSync(f, "utf8").split("\n");
const i = lines.findIndex((l) => l.startsWith("SMS_TEMPLATES="));
let cur = {};
if (i >= 0) { try { cur = JSON.parse(lines[i].slice(14).replace(/^\x27|\x27$/g, "")) || {}; } catch { cur = {}; } }
if (k) {
  if (v === "-") delete cur[k]; else cur[k] = v;
  const line = "SMS_TEMPLATES=\x27" + JSON.stringify(cur) + "\x27";
  if (i >= 0) lines[i] = line; else lines.splice(lines.length && lines[lines.length - 1] === "" ? lines.length - 1 : lines.length, 0, line);
  fs.writeFileSync(f + ".tmp", lines.join("\n")); fs.renameSync(f + ".tmp", f);
}
const names = { cart: "سبد خرید رها شده", cart_off: "سبد خرید با کد تخفیف", tracking: "کد رهگیری", winback: "مشتری قدیمی", down: "از کار افتادن سایت" };
for (const n of Object.keys(names)) console.log((cur[n] ? "✔ " : "✘ ") + n.padEnd(9) + " " + (cur[n] || "-") + "   (" + names[n] + ")");
' || exit 1
if [ -n "$K" ]; then chown saitor:saitor "$F"; chmod 600 "$F"; systemctl restart saitor && echo "ذخیره شد و سرور دوباره روشن شد."; fi
EOF
chmod 755 /usr/local/bin/saitor-sms-template
cat > /usr/local/bin/saitor-admin-url <<'EOF'
#!/bin/sh
# Shows the private address of the owner web panel.  --new makes a new one (the old stops working).
[ "$(id -u)" = 0 ] || { echo "با sudo اجرا کنید"; exit 1; }
F=/opt/saitor/.env
if [ "${1:-}" = "--new" ]; then
  grep -v '^ADMIN_PATH=' "$F" > "$F.tmp"; printf 'ADMIN_PATH=%s\n' "$(openssl rand -hex 20)" >> "$F.tmp"
  mv "$F.tmp" "$F"; chown saitor:saitor "$F"; chmod 600 "$F"; systemctl restart saitor
  echo "آدرس تازه ساخته شد؛ آدرس قبلی دیگر کار نمی‌کند."
fi
K=$(grep '^ADMIN_PATH=' "$F" | cut -d= -f2-)
D=$(grep '^SITE_DOMAIN=' "$F" | cut -d= -f2-); [ -n "$D" ] || D=$(grep '^PUBLIC_URL=' "$F" | cut -d= -f2- | sed 's#^https\?://##; s#/.*##')
[ -n "$K" ] || { echo "آدرس پنل ساخته نشده؛ یک بار sudo saitor-update بزنید."; exit 1; }
echo "آدرس خصوصی پنل مدیریت (به کسی ندهید):"
echo "  https://$D/v1/p/$K/"
EOF
chmod 755 /usr/local/bin/saitor-admin-url
cat > /usr/local/bin/saitor-model <<'EOF'
#!/bin/sh
# On-device AI model files hosted on this server (inside Iran), so customers can download them
# during an international outage, with resume. Each file costs disk and download traffic.
#   sudo saitor-model list            files here and their size
#   sudo saitor-model get <id> [url]  fetch one (resumes; checks SHA-256), e.g. gemma-4-e2b
#   sudo saitor-model remove <id>
[ "$(id -u)" = 0 ] || { echo "با sudo اجرا کنید"; exit 1; }
D=/opt/saitor/data/models; mkdir -p "$D"; chown saitor:saitor "$D"
NODE=/opt/saitor/node/bin/node
info() { cd /opt/saitor/server && "$NODE" -e 'import("./src/ai-models.js").then(m=>{const l=m.modelList();const x=l.find(y=>y.id===process.argv[1])||m.KNOWN[process.argv[1]];if(!x){console.log("");return}console.log([x.url||x.file,x.sha256,x.size].join(" "))})' "$1"; }
case "${1:-list}" in
  list) ls -la "$D"; df -h "$D" | tail -1 ;;
  get)
    [ -n "$2" ] || { echo "نام مدل را بدهید، مثلاً: sudo saitor-model get gemma-4-e2b"; exit 1; }
    set -- "$2" "${3:-}"; I=$(info "$1"); U=${2:-$(echo "$I" | cut -d' ' -f1)}; H=$(echo "$I" | cut -d' ' -f2)
    [ -n "$U" ] || { echo "این مدل شناخته نشد."; exit 1; }
    echo "دانلود $1 ..."; curl -fL --retry 20 --retry-delay 5 -C - -o "$D/$1.litertlm.part" "$U" || { echo "دانلود کامل نشد؛ دوباره بزنید تا ادامه دهد."; exit 1; }
    if [ -n "$H" ] && [ "$(sha256sum "$D/$1.litertlm.part" | cut -d' ' -f1)" != "$H" ]; then echo "فایل سالم نیست (SHA-256)."; rm -f "$D/$1.litertlm.part"; exit 1; fi
    mv "$D/$1.litertlm.part" "$D/$1.litertlm"; chown saitor:saitor "$D/$1.litertlm"; echo "آماده شد. از این به بعد مشتری‌ها $1 را از همین سرور دانلود می‌کنند." ;;
  remove) rm -f "$D/$2.litertlm" "$D/$2.litertlm.part"; echo "پاک شد." ;;
  *) echo "list | get <id> | remove <id>" ;;
esac
EOF
chmod 755 /usr/local/bin/saitor-model
cat > /usr/local/bin/saitor-owner-reset <<'EOF'
#!/bin/sh
# Clears the owner panel's second password (authenticator), e.g. after changing phones.
# Next time the owner opens the panel in the app, it asks to set it up again.
su postgres -c "psql -q -d saitor -c \"DELETE FROM owner_totp\"" && echo "رمز دوم پنل مالک پاک شد. در برنامه دوباره تنظیمش کنید."
EOF
chmod 755 /usr/local/bin/saitor-owner-reset
cat > /usr/local/bin/saitor-status <<'EOF'
#!/bin/sh
systemctl is-active saitor >/dev/null && echo "سرویس: روشن" || echo "سرویس: خاموش"
curl -fs http://127.0.0.1:8080/health >/dev/null && echo "پاسخ سرور: سالم" || echo "پاسخ سرور: ندارد"
journalctl -u saitor -n 15 --no-pager | grep -v -i -E "key|token|pass" || true
EOF
chmod 755 /usr/local/bin/saitor-update /usr/local/bin/saitor-set /usr/local/bin/saitor-status
# nightly database backup, 14 days kept
mkdir -p /var/backups/saitor && chmod 700 /var/backups/saitor
cat > /etc/cron.d/saitor-backup <<'EOF'
30 3 * * * postgres pg_dump -Fc saitor > /var/backups/saitor/saitor-$(date +\%F).dump && find /var/backups/saitor -name '*.dump' -mtime +14 -delete
EOF
ok "آماده"

ADDR=$(grep '^PUBLIC_URL=' "$ENVF" | cut -d= -f2-)
[ -f /etc/letsencrypt/live/api/fullchain.pem ] || ADDR=$(printf '%s' "$ADDR" | sed 's#^https://#http://#')
echo
echo "=============================================="
echo " سرور سایتور نسخه‌ی $VERSION روشن است."
echo " آدرس:  $ADDR"
echo " آزمایش: $ADDR/check  (صفحه‌ی گزارش سلامت سایت)"
echo
echo " دستورهای بعدی:"
echo "   sudo saitor-status          وضعیت سرور"
echo "   sudo saitor-update          به‌روزرسانی به نسخه‌ی تازه"
echo "   sudo saitor-web             دوباره گرفتن SSL (وقتی دامنه‌ها درست شد)"
echo "   sudo saitor-domains         عوض کردن دامنه‌ها"
echo "   sudo saitor-set NAME        گذاشتن یک رمز یا تنظیم (مثلاً SMS_API_KEY، ZARINPAL_MERCHANT، BALE_BOT_TOKEN)"
echo "   sudo saitor-mail            ایمیل info@ روی همین سرور (یک بار، دستی)"
echo "   sudo saitor-owner-reset     پاک کردن رمز دوم پنل مالک (وقتی گوشی عوض شد)"
echo "   sudo saitor-sms-template    ثبت نام الگوهای پیامک تأییدشده، یکی‌یکی"
echo "   sudo saitor-admin-url       آدرس خصوصی پنل مدیریت (‎--new برای عوض کردن)"
echo
/usr/local/bin/saitor-admin-url 2>/dev/null || true
echo " پشتیبان پایگاه داده هر شب در /var/backups/saitor"
if [ "$NAT" = 1 ]; then
  echo
  echo " این سرور پشت NAT است (آدرس داخلی $IP، آدرس عمومی $PUBIP)."
  echo " پورت‌های 80 و 443 باید در پنل سرور یا مودم به $IP فوروارد شده باشند."
fi
echo "=============================================="
