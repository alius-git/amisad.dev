<a id="amisad-buyer-app-poc-skeleton"></a>

# Android buyer app (AmisAd POC)

The Flutter app runs on Android test devices.
The app sends your request and budget to the AmisAd coordinator in a JSON string.
The app does not encrypt this string.
The default URLs use HTTP. Use test data only.

The source files are in `pubspec.yaml`, `lib/`, and `assets/`.
The icon in `assets/` is a copy from `components/art/`.
On the first build, `build.sh` runs `flutter create --platforms=android --project-name amisad_buyer .`.
This command creates the `android/` directory. Git ignores this directory.

1. From `poc/`, run `bazel run //components/apps/buyer-flutter:build`.
   Or, from the application directory, run `./build.sh`.
2. From the application directory, run `adb install build/app/outputs/flutter-apk/app-debug.apk`.

---

LICENSEURI https://yuruna.link/license

Copyright (c) 2026-2027 by Alisson Sol et al.
