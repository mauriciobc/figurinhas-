import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:image_editor/image_editor.dart' hide ImageSource;
import 'package:image_picker/image_picker.dart';
import 'package:stickers/generated/intl/app_localizations.dart';
import 'package:stickers/src/checker_painter.dart';
import 'package:stickers/src/constants.dart';
import 'package:stickers/src/data/load_store.dart';
import 'package:stickers/src/data/sticker.dart';
import 'package:stickers/src/data/sticker_pack.dart';
import 'package:stickers/src/globals.dart';
import 'package:stickers/src/sheet/sheet_splitter.dart';
import 'package:stickers/src/util.dart';

/// WhatsApp limits.
const int _maxStickers = 30;
const int _minStickers = 3;
const int _maxStaticBytes = 100 * 1024;

enum _Stage { intro, working, review, nothingFound, saving }

/// Picks one image holding many stickers, cuts it into separate stickers,
/// lets the person leave some out and saves the rest as a new pack, or into
/// [pack] when one is given.
class SheetImportPage extends StatefulWidget {
  const SheetImportPage({super.key, this.pack, this.imagePath});

  static const routeName = "/sheet";

  final StickerPack? pack;

  /// A sheet that was shared to the app; it is cut as soon as the page opens.
  final String? imagePath;

  @override
  State<SheetImportPage> createState() => _SheetImportPageState();
}

class _SheetImportPageState extends State<SheetImportPage> {
  _Stage _stage = _Stage.intro;
  List<Uint8List> _stickers = [];
  final Set<int> _selected = {};
  int _saved = 0;

  int get _capacity => _maxStickers - (widget.pack?.stickers.length ?? 0);

  @override
  void initState() {
    super.initState();
    final path = widget.imagePath;
    if (path != null) {
      _stage = _Stage.working;
      WidgetsBinding.instance.addPostFrameCallback((_) => _split(() => File(path).readAsBytes()));
    }
  }

  Future<void> _pickAndSplit() async {
    final XFile? file = await ImagePicker().pickImage(source: ImageSource.gallery, requestFullMetadata: false);
    if (file == null || !mounted) return;
    await _split(file.readAsBytes);
  }

  Future<void> _split(Future<Uint8List> Function() read) async {
    final l = AppLocalizations.of(context)!;
    setState(() => _stage = _Stage.working);
    try {
      final bytes = await read();
      final stickers = await compute(splitSheetToPngs, bytes);
      if (!mounted) return;
      setState(() {
        _stickers = stickers;
        _selected
          ..clear()
          ..addAll(List.generate(stickers.length.clamp(0, _capacity), (i) => i));
        _stage = stickers.isEmpty ? _Stage.nothingFound : _Stage.review;
      });
    } catch (e) {
      debugPrint("Sheet split failed: $e");
      if (!mounted) return;
      setState(() => _stage = _stickers.isEmpty ? _Stage.intro : _Stage.review);
      _snack(l.sheetCouldntRead);
    }
  }

  void _toggle(int index) {
    final l = AppLocalizations.of(context)!;
    setState(() {
      if (_selected.contains(index)) {
        _selected.remove(index);
      } else if (_selected.length < _capacity) {
        _selected.add(index);
      } else {
        _snack(l.sheetMaxReached(_capacity));
        return;
      }
      HapticFeedback.selectionClick();
    });
  }

  void _selectAll(bool all) {
    setState(() {
      _selected.clear();
      if (all) _selected.addAll(List.generate(_stickers.length.clamp(0, _capacity), (i) => i));
    });
  }

  void _snack(String text) {
    ScaffoldMessenger.of(context)
      ..hideCurrentSnackBar()
      ..showSnackBar(SnackBar(content: Text(text)));
  }

  Future<void> _confirm() async {
    StickerPack? pack = widget.pack;
    if (pack == null) {
      final names = await showModalBottomSheet<(String, String)>(
        context: context,
        isScrollControlled: true,
        showDragHandle: true,
        builder: (_) => const _NewPackSheet(),
      );
      if (names == null || !mounted) return;
      pack = StickerPack(names.$1, names.$2, "pack_${DateTime.now().millisecondsSinceEpoch}", [], "0", false);
    }
    await _save(pack, isNew: widget.pack == null);
  }

