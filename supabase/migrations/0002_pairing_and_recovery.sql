-- ============================================================================
-- CupidChat — Migration 0002: Atomic Pairing, Auth Challenges & Recovery RPCs
-- ============================================================================
-- All RPCs in this migration are SECURITY DEFINER and executable ONLY by
-- service_role (Edge Functions). Direct client calls are revoked.
-- ============================================================================

-- Non-secret keyed lookup hash for O(1) recovery credential lookup (never raw code).
alter table public.recovery_credentials
  add column if not exists lookup_id text unique;

-- ----------------------------------------------------------------------------
-- 1. Rate limiting (atomic sliding window + lockout)
-- ----------------------------------------------------------------------------
create or replace function public.consume_rate_limit(
  p_bucket_key text,
  p_max_attempts integer,
  p_window_seconds integer,
  p_lock_seconds integer
)
returns table (
  allowed boolean,
  remaining integer,
  retry_after_seconds integer
)
language plpgsql
security definer
set search_path = public
as $$
declare
  v_now timestamptz := timezone('utc', now());
  v_row public.rate_limits%rowtype;
begin
  insert into public.rate_limits (bucket_key, attempt_count, window_start, locked_until)
  values (p_bucket_key, 0, v_now, null)
  on conflict (bucket_key) do nothing;

  select * into v_row
  from public.rate_limits
  where bucket_key = p_bucket_key
  for update;

  if v_row.locked_until is not null and v_row.locked_until > v_now then
    return query select
      false,
      0,
      ceil(extract(epoch from (v_row.locked_until - v_now)))::integer;
    return;
  end if;

  if v_row.window_start + make_interval(secs => p_window_seconds) <= v_now then
    v_row.attempt_count := 1;
    v_row.window_start := v_now;
    v_row.locked_until := null;
  else
    v_row.attempt_count := v_row.attempt_count + 1;
  end if;

  if v_row.attempt_count > p_max_attempts then
    v_row.locked_until := v_now + make_interval(secs => p_lock_seconds);
    update public.rate_limits
    set attempt_count = v_row.attempt_count,
        window_start = v_row.window_start,
        locked_until = v_row.locked_until
    where bucket_key = p_bucket_key;

    return query select false, 0, p_lock_seconds;
    return;
  end if;

  update public.rate_limits
  set attempt_count = v_row.attempt_count,
      window_start = v_row.window_start,
      locked_until = null
  where bucket_key = p_bucket_key;

  return query select true, greatest(0, p_max_attempts - v_row.attempt_count), 0;
end;
$$;

-- ----------------------------------------------------------------------------
-- 2. Single-use auth challenges (replay protection)
-- ----------------------------------------------------------------------------
create or replace function public.create_auth_challenge(
  p_nonce_hash text,
  p_device_id uuid,
  p_purpose text,
  p_ttl_seconds integer default 60
)
returns timestamptz
language plpgsql
security definer
set search_path = public
as $$
declare
  v_expires_at timestamptz := timezone('utc', now()) + make_interval(secs => p_ttl_seconds);
begin
  -- Opportunistic pruning of old expired challenges
  delete from public.auth_challenges
  where expires_at < timezone('utc', now()) - interval '10 minutes';

  insert into public.auth_challenges (nonce_hash, device_id, purpose, expires_at)
  values (p_nonce_hash, p_device_id, p_purpose, v_expires_at);

  return v_expires_at;
end;
$$;

create or replace function public.consume_auth_challenge(
  p_nonce_hash text,
  p_device_id uuid,
  p_purpose text
)
returns boolean
language plpgsql
security definer
set search_path = public
as $$
declare
  v_now timestamptz := timezone('utc', now());
  v_id uuid;
begin
  update public.auth_challenges
  set used_at = v_now
  where nonce_hash = p_nonce_hash
    and purpose = p_purpose
    and used_at is null
    and expires_at > v_now
    and (
      (p_device_id is null and device_id is null)
      or device_id = p_device_id
    )
  returning id into v_id;

  return v_id is not null;
end;
$$;

