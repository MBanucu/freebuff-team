#!/usr/bin/env bash
# Build the phone board's APK without Gradle.
#
#   APKBUILD=~/projects/termux-apkbuild/bin/apkbuild ./android/build.sh
#   APKBUILD=... ./android/build.sh --out /tmp/board.apk
#
# The builder is not vendored and its path is not assumed: APKBUILD names it,
# so this repository does not depend on one machine's directory layout. The
# builder itself finds android.jar, aapt2, d8, zipalign and apksigner from the
# SDK (ANDROID_HOME / ANDROID_SDK_ROOT / ~/android-sdk, or ANDROID_JAR).
#
# CI does not run this: it has no Android SDK, and a wrong toolchain in CI would
# be a check that cannot pass. `android/test.sh` is the part CI can run.
set -euo pipefail

here=$(CDPATH='' cd -- "$(dirname -- "${BASH_SOURCE[0]}")" && pwd) || exit 1
out="$here/build/fb-team-board.apk"

usage() {
    cat <<'USAGE'
Build the phone board APK.

  APKBUILD=/path/to/apkbuild ./android/build.sh [--out FILE] [APKBUILD ARGS...]

Environment:
  APKBUILD   the Gradle-free builder to call (required)
  ANDROID_HOME, ANDROID_JAR, ANDROID_API, BUILD_TOOLS
             passed through; the builder resolves the SDK from them

Extra arguments are handed to `apkbuild apk`, for example --min-sdk or
--version-name. The APK is zipaligned and signed with the debug key.
USAGE
}

args=()
while [ $# -gt 0 ]; do
    case "$1" in
        -h|--help) usage; exit 0 ;;
        --out)
            out=${2:-}
            [ -n "$out" ] || { printf 'build.sh: --out needs a file\n' >&2; exit 2; }
            shift 2
            ;;
        *) args+=("$1"); shift ;;
    esac
done

if [ -z "${APKBUILD:-}" ]; then
    printf 'build.sh: set APKBUILD to a Gradle-free APK builder, for example\n' >&2
    printf '  APKBUILD=~/projects/termux-apkbuild/bin/apkbuild ./android/build.sh\n' >&2
    exit 2
fi
[ -f "$APKBUILD" ] || { printf 'build.sh: no such builder: %s\n' "$APKBUILD" >&2; exit 2; }

mkdir -p "$(dirname -- "$out")"
# The artifact is not repository state; android/build/ is ignored on purpose.
bash "$APKBUILD" apk \
    --manifest "$here/AndroidManifest.xml" \
    --sources "$here/src" \
    --out "$out" \
    --min-sdk 24 \
    --version-code 1 \
    --version-name 0.1 \
    "${args[@]}"

printf 'apk=%s\n' "$out"