  Future<void> _save(StickerPack pack, {required bool isNew}) async {
    final l = AppLocalizations.of(context)!;
    setState(() {
      _stage = _Stage.saving;
      _saved = 0;
    });
    final order = _selected.toList()..sort();
    try {
      final dir = Directory("$packsDir/${pack.id}");
      await dir.create(recursive: true);
      final stamp = DateTime.now().millisecondsSinceEpoch;
      final added = <Sticker>[];
      for (final i in order) {
        final webp = await _encodeWebp(_stickers[i]);
        final out = File("${dir.path}/sheet_${stamp}_$i.webp");
        await out.writeAsBytes(webp);
        added.add(Sticker(out.path, ["❤"]));
        if (mounted) setState(() => _saved++);
      }
      pack.stickers.addAll(added);
      if (isNew) packs.add(pack);
      pack.onEdit();
      savePacks(packs);
      homeState?.update();
      if (!mounted) return;
      if (isNew) {
        Navigator.of(context).pushReplacementNamed("/pack", arguments: pack);
      } else {
        Navigator.of(context).pop(true);
      }
    } catch (e) {
      debugPrint("Saving sheet stickers failed: $e");
      if (!mounted) return;
      setState(() => _stage = _Stage.review);
      _snack(l.sheetSaveFailed);
    }
  }

  /// Encodes a 512×512 PNG as lossy WebP under WhatsApp's 100 KB limit.
  static Future<Uint8List> _encodeWebp(Uint8List png) async {
    for (final quality in const [85, 72, 60, 45, 30, 15]) {
      final option = ImageMergeOption(canvasSize: const Size.square(512), format: OutputFormat.webp_lossy(quality));
      option.addImage(MergeImageConfig(
        image: MemoryImageSource(png),
        position: const ImagePosition(Offset.zero, Size.square(512)),
      ));
      final out = await ImageMerger.mergeToMemory(option: option);
      if (out != null && out.length < _maxStaticBytes) return out;
    }
    throw Exception("Sticker stays above ${_maxStaticBytes ~/ 1024} KB");
  }

  @override
  Widget build(BuildContext context) {
    final l = AppLocalizations.of(context)!;
    return Scaffold(
      appBar: AppBar(
        title: Text(l.sheetImport),
        actions: [
          if (_stage == _Stage.review)
            IconButton(
              tooltip: l.sheetChooseAnother,
              onPressed: _pickAndSplit,
              icon: const Icon(Icons.image_search_outlined),
            ),
        ],
      ),
      body: AnimatedSwitcher(
        duration: const Duration(milliseconds: 220),
        switchInCurve: Curves.easeOutCubic,
        child: switch (_stage) {
          _Stage.intro => _Message(
              key: const ValueKey("intro"),
              icon: Icons.auto_awesome_mosaic_outlined,
              title: l.sheetIntroTitle,
              body: l.sheetIntroBody,
              note: l.sheetIntroTip,
              action: FilledButton.icon(
                onPressed: _pickAndSplit,
                icon: const Icon(Icons.photo_library_outlined),
                label: Text(l.sheetChooseImage),
              ),
            ),
          _Stage.nothingFound => _Message(
              key: const ValueKey("empty"),
              icon: Icons.image_not_supported_outlined,
              title: l.sheetNothingFound,
              body: l.sheetNothingFoundBody,
              action: FilledButton.tonalIcon(
                onPressed: _pickAndSplit,
                icon: const Icon(Icons.photo_library_outlined),
                label: Text(l.sheetChooseAnother),
              ),
            ),
          _Stage.working => _Progress(key: const ValueKey("working"), label: l.sheetWorking),
          _Stage.saving => _Progress(
              key: const ValueKey("saving"),
              label: l.sheetSaving,
              value: _selected.isEmpty ? null : _saved / _selected.length,
            ),
          _Stage.review => _buildReview(context, l),
        },
      ),
      bottomNavigationBar: _stage == _Stage.review ? _buildBottomBar(context, l) : null,
    );
  }

