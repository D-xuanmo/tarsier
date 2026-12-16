#!/usr/bin/env bash
set -euo pipefail

ROOT_DIR="$(cd "$(dirname "$0")/.." && pwd)"
APP_NAME="Tarsier"
BUILD_CONFIG="${1:-release}"
APP_BUNDLE="${ROOT_DIR}/build/${APP_NAME}.app"
BUILD_UNIVERSAL="${BUILD_UNIVERSAL:-0}"
APP_VERSION="${APP_VERSION:-}"
APP_BUILD="${APP_BUILD:-}"

if [[ -z "${DEVELOPER_DIR:-}" && -d "/Applications/Xcode.app/Contents/Developer" ]]; then
    export DEVELOPER_DIR="/Applications/Xcode.app/Contents/Developer"
fi

if [[ -n "${DEVELOPER_DIR:-}" && -x "${DEVELOPER_DIR}/Toolchains/XcodeDefault.xctoolchain/usr/bin/swift" ]]; then
    SWIFT_BIN="${DEVELOPER_DIR}/Toolchains/XcodeDefault.xctoolchain/usr/bin/swift"
else
    SWIFT_BIN="$(command -v swift)"
fi

CACHE_DIR="${ROOT_DIR}/.build/module-cache"
mkdir -p "${CACHE_DIR}" "/tmp/tarsier-tmp"
export TMPDIR="/tmp/tarsier-tmp"
export CLANG_MODULE_CACHE_PATH="${CACHE_DIR}"
export SWIFTPM_MODULECACHE_OVERRIDE="${CACHE_DIR}"

SWIFT_ARGS=(
    -c "${BUILD_CONFIG}"
    --disable-sandbox
    --scratch-path "${ROOT_DIR}/.build"
    --cache-path "${ROOT_DIR}/.build/swiftpm-cache"
    -Xswiftc -module-cache-path -Xswiftc "${CACHE_DIR}"
)

if [[ "${BUILD_UNIVERSAL}" == "1" ]]; then
    echo "==> Building ${APP_NAME} (${BUILD_CONFIG}, universal: arm64 + x86_64)..."
    SWIFT_ARGS+=(--arch arm64 --arch x86_64)
else
    echo "==> Building ${APP_NAME} (${BUILD_CONFIG})..."
fi

cd "${ROOT_DIR}"
"${SWIFT_BIN}" build "${SWIFT_ARGS[@]}"

BIN_DIR="$("${SWIFT_BIN}" build "${SWIFT_ARGS[@]}" --show-bin-path)"
BIN_PATH="${BIN_DIR}/${APP_NAME}"
if [[ ! -f "${BIN_PATH}" ]]; then
    BIN_PATH="${ROOT_DIR}/.build/${BUILD_CONFIG}/${APP_NAME}"
fi
if [[ ! -f "${BIN_PATH}" ]]; then
    BIN_PATH="$(find "${ROOT_DIR}/.build" -type f -name "${APP_NAME}" -perm +111 | head -n 1)"
fi

HELPER_NAME="TarsierFanHelper"
HELPER_BIN_PATH="${BIN_DIR}/${HELPER_NAME}"
if [[ ! -f "${HELPER_BIN_PATH}" ]]; then
    HELPER_BIN_PATH="${ROOT_DIR}/.build/${BUILD_CONFIG}/${HELPER_NAME}"
fi
if [[ ! -f "${HELPER_BIN_PATH}" ]]; then
    HELPER_BIN_PATH="$(find "${ROOT_DIR}/.build" -type f -name "${HELPER_NAME}" -perm +111 | head -n 1 || true)"
fi

KEYLOCK_NAME="TarsierKeyLock"
KEYLOCK_APP_BUNDLE="${APP_BUNDLE}/Contents/Helpers/${KEYLOCK_NAME}.app"
KEYLOCK_BIN_PATH="${BIN_DIR}/${KEYLOCK_NAME}"
if [[ ! -f "${KEYLOCK_BIN_PATH}" ]]; then
    KEYLOCK_BIN_PATH="${ROOT_DIR}/.build/${BUILD_CONFIG}/${KEYLOCK_NAME}"
