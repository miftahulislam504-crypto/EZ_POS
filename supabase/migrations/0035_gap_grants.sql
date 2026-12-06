-- EZ POS - Gap pass - 0035: privileges for the functions added in 0030 to 0034 (same rules as 0004, 0012, 0022 and 0029).
revoke all on all functions in schema public from public, anon;
grant execute on all functions in schema public to authenticated;
grant usage on schema app to authenticated;
grant execute on all functions in schema app to authenticated;

-- Existing hand-offs for the Edge Functions stay service-role only (0022).
revoke execute on function public.claim_outbox(uuid, integer) from authenticated;
revoke execute on function public.complete_outbox(uuid, text, text, text) from authenticated;

-- The only things a person who is not signed in may run. Each answers for the single link token it is given and nothing else.
grant execute on function public.portal_data(text) to anon;
grant execute on function public.payment_link_public(text) to anon;
grant execute on function public.submit_payment_claim(text, text, text, text) to anon;

-- Service role only: the gateway webhook, the shop API and the push sender.
revoke execute on function public.settle_payment_link_system(text, text, text, numeric) from authenticated;
revoke execute on function public.channel_catalog(text, integer, integer) from authenticated;
revoke execute on function public.channel_import_order(text, jsonb) from authenticated;
revoke execute on function public.push_targets(uuid) from authenticated;
revoke execute on function public.push_record(uuid, uuid, text, text) from authenticated;
revoke execute on function public.push_pending(integer) from authenticated;

-- Helpers that run work as the business owner, and the all-business schedulers, are never for a signed-in person.
revoke execute on function app.impersonate_owner(uuid) from authenticated;
revoke execute on function app.restore_identity(text[]) from authenticated;
revoke execute on function app.run_as_owner(uuid, text) from authenticated;
revoke execute on function app.run_business_jobs(uuid, text) from authenticated;
revoke execute on function app.run_daily_all() from authenticated;
revoke execute on function app.run_hourly_all() from authenticated;
revoke execute on function app.daily_programs_all() from authenticated;
revoke execute on function app.channel_by_key(text) from authenticated;
revoke execute on function app.settle_payment_link(uuid, uuid, text) from authenticated;

do $$ begin
  if exists (select 1 from pg_roles where rolname = 'service_role') then
    grant execute on function public.claim_outbox(uuid, integer) to service_role;
    grant execute on function public.complete_outbox(uuid, text, text, text) to service_role;
    grant execute on function public.settle_payment_link_system(text, text, text, numeric) to service_role;
    grant execute on function public.channel_catalog(text, integer, integer) to service_role;
    grant execute on function public.channel_import_order(text, jsonb) to service_role;
    grant execute on function public.push_targets(uuid) to service_role;
    grant execute on function public.push_record(uuid, uuid, text, text) to service_role;
    grant execute on function public.push_pending(integer) to service_role;
    grant execute on function app.run_daily_all() to service_role;
    grant execute on function app.run_hourly_all() to service_role;
    grant execute on function app.daily_programs_all() to service_role;
    grant select on public.integration_secrets to service_role;
  end if;
end $$;
