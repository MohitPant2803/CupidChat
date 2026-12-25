import 'package:flutter/material.dart';

/// Represents an optional action contributed by a private/personal add-on
/// (e.g. an insider-joke widget, easter egg, or custom mini-feature).
///
/// Add-ons live under `lib/private_addons/` (gitignored) so the public
/// repository always builds cleanly without them.
class CupidAddonAction {
  const CupidAddonAction({
    required this.id,
    required this.label,
    required this.icon,
    required this.onTap,
  });

  final String id;
  final String label;
  final IconData icon;
  final void Function(BuildContext context) onTap;
}

/// Optional widget builder hook for add-ons.
typedef CupidWidgetHook = Widget Function(BuildContext context);

/// Interface implemented by any optional private add-on bundle.
abstract class CupidAddon {
  String get id;
  String get displayName;

  /// Extra actions displayed inside the chat composer menu.
  List<CupidAddonAction> composerActions() => const [];

  /// Extra actions displayed inside the chat app bar overflow/menu.
  List<CupidAddonAction> headerActions() => const [];

  /// Extra tiles rendered in Settings under a personal section.
  List<CupidAddonAction> settingsItems() => const [];

  /// Optional subtle widget shown on the welcome screen (e.g. easter egg).
  CupidWidgetHook? welcomeBadgeBuilder() => null;

  /// Optional subtle banner/overlay inside the chat screen.
  CupidWidgetHook? chatHeaderExtrasBuilder() => null;
}

/// Central in-memory registry for optional add-ons.
///
/// Public builds register zero add-ons and behave identically to stock
/// CupidChat. Private local builds can register add-ons before `runApp()`.
class AddonRegistry {
  AddonRegistry._();

  static final AddonRegistry instance = AddonRegistry._();

  final List<CupidAddon> _addons = [];

  List<CupidAddon> get addons => List.unmodifiable(_addons);

  void register(CupidAddon addon) {
    if (_addons.any((existing) => existing.id == addon.id)) return;
    _addons.add(addon);
  }

  void clear() {
    _addons.clear();
  }

  List<CupidAddonAction> get composerActions =>
      _addons.expand((a) => a.composerActions()).toList(growable: false);

  List<CupidAddonAction> get headerActions =>
      _addons.expand((a) => a.headerActions()).toList(growable: false);

  List<CupidAddonAction> get settingsItems =>
      _addons.expand((a) => a.settingsItems()).toList(growable: false);

  List<CupidWidgetHook> get welcomeBadgeBuilders => _addons
      .map((a) => a.welcomeBadgeBuilder())
      .whereType<CupidWidgetHook>()
      .toList(growable: false);

  List<CupidWidgetHook> get chatHeaderExtrasBuilders => _addons
      .map((a) => a.chatHeaderExtrasBuilder())
      .whereType<CupidWidgetHook>()
      .toList(growable: false);
}
