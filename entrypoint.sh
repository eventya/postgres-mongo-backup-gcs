#!/bin/bash
# Writes the Google key from the environment to a file, checks it, and starts cron with the
# backup at CRON_SCHEDULE. Cron is PID 1, so the backup's output, sent to /proc/1/fd/1,
# lands in the container's log (docker logs).
set -euo pipefail

for name in GCS_CREDENTIALS_JSON GCS_BUCKET CRON_SCHEDULE; do
  if [ -z "${!name:-}" ]; then
    echo "db_backup status=failed db=all error=missing_$name" >&2
    exit 1
  fi
done

umask 077
mkdir -p /secrets
# The key as JSON, or base64 of the JSON. Through Kamal it has to be base64: Kamal writes the
# secrets to a Docker env file with every backslash doubled, which breaks the "\n" escapes of
# the key's private_key.
case "$GCS_CREDENTIALS_JSON" in
  "{"*) printf '%s' "$GCS_CREDENTIALS_JSON" > /secrets/gcs.json ;;
  *)
    if ! printf '%s' "$GCS_CREDENTIALS_JSON" | base64 -d > /secrets/gcs.json 2> /dev/null; then
      echo "db_backup status=failed db=all error=GCS_CREDENTIALS_JSON_is_neither_json_nor_base64" >&2
      exit 1
    fi
    ;;
esac
# gcloud would write a log file under /root/.config/gcloud/logs on every call, kept in the
# container until it is recreated. Its errors go to stderr, which is enough.
gcloud config set core/disable_file_logging true --quiet 2> /dev/null
if ! gcloud auth activate-service-account --key-file=/secrets/gcs.json --quiet; then
  echo "db_backup status=failed db=all error=google_credentials_rejected" >&2
  exit 1
fi

# Cron starts jobs with an empty environment: hand them the variables backup.sh reads.
# The key itself stays out; gcloud keeps the activated account in /root/.config/gcloud.
# GCS_BUCKET is always there, so declare never runs without names (it would print everything).
# shellcheck disable=SC2046 # one word per variable name, which never holds a space
declare -px GCS_BUCKET $(compgen -e | grep -E '^(POSTGRES_|PG|MONGODB_URI$|GCS_PREFIX$|BACKUP_)' || true) > /scripts/env

# bash, because /scripts/env is written by bash's declare; flock skips a run while one is going.
printf 'SHELL=/bin/bash\n%s . /scripts/env; flock -n /tmp/backup.lock /scripts/backup.sh >> /proc/1/fd/1 2>&1\n' \
  "$CRON_SCHEDULE" | crontab -

echo "Starting cron with schedule: $CRON_SCHEDULE (UTC)"
exec cron -f
