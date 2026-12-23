-- The twin works without the API and writes down every call, its moment, its answer and its error.
\set ON_ERROR_STOP on
create table t.rec(n bigint generated always as identity,at timestamptz not null,step text not null,route text not null,body text not null,r text,sqlstate0 text,message text);
create or replace function t.call(step text,p jsonb) returns jsonb language plpgsql as $$
declare r jsonb; c text; m text; t0 timestamptz:=tclock.now();
begin
 begin r:=api.control(jsonb_build_object('p',p));exception when others then c:=sqlstate;m:=sqlerrm;r:=jsonb_build_object('error',c,'message',m);end;
 insert into t.rec(at,step,route,body,r,sqlstate0,message) values(t0,step,'control',jsonb_build_object('p',p)::text,case when c is null then r::text end,c,m);
 return r;
end$$;
create or replace function rpc.receipts(k text) returns jsonb language plpgsql as $$
declare r jsonb:=api.receipts(k);
begin insert into t.rec(at,step,route,body,r) values(tclock.now(),'receipts','receipts',k,r::text);return r;end$$;
create or replace function rpc.skip_hour(mode text) returns jsonb language plpgsql as $$
declare g jsonb; r jsonb; b jsonb;
begin
 g:=api.skip_begin(rpc.slot());
 insert into t.rec(at,step,route,body,r) values(tclock.now(),'skip begin','skip/begin',jsonb_build_object('scheduled_for',rpc.slot())::text,g::text);
 if g->>'status'<>'PLANNED' then return g;end if;
 if jsonb_array_length(g->'targets')>0 then
 if mode='abandon' then return g;end if;
 update tclock.t set ts=ts+interval '100 seconds';
 end if;
 b:=jsonb_build_object('job',g->>'job','pages',t.pages(g->'targets',mode));
 r:=api.skip_finish(b);
 insert into t.rec(at,step,route,body,r) values(tclock.now(),'skip finish','skip/finish',b::text,r::text);
 return r;
end$$;
