import 'addon_registry.dart';

/// Safe default add-on loader for public/fork builds.
///
/// This file intentionally has NO imports from `lib/private_addons/` so fresh
/// forks compile and run cleanly with zero private files present.
///
/// When building locally with private add-ons, provide a separate entrypoint
/// under `lib/private_addons/main_private.dart` that registers your add-ons
/// with `AddonRegistry.instance` and then delegates to `runCupidApp()`.
Future<void> loadConfiguredAddons() async {
  // No-op in the public repository.
  assert(AddonRegistry.instance.addons.isEmpty || true);
}
