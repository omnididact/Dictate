#!/usr/bin/env bash
set -euo pipefail

VERSION="${1:?usage: scripts/release.sh <version>, for example scripts/release.sh 1.0.0}"
ROOT_DIR="$(cd "$(dirname "$0")/.." && pwd)"
cd "${ROOT_DIR}"

if [[ "$(git rev-parse --abbrev-ref HEAD)" != "main" ]]; then
    echo "Release from main." >&2
    exit 1
fi

if [[ -n "$(git status --porcelain --untracked-files=no)" ]]; then
    echo "Commit or stash your changes first." >&2
    exit 1
fi

git fetch --quiet origin main
if [[ "$(git rev-parse HEAD)" != "$(git rev-parse origin/main)" ]]; then
    echo "HEAD doesn't match origin/main. Push (or pull) first, so the tag points at a published commit." >&2
    exit 1
fi

NOTES="$(awk -v heading="## ${VERSION}" '$0 == heading { found = 1; next } /^## / { found = 0 } found' CHANGELOG.md)"
if [[ -z "${NOTES//[[:space:]]/}" ]]; then
    echo "Add a '## ${VERSION}' section to CHANGELOG.md first." >&2
    exit 1
fi

VERSION="${VERSION}" scripts/build_app.sh

OUT=".build/release-artifacts/v${VERSION}"
rm -rf "${OUT}"
mkdir -p "${OUT}"
ditto -c -k --keepParent Dictate.app "${OUT}/Dictate-${VERSION}.zip"
.build/artifacts/sparkle/Sparkle/bin/generate_appcast \
    --download-url-prefix "https://github.com/omnididact/Dictate/releases/download/v${VERSION}/" \
    "${OUT}"
STAGE="$(mktemp -d)"
trap 'rm -rf "${STAGE}"' EXIT
ditto Dictate.app "${STAGE}/Dictate.app"
ln -s /Applications "${STAGE}/Applications"
hdiutil create -quiet -volname Dictate -srcfolder "${STAGE}" -ov -format UDZO "${OUT}/Dictate-${VERSION}.dmg"
echo "Built ${OUT}/Dictate-${VERSION}.dmg, ${OUT}/Dictate-${VERSION}.zip, and ${OUT}/appcast.xml"

if [[ "${PUBLISH:-1}" == "0" ]]; then
    exit 0
fi

git tag "v${VERSION}"
git push origin "v${VERSION}"
gh release create "v${VERSION}" "${OUT}/Dictate-${VERSION}.dmg" "${OUT}/Dictate-${VERSION}.zip" "${OUT}/appcast.xml" \
    --title "Dictate ${VERSION}" --notes "${NOTES}"
