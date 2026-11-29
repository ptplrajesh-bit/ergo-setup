#!/usr/bin/env bash
# Ergo — Hetzner test server installer (R-T1 Test access, D-046).
#
# Run once, as root, on the Hetzner server "ergo-gateway":
#     curl -fsSL https://raw.githubusercontent.com/ptplrajesh-bit/ergo-setup/main/install.sh | bash
#
# What it does (nothing else):
#   1. Installs Python, tesseract (OCR), git and Caddy (the HTTPS front, certificates renew themselves).
#   2. Makes a read-only GitHub deploy key and shows its PUBLIC half at https://setup.<ip>.sslip.io/key
#      (a public key is safe to show). It waits until RD has added it to the repo as a read-only deploy key.
#   3. Fetches Ergo from the private repo and sets up two copies, each with its own data:
#        staging  https://staging.<ip>.sslip.io   follows branch deploy/staging (every change that passed CI)
#        test     https://test.<ip>.sslip.io      follows branch deploy/test    (each frozen bolt, tag v*)
#   4. Starts both, and an updater that looks for new versions every 5 minutes (outbound only).
# Nothing listens on the internet except Caddy on 80/443. Ergo itself listens on 127.0.0.1 only.
# Test data only: no client data on this server until the Stage B security review (D-046).
set -euo pipefail

REPO_SSH="git@github.com:ptplrajesh-bit/ergo-platform.git"
BASE_DIR=/opt/ergo
DATA_DIR=/srv/ergo-data
ETC_DIR=/etc/ergo
LOG=/var/log/ergo-install.log
exec > >(tee -a "$LOG") 2>&1

say() { printf '\n==> %s\n' "$*"; }
[ "$(id -u)" = 0 ] || { echo "Run this as root."; exit 1; }
command -v apt-get >/dev/null || { echo "This installer expects Ubuntu or Debian."; exit 1; }

