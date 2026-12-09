FROM debian:trixie-slim

# pg_dump comes from the PostgreSQL project's repository (PGDG): client 18 dumps every server
# up to 18, so an upgrade of the cluster (16 today) does not break the backup.
# mongodump comes from MongoDB's own repository (bookworm build: Go binaries, they run on trixie).
# gcloud comes from Google's repository. Every key goes in a signed-by keyring, no apt-key.
RUN apt-get update \
 && apt-get install -y --no-install-recommends ca-certificates curl gnupg cron \
 && curl -fsSL https://www.postgresql.org/media/keys/ACCC4CF8.asc \
      | gpg --dearmor -o /usr/share/keyrings/pgdg.gpg \
 && echo "deb [signed-by=/usr/share/keyrings/pgdg.gpg] https://apt.postgresql.org/pub/repos/apt trixie-pgdg main" \
      > /etc/apt/sources.list.d/pgdg.list \
 && curl -fsSL https://packages.cloud.google.com/apt/doc/apt-key.gpg \
      | gpg --dearmor -o /usr/share/keyrings/cloud.google.gpg \
 && echo "deb [signed-by=/usr/share/keyrings/cloud.google.gpg] https://packages.cloud.google.com/apt cloud-sdk main" \
      > /etc/apt/sources.list.d/google-cloud-sdk.list \
 && curl -fsSL https://pgp.mongodb.com/server-8.0.asc \
      | gpg --dearmor -o /usr/share/keyrings/mongodb-server-8.0.gpg \
 && echo "deb [signed-by=/usr/share/keyrings/mongodb-server-8.0.gpg] https://repo.mongodb.org/apt/debian bookworm/mongodb-org/8.0 main" \
      > /etc/apt/sources.list.d/mongodb-org-8.0.list \
 && apt-get update \
 && apt-get install -y --no-install-recommends postgresql-client-18 google-cloud-cli mongodb-database-tools \
 && apt-get purge -y gnupg && apt-get autoremove -y \
 && rm -rf /var/lib/apt/lists/*

COPY backup.sh entrypoint.sh /scripts/
RUN chmod 0755 /scripts/backup.sh /scripts/entrypoint.sh

# UTC, like the container's clock: 01:00 is 03:00 or 04:00 in Bucharest.
ENV CRON_SCHEDULE="0 1 * * *"

CMD ["/scripts/entrypoint.sh"]
