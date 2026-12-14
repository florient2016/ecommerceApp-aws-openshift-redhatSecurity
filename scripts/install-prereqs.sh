#!/usr/bin/env bash
# Installs the command line tools of the project in ~/.local/bin (Linux / WSL2, x86_64).
# Tools already present are kept. aws, rosa and oc are expected from your usual setup.
set -euo pipefail
BIN="${HOME}/.local/bin"
mkdir -p "${BIN}"
have() { command -v "$1" >/dev/null 2>&1; }
tmp="$(mktemp -d)"
trap 'rm -rf "${tmp}"' EXIT

for c in aws rosa oc jq git python3 curl; do
  have "$c" || echo "missing: $c (install it with your package manager or the vendor installer)"
done

if ! have terraform; then
  curl -sSL https://releases.hashicorp.com/terraform/1.10.5/terraform_1.10.5_linux_amd64.zip -o "${tmp}/tf.zip"
  python3 -c "import zipfile,sys; zipfile.ZipFile(sys.argv[1]).extractall(sys.argv[2])" "${tmp}/tf.zip" "${BIN}"
  chmod +x "${BIN}/terraform"
fi
if ! have helm; then
  curl -sSL https://get.helm.sh/helm-v3.17.3-linux-amd64.tar.gz | tar -xz -C "${tmp}"
  install -m 0755 "${tmp}/linux-amd64/helm" "${BIN}/helm"
fi
if ! have cosign; then
  curl -sSL https://github.com/sigstore/cosign/releases/download/v2.5.0/cosign-linux-amd64 -o "${BIN}/cosign"
  chmod +x "${BIN}/cosign"
fi
if ! have podman && ! have docker; then
  echo "missing: podman (or docker), needed in module 2 only: sudo dnf install podman / sudo apt install podman"
fi
echo "tools in ${BIN}: make sure it is in your PATH"
for c in terraform helm cosign; do printf '  %-10s %s\n' "$c" "$("$c" version 2>/dev/null | head -1 || echo '?')"; done