-- ----------------------------------------------------------------------------
-- 3. Atomic owner space creation
-- ----------------------------------------------------------------------------
create or replace function public.create_private_space_tx(
  p_public_key text,
  p_e2ee_public_key text,
  p_device_label text,
  p_invite_verifier text,
  p_invite_expires_at timestamptz,
  p_recovery_lookup_id text,
  p_recovery_verifier text,
  p_encrypted_key_bundle text default null
)
returns table (
  private_space_id uuid,
  device_id uuid,
  participant_slot text,
  auth_epoch integer,
  invitation_id uuid,
  invitation_expires_at timestamptz
)
language plpgsql
security definer
set search_path = public
as $$
declare
  v_space_id uuid;
  v_device_id uuid;
  v_invite_id uuid;
begin
  insert into public.private_spaces (status)
  values ('awaiting_partner')
  returning id into v_space_id;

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
    v_space_id,
    'owner',
    p_public_key,
    p_e2ee_public_key,
    coalesce(nullif(trim(p_device_label), ''), 'Android device'),
    'active',
    1
  )
  returning id into v_device_id;

  insert into public.recovery_credentials (
    private_space_id,
    participant_slot,
    lookup_id,
    recovery_verifier,
    encrypted_key_bundle
  )
  values (
    v_space_id,
    'owner',
    p_recovery_lookup_id,
    p_recovery_verifier,
    p_encrypted_key_bundle
  );

  insert into public.invitations (
    private_space_id,
    code_verifier,
    purpose,
    target_slot,
    expires_at
  )
  values (
    v_space_id,
    p_invite_verifier,
    'initial_pair',
    'partner',
    p_invite_expires_at
  )
  returning id into v_invite_id;

  return query select
    v_space_id,
    v_device_id,
    'owner'::text,
    1,
    v_invite_id,
    p_invite_expires_at;
end;
$$;

