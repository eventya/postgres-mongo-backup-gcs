# postgres-mongo-backup-gcs

A container that dumps PostgreSQL databases and a MongoDB database on a cron schedule and streams each dump straight to Google Cloud Storage, with nothing written to disk. Eventya v5 production runs it as the Kamal accessory `db-backup` (see `plans/backup-baze-de-date-in-google-cloud.md` in the eventya repo).

Image: [`eventyapublisher/postgres-mongo-backup-gcs`](https://hub.docker.com/r/eventyapublisher/postgres-mongo-backup-gcs). It is a separate image from `postgres-backup-gcs`, which other projects use.

## What it does

At `CRON_SCHEDULE` (UTC):

- every database in `POSTGRES_DATABASES`: `pg_dump --format=custom --no-owner --no-acl` to `gs://$GCS_BUCKET/$GCS_PREFIX/postgres/<db>/<db>-<UTC stamp>.dump`;
- when `MONGODB_URI` is set, the database it names: `mongodump --archive --gzip` to `gs://$GCS_BUCKET/$GCS_PREFIX/mongo/mongo-<UTC stamp>.archive.gz`.

Each dump goes up as one streamed `PUT` to the XML API (`Transfer-Encoding: chunked`), so the service account needs only `storage.objects.create`: `gcloud storage cp` would also read the destination object first and get a 403 from a write-only account. `gcloud` only provides the access token. Retention is the bucket's lifecycle; the container never deletes anything.

Every database gets one line in the container's log:

```
db_backup status=ok db=eventya_db bytes=512345678 seconds=94 object=gs://…
db_backup status=failed db=mongo exit=1,0 error=<last error line, password hidden>
```

A failed database does not stop the others, and the run exits 1. A dump under `BACKUP_MIN_BYTES` counts as failed. A failed dump can still leave a short object in the bucket: restore only from a run whose line says `status=ok`.

The container stops at start, with `db_backup status=failed db=all error=…`, when the Google key is missing or rejected.

## Environment

| Variable | Required | Meaning |
|---|---|---|
| `GCS_CREDENTIALS_JSON` | yes | The service account key: base64 of the JSON file (`base64 < key.json \| tr -d '\n'`), or the JSON itself. Through Kamal it must be base64: Kamal writes secrets to a Docker env file with every backslash doubled, which breaks the key's `private_key`. |
| `GCS_BUCKET` | yes | Bucket name, without `gs://` |
| `GCS_PREFIX` | no | Folder inside the bucket, e.g. `eventya-v5` |
| `CRON_SCHEDULE` | no | Cron expression in UTC (default `0 1 * * *`) |
| `POSTGRES_HOST`, `POSTGRES_PORT`, `POSTGRES_USER`, `POSTGRES_PASSWORD` | for PostgreSQL | Connection (port default `5432`) |
| `POSTGRES_DATABASES` | for PostgreSQL | Databases, separated by spaces |
| `PGSSLMODE` | no | Default `require` |
| `MONGODB_URI` | for MongoDB | Connection string, with the database name |
| `BACKUP_MIN_BYTES` | no | Smallest dump that counts as good (default `1024`) |

Passwords reach `pg_dump` and `mongodump` through the environment and a 0600 file, never the command line.

## Tools

`pg_dump` 18 from PGDG (dumps servers up to 18), `mongodump` from MongoDB's repository, `gcloud` from Google's, on `debian:trixie-slim`.

## Build and publish

From a laptop, with a new version in `VERSION` each time (never `latest`):

```sh
docker build --platform linux/amd64 -t eventyapublisher/postgres-mongo-backup-gcs:$(cat VERSION) .
docker push eventyapublisher/postgres-mongo-backup-gcs:$(cat VERSION)
```

Then change the tag in the project's `config/deploy.production.yml` and reboot the accessory.

## Run by hand

```sh
kamal accessory exec db-backup --reuse "/scripts/backup.sh"
kamal accessory logs db-backup
```

## Restore

```sh
gcloud storage cp gs://<bucket>/<prefix>/postgres/<db>/<file>.dump .
pg_restore --no-owner --no-acl -j 4 -d <target database> <file>.dump

gcloud storage cp gs://<bucket>/<prefix>/mongo/<file>.archive.gz .
mongorestore --uri "<target uri>" --archive=<file>.archive.gz --gzip
```

## License

MIT
