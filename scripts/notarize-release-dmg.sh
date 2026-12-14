#!/bin/zsh

set -euo pipefail

if (( $# != 1 )); then
  print -u2 "Usage: $0 /path/to/ClipApp-<version>.dmg"
  exit 64
fi

dmg_path=${1:A}

if [[ ! -f $dmg_path || ${dmg_path:e} != dmg ]]; then
  print -u2 "Release disk image was not found: $dmg_path"
  exit 66
fi

if [[ -z ${DEVELOPER_ID_APPLICATION_IDENTITY:-} ]]; then
  print -u2 'Required environment variable is missing: DEVELOPER_ID_APPLICATION_IDENTITY'
  exit 78
fi

source "${0:A:h}/release-notary.sh"
require_notary_credentials

working_root=$(mktemp -d "${TMPDIR:-/tmp}/ClipApp-dmg-notarization.XXXXXX")
trap 'rm -rf "$working_root"' EXIT

codesign \
  --force \
  --timestamp \
  --sign "$DEVELOPER_ID_APPLICATION_IDENTITY" \
  "$dmg_path"
codesign --verify --verbose=4 "$dmg_path"

notarize_and_staple "$dmg_path" "$dmg_path" "$working_root"
xcrun stapler validate "$dmg_path"
codesign --verify --verbose=4 "$dmg_path"
spctl --assess --type open --context context:primary-signature --verbose=4 "$dmg_path"

print "Notarized $dmg_path"
