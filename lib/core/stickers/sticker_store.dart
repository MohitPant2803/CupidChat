import 'dart:convert';
import 'dart:io';

import 'package:path/path.dart' as p;
import 'package:path_provider/path_provider.dart';
import 'package:uuid/uuid.dart';

/// User-managed sticker item. CupidChat ships ZERO bundled/predefined stickers.
class StickerItem {
  const StickerItem({
    required this.id,
    required this.packId,
    required this.filePath,
    required this.extension,
    this.isFavorite = false,
    this.lastUsedAt,
  });

  final String id;
  final String packId;
  final String filePath;
  final String extension;
  final bool isFavorite;
  final DateTime? lastUsedAt;

  StickerItem copyWith({bool? isFavorite, DateTime? lastUsedAt}) => StickerItem(
        id: id,
        packId: packId,
        filePath: filePath,
        extension: extension,
        isFavorite: isFavorite ?? this.isFavorite,
        lastUsedAt: lastUsedAt ?? this.lastUsedAt,
      );

  Map<String, dynamic> toJson() => {
        'id': id,
        'packId': packId,
        'filePath': filePath,
        'extension': extension,
        'isFavorite': isFavorite,
        'lastUsedAt': lastUsedAt?.toUtc().toIso8601String(),
      };

  static StickerItem fromJson(Map<String, dynamic> json) => StickerItem(
        id: json['id'] as String,
        packId: json['packId'] as String,
        filePath: json['filePath'] as String,
        extension: json['extension'] as String,
        isFavorite: (json['isFavorite'] as bool?) ?? false,
        lastUsedAt: json['lastUsedAt'] != null
            ? DateTime.parse(json['lastUsedAt'] as String).toUtc()
            : null,
      );
}

class StickerPack {
  const StickerPack({
    required this.id,
    required this.name,
    required this.author,
    required this.createdAt,
    required this.stickers,
  });

  final String id;
  final String name;
  final String author;
  final DateTime createdAt;
  final List<StickerItem> stickers;

  StickerPack copyWith({String? name, List<StickerItem>? stickers}) => StickerPack(
        id: id,
        name: name ?? this.name,
        author: author,
        createdAt: createdAt,
        stickers: stickers ?? this.stickers,
      );

  Map<String, dynamic> toJson() => {
        'id': id,
        'name': name,
        'author': author,
        'createdAt': createdAt.toUtc().toIso8601String(),
        'stickers': stickers.map((s) => s.toJson()).toList(growable: false),
      };

  static StickerPack fromJson(Map<String, dynamic> json) => StickerPack(
        id: json['id'] as String,
        name: json['name'] as String,
        author: (json['author'] as String?) ?? 'User',
        createdAt: DateTime.parse(json['createdAt'] as String).toUtc(),
        stickers: ((json['stickers'] as List<dynamic>?) ?? const [])
            .map((e) => StickerItem.fromJson(Map<String, dynamic>.from(e as Map)))
            .toList(growable: false),
      );
}

/// Persistent local manager for user-created and imported PNG/WebP sticker packs.
/// Supports compatible JSON pack manifests (documented open format — no private
/// WhatsApp APIs or bundled proprietary assets).
class StickerStore {
  StickerStore({Directory? rootDirOverride}) : _rootOverride = rootDirOverride;

  static const Set<String> supportedExtensions = {'png', 'webp'};
  static const int maxStickerBytes = 2 * 1024 * 1024; // 2 MiB per sticker

  final Directory? _rootOverride;
  final Uuid _uuid = const Uuid();
  List<StickerPack> _packs = [];
  bool _loaded = false;

  List<StickerPack> get packs => List.unmodifiable(_packs);

  List<StickerItem> get favorites => _packs
      .expand((pack) => pack.stickers)
      .where((s) => s.isFavorite)
      .toList(growable: false);

  List<StickerItem> get recents {
    final used = _packs
        .expand((pack) => pack.stickers)
        .where((s) => s.lastUsedAt != null)
        .toList()
      ..sort((a, b) => b.lastUsedAt!.compareTo(a.lastUsedAt!));
    return used.take(24).toList(growable: false);
  }

  Future<Directory> _rootDir() async {
    if (_rootOverride != null) {
      if (!await _rootOverride.exists()) {
        await _rootOverride.create(recursive: true);
      }
      return _rootOverride;
    }
    final base = await getApplicationSupportDirectory();
    final dir = Directory(p.join(base.path, 'cupid_stickers'));
    if (!await dir.exists()) {
      await dir.create(recursive: true);
    }
    return dir;
  }

  Future<File> _manifestFile() async {
    final dir = await _rootDir();
    return File(p.join(dir.path, 'packs_manifest.json'));
  }

  Future<void> load() async {
    final file = await _manifestFile();
    if (!await file.exists()) {
      _packs = [];
      _loaded = true;
      return;
    }
    try {
      final decoded = jsonDecode(await file.readAsString()) as List<dynamic>;
      _packs = decoded
          .map((e) => StickerPack.fromJson(Map<String, dynamic>.from(e as Map)))
          .toList();
    } catch (_) {
      _packs = [];
    }
    _loaded = true;
  }

