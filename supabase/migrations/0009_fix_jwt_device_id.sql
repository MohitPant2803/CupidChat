-- ============================================================================
-- CupidChat — Migration 0009: Fix jwt_device_id() for Modern PostgREST
-- ============================================================================
-- Caught by live E2E testing on CupidChat (xuqlynmwdfvtwhihztfr):
-- Modern PostgREST sets `request.jwt.claims` (JSON) instead of individual
-- `request.jwt.claim.sub` GUCs, causing `jwt_device_id()` to return NULL.
-- ============================================================================

create or replace function public.jwt_device_id()
returns uuid
language sql
stable
as $$
  select nullif(
    coalesce(
      nullif(current_setting('request.jwt.claims', true), '')::jsonb ->> 'sub',
      current_setting('request.jwt.claim.sub', true)
    ),
    ''
  )::uuid;
$$;

create or replace function public.jwt_space_id()
returns uuid
language sql
stable
as $$
  select nullif(
    coalesce(nullif(current_setting('request.jwt.claims', true), ''), '{}')::jsonb ->> 'private_space_id',
    ''
  )::uuid;
$$;

create or replace function public.jwt_auth_epoch()
returns integer
language sql
stable
as $$
  select nullif(
    coalesce(nullif(current_setting('request.jwt.claims', true), ''), '{}')::jsonb ->> 'auth_epoch',
    ''
  )::integer;
$$;

-- Also ensure execute grants on all JWT helper functions for authenticated.
grant execute on function public.jwt_device_id() to authenticated;
grant execute on function public.jwt_space_id() to authenticated;
grant execute on function public.jwt_auth_epoch() to authenticated;
