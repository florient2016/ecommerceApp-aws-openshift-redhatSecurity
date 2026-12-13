#!/usr/bin/env bash
# Usage: env-resume.sh dev uat
source "$(dirname "$0")/lib.sh"
load_config
check_oc
[[ $# -gt 0 ]] || die "usage: $0 <env>..."
for e in "$@"; do resume_env "${e}"; done
