import 'dart:io';

import 'package:file_picker/file_picker.dart';
import 'package:flutter/material.dart';
import 'package:stickers/generated/intl/app_localizations.dart';
import 'package:stickers/src/data/load_store.dart';
import 'package:stickers/src/dialogs/create_pack_dialog.dart';
import 'package:stickers/src/dialogs/error_dialog.dart';
import 'package:stickers/src/globals.dart';
import 'package:stickers/src/pages/default_page.dart';
import 'package:stickers/src/widgets/sticker_pack_preview_card.dart';

/// The brand green of the icon. The hero card uses it as is, so the home
/// screen carries the same colour as the launcher icon in light and dark.
const Color brandGreen = Color(0xFF00897B);
const Color brandGreenDark = Color(0xFF00544A);

class StickerPacksPage extends StatefulWidget {
  const StickerPacksPage({super.key});

  static const routeName = "/";

  @override
  State<StickerPacksPage> createState() => StickerPacksPageState();
}

class StickerPacksPageState extends State<StickerPacksPage> {
  @override
  initState() {
    super.initState();
    homeState = this;
  }

  void update() {
    if (!mounted) return;
    setState(() {});
  }

  void _openSheetImport() {
    Navigator.of(context).pushNamed("/sheet").then((_) => update());
  }

  void _createFromScratch() {
    showDialog(context: context, builder: (_) => CreatePackDialog(packs)).then(
      (_) => setState(() {
        savePacks(packs);
      }),
    );
  }

  Future<void> _importFile() async {
    FilePickerResult? result = await FilePicker.platform.pickFiles(
        type: FileType.any, allowMultiple: true, dialogTitle: AppLocalizations.of(context)!.selectPack);
    if (result == null) return;
    for (final f in result.files) {
      try {
        await importPack(File(f.path!));
        setState(() {});
      } on Exception catch (e, st) {
        debugPrint(e.toString());
        debugPrintStack(stackTrace: st);
        if (!mounted) return;
        showDialog(
            context: context,
            builder: (context) => ErrorDialog(
                title: AppLocalizations.of(context)!.couldntImportPack,
                message: AppLocalizations.of(context)!.checkPack));
      }
    }
    setState(() {});
  }

  void _showNewPackSheet() {
    showModalBottomSheet(
      context: context,
      showDragHandle: true,
      useSafeArea: true,
      builder: (sheetContext) {
        final l = AppLocalizations.of(sheetContext)!;
        void pick(VoidCallback action) {
          Navigator.of(sheetContext).pop();
          action();
        }

        return SafeArea(
          child: Padding(
            padding: const EdgeInsets.fromLTRB(16, 0, 16, 16),
            child: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                Padding(
                  padding: const EdgeInsets.fromLTRB(8, 0, 8, 16),
                  child: Text(l.newPack, style: Theme.of(sheetContext).textTheme.headlineSmall),
                ),
                _StartOption(
                  title: l.cutSheet,
                  subtitle: l.cutSheetHint,
                  badge: l.recommended,
                  highlighted: true,
                  onTap: () => pick(_openSheetImport),
                ),
                const SizedBox(height: 12),
                _StartOption(
                  title: l.createFromScratch,
                  subtitle: l.createFromScratchHint,
                  icon: Icons.draw_outlined,
                  onTap: () => pick(_createFromScratch),
                ),
                const SizedBox(height: 12),
                _StartOption(
                  title: l.importFile,
                  subtitle: l.importPackHint,
                  icon: Icons.file_open_outlined,
                  onTap: () => pick(_importFile),
                ),
              ],
            ),
          ),
        );
      },
    );
  }

  @override
  Widget build(BuildContext context) {
    final l = AppLocalizations.of(context)!;
    return DefaultSliverActivity(
      actions: [
        IconButton(
          tooltip: l.settings,
          onPressed: () {
            Navigator.of(context).pushNamed("/settings");
          },
          icon: const Icon(Icons.settings_outlined),
        )
      ],
      fab: packs.isEmpty
          ? null
          : FloatingActionButton.extended(
              onPressed: _showNewPackSheet,
              icon: const Icon(Icons.add),
              label: Text(l.newPack),
            ),
      title: l.appTitle,
      child: packs.isEmpty
          ? _EmptyHome(
              onChooseSheet: _openSheetImport,
              onCreateFromScratch: _createFromScratch,
              onImport: _importFile,
            )
          : ListView.builder(
              padding: const EdgeInsets.only(top: 4, bottom: 96),
              itemBuilder: (context, index) => StickerPackPreviewCard(packs[index], () {
                setState(() {});
              }),
              itemCount: packs.length,
            ),
    );
  }
}

/// First run: show what the app does and offer one clear first step.
class _EmptyHome extends StatelessWidget {
  final VoidCallback onChooseSheet;
  final VoidCallback onCreateFromScratch;
  final VoidCallback onImport;

  const _EmptyHome({required this.onChooseSheet, required this.onCreateFromScratch, required this.onImport});

