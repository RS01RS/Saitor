#!/usr/bin/env bash
# نصب خودکار سرور «سایتور» روی Ubuntu 22.04 / 24.04 (فقط با یک دستور)
#   curl -fsSL https://cdn.jsdelivr.net/gh/OWNER/REPO@main/setup.sh | sudo bash
# هیچ رمز یا کلیدی داخل این فایل نیست. کلیدها همین‌جا روی سرور ساخته می‌شوند و
# رمزهایی مثل کلید پیامک موقع اجرا پرسیده می‌شوند و فقط روی خود سرور می‌مانند.
# بدون Docker و بدون npm کار می‌کند (هر دو از ایران مشکل دارند): Node و همه‌ی
# کتابخانه‌ها داخل بسته‌ی آماده هستند و بقیه از مخزن‌های apt خود اوبونتو می‌آید.
set -euo pipefail
export DEBIAN_FRONTEND=noninteractive

REPO="${SAITOR_REPO:-RS01RS/saitor}"
REF="${SAITOR_REF:-main}"
MIRRORS=("https://cdn.jsdelivr.net/gh/$REPO@$REF" "https://fastly.jsdelivr.net/gh/$REPO@$REF" "https://raw.githubusercontent.com/$REPO/$REF")
[ -n "${SAITOR_BASE:-}" ] && MIRRORS=("$SAITOR_BASE") # testing / own mirror
APP=/opt/saitor
ENVF=$APP/.env
TTY=/dev/tty

say(){ printf '\n\033[1;36m▶ %s\033[0m\n' "$*"; }
ok(){ printf '\033[1;32m✓ %s\033[0m\n' "$*"; }
warn(){ printf '\033[1;33m! %s\033[0m\n' "$*"; }
die(){ printf '\033[1;31m✗ %s\033[0m\n' "$*"; exit 1; }
ask(){ local v; read -r -p "$1: " v < "$TTY" 2>/dev/null || true; printf '%s' "${v:-${2:-}}"; }
asks(){ local v; read -r -s -p "$1: " v < "$TTY" 2>/dev/null || true; echo > "$TTY" 2>/dev/null || true; printf '%s' "$v"; }

[ "$(id -u)" = 0 ] || die "با sudo اجرا کنید (یا با کاربر root)."
grep -qi ubuntu /etc/os-release || warn "این اسکریپت برای Ubuntu نوشته شده؛ ادامه می‌دهیم."
[ "$(uname -m)" = x86_64 ] || die "فقط سرورهای 64 بیتی معمولی (x86_64) پشتیبانی می‌شوند."
IP=$(ip -4 route get 1.1.1.1 2>/dev/null | awk '{for(i=1;i<=NF;i++)if($i=="src")print $(i+1)}' | head -1); [ -n "$IP" ] || IP=$(hostname -I | awk '{print $1}')

echo "=============================================="
echo "   نصب سرور سایتور   ·   IP این سرور: $IP"
echo "=============================================="

UPDATE=0
[ -f "$ENVF" ] && UPDATE=1
# the package is locked; the password is kept only on this server after the first install
PASSF=$APP/.pkgpass
PKGPASS="${SAITOR_PASS:-}"
[ -z "$PKGPASS" ] && [ -f "$PASSF" ] && PKGPASS=$(cat "$PASSF")
[ -z "$PKGPASS" ] && PKGPASS=$(asks "رمز بسته‌ی نصب سایتور (موقع تایپ دیده نمی‌شود)")
PKGPASS=$(printf '%s' "$PKGPASS" | tr -d '\r' | sed 's/^[[:space:]]*//; s/[[:space:]]*$//')
[ -n "$PKGPASS" ] || die "بدون رمز بسته نصب نمی‌شود."
if [ "$UPDATE" = 1 ]; then
  warn "سایتور قبلاً نصب شده. فقط برنامه به‌روز می‌شود؛ تنظیمات و اطلاعات دست نمی‌خورد."