IP=$(curl -fsS4 https://api.ipify.org || hostname -I | awk '{print $1}')
DOMAIN_BASE="${ERGO_DOMAIN_BASE:-${IP//./-}.sslip.io}"
say "Server address $IP — web names under $DOMAIN_BASE"

say "1/6 Installing system packages"
export DEBIAN_FRONTEND=noninteractive
apt-get update -q
apt-get install -y -q python3 python3-venv python3-pip git tesseract-ocr curl debian-keyring \
    debian-archive-keyring apt-transport-https gnupg unattended-upgrades
if ! command -v caddy >/dev/null; then
  curl -1sLf 'https://dl.cloudsmith.io/public/caddy/stable/gpg.key' | gpg --dearmor --yes -o /usr/share/keyrings/caddy-stable-archive-keyring.gpg
  curl -1sLf 'https://dl.cloudsmith.io/public/caddy/stable/debian.deb.txt' > /etc/apt/sources.list.d/caddy-stable.list
  apt-get update -q && apt-get install -y -q caddy
fi
dpkg-reconfigure -f noninteractive unattended-upgrades || true   # security updates install themselves

say "2/6 Service user and folders"
id ergo >/dev/null 2>&1 || useradd --system --create-home --home-dir /home/ergo --shell /usr/sbin/nologin ergo
mkdir -p "$BASE_DIR" "$DATA_DIR/staging" "$DATA_DIR/test" "$ETC_DIR" /var/www/ergo-setup
chown -R ergo:ergo "$BASE_DIR" "$DATA_DIR"
chmod 750 "$DATA_DIR" "$DATA_DIR"/*

say "3/6 Read-only deploy key"
KEY=/home/ergo/.ssh/ergo_deploy
if [ ! -f "$KEY" ]; then
  sudo -u ergo mkdir -p /home/ergo/.ssh && chmod 700 /home/ergo/.ssh
  sudo -u ergo ssh-keygen -t ed25519 -N "" -C "ergo-gateway read-only" -f "$KEY" -q
fi
sudo -u ergo bash -c "ssh-keyscan -t ed25519 github.com >> /home/ergo/.ssh/known_hosts 2>/dev/null; sort -u -o /home/ergo/.ssh/known_hosts /home/ergo/.ssh/known_hosts"
cat > /home/ergo/.ssh/config <<EOF
Host github.com
  IdentityFile $KEY
  IdentitiesOnly yes
EOF
chown ergo:ergo /home/ergo/.ssh/config
cp "$KEY.pub" /var/www/ergo-setup/key && chmod 644 /var/www/ergo-setup/key

cat > /etc/caddy/Caddyfile <<EOF
setup.$DOMAIN_BASE {
	root * /var/www/ergo-setup
	file_server
}
EOF
systemctl enable --now caddy && systemctl reload caddy

echo
echo "  ------------------------------------------------------------------"
echo "  ACTION FOR YOU (RD):"
echo "  1. On your laptop open:   https://setup.$DOMAIN_BASE/key"
echo "  2. Copy the one line shown (starts with ssh-ed25519)."
echo "  3. Open github.com/ptplrajesh-bit/ergo-platform -> Settings -> Deploy keys -> Add deploy key"
echo "     Title: ergo-gateway   Key: paste   'Allow write access': leave UNTICKED   -> Add key"
echo "  This window carries on by itself once the key works (it checks every 20 seconds)."
echo "  ------------------------------------------------------------------"
until sudo -u ergo git ls-remote "$REPO_SSH" HEAD >/dev/null 2>&1; do sleep 20; printf '.'; done
echo " key accepted."

say "4/6 Fetching Ergo"
if [ ! -d "$BASE_DIR/repo.git" ]; then
  sudo -u ergo git clone --bare --filter=blob:none "$REPO_SSH" "$BASE_DIR/repo.git"
fi
sudo -u ergo git -C "$BASE_DIR/repo.git" config remote.origin.fetch '+refs/heads/*:refs/remotes/origin/*'
sudo -u ergo git -C "$BASE_DIR/repo.git" fetch -q origin
sudo -u ergo python3 -m venv "$BASE_DIR/venv"

for copy in staging test; do
  ref="origin/deploy/$copy"
  sudo -u ergo git -C "$BASE_DIR/repo.git" rev-parse -q --verify "$ref" >/dev/null || ref="origin/main"
  if [ ! -d "$BASE_DIR/$copy" ]; then
    sudo -u ergo git -C "$BASE_DIR/repo.git" worktree add --detach "$BASE_DIR/$copy" "$ref"
  fi
done
sudo -u ergo "$BASE_DIR/venv/bin/pip" install -q --upgrade pip
sudo -u ergo "$BASE_DIR/venv/bin/pip" install -q -r "$BASE_DIR/test/platform/code/requirements.txt"

say "5/6 Services"
echo "ERGO_PORT=8802
ERGO_PUBLIC_ORIGIN=https://staging.$DOMAIN_BASE" > "$ETC_DIR/staging.env"
echo "ERGO_PORT=8801
ERGO_PUBLIC_ORIGIN=https://test.$DOMAIN_BASE" > "$ETC_DIR/test.env"
echo "DOMAIN_BASE=$DOMAIN_BASE" > "$ETC_DIR/server.env"
SRC="$BASE_DIR/staging/deploy/hetzner"
[ -f "$SRC/update.sh" ] || SRC="$BASE_DIR/test/deploy/hetzner"
install -m 644 "$SRC/ergo@.service" /etc/systemd/system/ergo@.service
install -m 644 "$SRC/ergo-update.service" /etc/systemd/system/ergo-update.service
install -m 644 "$SRC/ergo-update.timer" /etc/systemd/system/ergo-update.timer
install -m 755 "$SRC/update.sh" /usr/local/bin/ergo-update

cat > /etc/caddy/Caddyfile <<EOF
test.$DOMAIN_BASE {
	reverse_proxy 127.0.0.1:8801
	header Strict-Transport-Security "max-age=31536000"
}
staging.$DOMAIN_BASE {
	reverse_proxy 127.0.0.1:8802
	header Strict-Transport-Security "max-age=31536000"
}
EOF
rm -rf /var/www/ergo-setup                 # the key page is no longer needed
systemctl daemon-reload
systemctl enable --now ergo@test ergo@staging ergo-update.timer
systemctl reload caddy

say "6/6 Checking"
sleep 8
for copy in test staging; do
  port=$(grep ERGO_PORT "$ETC_DIR/$copy.env" | cut -d= -f2)
  if curl -fsS -H "Host: 127.0.0.1:$port" "http://127.0.0.1:$port/auth/me" >/dev/null; then
    echo "  $copy: running"
  else
    echo "  $copy: NOT answering — send RD's photo of this screen to Claude"
  fi
done
echo
echo "  DONE. Testers' address:   https://test.$DOMAIN_BASE"
echo "        Staging (builds):   https://staging.$DOMAIN_BASE"
echo "  Next: open the test address, do the first-run set-up (you become the admin, with your"
echo "  authenticator), then add testers under Administration -> Users and seats."
