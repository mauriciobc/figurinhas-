import 'dart:io';

import 'package:animations/animations.dart';
import 'package:flutter/material.dart';
import 'package:stickers/generated/intl/app_localizations.dart';
import 'package:stickers/src/checker_painter.dart';
import 'package:stickers/src/constants.dart';
import 'package:stickers/src/data/load_store.dart';
import 'package:stickers/src/data/sticker_pack.dart';
import 'package:stickers/src/dialogs/delete_confirm_dialog.dart';
import 'package:stickers/src/dialogs/edit_pack_dialog.dart';
import 'package:stickers/src/globals.dart';
import 'package:stickers/src/pages/sticker_pack_page.dart';

/// WhatsApp only takes packs with at least this many stickers.
const int whatsappMinStickers = 3;

enum _PackAction { edit, delete }

class StickerPackPreviewCard extends StatefulWidget {
  final StickerPack pack;
  final Function deleteCallback;

  const StickerPackPreviewCard(this.pack, this.deleteCallback, {super.key});

  @override
  State<StickerPackPreviewCard> createState() => _StickerPackPreviewCardState();
}

class _StickerPackPreviewCardState extends State<StickerPackPreviewCard> {
  void _onAction(_PackAction action) {
    switch (action) {
      case _PackAction.edit:
        showDialog(context: context, builder: (context) => EditPackDialog(widget.pack)).then(
          (_) => setState(() {}),
        );
      case _PackAction.delete:
        showDialog<bool>(context: context, builder: (context) => DeleteConfirmDialog(widget.pack.title)).then(
          (value) async {
            if (value == true) {
              packs.remove(widget.pack);
              widget.deleteCallback();
              Directory("$packsDir/${widget.pack.id}").delete(recursive: true);
              savePacks(packs);
            }
          },
        );
    }
  }

  Widget _thumb(BuildContext context, String path, double size, double radius) {
    return Container(
      width: size,
      height: size,
      decoration: BoxDecoration(
        color: Theme.of(context).colorScheme.surfaceContainerHighest,
        borderRadius: BorderRadius.circular(radius),
      ),
      clipBehavior: Clip.antiAlias,
      child: CustomPaint(
        painter: CheckerPainter(context),
        child: Image.file(File(path), fit: BoxFit.contain, cacheWidth: 192),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final l = AppLocalizations.of(context)!;
    final theme = Theme.of(context);
    final pack = widget.pack;
    final count = pack.stickers.length;
    final missing = whatsappMinStickers - count;
    final subtitle = [
      l.stickerCount(count),
      if (pack.author.trim().isNotEmpty) l.byAuthor(pack.author),
    ].join(" · ");

    return Padding(
      padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 6),
      child: OpenContainer(
        closedColor: theme.colorScheme.surfaceContainer,
        openColor: theme.colorScheme.surface,
        middleColor: theme.colorScheme.surfaceContainer,
        closedElevation: 0,
        closedShape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(24)),
        closedBuilder: (context, open) => Padding(
          padding: const EdgeInsets.fromLTRB(16, 12, 4, 16),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              Row(
                children: [
                  if (count > 0)
                    _thumb(context, pack.trayIcon ?? pack.stickers.first.source, 44, 14)
                  else
                    Container(
                      width: 44,
                      height: 44,
                      decoration: BoxDecoration(
                        color: theme.colorScheme.surfaceContainerHighest,
                        borderRadius: BorderRadius.circular(14),
                      ),
                      child: Icon(Icons.collections_outlined, color: theme.colorScheme.onSurfaceVariant),
                    ),
                  const SizedBox(width: 12),
                  Expanded(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Text(
                          pack.title,
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: theme.textTheme.titleMedium?.copyWith(fontWeight: FontWeight.w600),
                        ),
                        Text(
                          subtitle,
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: theme.textTheme.bodySmall?.copyWith(color: theme.colorScheme.onSurfaceVariant),
                        ),
                      ],
                    ),
                  ),
                  if (pack.sentToWhatsapp)
                    Container(
                      margin: const EdgeInsets.only(left: 8),
                      padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 4),
                      decoration: BoxDecoration(
                        color: theme.colorScheme.primaryContainer,
                        borderRadius: BorderRadius.circular(12),
                      ),
                      child: Text(
                        l.inWhatsapp,
                        style: theme.textTheme.labelSmall?.copyWith(
                          color: theme.colorScheme.onPrimaryContainer,
                          fontWeight: FontWeight.w700,
                        ),
                      ),
                    ),
                  PopupMenuButton<_PackAction>(
                    tooltip: l.moreOptions,
                    onSelected: _onAction,
                    itemBuilder: (context) => [
                      PopupMenuItem(
                        value: _PackAction.edit,
                        child: ListTile(leading: const Icon(Icons.edit_outlined), title: Text(l.edit)),
                      ),
                      PopupMenuItem(
                        value: _PackAction.delete,
                        child: ListTile(leading: const Icon(Icons.delete_outline), title: Text(l.delete)),
                      ),
                    ],
                  ),
                ],
              ),
              if (count > 0) ...[
                const SizedBox(height: 12),
                SizedBox(
                  height: 64,
                  child: ListView.separated(
                    scrollDirection: Axis.horizontal,
                    padding: const EdgeInsets.only(right: 12),
                    itemCount: count,
                    separatorBuilder: (_, __) => const SizedBox(width: 8),
                    itemBuilder: (context, index) => _thumb(context, pack.stickers[index].source, 64, 16),
                  ),
                ),
              ],
              if (missing > 0) ...[
                const SizedBox(height: 12),
                Padding(
                  padding: const EdgeInsets.only(right: 12),
                  child: Material(
                    color: theme.colorScheme.secondaryContainer,
                    borderRadius: BorderRadius.circular(16),
                    clipBehavior: Clip.antiAlias,
                    child: InkWell(
                      onTap: open,
                      child: Padding(
                        padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 8),
                        child: Row(
                          children: [
                            Expanded(
                              child: Text(
                                l.missingStickers(missing),
                                style: theme.textTheme.bodySmall
                                    ?.copyWith(color: theme.colorScheme.onSecondaryContainer),
                              ),
                            ),
                            Text(
                              l.complete,
                              style: theme.textTheme.labelLarge?.copyWith(
                                color: theme.colorScheme.onSecondaryContainer,
                                fontWeight: FontWeight.w700,
                              ),
                            ),
                          ],
                        ),
                      ),
                    ),
                  ),
                ),
              ],
            ],
          ),
        ),
        openBuilder: (BuildContext context, void Function({Object? returnValue}) action) =>
            StickerPackPage(widget.pack, widget.deleteCallback),
      ),
    );
  }
}
