import 'dart:io';

import 'package:file_picker/file_picker.dart';
import 'package:flutter/material.dart';
import 'package:image_picker/image_picker.dart';

import '../../../core/stickers/sticker_store.dart';

/// User-managed sticker picker & pack manager (zero bundled stickers).
/// Supports Recents, Favorites, personal packs, photo-to-sticker creation,
/// and compatible transparent PNG/WebP + JSON manifest import.
class StickerPickerSheet extends StatefulWidget {
  const StickerPickerSheet({
    super.key,
    required this.store,
    required this.onSelectSticker,
  });

  final StickerStore store;
  final Future<void> Function(StickerItem sticker, List<int> bytes) onSelectSticker;

  @override
  State<StickerPickerSheet> createState() => _StickerPickerSheetState();
}

class _StickerPickerSheetState extends State<StickerPickerSheet> {
  final ImagePicker _imagePicker = ImagePicker();
  String _selectedTab = 'recents'; // 'recents', 'favorites', or pack.id
  bool _loading = true;
  String? _status;

  @override
  void initState() {
    super.initState();
    _init();
  }

  Future<void> _init() async {
    await widget.store.load();
    if (!mounted) return;
    setState(() => _loading = false);
  }

  Future<StickerPack> _ensureDefaultPack() async {
    if (widget.store.packs.isNotEmpty) {
      final matching = widget.store.packs.where((p) => p.id == _selectedTab);
      if (matching.isNotEmpty) return matching.first;
      return widget.store.packs.first;
    }
    return widget.store.createPack(name: 'My Stickers', author: 'Me');
  }

  Future<void> _createFromPhoto() async {
    try {
      final XFile? img = await _imagePicker.pickImage(
        source: ImageSource.gallery,
        maxWidth: 512,
        maxHeight: 512,
        imageQuality: 90,
      );
      if (img == null) return;
      final pack = await _ensureDefaultPack();
      final bytes = await img.readAsBytes();
      final lower = img.name.toLowerCase();
      final ext = lower.endsWith('.webp') ? 'webp' : 'png';
      await widget.store.addStickerBytes(packId: pack.id, bytes: bytes, extension: ext);
      if (!mounted) return;
      setState(() {
        _selectedTab = pack.id;
        _status = 'Added sticker to "${pack.name}".';
      });
    } catch (_) {
      if (mounted) setState(() => _status = 'Could not create sticker from photo (use PNG/WebP ≤ 2 MB).');
    }
  }

  Future<void> _importFilesOrManifest() async {
    try {
      final result = await FilePicker.platform.pickFiles(
        allowMultiple: true,
        type: FileType.custom,
        allowedExtensions: const ['png', 'webp', 'json'],
      );
      if (result == null || result.files.isEmpty) return;

      final manifestFiles = result.files.where(
        (f) => (f.extension ?? '').toLowerCase() == 'json' && f.path != null,
      );
      if (manifestFiles.isNotEmpty) {
        final imported = await widget.store.importFromManifestFile(File(manifestFiles.first.path!));
        if (!mounted) return;
        setState(() {
          _selectedTab = imported.id;
          _status = 'Imported pack "${imported.name}" (${imported.stickers.length} stickers).';
        });
        return;
      }

      final pack = await _ensureDefaultPack();
      var added = 0;
      for (final file in result.files) {
        if (file.path == null) continue;
        final ext = (file.extension ?? '').toLowerCase();
        if (!StickerStore.supportedExtensions.contains(ext)) continue;
        final bytes = await File(file.path!).readAsBytes();
        if (bytes.isNotEmpty && bytes.length <= StickerStore.maxStickerBytes) {
          await widget.store.addStickerBytes(packId: pack.id, bytes: bytes, extension: ext);
          added++;
        }
      }
      if (!mounted) return;
      setState(() {
        _selectedTab = pack.id;
        _status = added > 0
            ? 'Imported $added sticker(s) into "${pack.name}".'
            : 'No compatible PNG/WebP stickers found.';
      });
    } catch (_) {
      if (mounted) setState(() => _status = 'Import failed. Verify PNG/WebP or JSON format.');
    }
  }

