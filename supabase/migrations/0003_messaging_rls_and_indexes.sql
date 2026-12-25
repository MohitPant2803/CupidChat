-- ============================================================================
-- CupidChat — Migration 0003: Messaging Integrity Triggers & Realtime Setup
-- ============================================================================
-- Hardens database-level invariants for Phase 3 E2EE text messaging & receipts:
--   1. Prevents tampering with immutable message metadata on UPDATE.
--   2. Prevents cross-space reply_to probing.
--   3. Prevents a sender from forging delivered/read receipts on their own message.
--   4. Enables Supabase Realtime publication for messages, reactions, receipts.
-- ============================================================================

create index if not exists idx_messages_space_client_msg
  on public.messages (private_space_id, client_msg_id);

create index if not exists idx_receipts_message_id
  on public.message_receipts (message_id);

create index if not exists idx_reactions_message_id
  on public.message_reactions (message_id);

-- 1. Enforce reply_to belongs to the exact same private_space_id
create or replace function public.enforce_message_integrity()
returns trigger
language plpgsql
security definer
set search_path = public
as $$
declare
  v_reply_space uuid;
begin
  if tg_op = 'UPDATE' then
    if new.id <> old.id
      or new.private_space_id <> old.private_space_id
      or new.sender_device_id <> old.sender_device_id
      or new.client_msg_id <> old.client_msg_id
      or new.message_type <> old.message_type
      or new.created_at <> old.created_at then
      raise exception 'IMMUTABLE_MESSAGE_FIELD';
    end if;
  end if;

  if new.reply_to is not null then
    select private_space_id into v_reply_space
    from public.messages
    where id = new.reply_to;

    if v_reply_space is null or v_reply_space <> new.private_space_id then
      raise exception 'INVALID_REPLY_TARGET';
    end if;
  end if;

  return new;
end;
$$;

drop trigger if exists trg_enforce_message_integrity on public.messages;
create trigger trg_enforce_message_integrity
  before insert or update on public.messages
  for each row execute function public.enforce_message_integrity();

-- 2. Prevent senders from forging receipts on their own messages & enforce same space
create or replace function public.enforce_receipt_integrity()
returns trigger
language plpgsql
security definer
set search_path = public
as $$
declare
  v_msg_space uuid;
  v_msg_sender uuid;
begin
  select private_space_id, sender_device_id
  into v_msg_space, v_msg_sender
  from public.messages
  where id = new.message_id;

  if v_msg_space is null or v_msg_space <> new.private_space_id then
    raise exception 'INVALID_RECEIPT_MESSAGE';
  end if;

  if v_msg_sender = new.recipient_device_id then
    raise exception 'CANNOT_RECEIPT_OWN_MESSAGE';
  end if;

  -- Monotonic receipt timestamps: once set, cannot be erased.
  if tg_op = 'UPDATE' then
    if old.delivered_at is not null and new.delivered_at is null then
      new.delivered_at := old.delivered_at;
    end if;
    if old.read_at is not null and new.read_at is null then
      new.read_at := old.read_at;
    end if;
    if new.message_id <> old.message_id
      or new.private_space_id <> old.private_space_id
      or new.recipient_device_id <> old.recipient_device_id then
      raise exception 'IMMUTABLE_RECEIPT_FIELD';
    end if;
  end if;

  return new;
end;
$$;

drop trigger if exists trg_enforce_receipt_integrity on public.message_receipts;
create trigger trg_enforce_receipt_integrity
  before insert or update on public.message_receipts
  for each row execute function public.enforce_receipt_integrity();

-- 3. Prevent cross-space reaction insertion
create or replace function public.enforce_reaction_integrity()
returns trigger
language plpgsql
security definer
set search_path = public
as $$
declare
  v_msg_space uuid;
begin
  select private_space_id into v_msg_space
  from public.messages
  where id = new.message_id;

  if v_msg_space is null or v_msg_space <> new.private_space_id then
    raise exception 'INVALID_REACTION_MESSAGE';
  end if;

  return new;
end;
$$;

drop trigger if exists trg_enforce_reaction_integrity on public.message_reactions;
create trigger trg_enforce_reaction_integrity
  before insert or update on public.message_reactions
  for each row execute function public.enforce_reaction_integrity();

-- 4. Enable Supabase Realtime replication for live chat tables (idempotent)
do $$
begin
  if exists (select 1 from pg_publication where pubname = 'supabase_realtime') then
    if not exists (
      select 1 from pg_publication_tables
      where pubname = 'supabase_realtime' and schemaname = 'public' and tablename = 'messages'
    ) then
      alter publication supabase_realtime add table public.messages;
    end if;

    if not exists (
      select 1 from pg_publication_tables
      where pubname = 'supabase_realtime' and schemaname = 'public' and tablename = 'message_receipts'
    ) then
      alter publication supabase_realtime add table public.message_receipts;
    end if;

    if not exists (
      select 1 from pg_publication_tables
      where pubname = 'supabase_realtime' and schemaname = 'public' and tablename = 'message_reactions'
    ) then
      alter publication supabase_realtime add table public.message_reactions;
    end if;
  end if;
end;
$$;
