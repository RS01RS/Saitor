#!/bin/bash
# Saitor model download server (dl.saitor.ir), 2026-12-31.
# A small separate Ubuntu server that only hands out the offline AI model files to the Saitor
# apps: no customer data, no database, no keys of the main server. One shared secret signs the
# download links (the main server makes them, nginx checks them), so only signed-in customers
# can download and a link stops working after 24 hours. Resume (HTTP Range), a speed limit per
# download and a cap on how many downloads run at once, so the server never gets saturated.
#
# Install (as root or with sudo, on a fresh Ubuntu 22.04/24.04):
#   curl -fsSL https://cdn.jsdelivr.net/gh/RS01RS/Saitor@main/dl-setup.sh | sudo bash
# Then:
#   sudo saitor-dl get gemma-4-e2b      put a model on the server (or: import a copied file)
#   sudo saitor-dl status               what is there, disk, how many downloads now
set -e
[ "$(id -u)" = 0 ] || { echo "با sudo اجرا کنید"; exit 1; }
export DEBIAN_FRONTEND=noninteractive
DOMAIN=${DL_DOMAIN:-dl.saitor.ir}
ROOT=/srv/saitor-models
CONF=/etc/saitor-dl
mkdir -p "$ROOT/m" "$ROOT/incoming" "$CONF"
chmod 755 "$ROOT" "$ROOT/m"; chmod 700 "$CONF"

echo "== نصب nginx و گواهی SSL"
apt-get update -qq
apt-get install -y -qq nginx certbot python3-certbot-nginx curl ca-certificates unattended-upgrades >/dev/null
systemctl enable --now unattended-upgrades >/dev/null 2>&1 || true

# --- settings (change later with: sudo saitor-dl speed <MB/s per download> <downloads at once>)
[ -f "$CONF/env" ] || cat > "$CONF/env" <<EOF
DOMAIN=$DOMAIN
RATE_MB=4
MAX_DL=40
PER_IP=6
EOF
# --- the link secret: made here once; the same value goes on the main server
if [ ! -s "$CONF/secret" ]; then
  head -c 32 /dev/urandom | base64 | tr -d '=+/\n' | cut -c1-40 > "$CONF/secret"
  chmod 600 "$CONF/secret"
fi

# --- the published models (id, file name, SHA-256, size). Change here to add or drop one.
cat > "$CONF/models" <<'EOF'
gemma-4-e2b https://huggingface.co/litert-community/gemma-4-E2B-it-litert-lm/resolve/main/gemma-4-E2B-it.litertlm 3bbd6af6e175fec302cf1a0ebbbf13a0dd15a446215e20abec980042d9f27415 2481831936
gemma-4-e4b https://huggingface.co/litert-community/gemma-4-E4B-it-litert-lm/resolve/main/gemma-4-E4B-it.litertlm 5fe10535721076d52470ace26f54952b1648fbbaf5e56f707e5432a74dc5bd1d 3486040064
gemma-4-12b https://huggingface.co/litert-community/gemma-4-12B-it-litert-lm/resolve/main/gemma-4-12B-it.litertlm 58fd31b778ca2c21c80d634fb34fc5a89d11d563a38dfd3cbf1b40dbf252a8b6 6883278368
EOF


# --- this machine's own firewall (nftables; the cloud firewall is not touched).
# In: only SSH, 80, 443. Out: the internet is allowed (updates, model files), but nothing may be
# started from here towards the private network (Taraz, Saitor or any other machine there).
# The cloud's DNS resolver is the one exception. Replies to SSH/HTTPS stay allowed.
SSHP=$(ss -Htlnp 2>/dev/null | awk '/sshd/ {n=split($4,a,":"); print a[n]}' | sort -u | tr '\n' ',' | sed 's/,$//')
[ -n "$SSHP" ] || SSHP=22
DNS=$( (resolvectl dns 2>/dev/null | grep -oE '([0-9]{1,3}\.){3}[0-9]{1,3}'; grep -E '^nameserver ' /etc/resolv.conf | grep -oE '([0-9]{1,3}\.){3}[0-9]{1,3}') | grep -v '^127\.' | sort -u | tr '\n' ',' | sed 's/,$//')
DNSRULE=""
[ -n "$DNS" ] && DNSRULE="ip daddr { $DNS } meta l4proto { tcp, udp } th dport 53 accept"
apt-get install -y -qq nftables >/dev/null
cat > /etc/nftables.conf <<NFT
#!/usr/sbin/nft -f
flush ruleset
table inet saitor_dl {
  set private { type ipv4_addr; flags interval; elements = { 10.0.0.0/8, 172.16.0.0/12, 192.168.0.0/16, 100.64.0.0/10, 169.254.0.0/16 } }
  chain input {
    type filter hook input priority 0; policy drop;
    iif lo accept
    ct state established,related accept
    ip protocol icmp accept
    meta l4proto ipv6-icmp accept
    tcp dport { $SSHP, 80, 443 } accept
    udp sport 67 udp dport 68 accept
  }
  chain output {
    type filter hook output priority 0; policy accept;
    oif lo accept
    ct state established,related accept
    udp dport 67 accept
    $DNSRULE
    ip daddr @private counter drop
  }
}
NFT
if nft -c -f /etc/nftables.conf; then
  nft -f /etc/nftables.conf && systemctl enable nftables >/dev/null 2>&1 || true