-- ----------------------------------------------------------------------------
-- 4. Atomic single-use invitation claim (initial_pair or joint_recovery)
-- ----------------------------------------------------------------------------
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
  -- Lock the matching invitation row atomically.
  select * into v_inv
  from public.invitations
  where code_verifier = p_code_verifier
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

  -- Lock the parent private space row to serialize concurrent joins.
  select * into v_space
  from public.private_spaces
  where id = v_inv.private_space_id
  for update;

  if not found then
    raise exception 'SPACE_NOT_FOUND';
  end if;

  if v_inv.purpose = 'initial_pair' then
    if v_space.status <> 'awaiting_partner' then
      raise exception 'SPACE_ALREADY_PAIRED';
    end if;

    if exists (
      select 1 from public.authorized_devices
      where private_space_id = v_space.id
        and participant_slot = v_inv.target_slot
        and device_status = 'active'
    ) then
      raise exception 'SLOT_ALREADY_OCCUPIED';
    end if;

    v_new_epoch := 1;
  elsif v_inv.purpose = 'joint_recovery' then
    -- Revoke any previous active device in target_slot and bump epoch.
    select coalesce(max(auth_epoch), 0) into v_existing_epoch
    from public.authorized_devices
    where private_space_id = v_space.id
      and participant_slot = v_inv.target_slot;

    update public.authorized_devices
    set device_status = 'revoked',
        revoked_at = v_now,
        auth_epoch = auth_epoch + 1
    where private_space_id = v_space.id
      and participant_slot = v_inv.target_slot
      and device_status = 'active';

    -- Revoke prior recovery credential for this slot.
    update public.recovery_credentials
    set revoked_at = v_now
    where private_space_id = v_space.id
      and participant_slot = v_inv.target_slot
      and revoked_at is null;

    v_new_epoch := v_existing_epoch + 2;
  else
    raise exception 'UNSUPPORTED_INVITATION_PURPOSE';
  end if;

  -- Mark invitation permanently used BEFORE releasing locks.
  update public.invitations
  set used_at = v_now
  where id = v_inv.id;

  -- Register the new authorized device (partial unique index also enforces max 1 active/slot).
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

  update public.private_spaces
  set status = 'paired',
      paired_at = coalesce(paired_at, v_now)
  where id = v_space.id;

  v_other_slot := case when v_inv.target_slot = 'owner' then 'partner' else 'owner' end;
  select exists (
    select 1 from public.authorized_devices
    where private_space_id = v_space.id
      and participant_slot = v_other_slot
      and device_status = 'active'
      and revoked_at is null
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

-- ----------------------------------------------------------------------------
-- 5. Atomic device recovery (revokes old device, preserves space & history)
-- ----------------------------------------------------------------------------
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
  select * into v_cred
  from public.recovery_credentials
  where id = p_recovery_credential_id
    and revoked_at is null
  for update;

  if not found then
    raise exception 'INVALID_RECOVERY_CREDENTIAL';
  end if;

  select * into v_space
  from public.private_spaces
  where id = v_cred.private_space_id
  for update;

  select coalesce(max(auth_epoch), 0) into v_max_epoch
  from public.authorized_devices
  where private_space_id = v_cred.private_space_id
    and participant_slot = v_cred.participant_slot;

  -- Revoke previous active device(s) in this slot and bump epoch immediately.
  update public.authorized_devices
  set device_status = 'revoked',
      revoked_at = v_now,
      auth_epoch = auth_epoch + 1
  where private_space_id = v_cred.private_space_id
    and participant_slot = v_cred.participant_slot
    and device_status = 'active';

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

  update public.recovery_credentials
  set last_used_at = v_now
  where id = v_cred.id;

  -- If the space was locked after a disconnect, restore to paired if peer exists
  -- or awaiting_partner otherwise.
  v_other_slot := case when v_cred.participant_slot = 'owner' then 'partner' else 'owner' end;
  select exists (
    select 1 from public.authorized_devices
    where private_space_id = v_cred.private_space_id
      and participant_slot = v_other_slot
      and device_status = 'active'
      and revoked_at is null
  ) into v_peer_connected;

  update public.private_spaces
  set status = case when v_peer_connected then 'paired' else 'awaiting_partner' end
  where id = v_cred.private_space_id
    and status = 'locked';

  return query select
    v_cred.private_space_id,
    v_new_device_id,
    v_cred.participant_slot,
    v_new_epoch,
    v_cred.encrypted_key_bundle,
    v_peer_connected;
end;
$$;

-- (lookup_id column is added at the top of this migration)

-- ----------------------------------------------------------------------------
-- 7. Regenerate recovery credential for an active participant slot
-- ----------------------------------------------------------------------------
create or replace function public.regenerate_recovery_tx(
  p_device_id uuid,
  p_new_lookup_id text,
  p_new_verifier text,
  p_new_encrypted_key_bundle text default null
)
returns void
language plpgsql
security definer
set search_path = public
as $$
declare
  v_now timestamptz := timezone('utc', now());
  v_dev public.authorized_devices%rowtype;
begin
  select * into v_dev
  from public.authorized_devices
  where id = p_device_id
    and device_status = 'active'
    and revoked_at is null
  for update;

  if not found then
    raise exception 'DEVICE_NOT_ACTIVE';
  end if;

  update public.recovery_credentials
  set revoked_at = v_now
  where private_space_id = v_dev.private_space_id
    and participant_slot = v_dev.participant_slot
    and revoked_at is null;

  insert into public.recovery_credentials (
    private_space_id,
    participant_slot,
    lookup_id,
    recovery_verifier,
    encrypted_key_bundle
  )
  values (
    v_dev.private_space_id,
    v_dev.participant_slot,
    p_new_lookup_id,
    p_new_verifier,
    p_new_encrypted_key_bundle
  );
end;
$$;

-- ----------------------------------------------------------------------------
-- 8. Joint recovery invite approved by the still-connected partner
-- ----------------------------------------------------------------------------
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
declare
  v_dev public.authorized_devices%rowtype;
  v_target_slot text;
  v_inv_id uuid;
begin
  select * into v_dev
  from public.authorized_devices
  where id = p_approving_device_id
    and device_status = 'active'
    and revoked_at is null
  for update;

  if not found then
    raise exception 'DEVICE_NOT_ACTIVE';
  end if;

  v_target_slot := case when v_dev.participant_slot = 'owner' then 'partner' else 'owner' end;

  -- Invalidate any older unused joint_recovery invites for that slot.
  update public.invitations
  set used_at = timezone('utc', now())
  where private_space_id = v_dev.private_space_id
    and purpose = 'joint_recovery'
    and target_slot = v_target_slot
    and used_at is null;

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

-- ----------------------------------------------------------------------------
-- 9. Secure disconnect (revokes device and locks space — never reopens blindly)
-- ----------------------------------------------------------------------------
create or replace function public.disconnect_device_tx(
  p_device_id uuid,
  p_lock_space boolean default true
)
returns void
language plpgsql
security definer
set search_path = public
as $$
declare
  v_now timestamptz := timezone('utc', now());
  v_dev public.authorized_devices%rowtype;
begin
  select * into v_dev
  from public.authorized_devices
  where id = p_device_id
    and device_status = 'active'
    and revoked_at is null
  for update;

  if not found then
    raise exception 'DEVICE_NOT_ACTIVE';
  end if;

  update public.authorized_devices
  set device_status = 'revoked',
      revoked_at = v_now,
      auth_epoch = auth_epoch + 1
  where id = v_dev.id;

  if p_lock_space then
    update public.private_spaces
    set status = 'locked'
    where id = v_dev.private_space_id;
  end if;
end;
$$;

-- ----------------------------------------------------------------------------
-- 9b. Save Option-A client-encrypted E2EE key bundle for active slot
-- ----------------------------------------------------------------------------
create or replace function public.update_key_bundle_tx(
  p_device_id uuid,
  p_encrypted_key_bundle text
)
returns void
language plpgsql
security definer
set search_path = public
as $$
declare
  v_dev public.authorized_devices%rowtype;
begin
  select * into v_dev
  from public.authorized_devices
  where id = p_device_id
    and device_status = 'active'
    and revoked_at is null
  for update;

  if not found then
    raise exception 'DEVICE_NOT_ACTIVE';
  end if;

  update public.recovery_credentials
  set encrypted_key_bundle = p_encrypted_key_bundle
  where private_space_id = v_dev.private_space_id
    and participant_slot = v_dev.participant_slot
    and revoked_at is null;
end;
$$;

-- ----------------------------------------------------------------------------
-- 10. Lock down ALL privileged RPCs strictly to service_role
-- ----------------------------------------------------------------------------
revoke all on function public.update_key_bundle_tx(uuid, text) from public, anon, authenticated;
grant execute on function public.update_key_bundle_tx(uuid, text) to service_role;
revoke all on function public.consume_rate_limit(text, integer, integer, integer) from public, anon, authenticated;
revoke all on function public.create_auth_challenge(text, uuid, text, integer) from public, anon, authenticated;
revoke all on function public.consume_auth_challenge(text, uuid, text) from public, anon, authenticated;
revoke all on function public.create_private_space_tx(text, text, text, text, timestamptz, text, text, text) from public, anon, authenticated;
revoke all on function public.claim_invitation_tx(text, text, text, text, text, text, text) from public, anon, authenticated;
revoke all on function public.recover_device_tx(uuid, text, text, text) from public, anon, authenticated;
revoke all on function public.regenerate_recovery_tx(uuid, text, text, text) from public, anon, authenticated;
revoke all on function public.create_joint_recovery_invite_tx(uuid, text, timestamptz) from public, anon, authenticated;
revoke all on function public.disconnect_device_tx(uuid, boolean) from public, anon, authenticated;

grant execute on function public.consume_rate_limit(text, integer, integer, integer) to service_role;
grant execute on function public.create_auth_challenge(text, uuid, text, integer) to service_role;
grant execute on function public.consume_auth_challenge(text, uuid, text) to service_role;
grant execute on function public.create_private_space_tx(text, text, text, text, timestamptz, text, text, text) to service_role;
grant execute on function public.claim_invitation_tx(text, text, text, text, text, text, text) to service_role;
grant execute on function public.recover_device_tx(uuid, text, text, text) to service_role;
grant execute on function public.regenerate_recovery_tx(uuid, text, text, text) to service_role;
grant execute on function public.create_joint_recovery_invite_tx(uuid, text, timestamptz) to service_role;
grant execute on function public.disconnect_device_tx(uuid, boolean) to service_role;
