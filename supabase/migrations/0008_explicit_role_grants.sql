-- ============================================================================
-- CupidChat — Migration 0008: Explicit Least-Privilege Grants for Supabase 2026
-- ============================================================================
-- Caught by live E2E testing on CupidChat (xuqlynmwdfvtwhihztfr):
-- Modern Supabase projects do not implicitly grant privileges on newly created
-- `public.*` tables to `service_role` / `authenticated`.
--
-- Security posture:
--   - `anon` has ZERO table access.
--   - `authenticated` receives ONLY the exact verbs covered by live RLS policies.
--   - `invitations`, `recovery_credentials`, `auth_challenges`, `rate_limits`
--     remain strictly inaccessible to clients (`service_role` Edge Functions only).
-- ============================================================================

grant usage on schema public to authenticated, service_role;

-- Edge Functions (service_role)
grant select, insert, update, delete on all tables in schema public to service_role;
grant usage, select on all sequences in schema public to service_role;

-- Ensure zero client access on private/internal tables
revoke all on public.invitations from public, anon, authenticated;
revoke all on public.recovery_credentials from public, anon, authenticated;
revoke all on public.auth_challenges from public, anon, authenticated;
revoke all on public.rate_limits from public, anon, authenticated;

-- Least-privilege client grants (all guarded by RLS + is_active_authorized_device())
revoke all on public.private_spaces from public, anon;
revoke all on public.authorized_devices from public, anon;
revoke all on public.messages from public, anon;
revoke all on public.media_files from public, anon;
revoke all on public.message_reactions from public, anon;
revoke all on public.message_receipts from public, anon;
revoke all on public.device_tokens from public, anon;
revoke all on public.user_preferences from public, anon;

grant select on public.private_spaces to authenticated;
grant select on public.authorized_devices to authenticated;
grant select, insert, update on public.messages to authenticated;
grant select on public.media_files to authenticated;
grant select, insert, update, delete on public.message_reactions to authenticated;
grant select, insert, update on public.message_receipts to authenticated;
grant select, insert, update, delete on public.device_tokens to authenticated;
grant select, insert, update, delete on public.user_preferences to authenticated;
