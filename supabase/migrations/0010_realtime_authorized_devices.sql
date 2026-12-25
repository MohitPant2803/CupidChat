-- ============================================================================
-- CupidChat — Migration 0010: Enable Realtime for authorized_devices
-- ============================================================================
-- Caught by live Realtime v2 WebSocket diagnostics:
-- Subscribing to `authorized_devices` postgres_changes on the same channel as
-- `messages`/`message_receipts`/`message_reactions` fails the whole channel
-- unless `authorized_devices` is included in `supabase_realtime`.
-- ============================================================================

do $$
begin
  if exists (select 1 from pg_publication where pubname = 'supabase_realtime') then
    if not exists (
      select 1 from pg_publication_tables
      where pubname = 'supabase_realtime'
        and schemaname = 'public'
        and tablename = 'authorized_devices'
    ) then
      alter publication supabase_realtime add table public.authorized_devices;
    end if;
  end if;
end;
$$;