  Future<void> _save() async {
    final file = await _manifestFile();
    await file.writeAsString(
      jsonEncode(_packs.map((p) => p.toJson()).toList(growable: false)),
      flush: true,
    );
  }

  Future<StickerPack> createPack({
    required String name,
    String author = 'Me',
  }) async {
    if (!_loaded) await load();
    final pack = StickerPack(
      id: _uuid.v4(),
      name: name.trim().isEmpty ? 'My Stickers' : name.trim(),
      author: author.trim().isEmpty ? 'Me' : author.trim(),
      createdAt: DateTime.now().toUtc(),
      stickers: const [],
    );
    _packs = [..._packs, pack];
    await _save();
    return pack;
  }

  Future<StickerItem> addStickerBytes({
    required String packId,
    required List<int> bytes,
    required String extension,
  }) async {
    if (!_loaded) await load();
    final ext = extension.toLowerCase().replaceAll('.', '');
    if (!supportedExtensions.contains(ext)) {
      throw ArgumentError('Only transparent PNG and WebP stickers are supported.');
    }
    if (bytes.isEmpty || bytes.length > maxStickerBytes) {
      throw ArgumentError('Sticker file must be between 1 byte and 2 MB.');
    }

    final idx = _packs.indexWhere((pack) => pack.id == packId);
    if (idx == -1) {
      throw StateError('Sticker pack not found.');
    }

    final root = await _rootDir();
    final packDir = Directory(p.join(root.path, packId));
    if (!await packDir.exists()) {
      await packDir.create(recursive: true);
    }

    final stickerId = _uuid.v4();
    final filePath = p.join(packDir.path, '$stickerId.$ext');
    await File(filePath).writeAsBytes(bytes, flush: true);

    final item = StickerItem(
      id: stickerId,
      packId: packId,
      filePath: filePath,
      extension: ext,
    );
    final updatedPack = _packs[idx].copyWith(stickers: [..._packs[idx].stickers, item]);
    final updated = [..._packs];
    updated[idx] = updatedPack;
    _packs = updated;
    await _save();
    return item;
  }

  /// Imports a compatible folder/manifest JSON pointing to PNG/WebP sibling files.
  /// Expected manifest JSON:
  /// `{ "name": "Pack Name", "author": "Author", "stickers": ["a.webp", "b.png"] }`
  Future<StickerPack> importFromManifestFile(File manifestJsonFile) async {
    final decoded = jsonDecode(await manifestJsonFile.readAsString()) as Map<String, dynamic>;
    final name = (decoded['name'] as String?) ?? 'Imported Pack';
    final author = (decoded['author'] as String?) ?? 'External';
    final files = (decoded['stickers'] as List<dynamic>? ?? const []).cast<String>();
    final baseDir = manifestJsonFile.parent.path;

    final pack = await createPack(name: name, author: author);
    for (final relativeName in files) {
      // Prevent path traversal outside the manifest directory.
      final safeName = p.basename(relativeName);
      final candidate = File(p.join(baseDir, safeName));
      if (!await candidate.exists()) continue;
      final ext = p.extension(safeName).replaceAll('.', '').toLowerCase();
      if (!supportedExtensions.contains(ext)) continue;
      final bytes = await candidate.readAsBytes();
      if (bytes.isNotEmpty && bytes.length <= maxStickerBytes) {
        await addStickerBytes(packId: pack.id, bytes: bytes, extension: ext);
      }
    }
    return _packs.firstWhere((pk) => pk.id == pack.id);
  }

  Future<void> removePack(String packId) async {
    if (!_loaded) await load();
    final root = await _rootDir();
    final packDir = Directory(p.join(root.path, packId));
    if (await packDir.exists()) {
      await packDir.delete(recursive: true);
    }
    _packs = _packs.where((p) => p.id != packId).toList();
    await _save();
  }

  Future<void> toggleFavorite(String packId, String stickerId) async {
    if (!_loaded) await load();
    _updateSticker(packId, stickerId, (s) => s.copyWith(isFavorite: !s.isFavorite));
    await _save();
  }

  Future<void> markUsed(String packId, String stickerId) async {
    if (!_loaded) await load();
    _updateSticker(packId, stickerId, (s) => s.copyWith(lastUsedAt: DateTime.now().toUtc()));
    await _save();
  }

  void _updateSticker(
    String packId,
    String stickerId,
    StickerItem Function(StickerItem) transform,
  ) {
    final pIdx = _packs.indexWhere((pk) => pk.id == packId);
    if (pIdx == -1) return;
    final pack = _packs[pIdx];
    final nextStickers = pack.stickers
        .map((s) => s.id == stickerId ? transform(s) : s)
        .toList(growable: false);
    final nextPacks = [..._packs];
    nextPacks[pIdx] = pack.copyWith(stickers: nextStickers);
    _packs = nextPacks;
  }
}
