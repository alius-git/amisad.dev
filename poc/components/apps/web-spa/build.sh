#!/bin/bash
# LICENSEURI https://yuruna.link/license
# Copyright (c) 2026-2027 by Alisson Sol et al.
# GUID: 4238a175-cde5-4a8d-8a8a-c25bec7f74ee
# AmisAd web SPA - build wrapper invoked via `bazel run //components/apps/web-spa:build`.
set -euo pipefail
if [ -n "${BUILD_WORKSPACE_DIRECTORY:-}" ]; then
    cd "$BUILD_WORKSPACE_DIRECTORY/components/apps/web-spa"
else
    cd "$(dirname "$0")"
fi

# Install only the versions in package-lock.json. If package.json does not agree,
# stop with an error and do not rewrite the file. Dependency lifecycle scripts
# stay off: they are the usual npm supply-chain vector. Only fsevents declares
# one, and it is optional, macOS-only and unused by `vite build`.
npm ci --ignore-scripts --no-audit --no-fund
npm run build
echo "web-spa build complete: dist/"