  @override
  Widget build(BuildContext context) {
    final l = AppLocalizations.of(context)!;
    final theme = Theme.of(context);
    final sectionStyle = theme.textTheme.titleSmall?.copyWith(color: theme.colorScheme.primary);
    final steps = [l.howStep1, l.howStep2, l.howStep3];

    return ListView(
      padding: const EdgeInsets.fromLTRB(16, 4, 16, 24),
      children: [
        Container(
          decoration: BoxDecoration(color: brandGreen, borderRadius: BorderRadius.circular(28)),
          padding: const EdgeInsets.fromLTRB(24, 20, 24, 24),
          child: Column(
            children: [
              ExcludeSemantics(
                child: Image.asset("assets/icon/hero.png", height: 132, filterQuality: FilterQuality.medium),
              ),
              const SizedBox(height: 16),
              Text(
                l.homeHeroTitle,
                textAlign: TextAlign.center,
                style: theme.textTheme.headlineSmall?.copyWith(color: Colors.white, fontWeight: FontWeight.w700),
              ),
              const SizedBox(height: 8),
              Text(
                l.homeHeroBody,
                textAlign: TextAlign.center,
                style: theme.textTheme.bodyMedium?.copyWith(color: const Color(0xFFE0F2EF)),
              ),
              const SizedBox(height: 20),
              SizedBox(
                width: double.infinity,
                child: FilledButton(
                  style: FilledButton.styleFrom(
                    backgroundColor: Colors.white,
                    foregroundColor: brandGreenDark,
                    minimumSize: const Size(0, 52),
                    textStyle: theme.textTheme.titleMedium?.copyWith(fontWeight: FontWeight.w700),
                  ),
                  onPressed: onChooseSheet,
                  child: Text(l.homeHeroButton),
                ),
              ),
            ],
          ),
        ),
        const SizedBox(height: 28),
        Padding(
          padding: const EdgeInsets.symmetric(horizontal: 8),
          child: Text(l.howItWorks, style: sectionStyle),
        ),
        const SizedBox(height: 8),
        for (var i = 0; i < steps.length; i++)
          Padding(
            padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 6),
            child: Row(
              children: [
                CircleAvatar(
                  radius: 16,
                  backgroundColor: theme.colorScheme.surfaceContainerHighest,
                  child: Text(
                    "${i + 1}",
                    style: theme.textTheme.titleSmall?.copyWith(color: theme.colorScheme.primary),
                  ),
                ),
                const SizedBox(width: 16),
                Expanded(child: Text(steps[i], style: theme.textTheme.bodyLarge)),
              ],
            ),
          ),
        const SizedBox(height: 24),
        Padding(
          padding: const EdgeInsets.symmetric(horizontal: 8),
          child: Text(l.otherWaysToStart, style: sectionStyle),
        ),
        const SizedBox(height: 12),
        _StartOption(
          title: l.createFromScratch,
          subtitle: l.createFromScratchHint,
          icon: Icons.draw_outlined,
          onTap: onCreateFromScratch,
        ),
        const SizedBox(height: 8),
        _StartOption(
          title: l.import,
          subtitle: l.importPackHint,
          icon: Icons.file_open_outlined,
          onTap: onImport,
        ),
      ],
    );
  }
}

/// One way to start a pack: a tappable row with a title and a short hint.
class _StartOption extends StatelessWidget {
  final String title;
  final String subtitle;
  final IconData? icon;
  final String? badge;
  final bool highlighted;
  final VoidCallback onTap;

  const _StartOption({
    required this.title,
    required this.subtitle,
    required this.onTap,
    this.icon,
    this.badge,
    this.highlighted = false,
  });

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final fg = highlighted ? Colors.white : theme.colorScheme.onSurface;
    final fgSoft = highlighted ? const Color(0xFFE0F2EF) : theme.colorScheme.onSurfaceVariant;
    return Material(
      color: highlighted ? brandGreen : theme.colorScheme.surfaceContainer,
      borderRadius: BorderRadius.circular(20),
      clipBehavior: Clip.antiAlias,
      child: InkWell(
        onTap: onTap,
        child: ConstrainedBox(
          constraints: const BoxConstraints(minHeight: 64),
          child: Padding(
            padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 12),
            child: Row(
              children: [
                SizedBox(
                  width: 48,
                  height: 48,
                  child: highlighted
                      ? Image.asset("assets/icon/hero.png", filterQuality: FilterQuality.medium)
                      : Icon(icon, color: fgSoft, size: 28),
                ),
                const SizedBox(width: 16),
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(title, style: theme.textTheme.titleMedium?.copyWith(color: fg, fontWeight: FontWeight.w600)),
                      const SizedBox(height: 2),
                      Text(subtitle, style: theme.textTheme.bodySmall?.copyWith(color: fgSoft)),
                    ],
                  ),
                ),
                if (badge != null)
                  Container(
                    margin: const EdgeInsets.only(left: 8),
                    padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 4),
                    decoration: BoxDecoration(color: Colors.white, borderRadius: BorderRadius.circular(12)),
                    child: Text(
                      badge!,
                      style: theme.textTheme.labelSmall?.copyWith(color: brandGreenDark, fontWeight: FontWeight.w700),
                    ),
                  )
                else
                  Icon(Icons.chevron_right, color: fgSoft),
              ],
            ),
          ),
        ),
      ),
    );
  }
}
