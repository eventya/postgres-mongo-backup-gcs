#!/bin/bash
# Dumps each PostgreSQL database in POSTGRES_DATABASES (pg_dump -Fc) and, when MONGODB_URI is
# set, the MongoDB database it names (mongodump --archive --gzip), streaming each one straight
# to gs://$GCS_BUCKET/$GCS_PREFIX/..., with nothing written to disk.
#
# For every database it prints one line that the monitoring reads:
#   db_backup status=ok db=<name> bytes=<n> seconds=<n> object=gs://...
#   db_backup status=failed db=<name> error=<last error line>
# A failed database does not stop the others; the script exits 1 if any failed.
#
# A failed dump can still leave a short object in the bucket (gcloud finishes the upload when
# the pipe closes). The log line says which run is good; restore only from a status=ok one.
set -uo pipefail

GCS_PREFIX=${GCS_PREFIX:-}
BACKUP_MIN_BYTES=${BACKUP_MIN_BYTES:-1024}
export PGSSLMODE=${PGSSLMODE:-require}
# Secrets go through the environment and a 0600 file, never the command line, where ps shows them.
export PGPASSWORD=${POSTGRES_PASSWORD:-}
umask 077
stamp=$(date -u +%Y%m%dT%H%M%SZ)
base="gs://${GCS_BUCKET:?GCS_BUCKET is not set}${GCS_PREFIX:+/$GCS_PREFIX}"
work=$(mktemp -d)
trap 'rm -rf "$work"' EXIT
failures=0

# The last error line, on one line, with any password in a connection string hidden.
last_error() {
  grep -v '^[[:space:]]*$' "$1" | tail -n 1 | tr -s '[:space:]' ' ' | sed -E 's#://[^@/ ]*@#://***@#g'
}

# backup <name> <object> <command...>: runs the command, streams its stdout to the object.
backup() {
  local name=$1 object=$2
  shift 2
  local started=$SECONDS bytes
  : > "$work/err"

  "$@" 2> "$work/err" | dd bs=1M 2> "$work/dd" | gcloud storage cp - "$object" --quiet 2>> "$work/err"
  local codes=("${PIPESTATUS[@]}")
  bytes=$(grep -oE '^[0-9]+ bytes' "$work/dd" | cut -d' ' -f1)
  bytes=${bytes:-0}

  if [ "${codes[0]}" -ne 0 ] || [ "${codes[1]}" -ne 0 ] || [ "${codes[2]}" -ne 0 ]; then
    echo "db_backup status=failed db=$name exit=${codes[0]},${codes[2]} error=$(last_error "$work/err")"
    failures=$((failures + 1))
  elif [ "$bytes" -lt "$BACKUP_MIN_BYTES" ]; then
    echo "db_backup status=failed db=$name bytes=$bytes error=dump_smaller_than_${BACKUP_MIN_BYTES}_bytes"
    failures=$((failures + 1))
  else
    echo "db_backup status=ok db=$name bytes=$bytes seconds=$((SECONDS - started)) object=$object"
  fi
}

for db in ${POSTGRES_DATABASES:-}; do
  backup "$db" "$base/postgres/$db/$db-$stamp.dump" \
    pg_dump --format=custom --no-owner --no-acl --no-password \
      --host="${POSTGRES_HOST:?}" --port="${POSTGRES_PORT:-5432}" --username="${POSTGRES_USER:?}" --dbname="$db"
done

if [ -n "${MONGODB_URI:-}" ]; then
  printf 'uri: "%s"\n' "$MONGODB_URI" > "$work/mongo.yml"
  backup mongo "$base/mongo/mongo-$stamp.archive.gz" \
    mongodump --config="$work/mongo.yml" --archive --gzip --quiet
fi

[ "$failures" -eq 0 ]
