#!/bin/bash
#
# Deploy hook for acme.sh: loads a renewed certificate into an Epson device
# and verifies that the device really presents it afterwards.
#
# Why the extra verification: the upload script can only recognise the device's
# confirmation message when Web Config is set to English. This hook does not
# rely on that message. It compares the serial number of the certificate file
# with the serial number the device presents after its network restart.
#
# The device is briefly unreachable while it restarts its network service, for
# example right after an earlier upload. The hook therefore waits until the
# device answers before it uploads, and tries the upload a second time if the
# first attempt fails. It never tries more than twice, so that a wrong password
# cannot lock the device.
#
# Result: on success one line in the log and nothing else; on failure the
# reason on stderr, one mail (if EPSON_MAILTO is set) and exit code 1.
#
# Settings are read from an environment file, see epson-cert.env.example.
# Register with acme.sh once:
#   acme.sh --install-cert -d printer.example.com --reloadcmd "/opt/scripts/epson-deploy.sh"

set -u

ENV_FILE="${EPSON_ENV_FILE:-/root/.epson-cert.env}"
if [ ! -r "$ENV_FILE" ]; then
  echo "ERROR: settings file $ENV_FILE not found or not readable" >&2
  exit 1
fi
# shellcheck source=/dev/null
. "$ENV_FILE"

HOST="${EPSON_HOST:?EPSON_HOST is not set in $ENV_FILE}"
CERT_DIR="${EPSON_CERT_DIR:-$HOME/.acme.sh/$HOST}"
UPLOAD_SCRIPT="${EPSON_UPLOAD_SCRIPT:-/opt/epson-upload-certificate/epson_upload_certificate.py}"
LOG="${EPSON_LOG:-/var/log/epson-deploy.log}"
WAIT_SECONDS="${EPSON_WAIT_SECONDS:-300}"
MAILTO="${EPSON_MAILTO:-}"
MAILDOMAIN=$(hostname -d 2>/dev/null)
MAILFROM="${EPSON_MAILFROM:-epson-cert@${MAILDOMAIN:-localhost}}"
EXTRA_ARGS="${EPSON_UPLOAD_ARGS:-}"
FORCE_UPLOAD="${EPSON_FORCE_UPLOAD:-0}"
POLL_SECONDS=10

report_failure() {
  # $1 = one-line summary, $2 = details
  echo "$(date '+%F %T') ERROR: $1" >> "$LOG"
  echo "ERROR: $1" >&2
  echo "Details: $2" >&2
  if [ -n "$MAILTO" ] && [ -x /usr/sbin/sendmail ]; then
    printf 'From: Epson certificate <%s>\nTo: %s\nSubject: [Error] Certificate not loaded into Epson device %s\n\n%s\n\nDetails:\n%s\n\nRetry by hand: %s\n' \
      "$MAILFROM" "$MAILTO" "$HOST" "$1" "$2" "$0" | /usr/sbin/sendmail -f "$MAILFROM" -t
  fi
  exit 1
}

presented_serial() {
  echo | timeout 10 openssl s_client -connect "$HOST:443" -servername "$HOST" 2>/dev/null \
    | openssl x509 -noout -serial 2>/dev/null
}

# Waits until the device answers on port 443. Sets HAVE to the serial number it
# presents. Returns 1 if the device did not answer within WAIT_SECONDS.
wait_for_device() {
  local elapsed=0
  while :; do
    HAVE=$(presented_serial)
    [ -n "$HAVE" ] && return 0
    [ "$elapsed" -ge "$WAIT_SECONDS" ] && return 1
    sleep "$POLL_SECONDS"
    elapsed=$((elapsed + POLL_SECONDS))
  done
}

upload() {
  # shellcheck disable=SC2086
  OUT=$(python3 "$UPLOAD_SCRIPT" --url "https://$HOST" \
    --cert "$CERT_DIR/fullchain.cer" --key "$CERT_DIR/$HOST.key" $EXTRA_ARGS 2>&1)
}

WANT=$(openssl x509 -in "$CERT_DIR/$HOST.cer" -noout -serial 2>/dev/null)
[ -n "$WANT" ] || report_failure "Certificate file not readable." "$CERT_DIR/$HOST.cer"

HAVE=""
wait_for_device \
  || report_failure "The device does not answer on port 443." "waited $WAIT_SECONDS seconds for $HOST"

if [ "$HAVE" = "$WANT" ] && [ "$FORCE_UPLOAD" != "1" ]; then
  echo "$(date '+%F %T') OK: $HOST already presents $WANT, nothing uploaded" >> "$LOG"
  echo "Epson device already presents this certificate ($WANT); nothing uploaded."
  exit 0
fi

OUT=""
if ! upload; then
  FIRST_ERROR=$OUT
  echo "$(date '+%F %T') WARNING: first upload attempt failed, trying once more" >> "$LOG"
  sleep "$POLL_SECONDS"
  wait_for_device \
    || report_failure "The device stopped answering after a failed upload." "$FIRST_ERROR"
  if [ "$HAVE" != "$WANT" ]; then
    upload || report_failure "The upload script reported an error (two attempts)." "$OUT"
  fi
fi

# The device restarts its network service after the upload. Poll until it
# presents the new certificate.
ELAPSED=0
while [ "$ELAPSED" -lt "$WAIT_SECONDS" ]; do
  sleep "$POLL_SECONDS"
  ELAPSED=$((ELAPSED + POLL_SECONDS))
  HAVE=$(presented_serial)
  if [ "$HAVE" = "$WANT" ]; then
    echo "$(date '+%F %T') OK: $HOST presents $WANT" >> "$LOG"
    echo "Epson certificate loaded and verified ($WANT)."
    exit 0
  fi
done

report_failure "The device does not present the new certificate after $WAIT_SECONDS seconds." \
  "expected: $WANT / device: ${HAVE:-no answer}"
