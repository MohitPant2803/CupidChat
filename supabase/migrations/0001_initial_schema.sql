-- ============================================================================
-- CupidChat — Migration 0001: Initial Schema, Hard 2-Device Constraints & RLS
-- ============================================================================
-- Core invariant:
--   One private space -> at most two participant slots ('owner', 'partner')
--   -> at most one ACTIVE authorized device per slot.
--
-- Security model:
--   All privileged pairing, challenge-response auth, recovery, and cleanup
--   operations run inside Edge Functions (service_role) or SECURITY DEFINER
--   RPCs. Direct client access uses custom short-lived JWTs carrying:
--     sub              = authorized_devices.id (uuid)
--     private_space_id = authorized_devices.private_space_id (uuid)
--     participant_slot = 'owner' | 'partner'
--     auth_epoch       = integer matching authorized_devices.auth_epoch
--
--   Every RLS policy verifies live DB status via is_active_authorized_device()
--   so revoking a device blocks access immediately (without waiting for JWT TTL).
-- ============================================================================

create extension if not exists "pgcrypto";

-- ----------------------------------------------------------------------------
-- 1. Core tables
-- ----------------------------------------------------------------------------

create table public.private_spaces (
  id uuid primary key default gen_random_uuid(),
  status text not null default 'awaiting_partner'
    check (status in ('awaiting_partner', 'paired', 'locked')),
  created_at timestamptz not null default timezone('utc', now()),
  paired_at timestamptz
);

create table public.authorized_devices (
  id uuid primary key default gen_random_uuid(),
  private_space_id uuid not null references public.private_spaces(id) on delete cascade,
  participant_slot text not null check (participant_slot in ('owner', 'partner')),
  -- ECDSA P-256 public key (SPKI/JWK base64) used for challenge-response device auth
  public_key text not null,
  -- X25519 public key (base64) used for E2EE key agreement
  e2ee_public_key text not null,
  device_label text not null default 'Android device' check (char_length(device_label) <= 64),
  device_status text not null default 'active'
    check (device_status in ('active', 'revoked', 'pending')),
  -- Incremented on revocation/recovery to invalidate previously minted JWTs instantly
  auth_epoch integer not null default 1 check (auth_epoch >= 1),
  created_at timestamptz not null default timezone('utc', now()),
  last_seen_at timestamptz,
  revoked_at timestamptz
);

-- HARD DATABASE INVARIANT:
-- At most ONE active device for 'owner' and ONE active device for 'partner' per space.
create unique index idx_one_active_device_per_slot
  on public.authorized_devices (private_space_id, participant_slot)
  where device_status = 'active';

create index idx_devices_space_status
  on public.authorized_devices (private_space_id, device_status);

create table public.invitations (
  id uuid primary key default gen_random_uuid(),
  private_space_id uuid not null references public.private_spaces(id) on delete cascade,
  -- Store ONLY hardened verifier (HMAC-SHA256 / Argon2id). Never raw invite codes.
  code_verifier text not null unique,
  purpose text not null default 'initial_pair'
    check (purpose in ('initial_pair', 'joint_recovery')),
  target_slot text not null default 'partner'
    check (target_slot in ('owner', 'partner')),
  expires_at timestamptz not null,
  used_at timestamptz,
  created_at timestamptz not null default timezone('utc', now())
);

create index idx_invitations_space_purpose
  on public.invitations (private_space_id, purpose, expires_at);

create table public.recovery_credentials (
  id uuid primary key default gen_random_uuid(),
  private_space_id uuid not null references public.private_spaces(id) on delete cascade,
  participant_slot text not null check (participant_slot in ('owner', 'partner')),
  -- Store ONLY Argon2id / keyed verifier. Never raw recovery codes.
  recovery_verifier text not null,
  -- Optional Option-A encrypted E2EE key bundle (opaque ciphertext encrypted client-side)
  encrypted_key_bundle text,
  created_at timestamptz not null default timezone('utc', now()),
  last_used_at timestamptz,
  revoked_at timestamptz
);

-- At most one active (non-revoked) recovery credential per participant slot.
create unique index idx_one_active_recovery_per_slot
  on public.recovery_credentials (private_space_id, participant_slot)
  where revoked_at is null;

create table public.auth_challenges (
  id uuid primary key default gen_random_uuid(),
  nonce_hash text not null unique,
  device_id uuid references public.authorized_devices(id) on delete cascade,
  purpose text not null check (purpose in ('device_auth', 'recovery', 'joint_recovery_approve')),
  expires_at timestamptz not null,
  used_at timestamptz,
  created_at timestamptz not null default timezone('utc', now())
);

create index idx_auth_challenges_expires
  on public.auth_challenges (expires_at);

create table public.rate_limits (
  bucket_key text primary key,
  attempt_count integer not null default 0,
  window_start timestamptz not null default timezone('utc', now()),
  locked_until timestamptz
);

