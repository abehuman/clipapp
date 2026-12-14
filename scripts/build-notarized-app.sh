#!/bin/zsh

set -euo pipefail

sign_only=false
if [[ ${1:-} == --sign-only ]]; then
  sign_only=true
  shift
fi

if (( $# < 2 || $# > 3 )); then
  print -u2 "Usage: $0 [--sign-only] <version> <output-directory> [source-packages-directory]"
  exit 64
fi

version=$1
output_directory=${2:A}
project_root=${0:A:h:h}
source_packages_directory=${3:-$project_root/build/SourcePackages}
archive_path=$output_directory/ClipApp.xcarchive
export_directory=$output_directory/export
export_options=$output_directory/ExportOptions-DeveloperID.plist
notary_archive=$output_directory/ClipApp-${version}-notary.zip

if [[ $version != <->.<->.<-> ]]; then
  print -u2 "Version must use the <major>.<minor>.<patch> format: $version"
  exit 65
fi

if [[ ! -d $output_directory ]]; then
  print -u2 "Output directory was not found: $output_directory"
  exit 72
fi

if [[ -e $archive_path || -e $export_directory || -e $export_options || -e $notary_archive ]]; then
  print -u2 "Refusing to overwrite release output in: $output_directory"
  exit 73
fi

if [[ ! ${APPLE_TEAM_ID:-} =~ '^[A-Z0-9]{10}$' ]]; then
  print -u2 'Set APPLE_TEAM_ID to the 10-character Apple Developer Team ID.'
  exit 78
fi
if [[ ! ${DEVELOPER_ID_APPLICATION_IDENTITY:-} =~ '^[0-9a-fA-F]{40}$' ]]; then
  print -u2 'Set DEVELOPER_ID_APPLICATION_IDENTITY to the Developer ID Application certificate SHA-1 fingerprint.'
  exit 78
fi

if [[ $sign_only == false ]]; then
  source "$project_root/scripts/release-notary.sh"
  require_notary_credentials
fi

cp "$project_root/Configurations/ExportOptions-DeveloperID.plist" "$export_options"
/usr/libexec/PlistBuddy -c "Set :teamID $APPLE_TEAM_ID" "$export_options"
/usr/libexec/PlistBuddy -c "Set :signingCertificate $DEVELOPER_ID_APPLICATION_IDENTITY" "$export_options"

xcodebuild archive \
  -project "$project_root/ClipApp.xcodeproj" \
  -scheme ClipApp \
  -configuration Release \
  -destination 'generic/platform=macOS' \
  -archivePath "$archive_path" \
  -derivedDataPath "$output_directory/DerivedData" \
  -clonedSourcePackagesDirPath "${source_packages_directory:A}" \
  -packageCachePath "${source_packages_directory:A:h}/PackageCache" \
  -onlyUsePackageVersionsFromResolvedFile \
  -skipPackagePluginValidation \
  -skipMacroValidation \
  'ARCHS=arm64 x86_64' \
  ONLY_ACTIVE_ARCH=NO \
  DEVELOPMENT_TEAM="$APPLE_TEAM_ID" \
  CODE_SIGN_STYLE=Manual \
  CODE_SIGN_IDENTITY="$DEVELOPER_ID_APPLICATION_IDENTITY"

xcodebuild -exportArchive \
  -archivePath "$archive_path" \
  -exportPath "$export_directory" \
  -exportOptionsPlist "$export_options"

app_path=$export_directory/ClipApp.app
info_plist=$app_path/Contents/Info.plist

if [[ ! -d $app_path || ! -f $info_plist ]]; then
  print -u2 "Exported ClipApp.app was not found: $app_path"
  exit 66
fi

marketing_version=$(/usr/libexec/PlistBuddy -c 'Print :CFBundleShortVersionString' "$info_plist")
build_version=$(/usr/libexec/PlistBuddy -c 'Print :CFBundleVersion' "$info_plist")
if [[ $marketing_version != $version || $build_version != $version ]]; then
  print -u2 "Exported app version mismatch: marketing=$marketing_version build=$build_version expected=$version"
  exit 65
fi

"$project_root/scripts/verify-release-app.sh" "$app_path"
if [[ $sign_only == true ]]; then
  exit 0
fi

ditto -c -k --keepParent "$app_path" "$notary_archive"
notarize_and_staple "$notary_archive" "$app_path" "$output_directory"
"$project_root/scripts/verify-release-app.sh" "$app_path" --require-notarization

print "Created notarized app: $app_path"