else
  echo "هشدار: دیوار آتش خود ماشین روشن نشد؛ /etc/nftables.conf را ببینید."
fi

cat > /usr/local/sbin/saitor-dl-nginx <<'EOS'
#!/bin/bash
# writes the nginx site from /etc/saitor-dl/env + secret
. /etc/saitor-dl/env
SECRET=$(cat /etc/saitor-dl/secret)
CERT=/etc/letsencrypt/live/$DOMAIN
cat > /etc/nginx/conf.d/saitor-dl-zones.conf <<EOF
limit_conn_zone \$binary_remote_addr zone=dl_ip:10m;
limit_conn_zone \$server_name zone=dl_all:1m;
EOF
LOC=$(cat <<EOF
    server_tokens off;
    access_log off;
    root /srv/saitor-models;
    location /m/ {
        secure_link \$arg_s,\$arg_e;
        secure_link_md5 "\$secure_link_expires\$uri $SECRET";
        if (\$secure_link = "") { return 403; }
        if (\$secure_link = "0") { return 410; }
        limit_conn dl_ip $PER_IP;
        limit_conn dl_all $MAX_DL;
        limit_conn_status 429;
        limit_rate ${RATE_MB}m;
        add_header Cache-Control "no-store" always;
        add_header Accept-Ranges bytes always;
        default_type application/octet-stream;
        try_files \$uri =404;
    }
    location = /health { default_type text/plain; return 200 "ok\n"; }
    location / { return 404; }
EOF
)
if [ -f "$CERT/fullchain.pem" ]; then
cat > /etc/nginx/sites-available/saitor-dl <<EOF
server { listen 80; server_name $DOMAIN; location /.well-known/acme-challenge/ { root /var/www/html; } location / { return 301 https://\$host\$request_uri; } }
server {
    listen 443 ssl;
    server_name $DOMAIN;
    ssl_certificate $CERT/fullchain.pem;
    ssl_certificate_key $CERT/privkey.pem;
    ssl_protocols TLSv1.2 TLSv1.3;
$LOC
}
EOF
else
cat > /etc/nginx/sites-available/saitor-dl <<EOF
server {
    listen 80;
    server_name $DOMAIN;
    location /.well-known/acme-challenge/ { root /var/www/html; }
$LOC
}
EOF
fi
rm -f /etc/nginx/sites-enabled/default
ln -sf /etc/nginx/sites-available/saitor-dl /etc/nginx/sites-enabled/saitor-dl
nginx -t -q && systemctl reload nginx
EOS
chmod 700 /usr/local/sbin/saitor-dl-nginx

cat > /usr/local/bin/saitor-dl <<'EOS'
#!/bin/bash
# Saitor model download server.
#   sudo saitor-dl status                 files, disk, downloads running now
#   sudo saitor-dl get <id> [url]         download a model here (resumes; checks SHA-256)
#   sudo saitor-dl import <id> <file>     use a file you copied here yourself (e.g. with SFTP
#                                         into /srv/saitor-models/incoming/), checked by SHA-256
#   sudo saitor-dl remove <id>
#   sudo saitor-dl speed <MB/s> <n>       speed per download, how many downloads at once
#   sudo saitor-dl ssl                    get the HTTPS certificate (after DNS points here)
#   sudo saitor-dl secret                 show the link secret (for the main server)
[ "$(id -u)" = 0 ] || { echo "با sudo اجرا کنید"; exit 1; }
. /etc/saitor-dl/env
M=/srv/saitor-models/m
line() { grep "^$1 " /etc/saitor-dl/models; }
check() { # id file
  local H; H=$(line "$1" | awk '{print $3}')
  [ -n "$H" ] || { echo "این مدل در فهرست نیست: $1"; return 1; }
  echo "بررسی سالم بودن فایل (چند دقیقه)..."
  [ "$(sha256sum "$2" | cut -d' ' -f1)" = "$H" ] || { echo "فایل سالم یا همان مدل نیست (SHA-256 فرق دارد)."; return 1; }
}
case "${1:-status}" in
  status)
    echo "مدل‌های روی این سرور:"; ls -la "$M" | grep litertlm || echo "  (هنوز هیچ)"
    df -h /srv | tail -1
    echo "دانلودهای در حال اجرا: $(ss -Htn state established '( sport = :443 or sport = :80 )' | wc -l)"
    echo "سرعت هر دانلود: ${RATE_MB} مگابایت بر ثانیه · حداکثر هم‌زمان: $MAX_DL · برای هر نشانی: $PER_IP"
    curl -fsS -o /dev/null "http://127.0.0.1/health" -H "Host: $DOMAIN" && echo "nginx: سالم" || echo "nginx: جواب نمی‌دهد" ;;
  get)
    [ -n "$2" ] || { echo "مثلاً: sudo saitor-dl get gemma-4-e2b"; exit 1; }
    U=${3:-$(line "$2" | awk '{print $2}')}
    [ -n "$U" ] || { echo "این مدل در فهرست نیست: $2"; exit 1; }
    echo "دانلود $2 ..."
    if ! curl -fL --retry 30 --retry-delay 5 --connect-timeout 20 -C - -o "$M/$2.litertlm.part" "$U"; then
      echo; echo "دانلود کامل نشد. اگر دوباره بزنید از همان‌جا ادامه می‌دهد."
      echo "اگر این سرور به سایت مدل (Hugging Face) دسترسی ندارد: فایل را روی کامپیوتر دانلود کنید یا از برنامه‌ی گوشی/ویندوز «کپی فایل مدل» بگیرید،"
      echo "با SFTP (مثلاً Termius) در /srv/saitor-models/incoming/ بگذارید و بزنید:  sudo saitor-dl import $2 /srv/saitor-models/incoming/<نام فایل>"
      exit 1
    fi
    check "$2" "$M/$2.litertlm.part" || { rm -f "$M/$2.litertlm.part"; exit 1; }
    mv "$M/$2.litertlm.part" "$M/$2.litertlm"; chmod 644 "$M/$2.litertlm"; echo "آماده شد: $2" ;;
  import)
    [ -n "$3" ] && [ -f "$3" ] || { echo "مثلاً: sudo saitor-dl import gemma-4-e2b /srv/saitor-models/incoming/gemma-4-E2B-it.litertlm"; exit 1; }
    check "$2" "$3" || exit 1
    mv "$3" "$M/$2.litertlm"; chmod 644 "$M/$2.litertlm"; echo "آماده شد: $2" ;;
  remove) rm -f "$M/$2.litertlm" "$M/$2.litertlm.part"; echo "پاک شد." ;;
  speed)
    [ -n "$2" ] && [ -n "$3" ] || { echo "مثلاً: sudo saitor-dl speed 4 40"; exit 1; }
    sed -i "s/^RATE_MB=.*/RATE_MB=$2/; s/^MAX_DL=.*/MAX_DL=$3/" /etc/saitor-dl/env
    /usr/local/sbin/saitor-dl-nginx && echo "ثبت شد." ;;
  ssl)
    certbot certonly --webroot -w /var/www/html -d "$DOMAIN" --non-interactive --agree-tos --register-unsafely-without-email \
      && /usr/local/sbin/saitor-dl-nginx && echo "HTTPS روشن شد: https://$DOMAIN/health" \
      || { echo "گواهی گرفته نشد. باید رکورد $DOMAIN در آروان به نشانی این سرور باشد (پروکسی/ابر خاموش) و درگاه 80 از بیرون باز باشد."; exit 1; } ;;
  secret) cat /etc/saitor-dl/secret ;;
  *) sed -n 2,10p "$0" ;;
