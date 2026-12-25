-- ============================================================================
-- CupidChat — Migration 0005: Encrypted Media Storage & Configurable Retention
-- ============================================================================
-- Default policy (per product decision): photos & videos are stored permanently
-- (expires_at IS NULL when retention hours = 0). If a fork configures a positive
-- retention policy (e.g., PHOTO_VIDEO_EXPIRY_HOURS=48), expires_at is set using
-- trusted backend UTC time and cleaned up by the media-cleanup Edge Function.
-- ============================================================================

create or replace function public.register_media_file_tx(
  p_device_id uuid,
  p_message_id uuid,
  p_storage_path text,
  p_file_type text,
  p_file_size bigint,
  p_retention_hours integer default 0
)
returns table (
  id uuid,
  uploaded_at timestamptz,
  expires_at timestamptz
)
language plpgsql
security definer
set search_path = public
as $$
declare
  v_now timestamptz := timezone('utc', now());
  v_dev public.authorized_devices%rowtype;
  v_msg_space uuid;
  v_expires_at timestamptz;
  v_id uuid;
begin
  select * into v_dev
  from public.authorized_devices
  where id = p_device_id
    and device_status = 'active'
    and revoked_at is null;

  if not found then
    raise exception 'DEVICE_NOT_ACTIVE';
  end if;

  select private_space_id into v_msg_space
  from public.messages
  where id = p_message_id;

  if v_msg_space is null or v_msg_space <> v_dev.private_space_id then
    raise exception 'INVALID_MEDIA_MESSAGE';
  end if;

  if p_storage_path not like (v_dev.private_space_id::text || '/%') then
    raise exception 'INVALID_STORAGE_PATH';
  end if;

  if p_retention_hours is not null and p_retention_hours > 0 then
    v_expires_at := v_now + make_interval(hours => p_retention_hours);
  else
    v_expires_at := null;
  end if;

  insert into public.media_files (
    message_id,
    private_space_id,
    storage_path,
    file_type,
    file_size,
    uploaded_at,
    expires_at,
    deletion_status
  )
  values (
    p_message_id,
    v_dev.private_space_id,
    p_storage_path,
    p_file_type,
    p_file_size,
    v_now,
    v_expires_at,
    'active'
  )
  returning media_files.id into v_id;

  return query select v_id, v_now, v_expires_at;
end;
$$;

revoke all on function public.register_media_file_tx(uuid, uuid, text, text, bigint, integer) from public, anon, authenticated;
grant execute on function public.register_media_file_tx(uuid, uuid, text, text, bigint, integer) to service_role;