else
  echo
  echo "چند سؤال کوتاه (هر جا نمی‌دانید، فقط Enter بزنید):"
  DOMAIN=$(ask "آدرس سرور (مثلاً api.saitor.ir؛ اگر هنوز دامنه ندارید Enter)" "")
  DOMAIN=$(printf '%s' "$DOMAIN" | sed -E 's#^https?://##; s#/.*$##' | tr 'A-Z' 'a-z')
  EMAIL=""
  [ -n "$DOMAIN" ] && EMAIL=$(ask "ایمیل برای گواهی SSL (اختیاری)" "")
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
apt-get update -qq || warn "به‌روزرسانی فهرست بسته‌ها کامل نشد؛ ادامه می‌دهیم."
apt-get install -y -qq postgresql nginx curl ca-certificates openssl xz-utils ufw cron >/dev/null
if [ -n "${DOMAIN:-}" ] || [ "$UPDATE" = 1 ]; then apt-get install -y -qq certbot python3-certbot-nginx >/dev/null 2>&1 || warn "certbot نصب نشد؛ بعداً دوباره اجرا کنید."; fi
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
mkdir -p "$APP"; ( umask 077; printf '%s' "$PKGPASS" > "$PASSF" ); chmod 600 "$PASSF"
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
  if [ -n "$DOMAIN" ]; then PUB="https://$DOMAIN"; else PUB="http://$IP"; fi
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
TRIAL_DAYS=14
UPTIME_EVERY_MIN=5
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
say "۶/۷ تنظیم nginx و گواهی SSL"
NAME="${DOMAIN:-_}"
cat > /etc/nginx/sites-available/saitor <<EOF
server {
  listen 80 default_server;
  server_name $NAME;
  client_max_body_size 4m;
  location / {
    proxy_pass http://127.0.0.1:8080;
    proxy_set_header Host \$host;
    proxy_set_header X-Forwarded-For \$proxy_add_x_forwarded_for;
    proxy_set_header X-Forwarded-Proto \$scheme;
    proxy_read_timeout 330s;
  }
}
EOF
ln -sf /etc/nginx/sites-available/saitor /etc/nginx/sites-enabled/saitor
rm -f /etc/nginx/sites-enabled/default
nginx -t >/dev/null 2>&1 && systemctl reload nginx || { systemctl restart nginx || die "nginx روشن نشد."; }
if [ -n "${DOMAIN:-}" ] && [ ! -d "/etc/letsencrypt/live/$DOMAIN" ]; then
  if getent hosts "$DOMAIN" | grep -q "$IP"; then
    if [ -n "${EMAIL:-}" ]; then CB=(-m "$EMAIL"); else CB=(--register-unsafely-without-email); fi
    certbot --nginx -n --agree-tos --redirect -d "$DOMAIN" "${CB[@]}" >/dev/null 2>&1 \
      && ok "گواهی SSL گرفته شد" || warn "گرفتن گواهی SSL انجام نشد. بعداً همین دستور را دوباره اجرا کنید."
  else
    warn "دامنه‌ی $DOMAIN هنوز به IP $IP اشاره نمی‌کند. رکورد A دامنه را روی این IP بگذارید و چند دقیقه بعد همین دستور را دوباره اجرا کنید."
  fi
fi

# ---------- 7. firewall + helpers ----------
say "۷/۷ دیوار آتش و ابزارهای کمکی"
ufw allow 22/tcp >/dev/null 2>&1 || true
ufw allow 80/tcp >/dev/null 2>&1 || true
ufw allow 443/tcp >/dev/null 2>&1 || true
ufw --force enable >/dev/null 2>&1 || true
cat > /usr/local/bin/saitor-update <<EOF
#!/bin/sh
curl -fsSL ${MIRRORS[0]}/setup.sh | sudo bash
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
[ -n "${DOMAIN:-}" ] && [ -d "/etc/letsencrypt/live/$DOMAIN" ] && ADDR="https://$DOMAIN"
echo
echo "=============================================="
echo " سرور سایتور نسخه‌ی $VERSION روشن است."
echo " آدرس:  $ADDR"
echo " آزمایش: $ADDR/check  (صفحه‌ی گزارش سلامت سایت)"
echo
echo " دستورهای بعدی:"
echo "   sudo saitor-status          وضعیت سرور"
echo "   sudo saitor-update          به‌روزرسانی به نسخه‌ی تازه"
echo "   sudo saitor-set NAME        گذاشتن یک رمز یا تنظیم (مثلاً SMS_API_KEY، ZARINPAL_MERCHANT، BALE_BOT_TOKEN)"
echo " پشتیبان پایگاه داده هر شب در /var/backups/saitor"
echo "=============================================="
