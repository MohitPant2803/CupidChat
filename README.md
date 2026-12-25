# CupidChat

> **One private space. Two people. Two authorized devices. No public accounts. No unnecessary features.**

CupidChat is a private, Android-first, two-person messenger built with Flutter and Supabase. The owner shares the APK directly with their partner; pairing happens through a single-use, cryptographically secure invitation code with no sign-up, email, phone number, or password.

---

## Key Principles

- Exactly **two authorized participants** (`owner` and `partner`) and **two active devices**, enforced in PostgreSQL constraints and transactions.
- Device-based asymmetric cryptographic identity (Android Keystore-backed) with challenge-response authentication.
- High-entropy single-use invitation codes and per-participant recovery codes (only hardened verifiers stored server-side).
- End-to-end encrypted messages and media (implemented in Phase 3; do not market as E2EE before audit & verification).
- **48-hour automatic expiration** for photos and videos (UTC backend timestamps, short-lived signed URLs, scheduled Storage object deletion). Separate configurable retention for voice notes (default: 30 days).
- User-managed sticker packs (no bundled stickers).
- **Fork-friendly & private add-on ready:** personal "insider joke" features live in gitignored folders so the public repo always builds cleanly.

---

## Fork & Self-Host Setup

1. **Fork & clone** this repository:
   ```bash
   git clone https://github.com/MohitPant2803/CupidChat.git
   cd CupidChat
   ```
2. **Copy secret templates** (all target files are already in `.gitignore`):
   ```bash
   cp config/app_secrets.example.json config/app_secrets.json
   cp supabase/.env.example supabase/.env
   cp android/app/google-services.example.json android/app/google-services.json
   ```
3. **Fill in your own values** for Supabase (URL, anon key, Edge Function secrets) and Firebase Cloud Messaging. Never commit real secrets, keystores, or service-role keys.
4. **Apply database migrations** (Phase 1+):
   ```bash
   npx supabase db push
   ```
5. **Run the app** (requires Flutter SDK):
   ```bash
   flutter pub get
   flutter run --dart-define-from-file=config/app_secrets.json
   ```

---

## Private Add-ons ("Insider Joke" Features)

Any personal features placed in these directories are automatically ignored by Git:

- `lib/private_addons/`
- `assets/private_addons/`
- `supabase/private_addons/`
- `test/private_addons/`

CupidChat uses an `AddonRegistry` hook system (`lib/addons/`). Public clones run with zero private files and clean default behavior. Local builds can register private add-ons against exposed extension hooks (composer actions, chat header actions, bubble overlays, settings items, welcome easter eggs, theme overrides) without modifying core code.

---

## Status

Currently in **Phase 1: Foundation & Fork-Safe Setup**. See the project roadmap:
1. Foundation & Fork-Safe Setup *(in progress)*
2. Private Pairing & Recovery
3. Secure Messaging & E2EE
4. Chat Interactions (replies, reactions, edit/delete, presence, typing)
5. Media & 48h Expiration
6. Voice Notes & User-Managed Stickers
7. Notifications & Offline Support
8. Signature UI/Feel Polish & Private Add-on Hooks
9. Security Audit & Release