  Future<void> _newPackDialog() async {
    final controller = TextEditingController();
    final name = await showDialog<String>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: const Text('Create sticker pack'),
        content: TextField(
          controller: controller,
          maxLength: 40,
          decoration: const InputDecoration(hintText: 'Pack name'),
        ),
        actions: [
          TextButton(onPressed: () => Navigator.of(ctx).pop(), child: const Text('Cancel')),
          FilledButton(
            onPressed: () => Navigator.of(ctx).pop(controller.text.trim()),
            child: const Text('Create'),
          ),
        ],
      ),
    );
    controller.dispose();
    if (name == null || name.isEmpty) return;
    final pack = await widget.store.createPack(name: name);
    if (!mounted) return;
    setState(() => _selectedTab = pack.id);
  }

  Future<void> _removeCurrentPack(StickerPack pack) async {
    final ok = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: Text('Remove "${pack.name}"?'),
        content: const Text('Deletes this local sticker pack and its cached stickers.'),
        actions: [
          TextButton(onPressed: () => Navigator.of(ctx).pop(false), child: const Text('Cancel')),
          FilledButton(onPressed: () => Navigator.of(ctx).pop(true), child: const Text('Remove')),
        ],
      ),
    );
    if (ok != true) return;
    await widget.store.removePack(pack.id);
    if (!mounted) return;
    setState(() => _selectedTab = 'recents');
  }

  List<StickerItem> _visibleStickers() {
    if (_selectedTab == 'recents') return widget.store.recents;
    if (_selectedTab == 'favorites') return widget.store.favorites;
    final pack = widget.store.packs.where((p) => p.id == _selectedTab);
    return pack.isEmpty ? const [] : pack.first.stickers;
  }

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final stickers = _visibleStickers();
    final activePack = widget.store.packs.where((p) => p.id == _selectedTab).firstOrNull;

    return SizedBox(
      height: 360,
      child: Column(
        children: [
          Padding(
            padding: const EdgeInsets.fromLTRB(12, 10, 12, 6),
            child: Row(
              children: [
                Text(
                  'Stickers',
                  style: Theme.of(context).textTheme.titleSmall?.copyWith(fontWeight: FontWeight.w700),
                ),
                const Spacer(),
                IconButton(
                  tooltip: 'Create from photo',
                  icon: const Icon(Icons.add_photo_alternate_outlined),
                  onPressed: _createFromPhoto,
                ),
                IconButton(
                  tooltip: 'Import PNG/WebP or JSON pack',
                  icon: const Icon(Icons.file_upload_outlined),
                  onPressed: _importFilesOrManifest,
                ),
                IconButton(
                  tooltip: 'New pack',
                  icon: const Icon(Icons.create_new_folder_outlined),
                  onPressed: _newPackDialog,
                ),
                if (activePack != null)
                  IconButton(
                    tooltip: 'Remove pack',
                    icon: Icon(Icons.delete_outline, color: scheme.error),
                    onPressed: () => _removeCurrentPack(activePack),
                  ),
              ],
            ),
          ),
          if (_status != null)
            Padding(
              padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 2),
              child: Text(
                _status!,
                style: TextStyle(fontSize: 11, color: scheme.onSurfaceVariant),
              ),
            ),
          SizedBox(
            height: 40,
            child: ListView(
              scrollDirection: Axis.horizontal,
              padding: const EdgeInsets.symmetric(horizontal: 8),
              children: [
                _tabChip('recents', 'Recents'),
                _tabChip('favorites', 'Favorites'),
                ...widget.store.packs.map((pk) => _tabChip(pk.id, pk.name)),
              ],
            ),
          ),
          const Divider(height: 1),
          Expanded(
            child: _loading
                ? const Center(child: CircularProgressIndicator())
                : stickers.isEmpty
                    ? Center(
                        child: Padding(
                          padding: const EdgeInsets.all(24),
                          child: Text(
                            widget.store.packs.isEmpty
                                ? 'No stickers yet. CupidChat includes zero built-in stickers — '
                                    'add your own from a photo or import transparent PNG/WebP packs.'
                                : 'Nothing in this section yet.',
                            textAlign: TextAlign.center,
                            style: TextStyle(color: scheme.onSurfaceVariant, fontSize: 13),
                          ),
                        ),
                      )
                    : GridView.builder(
                        padding: const EdgeInsets.all(10),
                        gridDelegate: const SliverGridDelegateWithFixedCrossAxisCount(
                          crossAxisCount: 4,
                          crossAxisSpacing: 8,
                          mainAxisSpacing: 8,
                        ),
                        itemCount: stickers.length,
                        itemBuilder: (context, index) {
                          final item = stickers[index];
                          final file = File(item.filePath);
                          return InkWell(
                            borderRadius: BorderRadius.circular(12),
                            onTap: () async {
                              if (!await file.exists()) return;
                              final bytes = await file.readAsBytes();
                              await widget.store.markUsed(item.packId, item.id);
                              if (context.mounted) Navigator.of(context).pop();
                              await widget.onSelectSticker(item, bytes);
                            },
                            onLongPress: () async {
                              await widget.store.toggleFavorite(item.packId, item.id);
                              if (mounted) {
                                setState(() {
                                  _status = item.isFavorite
                                      ? 'Removed from Favorites.'
                                      : 'Added to Favorites.';
                                });
                              }
                            },
                            child: Stack(
                              children: [
                                Positioned.fill(
                                  child: Padding(
                                    padding: const EdgeInsets.all(4),
                                    child: Image.file(
                                      file,
                                      fit: BoxFit.contain,
                                      errorBuilder: (_, __, ___) =>
                                          const Icon(Icons.broken_image_outlined),
                                    ),
                                  ),
                                ),
                                if (item.isFavorite)
                                  Positioned(
                                    right: 2,
                                    top: 2,
                                    child: Icon(
                                      Icons.star_rounded,
                                      size: 14,
                                      color: scheme.primary,
                                    ),
                                  ),
                              ],
                            ),
                          );
                        },
                      ),
          ),
        ],
      ),
    );
  }

  Widget _tabChip(String id, String label) {
    final selected = _selectedTab == id;
    return Padding(
      padding: const EdgeInsets.symmetric(horizontal: 4, vertical: 4),
      child: ChoiceChip(
        label: Text(label, style: const TextStyle(fontSize: 12)),
        selected: selected,
        onSelected: (_) => setState(() => _selectedTab = id),
        visualDensity: VisualDensity.compact,
      ),
    );
  }
}
