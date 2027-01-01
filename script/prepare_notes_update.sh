#!/usr/bin/env bash
# Prepares new notes for the stable version that the feed serves now. The text
# comes from CHANGELOG.md. Writes the GitHub Pages content, the release page
# text and the feeds it started from. Publishes nothing.
set -euo pipefail

VERSION="${1:?usage: prepare_notes_update.sh VERSION OUTPUT_DIR}"
OUTPUT_DIR="${2:?usage: prepare_notes_update.sh VERSION OUTPUT_DIR}"
ROOT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
REPOSITORY="${GITHUB_REPOSITORY:-progresshans/powerlens}"
FEED_BASE_URL="${POWERLENS_FEED_BASE_URL:-https://progresshans.github.io/powerlens}"

die() {
  echo "notes update: $*" >&2
  exit 2
}

[[ "$VERSION" =~ ^[0-9]+\.[0-9]+\.[0-9]+$ ]] || die "not a stable version: $VERSION"
[[ ! -e "$OUTPUT_DIR" ]] || die "already exists: $OUTPUT_DIR"
mkdir -p "$OUTPUT_DIR/live" "$OUTPUT_DIR/pages"

"$ROOT_DIR/script/generate_release_notes.sh" \
  "$VERSION" \
  "$OUTPUT_DIR/release-body.md" \
  "$ROOT_DIR/CHANGELOG.md" \
  require-notes
python3 "$ROOT_DIR/script/generate_update_notes.py" \
  "$OUTPUT_DIR/release-body.md" \
  "$OUTPUT_DIR/update-notes.md" \
  "$REPOSITORY"

for feed in appcast.xml appcast-alpha.xml; do
  curl \
    --fail \
    --silent \
    --show-error \
    --location \
    --retry 3 \
    --retry-all-errors \
    --connect-timeout 15 \
    --max-time 60 \
    --output "$OUTPUT_DIR/live/$feed" \
    "$FEED_BASE_URL/$feed?powerlens-notes=$(date +%s)" \
    || die "could not read the live $feed"
done

# A Pages deployment replaces the whole site, so carry both feeds over.
cp -R "$ROOT_DIR/docs/." "$OUTPUT_DIR/pages/"
cp "$OUTPUT_DIR/live/appcast-alpha.xml" "$OUTPUT_DIR/pages/appcast-alpha.xml"
python3 "$ROOT_DIR/script/replace_feed_notes.py" \
  "$OUTPUT_DIR/live/appcast.xml" \
  "$VERSION" \
  "$OUTPUT_DIR/update-notes.md" \
  "$OUTPUT_DIR/pages/appcast.xml"
"$ROOT_DIR/script/validate_appcast_progression.sh" \
  "$OUTPUT_DIR/live/appcast.xml" \
  "$OUTPUT_DIR/live/appcast-alpha.xml" \
  "$OUTPUT_DIR/pages/appcast.xml" \
  "$VERSION" \
  stable

# The release workflow recognizes its own release by these two lines.
markers="$(
  gh release view "v$VERSION" --repo "$REPOSITORY" --json body --jq .body \
    | tr -d '\r' \
    | grep -E '^<!-- powerlens-release-(run-id|sha): [0-9a-f]+ -->$'
)" || die "the v$VERSION release page has no provenance markers"
[[ "$(wc -l <<< "$markers" | tr -d ' ')" == 2 ]] \
  || die "the v$VERSION release page must have exactly two provenance markers"
printf '\n%s\n' "$markers" >> "$OUTPUT_DIR/release-body.md"

echo "notes update: prepared the notes of $VERSION in $OUTPUT_DIR"
