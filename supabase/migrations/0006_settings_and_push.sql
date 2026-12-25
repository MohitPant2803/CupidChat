-- ============================================================================
-- CupidChat — Migration 0006: Narrow Device Label RPC for Settings
-- ============================================================================
-- Lets an active authorized device update ONLY its own `device_label`
-- (max 64 chars) without granting broad UPDATE permissions on authorized_devices.
-- ============================================================================

create or replace function public.update_device_label(p_label text)
returns text
language plpgsql
security definer
set search_path = public
as $$
declare
  v_device_id uuid := public.jwt_device_id();
  v_space_id uuid := public.jwt_space_id();
  v_clean text := trim(coalesce(p_label, ''));
begin
  if v_device_id is null or v_space_id is null then
    raise exception 'UNAUTHORIZED';
  end if;

  if not public.is_active_authorized_device(v_space_id) then
    raise exception 'DEVICE_NOT_ACTIVE';
  end if;

  if char_length(v_clean) < 1 or char_length(v_clean) > 64 then
    raise exception 'INVALID_LABEL';
  end if;

  update public.authorized_devices
  set device_label = v_clean
  where id = v_device_id
    and private_space_id = v_space_id
    and device_status = 'active'
    and revoked_at is null;

  return v_clean;
end;
$$;

revoke all on function public.update_device_label(text) from public, anon;
grant execute on function public.update_device_label(text) to authenticated;