  Widget _buildReview(BuildContext context, AppLocalizations l) {
    final theme = Theme.of(context);
    final allSelected = _selected.length == _stickers.length.clamp(0, _capacity);
    return CustomScrollView(
      key: const ValueKey("review"),
      slivers: [
        SliverPadding(
          padding: const EdgeInsets.fromLTRB(16, 16, 8, 4),
          sliver: SliverToBoxAdapter(
            child: Row(
              children: [
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(l.sheetFound(_stickers.length, _selected.length), style: theme.textTheme.titleMedium),
                      const SizedBox(height: 2),
                      Text(
                        l.sheetTapToToggle,
                        style: theme.textTheme.bodyMedium?.copyWith(color: theme.colorScheme.onSurfaceVariant),
                      ),
                    ],
                  ),
                ),
                TextButton(
                  onPressed: () => _selectAll(!allSelected),
                  child: Text(allSelected ? l.sheetSelectNone : l.sheetSelectAll),
                ),
              ],
            ),
          ),
        ),
        SliverPadding(
          padding: const EdgeInsets.fromLTRB(12, 8, 12, 24),
          sliver: SliverGrid.builder(
            itemCount: _stickers.length,
            gridDelegate: SliverGridDelegateWithFixedCrossAxisCount(
              crossAxisCount: colCount(MediaQuery.sizeOf(context).width),
              crossAxisSpacing: 8,
              mainAxisSpacing: 8,
            ),
            itemBuilder: (context, i) => _StickerTile(
              png: _stickers[i],
              index: i,
              selected: _selected.contains(i),
              onTap: () => _toggle(i),
            ),
          ),
        ),
      ],
    );
  }

  Widget _buildBottomBar(BuildContext context, AppLocalizations l) {
    final theme = Theme.of(context);
    final count = _selected.length;
    final total = count + (widget.pack?.stickers.length ?? 0);
    final String? hint = total < _minStickers
        ? l.sheetNeedThree
        : _stickers.length > _capacity
            ? l.sheetMaxReached(_capacity)
            : null;
    return Material(
      color: theme.colorScheme.surfaceContainer,
      child: SafeArea(
        top: false,
        child: Padding(
          padding: const EdgeInsets.fromLTRB(16, 12, 16, 12),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              if (hint != null) ...[
                Text(
                  hint,
                  textAlign: TextAlign.center,
                  style: theme.textTheme.bodySmall?.copyWith(color: theme.colorScheme.onSurfaceVariant),
                ),
                const SizedBox(height: 8),
              ],
              FilledButton.icon(
                style: FilledButton.styleFrom(minimumSize: const Size.fromHeight(48)),
                onPressed: count == 0 || total < _minStickers ? null : _confirm,
                icon: Icon(widget.pack == null ? Icons.add : Icons.playlist_add),
                label: Text(widget.pack == null ? l.sheetCreatePack(count) : l.sheetAddToPack(count)),
              ),
            ],
          ),
        ),
      ),
    );
  }
}

class _StickerTile extends StatelessWidget {
  const _StickerTile({required this.png, required this.index, required this.selected, required this.onTap});

