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
# The upload is one streamed PUT to the XML API (Transfer-Encoding: chunked), which needs only
# storage.objects.create. `gcloud storage cp` also reads the destination object first, so a
# write-only service account gets a 403 from it. gcloud only hands out the access token.
#
# A failed dump can still leave a short object in the bucket (the upload ends when the pipe
# closes). The log line says which run is good; restore only from a status=ok one.
set -uo pipefail

GCS_PREFIX=${GCS_PREFIX:-}
BACKUP_MIN_BYTES=${BACKUP_MIN_BYTES:-1024}
export PGSSLMODE=${PGSSLMODE:-require}
# Secrets go through the environment and a 0600 file, never the command line, where ps shows them.
export PGPASSWORD=${POSTGRES_PASSWORD:-}
umask 077
stamp=$(date -u +%Y%m%dT%H%M%SZ)
GCS_ENDPOINT=${GCS_ENDPOINT:-https://storage.googleapis.com}
prefix="${GCS_BUCKET:?GCS_BUCKET is not set}${GCS_PREFIX:+/$GCS_PREFIX}"
work=$(mktemp -d)
trap 'rm -rf "$work"' EXIT
failures=0

# The last error line, on one line, with any password in a connection string hidden.
last_error() {
  grep -v '^[[:space:]]*$' "$1" | tail -n 1 | tr -s '[:space:]' ' ' | sed -E 's#://[^@/ ]*@#://***@#g'
}

# upload <bucket/object path>: streams stdin to the object. The token goes in a 0600 header
# file, not on curl's command line.
upload() {
  local token
  token=$(gcloud auth print-access-token 2>> "$work/err") || return 1
  printf 'Authorization: Bearer %s\n' "$token" > "$work/auth"
  curl --silent --show-error --http1.1 --fail-with-body --request PUT --upload-file - \
    --header @"$work/auth" --header "Content-Type: application/octet-stream" \
    --header "Transfer-Encoding: chunked" --output "$work/response" \
    "$GCS_ENDPOINT/$1" 2>> "$work/err"
  local code=$?
  [ "$code" -ne 0 ] && tr -s '[:space:]' ' ' < "$work/response" >> "$work/err"
  return "$code"
}

# backup <name> <bucket/object path> <command...>: runs the command, streams its stdout to the object.
backup() {
  local name=$1 path=$2
  shift 2
  local started=$SECONDS bytes
  : > "$work/err"
  : > "$work/response"

  "$@" 2> "$work/err" | dd bs=1M 2> "$work/dd" | upload "$path"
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
    echo "db_backup status=ok db=$name bytes=$bytes seconds=$((SECONDS - started)) object=gs://$path"
  fi
}

for db in ${POSTGRES_DATABASES:-}; do
  backup "$db" "$prefix/postgres/$db/$db-$stamp.dump" \
    pg_dump --format=custom --no-owner --no-acl --no-password \
      --host="${POSTGRES_HOST:?}" --port="${POSTGRES_PORT:-5432}" --username="${POSTGRES_USER:?}" --dbname="$db"
done

if [ -n "${MONGODB_URI:-}" ]; then
  printf 'uri: "%s"\n' "$MONGODB_URI" > "$work/mongo.yml"
  backup mongo "$prefix/mongo/mongo-$stamp.archive.gz" \
    mongodump --config="$work/mongo.yml" --archive --gzip --quiet
fi

[ "$failures" -eq 0 ]