create table public.messages (
  id uuid primary key default gen_random_uuid(),
  private_space_id uuid not null references public.private_spaces(id) on delete cascade,
  sender_device_id uuid not null references public.authorized_devices(id),
  -- Client-generated idempotency key for offline retry & duplicate-send prevention
  client_msg_id uuid not null,
  message_type text not null
    check (message_type in ('text', 'photo', 'video', 'voice_note', 'sticker')),
  -- End-to-end encrypted payload (ciphertext + nonce + key version metadata).
  -- Never store plaintext message content or media keys here.
  encrypted_payload jsonb not null,
  reply_to uuid references public.messages(id) on delete set null,
  created_at timestamptz not null default timezone('utc', now()),
  edited_at timestamptz,
  deleted_at timestamptz,
  unique (sender_device_id, client_msg_id)
);

create index idx_messages_space_created
  on public.messages (private_space_id, created_at desc);

create table public.media_files (
  id uuid primary key default gen_random_uuid(),
  message_id uuid not null references public.messages(id) on delete cascade,
  private_space_id uuid not null references public.private_spaces(id) on delete cascade,
  storage_path text not null unique,
  file_type text not null check (file_type in ('photo', 'video', 'voice_note', 'sticker')),
  file_size bigint not null check (file_size > 0),
  uploaded_at timestamptz not null default timezone('utc', now()),
  -- Trusted backend UTC expiration. Null only if a policy explicitly uses no expiry.
  expires_at timestamptz,
  deletion_status text not null default 'active'
    check (deletion_status in ('active', 'pending_delete', 'deleted', 'failed')),
  deletion_attempts integer not null default 0,
  deleted_at timestamptz,
  last_error text
);

create index idx_media_files_expiry_status
  on public.media_files (expires_at, deletion_status)
  where expires_at is not null and deletion_status in ('active', 'failed');

create table public.message_reactions (
  id uuid primary key default gen_random_uuid(),
  message_id uuid not null references public.messages(id) on delete cascade,
  private_space_id uuid not null references public.private_spaces(id) on delete cascade,
  device_id uuid not null references public.authorized_devices(id),
  emoji text not null check (char_length(emoji) between 1 and 16),
  created_at timestamptz not null default timezone('utc', now()),
  unique (message_id, device_id)
);

create table public.message_receipts (
  id uuid primary key default gen_random_uuid(),
  message_id uuid not null references public.messages(id) on delete cascade,
  private_space_id uuid not null references public.private_spaces(id) on delete cascade,
  recipient_device_id uuid not null references public.authorized_devices(id),
  delivered_at timestamptz,
  read_at timestamptz,
  unique (message_id, recipient_device_id)
);

create table public.device_tokens (
  id uuid primary key default gen_random_uuid(),
  device_id uuid not null unique references public.authorized_devices(id) on delete cascade,
  token text not null,
  platform text not null default 'android' check (platform in ('android', 'ios')),
  updated_at timestamptz not null default timezone('utc', now())
);

create table public.user_preferences (
  id uuid primary key default gen_random_uuid(),
  device_id uuid not null unique references public.authorized_devices(id) on delete cascade,
  notification_settings jsonb not null default '{}'::jsonb,
  privacy_settings jsonb not null default '{}'::jsonb,
  media_settings jsonb not null default '{}'::jsonb,
  updated_at timestamptz not null default timezone('utc', now())
);

-- ----------------------------------------------------------------------------
-- 2. JWT claim helpers & live revocation check
-- ----------------------------------------------------------------------------

create or replace function public.jwt_device_id()
returns uuid
language sql
stable
as $$
  select nullif(current_setting('request.jwt.claim.sub', true), '')::uuid;
$$;

create or replace function public.jwt_space_id()
returns uuid
language sql
stable
as $$
  select nullif(
    coalesce(current_setting('request.jwt.claims', true), '{}')::jsonb ->> 'private_space_id',
    ''
  )::uuid;
$$;

create or replace function public.jwt_auth_epoch()
returns integer
language sql
stable
as $$
  select nullif(
    coalesce(current_setting('request.jwt.claims', true), '{}')::jsonb ->> 'auth_epoch',
    ''
  )::integer;
$$;

create or replace function public.is_active_authorized_device(target_space_id uuid)
returns boolean
language sql
stable
security definer
set search_path = public
as $$
  select exists (
    select 1
    from public.authorized_devices d
    where d.id = public.jwt_device_id()
      and d.private_space_id = target_space_id
      and d.private_space_id = public.jwt_space_id()
      and d.device_status = 'active'
      and d.revoked_at is null
      and d.auth_epoch = public.jwt_auth_epoch()
  );
$$;