  final Uint8List png;
  final int index;
  final bool selected;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    const radius = BorderRadius.all(Radius.circular(16));
    return Semantics(
      button: true,
      selected: selected,
      label: "${index + 1}",
      child: Material(
        shape: RoundedRectangleBorder(
          borderRadius: radius,
          side: BorderSide(
            color: selected ? scheme.primary : scheme.outlineVariant,
            width: selected ? 2.5 : 1,
          ),
        ),
        clipBehavior: Clip.antiAlias,
        child: InkWell(
          onTap: onTap,
          child: Stack(
            fit: StackFit.expand,
            children: [
              CustomPaint(painter: CheckerPainter(context)),
              AnimatedOpacity(
                duration: const Duration(milliseconds: 160),
                opacity: selected ? 1 : 0.35,
                child: Padding(
                  padding: const EdgeInsets.all(4),
                  child: Image.memory(png, gaplessPlayback: true, filterQuality: FilterQuality.medium),
                ),
              ),
              Positioned(
                top: 6,
                right: 6,
                child: AnimatedSwitcher(
                  duration: const Duration(milliseconds: 160),
                  child: selected
                      ? Icon(Icons.check_circle, key: const ValueKey(true), color: scheme.primary, size: 24)
                      : Icon(Icons.radio_button_unchecked,
                          key: const ValueKey(false), color: scheme.onSurfaceVariant, size: 24),
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }
}

class _Message extends StatelessWidget {
  const _Message({super.key, required this.icon, required this.title, required this.body, this.note, this.action});

  final IconData icon;
  final String title;
  final String body;
  final String? note;
  final Widget? action;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    return Center(
      child: SingleChildScrollView(
        padding: const EdgeInsets.symmetric(horizontal: 32, vertical: 24),
        child: ConstrainedBox(
          constraints: const BoxConstraints(maxWidth: 420),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              Icon(icon, size: 56, color: theme.colorScheme.primary),
              const SizedBox(height: 24),
              Text(title, textAlign: TextAlign.center, style: theme.textTheme.headlineSmall),
              const SizedBox(height: 12),
              Text(
                body,
                textAlign: TextAlign.center,
                style: theme.textTheme.bodyLarge?.copyWith(color: theme.colorScheme.onSurfaceVariant),
              ),
              if (note != null) ...[
                const SizedBox(height: 8),
                Text(
                  note!,
                  textAlign: TextAlign.center,
                  style: theme.textTheme.bodySmall?.copyWith(color: theme.colorScheme.onSurfaceVariant),
                ),
              ],
              if (action != null) ...[const SizedBox(height: 32), action!],
            ],
          ),
        ),
      ),
    );
  }
}

class _Progress extends StatelessWidget {
  const _Progress({super.key, required this.label, this.value});

  final String label;
  final double? value;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    return Center(
      child: Padding(
        padding: const EdgeInsets.all(32),
        child: ConstrainedBox(
          constraints: const BoxConstraints(maxWidth: 320),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              LinearProgressIndicator(value: value, borderRadius: BorderRadius.circular(4)),
              const SizedBox(height: 16),
              Text(label, style: theme.textTheme.bodyLarge),
            ],
          ),
        ),
      ),
    );
  }
}

/// Bottom sheet asking for the new pack's name and author.
class _NewPackSheet extends StatefulWidget {
  const _NewPackSheet();

  @override
  State<_NewPackSheet> createState() => _NewPackSheetState();
}

class _NewPackSheetState extends State<_NewPackSheet> {
  final _formKey = GlobalKey<FormState>();
  final _title = TextEditingController();
  late final TextEditingController _author =
      TextEditingController(text: packs.isNotEmpty ? packs.last.author : "");

  @override
  void dispose() {
    _title.dispose();
    _author.dispose();
    super.dispose();
  }

  void _submit() {
    if (!_formKey.currentState!.validate()) return;
    Navigator.of(context).pop((_title.text.trim(), _author.text.trim()));
  }

  @override
  Widget build(BuildContext context) {
    final l = AppLocalizations.of(context)!;
    return Padding(
      padding: EdgeInsets.fromLTRB(24, 0, 24, 24 + MediaQuery.viewInsetsOf(context).bottom),
      child: Form(
        key: _formKey,
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Text(l.sheetNewPackTitle, style: Theme.of(context).textTheme.titleLarge),
            const SizedBox(height: 16),
            TextFormField(
              controller: _title,
              autofocus: true,
              maxLength: 128,
              textCapitalization: TextCapitalization.sentences,
              textInputAction: TextInputAction.next,
              validator: (v) => titleValidator(v?.trim(), context),
              decoration: InputDecoration(labelText: l.packTitle, border: const OutlineInputBorder()),
            ),
            const SizedBox(height: 8),
            TextFormField(
              controller: _author,
              maxLength: 128,
              textCapitalization: TextCapitalization.words,
              textInputAction: TextInputAction.done,
              onFieldSubmitted: (_) => _submit(),
              validator: (v) => authorValidator(v?.trim(), context),
              decoration: InputDecoration(labelText: l.author, border: const OutlineInputBorder()),
            ),
            const SizedBox(height: 16),
            FilledButton(
              style: FilledButton.styleFrom(minimumSize: const Size.fromHeight(48)),
              onPressed: _submit,
              child: Text(l.createPack),
            ),
          ],
        ),
      ),
    );
  }
}
