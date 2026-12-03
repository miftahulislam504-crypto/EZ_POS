-- EZ POS - Phase 3 - 0022: privileges for the Phase 3 functions (same rules as 0004 and 0012), plus the delivery
-- hand-off functions that only the service role (the Edge Functions) may call.
revoke all on all functions in schema public from public, anon;
grant execute on all functions in schema public to authenticated;
grant usage on schema app to authenticated;
grant execute on all functions in schema app to authenticated;

revoke execute on function public.claim_outbox(uuid, integer) from authenticated;
revoke execute on function public.complete_outbox(uuid, text, text, text) from authenticated;
do $$ begin
  if exists (select 1 from pg_roles where rolname = 'service_role') then
    grant execute on function public.claim_outbox(uuid, integer) to service_role;
    grant execute on function public.complete_outbox(uuid, text, text, text) to service_role;
  end if;
end $$;