esac
EOS
chmod 755 /usr/local/bin/saitor-dl
# certificate renewals reload nginx
mkdir -p /etc/letsencrypt/renewal-hooks/deploy
printf '#!/bin/sh\nsystemctl reload nginx\n' > /etc/letsencrypt/renewal-hooks/deploy/saitor-dl.sh
chmod 755 /etc/letsencrypt/renewal-hooks/deploy/saitor-dl.sh
mkdir -p /var/www/html
/usr/local/sbin/saitor-dl-nginx
systemctl enable --now nginx >/dev/null
/usr/local/bin/saitor-dl ssl || true

echo
echo "=============================================="
echo " سرور دانلود مدل سایتور آماده است."
echo
echo " ۱. مدل‌ها را بگذارید:"
echo "      sudo saitor-dl get gemma-4-e2b"
echo "      sudo saitor-dl get gemma-4-e4b"
echo "      sudo saitor-dl get gemma-4-12b"
echo " ۲. روی سرور اصلی سایتور (نه این‌جا) بزنید:  sudo saitor-set MODEL_DL_SECRET"
echo "    و این را بچسبانید (در هیچ چت یا پیامی نفرستید):"
echo "      $(cat $CONF/secret)"
echo "    بعد:  sudo saitor-set MODEL_DL_BASE   و بنویسید:  https://$DOMAIN"
echo " ۳. وضعیت:  sudo saitor-dl status"
echo "=============================================="
