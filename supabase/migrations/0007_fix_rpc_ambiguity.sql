-- ============================================================================
-- CupidChat — Migration 0007: Fix PL/pgSQL Output-Variable Name Collisions
-- ============================================================================
-- Caught by live E2E testing against CupidChat production:
-- `returns table (private_space_id, participant_slot, auth_epoch, ...)` creates
-- implicit PL/pgSQL variables that collide with unqualified column references.
-- Fixed by qualifying table aliases everywhere + `#variable_conflict use_column`.
-- ============================================================================

create or replace function public.claim_invitation_tx(
  p_code_verifier text,
  p_public_key text,
  p_e2ee_public_key text,
  p_device_label text,
  p_recovery_lookup_id text,
  p_recovery_verifier text,
  p_encrypted_key_bundle text default null
)
returns table (
  private_space_id uuid,
  device_id uuid,
  participant_slot text,
  auth_epoch integer,
  purpose text,
  space_status text,
  peer_connected boolean
)
language plpgsql
security definer
set search_path = public
as $$
#variable_conflict use_column
declare
  v_now timestamptz := timezone('utc', now());
  v_inv public.invitations%rowtype;
  v_space public.private_spaces%rowtype;
  v_existing_epoch integer := 0;
  v_new_epoch integer := 1;
  v_new_device_id uuid;
  v_other_slot text;
  v_peer_connected boolean;
begin
  select i.* into v_inv
  from public.invitations i
  where i.code_verifier = p_code_verifier
  for update;

  if not found then
    raise exception 'INVALID_INVITATION';
  end if;

  if v_inv.used_at is not null then
    raise exception 'INVITATION_ALREADY_USED';
  end if;

  if v_inv.expires_at <= v_now then
    raise exception 'INVITATION_EXPIRED';
  end if;

  select s.* into v_space
  from public.private_spaces s
  where s.id = v_inv.private_space_id
  for update;

  if not found then
    raise exception 'SPACE_NOT_FOUND';
  end if;

  if v_inv.purpose = 'initial_pair' then
    if v_space.status <> 'awaiting_partner' then
      raise exception 'SPACE_ALREADY_PAIRED';
    end if;

    if exists (
      select 1 from public.authorized_devices d
      where d.private_space_id = v_space.id
        and d.participant_slot = v_inv.target_slot
        and d.device_status = 'active'
    ) then
      raise exception 'SLOT_ALREADY_OCCUPIED';
    end if;

    v_new_epoch := 1;
  elsif v_inv.purpose = 'joint_recovery' then
    select coalesce(max(d.auth_epoch), 0) into v_existing_epoch
    from public.authorized_devices d
    where d.private_space_id = v_space.id
      and d.participant_slot = v_inv.target_slot;

    update public.authorized_devices d
    set device_status = 'revoked',
        revoked_at = v_now,
        auth_epoch = d.auth_epoch + 1
    where d.private_space_id = v_space.id
      and d.participant_slot = v_inv.target_slot
      and d.device_status = 'active';

    update public.recovery_credentials r
    set revoked_at = v_now
    where r.private_space_id = v_space.id
      and r.participant_slot = v_inv.target_slot
      and r.revoked_at is null;

    v_new_epoch := v_existing_epoch + 2;
  else
    raise exception 'UNSUPPORTED_INVITATION_PURPOSE';
  end if;

  update public.invitations i
  set used_at = v_now
  where i.id = v_inv.id;

  insert into public.authorized_devices (
    private_space_id,
    participant_slot,
    public_key,
    e2ee_public_key,
    device_label,
    device_status,
    auth_epoch
  )
  values (
    v_space.id,
    v_inv.target_slot,
    p_public_key,
    p_e2ee_public_key,
    coalesce(nullif(trim(p_device_label), ''), 'Android device'),
    'active',
    v_new_epoch
  )
  returning id into v_new_device_id;

  insert into public.recovery_credentials (
    private_space_id,
    participant_slot,
    lookup_id,
    recovery_verifier,
    encrypted_key_bundle
  )
  values (
    v_space.id,
    v_inv.target_slot,
    p_recovery_lookup_id,
    p_recovery_verifier,
    p_encrypted_key_bundle
  );

  update public.private_spaces s
  set status = 'paired',
      paired_at = coalesce(s.paired_at, v_now)
  where s.id = v_space.id;

  v_other_slot := case when v_inv.target_slot = 'owner' then 'partner' else 'owner' end;
  select exists (
    select 1 from public.authorized_devices d
    where d.private_space_id = v_space.id
      and d.participant_slot = v_other_slot
      and d.device_status = 'active'
      and d.revoked_at is null
  ) into v_peer_connected;

  return query select
    v_space.id,
    v_new_device_id,
    v_inv.target_slot,
    v_new_epoch,
    v_inv.purpose,
    'paired'::text,
    v_peer_connected;
end;
$$;

create or replace function public.recover_device_tx(
  p_recovery_credential_id uuid,
  p_public_key text,
  p_e2ee_public_key text,
  p_device_label text
)
returns table (
  private_space_id uuid,
  device_id uuid,
  participant_slot text,
  auth_epoch integer,
  encrypted_key_bundle text,
  peer_connected boolean
)
language plpgsql
security definer
set search_path = public
as $$
#variable_conflict use_column
declare
  v_now timestamptz := timezone('utc', now());
  v_cred public.recovery_credentials%rowtype;
  v_space public.private_spaces%rowtype;
  v_max_epoch integer := 0;
  v_new_epoch integer;
  v_new_device_id uuid;
  v_other_slot text;
  v_peer_connected boolean;
