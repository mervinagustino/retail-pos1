#!/usr/bin/env bash
set -euo pipefail
PROJECT_DIR="$(cd "$(dirname "$0")" && pwd)"
cd "$PROJECT_DIR"
FLUTTER_BIN="${FLUTTER_BIN:-flutter}"
if [[ -n "${FIREBASE_ENABLED+x}" ]]; then
  FIREBASE_ENABLED_BUILD="$FIREBASE_ENABLED"
elif [[ -f "android/app/src/admin/google-services.json" &&
        -f "android/app/src/owner/google-services.json" &&
        -f "android/app/src/customer/google-services.json" ]]; then
  FIREBASE_ENABLED_BUILD=true
else
  FIREBASE_ENABLED_BUILD=false
fi
if ! command -v "$FLUTTER_BIN" >/dev/null 2>&1 && [[ -x /opt/flutter/bin/flutter ]]; then
  FLUTTER_BIN=/opt/flutter/bin/flutter
fi
if [[ -z "${ANDROID_HOME:-}" && -f android/local.properties ]]; then
  ANDROID_HOME="$(sed -n 's/^sdk\.dir=//p' android/local.properties | head -n 1)"
  export ANDROID_HOME
fi
if [[ -n "${ANDROID_HOME:-}" && -z "${ANDROID_SDK_ROOT:-}" ]]; then
  export ANDROID_SDK_ROOT="$ANDROID_HOME"
fi
if ! command -v "$FLUTTER_BIN" >/dev/null 2>&1; then
  echo "Flutter SDK not found. Set FLUTTER_BIN to the Flutter executable or add Flutter to PATH." >&2
  exit 127
fi
if [[ "$FIREBASE_ENABLED_BUILD" == "true" ]]; then
  for FLAVOR in owner admin customer; do
    if [[ ! -f "android/app/src/$FLAVOR/google-services.json" ]]; then
      echo "Firebase is enabled but android/app/src/$FLAVOR/google-services.json is missing." >&2
      echo "Add the flavor Firebase config files before building a synchronized release." >&2
      exit 2
    fi
  done
fi
"$FLUTTER_BIN" pub get
"$FLUTTER_BIN" analyze --no-fatal-infos
if [[ -d test ]]; then
  "$FLUTTER_BIN" test
else
  echo "No test directory found; skipping Flutter tests."
fi
mkdir -p release-apks
APP_VERSION="$(sed -n 's/^version: *//p' pubspec.yaml | head -n 1)"
if [[ -z "$APP_VERSION" ]]; then
  echo "Could not read app version from pubspec.yaml." >&2
  exit 1
fi
for FLAVOR in owner admin customer; do
  echo "Building ${FLAVOR} release APK..."
  APK_PATH="android/app/build/outputs/apk/${FLAVOR}/release/app-${FLAVOR}-release.apk"
  LEGACY_APK_PATH="android/app/build/outputs/flutter-apk/app-${FLAVOR}-release.apk"
  rm -f "$APK_PATH" "$LEGACY_APK_PATH"
  set +e
  if [[ "$FIREBASE_ENABLED_BUILD" == "true" ]]; then
    export ORG_GRADLE_PROJECT_firebaseEnabled=true
  else
    unset ORG_GRADLE_PROJECT_firebaseEnabled
  fi
  "$FLUTTER_BIN" build apk --release --flavor "$FLAVOR" \
    --dart-define="APP_FLAVOR=$FLAVOR" \
    --dart-define="FIREBASE_ENABLED=$FIREBASE_ENABLED_BUILD" \
    --build-number="${APP_VERSION##*+}" \
    --build-name="${APP_VERSION%%+*}"
  BUILD_STATUS=$?
  set -e
  if [[ ! -f "$APK_PATH" && ! -f "$LEGACY_APK_PATH" ]]; then
    echo "Build failed for ${FLAVOR}; no APK found (Flutter exit: $BUILD_STATUS)." >&2
    exit "${BUILD_STATUS:-1}"
  fi
  if [[ ! -f "$APK_PATH" ]]; then
    APK_PATH="$LEGACY_APK_PATH"
  fi
  if [[ "$BUILD_STATUS" -ne 0 ]]; then
    echo "Flutter returned $BUILD_STATUS, but the verified flavor APK exists; collecting it."
  fi
  case "$FLAVOR" in
    owner) DEST="retail-pos-owner-kiosk-${APP_VERSION}.apk" ;;
    admin) DEST="retail-pos-admin-${APP_VERSION}.apk" ;;
    customer) DEST="retail-pos-customer-display-${APP_VERSION}.apk" ;;
  esac
  cp -f "$APK_PATH" "release-apks/$DEST"
done
echo "Created release APKs:"
ls -lh release-apks/*.apk
