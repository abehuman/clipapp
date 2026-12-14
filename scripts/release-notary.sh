# Shared by the app and disk-image release scripts.

require_notary_credentials() {
  if [[ -n ${CLIPAPP_ASC_PROFILE:-} ]]; then
    if ! command -v asc >/dev/null; then
      print -u2 'The asc CLI is required when CLIPAPP_ASC_PROFILE is set.'
      return 78
    fi
    return 0
  fi

  local variable_name
  for variable_name in APP_STORE_CONNECT_API_KEY_ID APP_STORE_CONNECT_API_ISSUER_ID APP_STORE_CONNECT_API_KEY_PATH; do
    if [[ -z ${(P)variable_name:-} ]]; then
      print -u2 "Set $variable_name for notarytool, or set CLIPAPP_ASC_PROFILE for local asc authentication."
      return 78
    fi
  done

  if [[ ! -f $APP_STORE_CONNECT_API_KEY_PATH ]]; then
    print -u2 "App Store Connect API key was not found: $APP_STORE_CONNECT_API_KEY_PATH"
    return 66
  fi
}

notarize_and_staple() {
  local artifact=$1 staple_target=$2 diagnostics_directory=$3
  local notary_result=$diagnostics_directory/notary-result.json
  local notary_log=$diagnostics_directory/notary-log.json
  local status_key id_key notary_status submission_id log_url
  local submit_status=0
  local -a notarytool_auth

  if [[ -n ${CLIPAPP_ASC_PROFILE:-} ]]; then
    status_key=data.attributes.status
    id_key=data.id
    asc --profile "$CLIPAPP_ASC_PROFILE" --strict-auth notarization submit \
      --file "$artifact" --wait --timeout 30m --output json > "$notary_result" || submit_status=$?
  else
    status_key=status
    id_key=id
    notarytool_auth=(
      --key "$APP_STORE_CONNECT_API_KEY_PATH"
      --key-id "$APP_STORE_CONNECT_API_KEY_ID"
      --issuer "$APP_STORE_CONNECT_API_ISSUER_ID"
    )
    xcrun notarytool submit "$artifact" "${notarytool_auth[@]}" \
      --wait --timeout 30m --output-format json > "$notary_result" || submit_status=$?
  fi

  notary_status=$(/usr/bin/plutil -extract "$status_key" raw -o - "$notary_result" 2>/dev/null || true)
  submission_id=$(/usr/bin/plutil -extract "$id_key" raw -o - "$notary_result" 2>/dev/null || true)
  if (( submit_status != 0 )) || [[ $notary_status != Accepted ]]; then
    print -u2 "Apple notarization failed for ${artifact:t}: ${notary_status:-unknown} (submission: ${submission_id:-unavailable})"
    if [[ -n $submission_id && ( $notary_status == Invalid || $notary_status == Rejected ) ]]; then
      if [[ -n ${CLIPAPP_ASC_PROFILE:-} ]]; then
        log_url=$(asc --profile "$CLIPAPP_ASC_PROFILE" --strict-auth notarization log \
          --id "$submission_id" --output json | \
          /usr/bin/plutil -extract data.attributes.developerLogUrl raw -o - - 2>/dev/null) || log_url=
        if [[ -n $log_url ]]; then
          curl --fail --proto '=https' --silent --max-time 30 \
            --output "$notary_log" "$log_url" || true
        fi
      else
        xcrun notarytool log "$submission_id" "${notarytool_auth[@]}" "$notary_log" || true
      fi
      if [[ -s $notary_log ]]; then
        /usr/bin/plutil -extract issues json -o - "$notary_log" >&2 || true
      fi
    fi
    return 1
  fi

  print "Apple notarization accepted ${artifact:t} (submission: $submission_id)"
  xcrun stapler staple "$staple_target"
}
