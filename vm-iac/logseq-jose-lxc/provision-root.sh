#!/bin/bash
# Provision CT 811 logseq-jose (run as root inside the CT). Mirrors CT 810 RUNBOOK build steps.
set -euo pipefail
export DEBIAN_FRONTEND=noninteractive
apt-get update -q >/dev/null
apt-get install -y -q unzip curl ca-certificates sudo xz-utils libsecret-1-0 libatomic1 unattended-upgrades python3 git >/dev/null
# masked logind: unprivileged LXC ssh-login hang
systemctl mask systemd-logind >/dev/null 2>&1 || true
id hermes >/dev/null 2>&1 || adduser --disabled-password --gecos "" hermes >/dev/null
# Node: same version as CT 810
NV=v24.22.1
if [ ! -x /opt/node/bin/node ]; then
  cd /tmp
  curl -fsSLO https://nodejs.org/dist/$NV/node-$NV-linux-x64.tar.xz
  curl -fsSLO https://nodejs.org/dist/$NV/SHASUMS256.txt
  grep " node-$NV-linux-x64.tar.xz\$" SHASUMS256.txt | sha256sum -c -
  mkdir -p /opt/node && tar -xJf node-$NV-linux-x64.tar.xz -C /opt/node --strip-components=1
  ln -sf /opt/node/bin/node /usr/local/bin/node; ln -sf /opt/node/bin/npm /usr/local/bin/npm; ln -sf /opt/node/bin/npx /usr/local/bin/npx
fi
install -m 755 /tmp/p/install-logseq-cli.sh /usr/local/sbin/install-logseq-cli
install -m 755 /tmp/p/logseq-sync-loop.sh /usr/local/bin/logseq-sync-loop
install -m 755 /tmp/p/logseq-backup.sh /usr/local/bin/logseq-backup
/usr/local/sbin/install-logseq-cli 2.0.2 | tail -3
# systemd units
python3 - <<'E'
import re
s=open('/tmp/p/systemd.units').read()
for name,body in re.findall(r'^### (\S+)\n(.*?)(?=^### |\Z)', s, re.S|re.M):
    open('/etc/systemd/system/'+name,'w').write(body.strip()+'\n')
    print('unit',name)
E
systemctl daemon-reload
systemctl enable logseq-sync.service >/dev/null 2>&1
systemctl enable --now logseq-backup.timer >/dev/null 2>&1
# hermes user: keys (Hermes fleet key + José sandbox key), xdg-open shim
install -d -m 700 -o hermes -g hermes /home/hermes/.ssh /home/hermes/bin /home/hermes/.config
cat /tmp/p/authorized_keys > /home/hermes/.ssh/authorized_keys
chown hermes:hermes /home/hermes/.ssh/authorized_keys; chmod 600 /home/hermes/.ssh/authorized_keys
printf '#!/bin/sh\nprintf "%%s\\n" "$1" > "$HOME/login-url"\n' > /home/hermes/bin/xdg-open
chmod 755 /home/hermes/bin/xdg-open; chown hermes:hermes /home/hermes/bin/xdg-open
grep -q 'HOME/bin' /home/hermes/.profile || echo 'PATH="$HOME/bin:$PATH"' >> /home/hermes/.profile
[ -f /home/hermes/.config/logseq-sync.env ] || { echo "GRAPH=" > /home/hermes/.config/logseq-sync.env; chown hermes:hermes /home/hermes/.config/logseq-sync.env; chmod 600 /home/hermes/.config/logseq-sync.env; }
cat > /etc/sudoers.d/hermes <<'E'
Defaults:hermes logfile=/var/log/sudo-hermes.log
hermes ALL=(root) NOPASSWD: /usr/bin/systemctl restart logseq-sync.service, /usr/bin/systemctl stop logseq-sync.service, /usr/bin/systemctl start logseq-sync.service, /usr/bin/systemctl start logseq-backup.service, /usr/local/sbin/install-logseq-cli [0-9]*.[0-9]*.[0-9]*
E
chmod 440 /etc/sudoers.d/hermes; visudo -cf /etc/sudoers.d/hermes
su - hermes -c 'logseq --version 2>&1 | head -2; logseq graph list 2>&1 | head -3'
echo DONE
