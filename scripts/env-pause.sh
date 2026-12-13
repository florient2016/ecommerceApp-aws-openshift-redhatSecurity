#!/usr/bin/env bash
# Frees CPU and memory: stops Argo CD auto-sync and scales the environments to 0.
# Usage: env-pause.sh dev uat
source "$(dirname "$0")/lib.sh"
load_config
check_oc
[[ $# -gt 0 ]] || die "usage: $0 <env>..."
for e in "$@"; do pause_env "${e}"; done
