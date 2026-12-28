#!/bin/bash
# LICENSEURI https://yuruna.link/license
# Copyright (c) 2026-2027 by Alisson Sol et al.
# GUID: 42e632ae-3fa8-4477-97d9-1870185e39df
# AmisAd buyer app - build wrapper invoked via `bazel run //components/apps/buyer-flutter:build`.
# Hydrates the Android platform scaffolding on first run, then builds a debug APK.
set -euo pipefail
if [ -n "${BUILD_WORKSPACE_DIRECTORY:-}" ]; then
    cd "$BUILD_WORKSPACE_DIRECTORY/components/apps/buyer-flutter"
else
    cd "$(dirname "$0")"
fi

if [ ! -d android ]; then
    flutter create --platforms=android --project-name amisad_buyer .
fi
flutter pub get
flutter build apk --debug
echo "buyer-flutter build complete: build/app/outputs/flutter-apk/app-debug.apk"
