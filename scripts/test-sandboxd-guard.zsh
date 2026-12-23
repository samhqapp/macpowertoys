#!/bin/zsh
# Checks when the root helper may restart sandboxd. Compiles the shipping policy; signals nothing.
# Usage: zsh scripts/test-sandboxd-guard.zsh <absolute path for the check binary>
set -euo pipefail
cd "${0:A:h:h}"
out=${1:?Pass an absolute path for the check binary}
swiftc -D MPT_EXTRAS -parse-as-library NetToysHelper/SandboxdGuard.swift powertoys/Core/MacPowerToysHelperXPC.swift scripts/SandboxdGuardChecks.swift -o "$out"
"$out"
