-- Idea Lab: shared document store, two-person access, live updates.
begin;

-- Who may use the board. Add the two emails (see seed_members.sql).
create table allowed_emails (email text primary key check (email = lower(email)));
alter table allowed_emails enable row level security;  -- no policies: only security-definer functions read it

create function is_member() returns boolean
language sql stable security definer set search_path = public as $$
  select exists (select 1 from allowed_emails where email = lower(auth.jwt() ->> 'email'));
$$;

-- Same shape as the Claude artifact database: collection/id + jsonb document.
create table documents (
  collection text not null,
  id text not null,
  version integer not null default 1,
  server_updated_at timestamptz not null default now(),
  data jsonb not null,
  primary key (collection, id)
);
alter table documents enable row level security;
create policy members_all on documents for all to authenticated using (is_member()) with check (is_member());

create function documents_touch() returns trigger language plpgsql as $$
begin new.version := old.version + 1; new.server_updated_at := now(); return new; end $$;
create trigger documents_touch before update on documents for each row execute function documents_touch();

-- Whole-document write (create / replace)
create function doc_set(c text, i text, d jsonb) returns void language sql as $$
  insert into documents (collection, id, data) values (c, i, d)
  on conflict (collection, id) do update set data = excluded.data;
$$;
-- Top-level merge (what the board's update() relies on); atomic, so two people editing different fields don't clash
create function doc_patch(c text, i text, p jsonb) returns void language plpgsql as $$
begin
  update documents set data = data || p where collection = c and id = i;
  if not found then raise exception 'document % / % not found', c, i using errcode = 'P0002'; end if;
end $$;

-- Display names for "last edited by"
create table profiles (id uuid primary key references auth.users on delete cascade, name text);
alter table profiles enable row level security;
create policy members_read on profiles for select to authenticated using (is_member());
create policy own_update on profiles for update to authenticated using (id = auth.uid()) with check (id = auth.uid());
create function handle_new_user() returns trigger language plpgsql security definer set search_path = public as $$
begin insert into profiles (id, name) values (new.id, split_part(new.email, '@', 1)) on conflict do nothing; return new; end $$;
create trigger on_auth_user_created after insert on auth.users for each row execute function handle_new_user();
insert into profiles (id, name) select id, split_part(email, '@', 1) from auth.users on conflict do nothing;

-- Live updates
alter publication supabase_realtime add table documents;

commit;
