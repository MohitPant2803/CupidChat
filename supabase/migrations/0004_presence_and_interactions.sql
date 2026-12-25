-- ============================================================================
-- CupidChat — Migration 0004: Presence Last-Seen RPC & Reactions Hardening
-- ============================================================================
-- Allows an active authorized device to update ONLY its own `last_seen_at`
-- timestamp without granting broad UPDATE permissions on `authorized_devices`.
-- ============================================================================

create or replace function public.touch_last_seen()
returns timestamptz
language plpgsql
security definer
set search_path = public
as $$
declare
  v_now timestamptz := timezone('utc', now());
  v_device_id uuid := public.jwt_device_id();
  v_space_id uuid := public.jwt_space_id();
begin
  if v_device_id is null or v_space_id is null then
    raise exception 'UNAUTHORIZED';
  end if;

  if not public.is_active_authorized_device(v_space_id) then
    raise exception 'DEVICE_NOT_ACTIVE';
  end if;

  update public.authorized_devices
  set last_seen_at = v_now
  where id = v_device_id
    and private_space_id = v_space_id
    and device_status = 'active'
    and revoked_at is null;

  return v_now;
end;
$$;

revoke all on function public.touch_last_seen() from public, anon;
grant execute on function public.touch_last_seen() to authenticated;

-- Ensure REPLICA IDENTITY FULL on message_reactions so Realtime DELETE payloads
-- include `message_id` and `device_id` for immediate removal on both clients.
alter table public.message_reactions replica identity full;