revoke all on function public.is_active_authorized_device(uuid) from public;
grant execute on function public.is_active_authorized_device(uuid) to authenticated;

-- ----------------------------------------------------------------------------
-- 3. Row Level Security (default-deny everywhere)
-- ----------------------------------------------------------------------------

alter table public.private_spaces enable row level security;
alter table public.authorized_devices enable row level security;
alter table public.invitations enable row level security;
alter table public.recovery_credentials enable row level security;
alter table public.auth_challenges enable row level security;
alter table public.rate_limits enable row level security;
alter table public.messages enable row level security;
alter table public.media_files enable row level security;
alter table public.message_reactions enable row level security;
alter table public.message_receipts enable row level security;
alter table public.device_tokens enable row level security;
alter table public.user_preferences enable row level security;

-- NOTE: invitations, recovery_credentials, auth_challenges, and rate_limits
-- intentionally have NO client policies (service_role Edge Functions only).

-- private_spaces: active devices can read their own space
create policy "space_select_authorized"
  on public.private_spaces for select to authenticated
  using (public.is_active_authorized_device(id));

-- authorized_devices: active devices can read devices in their space (for presence / safety fingerprint)
create policy "devices_select_authorized"
  on public.authorized_devices for select to authenticated
  using (public.is_active_authorized_device(private_space_id));

-- messages: active devices can read/insert in their own space; sender owns edits/deletes
create policy "messages_select_authorized"
  on public.messages for select to authenticated
  using (public.is_active_authorized_device(private_space_id));

create policy "messages_insert_authorized"
  on public.messages for insert to authenticated
  with check (
    public.is_active_authorized_device(private_space_id)
    and sender_device_id = public.jwt_device_id()
  );

create policy "messages_update_sender"
  on public.messages for update to authenticated
  using (
    public.is_active_authorized_device(private_space_id)
    and sender_device_id = public.jwt_device_id()
  )
  with check (
    public.is_active_authorized_device(private_space_id)
    and sender_device_id = public.jwt_device_id()
  );

-- media_files: active devices can view metadata for their space; mutations go through Edge Functions
create policy "media_select_authorized"
  on public.media_files for select to authenticated
  using (public.is_active_authorized_device(private_space_id));

-- message_reactions: active devices manage their own reaction within their space
create policy "reactions_select_authorized"
  on public.message_reactions for select to authenticated
  using (public.is_active_authorized_device(private_space_id));

create policy "reactions_insert_own"
  on public.message_reactions for insert to authenticated
  with check (
    public.is_active_authorized_device(private_space_id)
    and device_id = public.jwt_device_id()
  );

create policy "reactions_update_own"
  on public.message_reactions for update to authenticated
  using (
    public.is_active_authorized_device(private_space_id)
    and device_id = public.jwt_device_id()
  )
  with check (
    public.is_active_authorized_device(private_space_id)
    and device_id = public.jwt_device_id()
  );

create policy "reactions_delete_own"
  on public.message_reactions for delete to authenticated
  using (
    public.is_active_authorized_device(private_space_id)
    and device_id = public.jwt_device_id()
  );

-- message_receipts: active devices read space receipts and write only their own recipient receipts
create policy "receipts_select_authorized"
  on public.message_receipts for select to authenticated
  using (public.is_active_authorized_device(private_space_id));

create policy "receipts_insert_own"
  on public.message_receipts for insert to authenticated
  with check (
    public.is_active_authorized_device(private_space_id)
    and recipient_device_id = public.jwt_device_id()
  );

create policy "receipts_update_own"
  on public.message_receipts for update to authenticated
  using (
    public.is_active_authorized_device(private_space_id)
    and recipient_device_id = public.jwt_device_id()
  )
  with check (
    public.is_active_authorized_device(private_space_id)
    and recipient_device_id = public.jwt_device_id()
  );

-- device_tokens & user_preferences: strictly scoped to own active device
create policy "tokens_manage_own"
  on public.device_tokens for all to authenticated
  using (
    device_id = public.jwt_device_id()
    and public.is_active_authorized_device(public.jwt_space_id())
  )
  with check (
    device_id = public.jwt_device_id()
    and public.is_active_authorized_device(public.jwt_space_id())
  );

create policy "prefs_manage_own"
  on public.user_preferences for all to authenticated
  using (
    device_id = public.jwt_device_id()
    and public.is_active_authorized_device(public.jwt_space_id())
  )
  with check (
    device_id = public.jwt_device_id()
    and public.is_active_authorized_device(public.jwt_space_id())
  );

-- ----------------------------------------------------------------------------
-- 4. Private Storage bucket (never public; short-lived signed URLs only)
-- ----------------------------------------------------------------------------
insert into storage.buckets (id, name, public, file_size_limit)
values ('cupidchat-media', 'cupidchat-media', false, 52428800)
on conflict (id) do nothing;
