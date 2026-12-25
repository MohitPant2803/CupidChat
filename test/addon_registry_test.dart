import 'package:cupidchat/addons/addon_registry.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

class _TestAddon extends CupidAddon {
  @override
  String get id => 'test_insider_joke';

  @override
  String get displayName => 'Test Insider Joke';

  @override
  List<CupidAddonAction> composerActions() => [
        CupidAddonAction(
          id: 'joke_btn',
          label: 'Joke',
          icon: Icons.sentiment_very_satisfied,
          onTap: (_) {},
        ),
      ];
}

void main() {
  setUp(() => AddonRegistry.instance.clear());

  test('starts empty in public builds', () {
    expect(AddonRegistry.instance.addons, isEmpty);
    expect(AddonRegistry.instance.composerActions, isEmpty);
    expect(AddonRegistry.instance.welcomeBadgeBuilders, isEmpty);
  });

  test('registers add-on idempotently and exposes hooks', () {
    final addon = _TestAddon();
    AddonRegistry.instance.register(addon);
    AddonRegistry.instance.register(addon);

    expect(AddonRegistry.instance.addons.length, 1);
    expect(AddonRegistry.instance.composerActions.length, 1);
    expect(AddonRegistry.instance.composerActions.first.id, 'joke_btn');
  });
}
