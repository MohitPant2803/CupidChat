import 'dart:convert';
import 'dart:io';

import 'package:cupidchat/core/stickers/sticker_store.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:path/path.dart' as p;

void main() {
  late Directory tempDir;

  setUp(() async {
    tempDir = await Directory.systemTemp.createTemp('cupid_sticker_test_');
  });

  tearDown(() async {
    if (await tempDir.exists()) {
      await tempDir.delete(recursive: true);
    }
  });

  test('StickerStore starts completely empty (zero bundled stickers)', () async {
    final store = StickerStore(rootDirOverride: tempDir);
    await store.load();
    expect(store.packs, isEmpty);
    expect(store.favorites, isEmpty);
    expect(store.recents, isEmpty);
  });

  test('creates pack, adds PNG/WebP sticker, tracks favorites/recents, persists & removes', () async {
    final store = StickerStore(rootDirOverride: tempDir);
    final pack = await store.createPack(name: 'Us', author: 'Me');
    final sticker = await store.addStickerBytes(
      packId: pack.id,
      bytes: [137, 80, 78, 71, 13, 10, 26, 10],
      extension: 'png',
    );

    await store.toggleFavorite(pack.id, sticker.id);
    await store.markUsed(pack.id, sticker.id);

    // Reload from disk to prove persistence.
    final reloaded = StickerStore(rootDirOverride: tempDir);
    await reloaded.load();
    expect(reloaded.packs.length, 1);
    expect(reloaded.favorites.length, 1);
    expect(reloaded.recents.length, 1);

    await reloaded.removePack(pack.id);
    expect(reloaded.packs, isEmpty);
  });

  test('rejects unsupported sticker formats and prevents path traversal on manifest import', () async {
    final store = StickerStore(rootDirOverride: tempDir);
    final pack = await store.createPack(name: 'Check');
    expect(
      () => store.addStickerBytes(packId: pack.id, bytes: [1, 2, 3], extension: 'exe'),
      throwsArgumentError,
    );

    final importDir = await Directory(p.join(tempDir.path, 'import_src')).create();
    final validWebp = File(p.join(importDir.path, 'cat.webp'));
    await validWebp.writeAsBytes([82, 73, 70, 70, 1, 2, 3, 4]);
    final manifest = File(p.join(importDir.path, 'pack.json'));
    await manifest.writeAsString(
      jsonEncode({
        'name': 'Imported',
        'author': 'Friend',
        'stickers': ['cat.webp', '../outside_secret.png', 'bad.svg'],
      }),
    );

    final imported = await store.importFromManifestFile(manifest);
    expect(imported.name, 'Imported');
    expect(imported.stickers.length, 1);
    expect(imported.stickers.first.extension, 'webp');
  });
}
