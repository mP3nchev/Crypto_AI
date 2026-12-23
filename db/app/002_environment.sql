-- What this server is for, declared once by "period.sh init", and the archive that a restored period came from.
create table crypto_app.environment(
 singleton boolean primary key default true check(singleton),
 kind text not null check(kind in ('isolated','operational')),declared_at timestamptz not null default clock_timestamp()
);
alter table crypto_app.environment enable row level security;
revoke all on crypto_app.environment from public;
-- sha256 of the SHA256SUMS file of the archive set.
alter table crypto_app.periods add column archive_sha text check(archive_sha ~ '^[0-9a-f]{64}$');
alter table crypto_app.periods add constraint restored_has_archive check((origin='restored')=(archive_sha is not null));
