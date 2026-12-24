-- A period that was stopped after a cutover went wrong (TECHNICAL_SPEC 11.3). It keeps its database, its numbers and its row, it can never
-- be started again, and its dates become free. Without this state no new period could begin before the old plan has run out.
alter table crypto_app.periods drop constraint periods_status_check;
alter table crypto_app.periods add constraint periods_status_check check(status in ('PLANNED','WARMUP','ACTIVE','DRAINING','CLOSED','ARCHIVED','DISCARDED','ABORTED'));
alter table crypto_app.periods drop constraint periods_tstzrange_excl;
alter table crypto_app.periods add constraint periods_tstzrange_excl exclude using gist (tstzrange(warmup_from,drain_end) with &&) where (status not in ('DISCARDED','ABORTED'));
alter table crypto_app.periods add constraint aborted_has_decision check(status<>'ABORTED' or owner_decision is not null);
create or replace function crypto_app.move(name0 text,from0 text,to0 text,note0 text default null) returns text language plpgsql set search_path='' as $$
declare p crypto_app.periods; t timestamptz:=clock_timestamp();
begin
 select * into p from crypto_app.periods where name=name0 for update;
 if not found then raise exception 'PERIOD_UNKNOWN';end if;
 if p.status=to0 then return 'ALREADY_'||to0;end if;
 if p.status<>from0 or (from0,to0) not in (('PLANNED','WARMUP'),('WARMUP','PLANNED'),('WARMUP','ACTIVE'),('ACTIVE','DRAINING'),('DRAINING','CLOSED'),('CLOSED','ARCHIVED'),('PLANNED','DISCARDED'),('ACTIVE','ABORTED'),('DRAINING','ABORTED')) then
 raise exception 'BAD_TRANSITION % -> %',p.status,to0;end if;
 if to0='WARMUP' and (p.prepared_at is null or t<p.warmup_from or t>=p.starts_at) then raise exception 'OUTSIDE_WARMUP';end if;
 if to0='ABORTED' and length(coalesce(note0,''))<10 then raise exception 'DECISION_REQUIRED';end if;
 -- A first scan needs a few minutes; after the start the whole slot plan would no longer be complete.
 if to0='ACTIVE' and t>=p.starts_at+interval '2 minutes' then raise exception 'START_MISSED';end if;
 if to0='DRAINING' and t<p.scan_end then raise exception 'SCANS_NOT_FINISHED';end if;
 update crypto_app.periods set status=to0,changed_at=t where name=name0;
 insert into crypto_app.period_log(name,from_status,to_status,note) values(name0,from0,to0,note0);
 return to0;
end$$;
