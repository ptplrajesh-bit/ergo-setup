#!/bin/bash
# Ergo: GitHub Actions runners on the Hetzner server (ergo-gateway), so the automatic checks
# run here instead of on GitHub's paid machines.
# Usage (as root, in the Hetzner console):
#   curl -fsSL https://raw.githubusercontent.com/ptplrajesh-bit/ergo-setup/main/runner.sh | bash -s <TOKEN>
# <TOKEN> comes from GitHub: ergo-platform -> Settings -> Actions -> Runners -> New self-hosted runner
# (the long code after --token). It is valid for one hour.
# Outbound only: the runners call GitHub; nothing new is opened to the internet.
set -euo pipefail
TOKEN="${1:?Paste the token after bash -s}"
REPO_URL="https://github.com/ptplrajesh-bit/ergo-platform"
COUNT=2                      # CX33 (4 CPU, 8 GB, RD 30-Nov): two runners; an existing one is kept
BASE=/opt/ghrunner

echo "== 1/5 packages"
export DEBIAN_FRONTEND=noninteractive
apt-get update -q
apt-get install -y -q curl tar git tesseract-ocr python3 python3-venv >/dev/null

echo "== 2/5 runner user (no admin rights, cannot read Ergo's data)"
id ghrunner >/dev/null 2>&1 || useradd -m -s /bin/bash ghrunner
for d in /srv/ergo-data /etc/ergo; do [ -d "$d" ] && chmod o-rwx "$d" || true; done

echo "== 3/5 download the GitHub runner"
VER=$(curl -fsSLI -o /dev/null -w '%{url_effective}' https://github.com/actions/runner/releases/latest | sed 's#.*/tag/v##')
case "$VER" in [0-9]*.[0-9]*) echo "   runner version $VER";; *) echo "Could not find the runner version (got: $VER)"; exit 1;; esac
ARCH=x64; [ "$(uname -m)" = "aarch64" ] && ARCH=arm64
mkdir -p "$BASE"
TARBALL="$BASE/actions-runner-linux-$ARCH-$VER.tar.gz"
[ -f "$TARBALL" ] || curl -fsSL -o "$TARBALL" "https://github.com/actions/runner/releases/download/v$VER/actions-runner-linux-$ARCH-$VER.tar.gz"

for n in $(seq 1 $COUNT); do
  DIR="$BASE/r$n"
  echo "== 4/5 runner $n of $COUNT in $DIR"
  if [ -f "$DIR/.runner" ]; then echo "   already set up, skipping"; continue; fi
  mkdir -p "$DIR"; tar -xzf "$TARBALL" -C "$DIR"; chown -R ghrunner:ghrunner "$DIR"
  "$DIR/bin/installdependencies.sh" >/dev/null
  sudo -u ghrunner bash -c "cd '$DIR' && ./config.sh --unattended --url '$REPO_URL' --token '$TOKEN' \
      --name ergo-gateway-$n --labels hetzner --work _work --replace"
  (cd "$DIR" && ./svc.sh install ghrunner >/dev/null && ./svc.sh start >/dev/null)
done

echo "== 5/5 keep Ergo first: runners get lower CPU priority"
for unit in $(systemctl list-units --type=service --no-legend 'actions.runner.*' | awk '{print $1}'); do
  mkdir -p "/etc/systemd/system/$unit.d"
  printf '[Service]\nNice=10\nIOSchedulingClass=idle\n' > "/etc/systemd/system/$unit.d/ergo.conf"
done
systemctl daemon-reload
for unit in $(systemctl list-units --type=service --no-legend 'actions.runner.*' | awk '{print $1}'); do systemctl restart "$unit"; done

sleep 5
echo
systemctl list-units --type=service --no-legend 'actions.runner.*' | awk '{print "   " $1 ": " $4}'
echo
echo "DONE. On GitHub (Settings -> Actions -> Runners) you should see ergo-gateway-1 and ergo-gateway-2 as Idle."
