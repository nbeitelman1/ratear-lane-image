#!/bin/bash
# Pod entrypoint for the lane image: install the controller's SSH key
# (RunPod passes it as the PUBLIC_KEY env var), start sshd, then hold.
set -e

if [ -n "${PUBLIC_KEY:-}" ]; then
  mkdir -p /root/.ssh
  echo "$PUBLIC_KEY" > /root/.ssh/authorized_keys
  chmod 700 /root/.ssh
  chmod 600 /root/.ssh/authorized_keys
fi

ssh-keygen -A >/dev/null 2>&1 || true
mkdir -p /var/run/sshd
/usr/sbin/sshd

echo "[entrypoint] sshd up; pod ready for the lane controller"
exec sleep infinity