fi
if [[ ! -f "${KEYLOCK_BIN_PATH}" ]]; then
    KEYLOCK_BIN_PATH="$(find "${ROOT_DIR}/.build" -type f -name "${KEYLOCK_NAME}" -perm +111 | head -n 1 || true)"
fi

echo "==> Assembling ${APP_BUNDLE}..."
rm -rf "${APP_BUNDLE}"
mkdir -p "${APP_BUNDLE}/Contents/MacOS" "${APP_BUNDLE}/Contents/Helpers" "${APP_BUNDLE}/Contents/Resources"

cp "${BIN_PATH}" "${APP_BUNDLE}/Contents/MacOS/${APP_NAME}"
if [[ -n "${HELPER_BIN_PATH}" && -f "${HELPER_BIN_PATH}" ]]; then
    cp "${HELPER_BIN_PATH}" "${APP_BUNDLE}/Contents/Helpers/${HELPER_NAME}"
    chmod 755 "${APP_BUNDLE}/Contents/Helpers/${HELPER_NAME}"
else
    echo "Warning: ${HELPER_NAME} binary not found; falling back to one-shot fan control." >&2
fi
if [[ -n "${KEYLOCK_BIN_PATH}" && -f "${KEYLOCK_BIN_PATH}" ]]; then
    mkdir -p "${KEYLOCK_APP_BUNDLE}/Contents/MacOS" "${KEYLOCK_APP_BUNDLE}/Contents/Resources"
    cp "${KEYLOCK_BIN_PATH}" "${KEYLOCK_APP_BUNDLE}/Contents/MacOS/${KEYLOCK_NAME}"
    chmod 755 "${KEYLOCK_APP_BUNDLE}/Contents/MacOS/${KEYLOCK_NAME}"
    cp "${ROOT_DIR}/Resources/KeyLock-Info.plist" "${KEYLOCK_APP_BUNDLE}/Contents/Info.plist"
    if [[ -f "${ROOT_DIR}/Resources/AppIcon.icns" ]]; then
        cp "${ROOT_DIR}/Resources/AppIcon.icns" "${KEYLOCK_APP_BUNDLE}/Contents/Resources/AppIcon.icns"
    fi
else
    echo "Warning: ${KEYLOCK_NAME} binary not found; keyboard lock will use in-process fallback." >&2
fi
cp "${ROOT_DIR}/Resources/Info.plist" "${APP_BUNDLE}/Contents/Info.plist"

if [[ -n "${APP_VERSION}" ]]; then
    /usr/libexec/PlistBuddy -c "Set :CFBundleShortVersionString ${APP_VERSION}" "${APP_BUNDLE}/Contents/Info.plist"
fi
if [[ -n "${APP_BUILD}" ]]; then
    /usr/libexec/PlistBuddy -c "Set :CFBundleVersion ${APP_BUILD}" "${APP_BUNDLE}/Contents/Info.plist"
fi

if [[ -f "${ROOT_DIR}/Resources/AppIcon.icns" ]]; then
    cp "${ROOT_DIR}/Resources/AppIcon.icns" "${APP_BUNDLE}/Contents/Resources/AppIcon.icns"
fi
if [[ -f "${ROOT_DIR}/LICENSE" ]]; then
    cp "${ROOT_DIR}/LICENSE" "${APP_BUNDLE}/Contents/Resources/LICENSE"
fi

SIGN_IDENTITY="${CODESIGN_IDENTITY:--}"
if [[ -f "$APP_BUNDLE/Contents/Helpers/$HELPER_NAME" ]]; then
    codesign --force --options runtime --sign "$SIGN_IDENTITY" "$APP_BUNDLE/Contents/Helpers/$HELPER_NAME"
fi
if [[ -d "${KEYLOCK_APP_BUNDLE}" ]]; then
    codesign --force --options runtime --sign "$SIGN_IDENTITY" "${KEYLOCK_APP_BUNDLE}"
fi
codesign --force --options runtime --sign "$SIGN_IDENTITY" "$APP_BUNDLE"
codesign --verify --deep --strict "$APP_BUNDLE"

echo "==> Done! App bundle ready at: ${APP_BUNDLE}"
echo "    Launch with: open \"${APP_BUNDLE}\""
