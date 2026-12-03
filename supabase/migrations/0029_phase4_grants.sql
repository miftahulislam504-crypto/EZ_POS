-- EZ POS - Phase 4 - 0029: privileges for the Phase 4 functions (same rules as 0004, 0012 and 0022) and the daily job.
revoke all on all functions in schema public from public, anon;
grant execute on all functions in schema public to authenticated;
grant usage on schema app to authenticated;
grant execute on all functions in schema app to authenticated;

-- the Edge Functions keep their service-role-only hand-offs (see 0022)
revoke execute on function public.claim_outbox(uuid, integer) from authenticated;
revoke execute on function public.complete_outbox(uuid, text, text, text) from authenticated;

-- The all-business daily upkeep is for the scheduler only. A person runs their own business's version, run_daily_programs().
revoke execute on function app.daily_programs_all() from authenticated;
do $$ begin
  if exists (select 1 from pg_roles where rolname = 'service_role') then
    grant execute on function app.daily_programs_all() to service_role;
  end if;
end $$;

-- Daily at 00:10 UTC (06:10 in Dhaka): expire points, birthday bonuses, expire memberships. Scheduled only when the pg_cron
-- extension is switched on. Without it, a manager can run the same upkeep from Settings, or call run_daily_programs().
do $$ begin
  if exists (select 1 from pg_extension where extname = 'pg_cron') then
    perform cron.schedule('ezpos-daily-programs', '10 0 * * *', 'select app.daily_programs_all()');
  end if;
end $$;
