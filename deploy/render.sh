#!/usr/bin/env bash
# Fills in the student settings from deploy/settings.env and prints the result.
#
#   deploy/render.sh <file>        render one file
#   ... | deploy/render.sh         render stdin (e.g. the output of kubectl kustomize)
#
# Examples (repo root):
#   kubectl kustomize deploy/monitoring/objects/ | deploy/render.sh | kubectl apply -f -
#   deploy/render.sh deploy/loadtest/k6-smoke.yaml | kubectl apply -f -
#   deploy/render.sh deploy/monitoring/kps-values.yaml      # see the values Helm gets
#
# Replaced (exact text, nothing else in the files changes):
#   ${DOMAIN}            e.g. example.com
#   ${ALERT_EMAIL_FROM}  e.g. alerts@gmail.com (also the SMTP login)
#   ${ALERT_EMAIL_TO}    e.g. you@example.com
set -euo pipefail

SETTINGS="$(dirname "$0")/settings.env"
[ -r "$SETTINGS" ] || { echo "ERROR: $SETTINGS not found" >&2; exit 1; }

DOMAIN_RE='^([a-z0-9]([a-z0-9-]*[a-z0-9])?\.)+[a-z]{2,}$'
EMAIL_RE='^[A-Za-z0-9._%+-]+@([A-Za-z0-9]([A-Za-z0-9-]*[A-Za-z0-9])?\.)+[A-Za-z]{2,}$'

# Reads KEY= from settings.env without running the file as shell code, checks the format.
setting() {
  local key="$1" re="$2" example="$3" val
  val="$(sed -n "s/^$key=//p" "$SETTINGS" | tail -n1 | tr -d '\r')"
  if ! printf '%s' "$val" | grep -Eq "$re"; then
    echo "ERROR: $SETTINGS: $key='$val' is not valid (expected e.g. $key=$example)" >&2
    exit 1
  fi
  printf '%s' "$val"
}

DOMAIN="$(setting DOMAIN "$DOMAIN_RE" example.com)"
ALERT_EMAIL_FROM="$(setting ALERT_EMAIL_FROM "$EMAIL_RE" alerts@gmail.com)"
ALERT_EMAIL_TO="$(setting ALERT_EMAIL_TO "$EMAIL_RE" you@example.com)"

# The formats above allow no / & \ characters, so the values are safe in sed.
sed -e "s/\${DOMAIN}/$DOMAIN/g" \
    -e "s/\${ALERT_EMAIL_FROM}/$ALERT_EMAIL_FROM/g" \
    -e "s/\${ALERT_EMAIL_TO}/$ALERT_EMAIL_TO/g" \
    "${1:--}"