begin
  select r.* into v_cred
  from public.recovery_credentials r
  where r.id = p_recovery_credential_id
    and r.revoked_at is null
  for update;

  if not found then
    raise exception 'INVALID_RECOVERY_CREDENTIAL';
  end if;

  select s.* into v_space
  from public.private_spaces s
  where s.id = v_cred.private_space_id
  for update;

  select coalesce(max(d.auth_epoch), 0) into v_max_epoch
  from public.authorized_devices d
  where d.private_space_id = v_cred.private_space_id
    and d.participant_slot = v_cred.participant_slot;

  update public.authorized_devices d
  set device_status = 'revoked',
      revoked_at = v_now,
      auth_epoch = d.auth_epoch + 1
  where d.private_space_id = v_cred.private_space_id
    and d.participant_slot = v_cred.participant_slot
    and d.device_status = 'active';

  v_new_epoch := v_max_epoch + 2;

  insert into public.authorized_devices (
    private_space_id,
    participant_slot,
    public_key,
    e2ee_public_key,
    device_label,
    device_status,
    auth_epoch
  )
  values (
    v_cred.private_space_id,
    v_cred.participant_slot,
    p_public_key,
    p_e2ee_public_key,
    coalesce(nullif(trim(p_device_label), ''), 'Replacement Android device'),
    'active',
    v_new_epoch
  )
  returning id into v_new_device_id;

  update public.recovery_credentials r
  set last_used_at = v_now
  where r.id = v_cred.id;

  v_other_slot := case when v_cred.participant_slot = 'owner' then 'partner' else 'owner' end;
  select exists (
    select 1 from public.authorized_devices d
    where d.private_space_id = v_cred.private_space_id
      and d.participant_slot = v_other_slot
      and d.device_status = 'active'
      and d.revoked_at is null
  ) into v_peer_connected;

  update public.private_spaces s
  set status = case when v_peer_connected then 'paired' else 'awaiting_partner' end
  where s.id = v_cred.private_space_id
    and s.status = 'locked';

  return query select
    v_cred.private_space_id,
    v_new_device_id,
    v_cred.participant_slot,
    v_new_epoch,
    v_cred.encrypted_key_bundle,
    v_peer_connected;
end;
$$;

create or replace function public.create_joint_recovery_invite_tx(
  p_approving_device_id uuid,
  p_invite_verifier text,
  p_expires_at timestamptz
)
returns table (
  invitation_id uuid,
  target_slot text,
  expires_at timestamptz
)
language plpgsql
security definer
set search_path = public
as $$
#variable_conflict use_column
declare
  v_dev public.authorized_devices%rowtype;
  v_target_slot text;
  v_inv_id uuid;
begin
  select d.* into v_dev
  from public.authorized_devices d
  where d.id = p_approving_device_id
    and d.device_status = 'active'
    and d.revoked_at is null
  for update;

  if not found then
    raise exception 'DEVICE_NOT_ACTIVE';
  end if;

  v_target_slot := case when v_dev.participant_slot = 'owner' then 'partner' else 'owner' end;

  update public.invitations i
  set used_at = timezone('utc', now())
  where i.private_space_id = v_dev.private_space_id
    and i.purpose = 'joint_recovery'
    and i.target_slot = v_target_slot
    and i.used_at is null;

  insert into public.invitations (
    private_space_id,
    code_verifier,
    purpose,
    target_slot,
    expires_at
  )
  values (
    v_dev.private_space_id,
    p_invite_verifier,
    'joint_recovery',
    v_target_slot,
    p_expires_at
  )
  returning id into v_inv_id;

  return query select v_inv_id, v_target_slot, p_expires_at;
end;
$$;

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
#variable_conflict use_column
declare
  v_now timestamptz := timezone('utc', now());
  v_dev public.authorized_devices%rowtype;
  v_msg_space uuid;
  v_expires_at timestamptz;
  v_id uuid;
begin
  select d.* into v_dev
  from public.authorized_devices d
  where d.id = p_device_id
    and d.device_status = 'active'
    and d.revoked_at is null;

  if not found then
    raise exception 'DEVICE_NOT_ACTIVE';
  end if;

  select m.private_space_id into v_msg_space
  from public.messages m
  where m.id = p_message_id;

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

revoke all on function public.claim_invitation_tx(text, text, text, text, text, text, text) from public, anon, authenticated;
revoke all on function public.recover_device_tx(uuid, text, text, text) from public, anon, authenticated;
revoke all on function public.create_joint_recovery_invite_tx(uuid, text, timestamptz) from public, anon, authenticated;
revoke all on function public.register_media_file_tx(uuid, uuid, text, text, bigint, integer) from public, anon, authenticated;

grant execute on function public.claim_invitation_tx(text, text, text, text, text, text, text) to service_role;
grant execute on function public.recover_device_tx(uuid, text, text, text) to service_role;
grant execute on function public.create_joint_recovery_invite_tx(uuid, text, timestamptz) to service_role;
grant execute on function public.register_media_file_tx(uuid, uuid, text, text, bigint, integer) to service_role;
