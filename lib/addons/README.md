# Private Add-ons Directory (`lib/addons/`)

This folder holds the **public, fork-safe** plugin contract for CupidChat:
- `addon_registry.dart` — interfaces & hooks (`CupidAddon`, `AddonRegistry`)
- `addon_loader.dart` — default no-op loader for public clones

Your personal "insider joke" add-ons should go in **`lib/private_addons/`** (which is in `.gitignore`).

## How to run locally with private add-ons

1. Create `lib/private_addons/my_addons.dart` implementing `CupidAddon`.
2. Create `lib/private_addons/main_private.dart`:
   ```dart
   import 'package:cupidchat/addons/addon_registry.dart';
   import 'package:cupidchat/app/cupid_app.dart';
   import 'my_addons.dart';

   Future<void> main() async {
     AddonRegistry.instance.register(MyInsiderJokeAddon());
     await runCupidApp(skipDefaultAddonLoader: true);
   }
   ```
3. Run:
   ```bash
   flutter run -t lib/private_addons/main_private.dart --dart-define-from-file=config/app_secrets.json
   ```

Because `lib/private_addons/` is gitignored, none of your personal files ever enter GitHub, and every public fork builds normally with `lib/main.dart`.
