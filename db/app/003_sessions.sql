-- Sessions of the Dashboard. Only the sha256 of a token is kept. A session ends after 12 hours without a request and after 7 days in any case.
create table crypto_app.sessions(
 token_hash bytea primary key check(length(token_hash)=32),
 login_hash bytea not null check(length(login_hash)=32), -- of the login file: a new password ends every older session
 created_at timestamptz not null default clock_timestamp(),seen_at timestamptz not null default clock_timestamp()
);
alter table crypto_app.sessions enable row level security;
create function crypto_app.session_ends(created timestamptz,seen timestamptz) returns timestamptz language sql immutable set search_path='' as $$
 select least(seen+interval '12 hours',created+interval '7 days')
$$;
create function crypto_app.session_open(token bytea,login bytea) returns void language sql security definer set search_path='' as $$
 delete from crypto_app.sessions where crypto_app.session_ends(created_at,seen_at)<=clock_timestamp();
 insert into crypto_app.sessions(token_hash,login_hash) values(token,login);
$$;
-- The end of the session, or null when there is none. A request counts as activity; the row is written at most once a minute.
create function crypto_app.session_read(token bytea,login bytea) returns text language plpgsql security definer set search_path='' set timezone='UTC' as $$
declare s crypto_app.sessions; t timestamptz:=clock_timestamp();
begin
 select * into s from crypto_app.sessions where token_hash=token and login_hash=login;
 if not found or crypto_app.session_ends(s.created_at,s.seen_at)<=t then return null;end if;
 if s.seen_at<t-interval '1 minute' then update crypto_app.sessions set seen_at=t where token_hash=token;s.seen_at:=t;end if;
 return to_char(crypto_app.session_ends(s.created_at,s.seen_at),'YYYY-MM-DD"T"HH24:MI:SS"Z"');
end$$;
create function crypto_app.session_close(token bytea) returns void language sql security definer set search_path='' as $$
 delete from crypto_app.sessions where token_hash=token
$$;
revoke all on crypto_app.sessions from public;
revoke all on function crypto_app.session_ends(timestamptz,timestamptz),crypto_app.session_open(bytea,bytea),crypto_app.session_read(bytea,bytea),crypto_app.session_close(bytea) from public;
grant execute on function crypto_app.session_open(bytea,bytea),crypto_app.session_read(bytea,bytea),crypto_app.session_close(bytea) to crypto_report;
