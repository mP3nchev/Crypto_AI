-- Adapter to the new system: the functions that the API will call.
\set ON_ERROR_STOP on
create schema rpc;
create function rpc.control(p jsonb) returns jsonb language sql as $$select api.control(jsonb_build_object('p',p))$$;
create function rpc.receipts(k text) returns jsonb language sql as 'select api.receipts(k)';
create function rpc.report(a jsonb) returns jsonb language sql as $$select api.report(a->>0,a->>1,a->>2,a->>3,(a->>4)::date,(a->>5)::date,a->>6,a->>7,(a->>8)::int,a->>9)$$;
create function rpc.skip_report() returns jsonb language sql as 'select api.skip_report()';
create function rpc.slot() returns timestamptz language sql as $$select date_trunc('hour',tclock.now(),'UTC')+interval '10 minutes'$$;
create function rpc.skip_hour(mode text) returns jsonb language plpgsql as $$
declare g jsonb; r jsonb;
begin
 g:=api.skip_begin(rpc.slot());
 if g->>'status'<>'PLANNED' then return g;end if;
 if jsonb_array_length(g->'targets')>0 then
 if mode='abandon' then return jsonb_build_object('targets',g->'targets');end if;
 update tclock.t set ts=ts+interval '100 seconds';
 end if;
 r:=api.skip_finish(jsonb_build_object('job',g->>'job','pages',t.pages(g->'targets',mode)));
 return jsonb_build_object('targets',g->'targets','result',r);
end$$;
