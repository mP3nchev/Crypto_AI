-- Idea Lab Board: PostgreSQL / Supabase schema
-- Source artifact dac650d1-6ab7-444a-8d9f-b0b1a24ab59d, exported 2026-12-04T19:11:36Z
-- Run 01_schema.sql, then 02_data.sql. Both run inside one transaction each.
begin;

create table raw_documents (
  collection text not null,
  id text not null,
  version integer not null,
  server_updated_at timestamptz not null,
  data jsonb not null,
  primary key (collection, id)
);
comment on table raw_documents is 'Every source document exactly as stored in the Claude artifact database. The normalised tables are derived from this.';

create table users (
  id text primary key,
  display_name text,
  referenced_in text
);

create table ideas (
  id text primary key,
  doc_version integer not null,
  doc_server_updated_at timestamptz not null,
  title text,
  stage text,
  status text,
  pitch text,
  description text,
  market text,
  why_like text,
  worries text,
  unknowns text,
  related text,
  links text,
  customer text,
  problem text,
  how_buy text,
  product text,
  angle text,
  bg_check text,
  sourcing text,
  research text,
  blocker text,
  numbers_notes text,
  verdict text,
  decision text,
  notes text,
  score_note text,
  doc_url text,
  tags text,
  startup text,
  created_at timestamptz,
  created_by text,
  updated_at timestamptz,
  updated_by text
);

create table idea_competitors (
  id text primary key,
  idea_id text not null references ideas(id) on delete cascade,
  position integer not null,
  name text,
  product text,
  country text,
  price text,
  url text,
  notes text
);
create index on idea_competitors (idea_id, position);

create table idea_signals (
  id text primary key,
  idea_id text not null references ideas(id) on delete cascade,
  position integer not null,
  type text,
  note text,
  url text,
  date text
);
create index on idea_signals (idea_id, position);

create table idea_suppliers (
  id text primary key,
  idea_id text not null references ideas(id) on delete cascade,
  position integer not null,
  name text,
  country text,
  moq text,
  unit text,
  sample text,
  url text,
  notes text
);
create index on idea_suppliers (idea_id, position);

create table idea_legal_items (
  id text primary key,
  idea_id text not null references ideas(id) on delete cascade,
  position integer not null,
  done boolean,
  text text,
  notes text
);
create index on idea_legal_items (idea_id, position);

create table idea_tests (
  id text primary key,
  idea_id text not null references ideas(id) on delete cascade,
  position integer not null,
  name text,
  cost text,
  time text,
  pass text,
  result text,
  outcome text
);
create index on idea_tests (idea_id, position);

create table tasks (
  id text primary key,
  scope text not null check (scope in ('idea','general')),
  idea_id text references ideas(id) on delete cascade,
  position integer not null,
  done boolean,
  text text,
  type text,
  prio text,
  who text,
  answer text,
  check ((scope = 'idea' and idea_id is not null) or (scope = 'general' and idea_id is null))
);
create index on tasks (idea_id, position);

create table idea_offers (
  id text primary key,
  idea_id text not null references ideas(id) on delete cascade,
  position integer not null,
  name text,
  price text,
  cost text,
  mkt text,
  notes text
);
create index on idea_offers (idea_id, position);

create table idea_scores (
  id text primary key,
  idea_id text not null references ideas(id) on delete cascade,
  criterion text not null,
  criterion_label text,
  weight integer not null,
  value text,
  evidence text,
  why text
);

create table board_meta (
  id text primary key,
  doc_version integer not null,
  doc_server_updated_at timestamptz not null,
  updated_at timestamptz,
  updated_by text
);

alter table ideas add constraint ideas_created_by_fk foreign key (created_by) references users(id);
alter table ideas add constraint ideas_updated_by_fk foreign key (updated_by) references users(id);
alter table ideas add constraint ideas_stage_chk check (stage is null or stage in ('Spark', 'Research', 'Numbers & feasibility', 'Test', 'Decision'));
alter table ideas add constraint ideas_status_chk check (status is null or status in ('Active', 'Parked', 'Go', 'Dropped'));
alter table idea_scores add constraint idea_scores_unique unique (idea_id, criterion);

-- Score view: same arithmetic as the board (sum of weight * score / 5 over filled criteria;
-- unfilled criteria add 0, and the board then shows "N+ (incomplete)")
create view idea_score_totals as
select i.id as idea_id,
       round(coalesce(sum(s.weight * s.value::numeric / 5) filter (where s.value ~ '^[1-5]$'), 0)) as score_points,
       count(*) filter (where s.value ~ '^[1-5]$') as criteria_scored,
       array_remove(array_agg(case when s.value !~ '^[1-5]$' or s.value is null then s.criterion end), null) as criteria_missing
from ideas i left join idea_scores s on s.idea_id = i.id
group by i.id;

commit;
