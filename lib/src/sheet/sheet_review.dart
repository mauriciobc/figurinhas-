// The review step of cutting a sheet: the person checks what the automatic
// cut found, sees each sticker on the original sheet and up close, and fixes
// a sticker by moving its box instead of only leaving it out.

import 'dart:math' as math;
import 'dart:typed_data';

import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:stickers/generated/intl/app_localizations.dart';
import 'package:stickers/src/checker_painter.dart';
import 'package:stickers/src/sheet/sheet_splitter.dart';

enum ReviewBackground { checker, chatLight, chatDark }

const Color _chatLight = Color(0xFFE7DDD0);
const Color _chatDark = Color(0xFF0B141A);
const Color _attention = Color(0xFFFFC857);
const Color _onAttention = Color(0xFF3A2F12);

class ReviewItem {
  Uint8List png;
  SheetPiece piece;

  /// Opened up close or adjusted: its warning no longer counts.
  bool reviewed = false;

  ReviewItem(this.png, this.piece);

  bool get needsLook => piece.flags.isNotEmpty && !reviewed;
}

/// State shared by the grid, the sheet view, the close-up and the adjust page.
class SheetReviewModel extends ChangeNotifier {
  /// The image as it was picked, for cutting by hand at full resolution.
  final Uint8List original;
  final Uint8List preview;
  final int sheetWidth, sheetHeight;
  final int capacity;
  final List<ReviewItem> items;
  final Set<int> selected = {};
  ReviewBackground background = ReviewBackground.chatLight;

  SheetReviewModel(SheetReview r, this.original, this.capacity)
      : preview = r.preview,
        sheetWidth = r.sheetWidth,
        sheetHeight = r.sheetHeight,
        items = [for (var i = 0; i < r.pngs.length; i++) ReviewItem(r.pngs[i], r.pieces[i])] {
    selected.addAll(List.generate(items.length.clamp(0, capacity), (i) => i));
  }

  int get needsLook => items.where((i) => i.needsLook).length;
  int get leftOut => items.length - selected.length;
  bool get allSelected => selected.length == items.length.clamp(0, capacity);

  /// Returns false when the pack is full.
  bool toggle(int index) {
    if (selected.contains(index)) {
      selected.remove(index);
    } else if (selected.length < capacity) {
      selected.add(index);
    } else {
      return false;
    }
    notifyListeners();
    return true;
  }

  void selectAll(bool all) {
    selected.clear();
    if (all) selected.addAll(List.generate(items.length.clamp(0, capacity), (i) => i));
    notifyListeners();
  }

  void setBackground(ReviewBackground b) {
    background = b;
    notifyListeners();
  }

  void markReviewed(int index) {
    if (items[index].reviewed) return;
    items[index].reviewed = true;
    notifyListeners();
  }

  void replace(int index, Uint8List png, SheetPiece piece) {
    items[index]
      ..png = png
      ..piece = piece
      ..reviewed = true;
    if (selected.length < capacity) selected.add(index);
    notifyListeners();
  }

  /// Adds a sticker cut by hand; returns its index.
  int add(Uint8List png, SheetPiece piece) {
    items.add(ReviewItem(png, piece)..reviewed = true);
    final index = items.length - 1;
    if (selected.length < capacity) selected.add(index);
    notifyListeners();
    return index;
  }

  /// Cuts the sticker inside a rectangle of the sheet, off the UI thread.
  Future<(Uint8List, SheetPiece)?> cut(Rect r) => compute(
        cutRegion,
        CutRequest(original, r.left.round(), r.top.round(), r.width.round(), r.height.round()),
      );
}

PieceFlag? mainFlag(SheetPiece p) => p.flags.isEmpty ? null : p.flags.first;

String flagLabel(AppLocalizations l, PieceFlag f) => switch (f) {
      PieceFlag.touching => l.flagTouching,
      PieceFlag.border => l.flagBorder,
      PieceFlag.small => l.flagSmall,
      PieceFlag.lowRes => l.flagLowRes,
    };

String flagTitle(AppLocalizations l, PieceFlag f) => switch (f) {
      PieceFlag.touching => l.flagTouchingTitle,
      PieceFlag.border => l.flagBorderTitle,
      PieceFlag.small => l.flagSmallTitle,
      PieceFlag.lowRes => l.flagLowResTitle,
    };

String flagBody(AppLocalizations l, PieceFlag f) => switch (f) {
      PieceFlag.touching => l.flagTouchingBody,
      PieceFlag.border => l.flagBorderBody,
      PieceFlag.small => l.flagSmallBody,
      PieceFlag.lowRes => l.flagLowResBody,
    };

/// The sticker on the chosen background: checker, or a light or dark chat.
class StickerBackdrop extends StatelessWidget {
  const StickerBackdrop({super.key, required this.background, required this.child, this.radius = 18});

  final ReviewBackground background;
  final Widget child;
  final double radius;

  @override
  Widget build(BuildContext context) {
    return ClipRRect(
      borderRadius: BorderRadius.circular(radius),
      child: switch (background) {
        ReviewBackground.checker => CustomPaint(painter: CheckerPainter(context), child: child),
        ReviewBackground.chatLight => ColoredBox(color: _chatLight, child: child),
        ReviewBackground.chatDark => ColoredBox(color: _chatDark, child: child),
      },
    );
  }
}

class _FlagBadge extends StatelessWidget {
  const _FlagBadge(this.text);

  final String text;

  @override
  Widget build(BuildContext context) {
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 3),
      decoration: BoxDecoration(color: _attention, borderRadius: BorderRadius.circular(10)),
      child: Text(
        text,
        style: Theme.of(context).textTheme.labelSmall?.copyWith(color: _onAttention, fontWeight: FontWeight.w700),
      ),
    );
  }
}

/// "Figurinhas" view: the grid with warnings and the background choice.
class ReviewGrid extends StatelessWidget {
  const ReviewGrid({super.key, required this.model, required this.onOpen, required this.onFull});

  final SheetReviewModel model;
  final void Function(int index) onOpen;
  final VoidCallback onFull;

  @override
  Widget build(BuildContext context) {
    final l = AppLocalizations.of(context)!;
    final theme = Theme.of(context);
    final width = MediaQuery.sizeOf(context).width;
    final columns = width < 500 ? 3 : (width < 800 ? 5 : 7);
    final needsLook = model.needsLook;
    return CustomScrollView(
      slivers: [
        SliverPadding(
          padding: const EdgeInsets.fromLTRB(20, 16, 8, 0),
          sliver: SliverToBoxAdapter(
            child: Row(
              children: [
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(l.reviewFound(model.items.length),
                          style: theme.textTheme.titleMedium?.copyWith(fontWeight: FontWeight.w700)),
                      const SizedBox(height: 2),
                      Text(l.reviewTapHint,
                          style: theme.textTheme.bodyMedium?.copyWith(color: theme.colorScheme.onSurfaceVariant)),
                    ],
                  ),
                ),
                TextButton(
                  onPressed: () => model.selectAll(!model.allSelected),
                  child: Text(model.allSelected ? l.sheetSelectNone : l.sheetSelectAll),
                ),
              ],
            ),
          ),
        ),
        if (needsLook > 0)
          SliverPadding(
            padding: const EdgeInsets.fromLTRB(16, 12, 16, 0),
            sliver: SliverToBoxAdapter(
              child: Material(
                color: _onAttention,
                borderRadius: BorderRadius.circular(14),
                clipBehavior: Clip.antiAlias,
                child: InkWell(
                  onTap: () => onOpen(model.items.indexWhere((i) => i.needsLook)),
                  child: Padding(
                    padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 12),
                    child: Row(
                      children: [
                        const Icon(Icons.error, color: _attention, size: 20),
                        const SizedBox(width: 10),
                        Expanded(
                          child: Text(l.reviewNeedsLook(needsLook),
                              style: theme.textTheme.labelLarge?.copyWith(color: _attention)),
                        ),
                        Text(l.reviewSee,
                            style:
                                theme.textTheme.labelLarge?.copyWith(color: _attention, fontWeight: FontWeight.w700)),
                      ],
                    ),
                  ),
                ),
              ),
            ),
          ),
        SliverPadding(
          padding: const EdgeInsets.fromLTRB(16, 12, 16, 4),
          sliver: SliverToBoxAdapter(
            child: BackgroundChoice(model: model),
          ),
        ),
        SliverPadding(
          padding: const EdgeInsets.fromLTRB(16, 8, 16, 24),
          sliver: SliverGrid.builder(
            itemCount: model.items.length,
            gridDelegate: SliverGridDelegateWithFixedCrossAxisCount(
              crossAxisCount: columns,
              crossAxisSpacing: 10,
              mainAxisSpacing: 10,
            ),
            itemBuilder: (context, i) => _Tile(
              model: model,
              index: i,
              onOpen: () => onOpen(i),
              onFull: onFull,
            ),
          ),
        ),
      ],
    );
  }
}

class BackgroundChoice extends StatelessWidget {
  const BackgroundChoice({super.key, required this.model});

  final SheetReviewModel model;

  @override
  Widget build(BuildContext context) {
    final l = AppLocalizations.of(context)!;
    final labels = {
      ReviewBackground.checker: l.bgChecker,
      ReviewBackground.chatLight: l.bgChatLight,
      ReviewBackground.chatDark: l.bgChatDark,
    };
    return Wrap(
      spacing: 6,
      runSpacing: 4,
      crossAxisAlignment: WrapCrossAlignment.center,
      children: [
        Text(l.reviewBackground, style: Theme.of(context).textTheme.bodySmall),
        for (final b in ReviewBackground.values)
          Padding(
            padding: EdgeInsets.zero,
            child: ChoiceChip(
              label: Text(labels[b]!),
              selected: model.background == b,
              showCheckmark: false,
              visualDensity: VisualDensity.compact,
              onSelected: (_) => model.setBackground(b),
            ),
          ),
      ],
    );
  }
}

class _Tile extends StatelessWidget {
  const _Tile({required this.model, required this.index, required this.onOpen, required this.onFull});

  final SheetReviewModel model;
  final int index;
  final VoidCallback onOpen;
  final VoidCallback onFull;

  @override
  Widget build(BuildContext context) {
    final l = AppLocalizations.of(context)!;
    final scheme = Theme.of(context).colorScheme;
    final item = model.items[index];
    final selected = model.selected.contains(index);
    final flag = item.needsLook ? mainFlag(item.piece) : null;
    return Stack(
      fit: StackFit.expand,
      children: [
        Semantics(
          button: true,
          label: "${index + 1}",
          child: GestureDetector(
            onTap: onOpen,
            child: StickerBackdrop(
              background: model.background,
              child: AnimatedOpacity(
                duration: const Duration(milliseconds: 160),
                opacity: selected ? 1 : 0.35,
                child: Padding(
                  padding: const EdgeInsets.all(8),
                  child: Image.memory(item.png, gaplessPlayback: true, filterQuality: FilterQuality.medium),
                ),
              ),
            ),
          ),
        ),
        if (flag != null)
          IgnorePointer(
            child: DecoratedBox(
              decoration: BoxDecoration(
                borderRadius: BorderRadius.circular(18),
                border: Border.all(color: _attention, width: 2.5),
              ),
            ),
          ),
        if (flag != null) Positioned(left: 6, bottom: 6, child: IgnorePointer(child: _FlagBadge(flagLabel(l, flag)))),
        Positioned(
          top: 0,
          right: 0,
          child: Semantics(
            checked: selected,
            label: selected ? l.removeFromPack : l.putBack,
            child: InkResponse(
              radius: 24,
              onTap: () {
                if (model.toggle(index)) {
                  HapticFeedback.selectionClick();
                } else {
                  onFull();
                }
              },
              child: SizedBox(
                width: 44,
                height: 44,
                child: Center(
                  child: selected
                      ? Icon(Icons.check_circle, color: scheme.primary, size: 26)
                      : Icon(Icons.radio_button_unchecked, color: Colors.white, size: 26, shadows: const [
                          Shadow(color: Colors.black54, blurRadius: 4),
                        ]),
                ),
              ),
            ),
          ),
        ),
      ],
    );
  }
}

/// Fits the sheet preview into the available space and maps sheet
/// coordinates to it.
class _SheetFrame {
  final double scale;
  final Size size;

  _SheetFrame(SheetReviewModel m, BoxConstraints c)
      : scale = math.min(c.maxWidth / m.sheetWidth, c.maxHeight / m.sheetHeight),
        size = Size(m.sheetWidth * math.min(c.maxWidth / m.sheetWidth, c.maxHeight / m.sheetHeight),
            m.sheetHeight * math.min(c.maxWidth / m.sheetWidth, c.maxHeight / m.sheetHeight));

  Rect toView(SheetPiece p) => Rect.fromLTWH(p.x * scale, p.y * scale, p.width * scale, p.height * scale);

  Rect toSheet(Rect r) => Rect.fromLTRB(r.left / scale, r.top / scale, r.right / scale, r.bottom / scale);
}

class _BoxesPainter extends CustomPainter {
  _BoxesPainter(this.model, this.frame, this.scheme, this.draft, this.textDirection);

  final SheetReviewModel model;
  final _SheetFrame frame;
  final ColorScheme scheme;
  final Rect? draft;
  final TextDirection textDirection;

  @override
  void paint(Canvas canvas, Size size) {
    for (var i = 0; i < model.items.length; i++) {
      final item = model.items[i];
      final r = frame.toView(item.piece).inflate(3);
      final selected = model.selected.contains(i);
      final color = item.needsLook ? _attention : (selected ? scheme.primary : Colors.grey);
      final paint = Paint()
        ..style = PaintingStyle.stroke
        ..strokeWidth = 2.4
        ..color = color;
      final rr = RRect.fromRectAndRadius(r, const Radius.circular(6));
      if (selected) {
        canvas.drawRRect(rr, paint);
      } else {
        _dashed(canvas, r, paint);
      }
      final tp = TextPainter(
        text: TextSpan(
          text: "${i + 1}",
          style: TextStyle(
            fontFamily: 'Roboto',
            fontSize: 11,
            fontWeight: FontWeight.w700,
            color: item.needsLook ? _onAttention : Colors.white,
          ),
        ),
        textDirection: textDirection,
      )..layout();
      final label = Rect.fromLTWH(r.left - 1, r.top - tp.height - 4, tp.width + 10, tp.height + 4);
      canvas.drawRRect(RRect.fromRectAndRadius(label, const Radius.circular(5)), Paint()..color = color);
      tp.paint(canvas, Offset(label.left + 5, label.top + 2));
    }
    final d = draft;
    if (d != null) {
      canvas.drawRect(d, Paint()..color = scheme.primary.withValues(alpha: 0.18));
      _dashed(
          canvas,
          d,
          Paint()
            ..style = PaintingStyle.stroke
            ..strokeWidth = 2
            ..color = scheme.primary);
    }
  }

  void _dashed(Canvas canvas, Rect r, Paint paint) {
    const dash = 6.0, gap = 5.0;
    void line(Offset a, Offset b) {
      final len = (b - a).distance;
      final dir = (b - a) / len;
      for (var d = 0.0; d < len; d += dash + gap) {
        canvas.drawLine(a + dir * d, a + dir * math.min(d + dash, len), paint);
      }
    }

    line(r.topLeft, r.topRight);
    line(r.topRight, r.bottomRight);
    line(r.bottomRight, r.bottomLeft);
    line(r.bottomLeft, r.topLeft);
  }

  @override
  bool shouldRepaint(_BoxesPainter old) => true;
}

/// "Na folha" view: the original sheet with a numbered box on each sticker.
class SheetBoxesView extends StatefulWidget {
  const SheetBoxesView({super.key, required this.model, required this.onOpen, required this.onMessage});

  final SheetReviewModel model;
  final void Function(int index) onOpen;
  final void Function(String text) onMessage;

  @override
  State<SheetBoxesView> createState() => _SheetBoxesViewState();
}

class _SheetBoxesViewState extends State<SheetBoxesView> {
  bool _drawing = false;
  bool _cutting = false;
  Offset? _start;
  Rect? _draft;

  Future<void> _finishDraft(_SheetFrame frame) async {
    final l = AppLocalizations.of(context)!;
    final draft = _draft;
    setState(() {
      _start = null;
      _draft = null;
    });
    if (draft == null || draft.width < 12 || draft.height < 12) return;
    setState(() => _cutting = true);
    try {
      final result = await widget.model.cut(frame.toSheet(draft));
      if (!mounted) return;
      if (result == null) {
        widget.onMessage(l.cutNothing);
      } else {
        final index = widget.model.add(result.$1, result.$2);
        widget.onMessage(l.cutAdded(index + 1));
        setState(() => _drawing = false);
      }
    } catch (e) {
      debugPrint("Cutting by hand failed: $e");
      if (mounted) widget.onMessage(l.cutNothing);
    } finally {
      if (mounted) setState(() => _cutting = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final l = AppLocalizations.of(context)!;
    final theme = Theme.of(context);
    final model = widget.model;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Padding(
          padding: const EdgeInsets.fromLTRB(20, 16, 20, 8),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text(_drawing ? l.drawHint : l.sheetViewHint, style: theme.textTheme.bodyLarge),
              if (!_drawing)
                Text(l.sheetViewHintMissing,
                    style: theme.textTheme.bodySmall?.copyWith(color: theme.colorScheme.onSurfaceVariant)),
            ],
          ),
        ),
        Expanded(
          child: Padding(
            padding: const EdgeInsets.symmetric(horizontal: 16),
            child: LayoutBuilder(builder: (context, constraints) {
              final frame = _SheetFrame(model, constraints);
              return Center(
                child: ClipRRect(
                  borderRadius: BorderRadius.circular(12),
                  child: InteractiveViewer(
                    maxScale: 6,
                    panEnabled: !_drawing,
                    child: SizedBox.fromSize(
                      size: frame.size,
                      child: GestureDetector(
                        onTapUp: _drawing
                            ? null
                            : (d) {
                                for (var i = model.items.length - 1; i >= 0; i--) {
                                  if (frame.toView(model.items[i].piece).inflate(6).contains(d.localPosition)) {
                                    widget.onOpen(i);
                                    return;
                                  }
                                }
                              },
                        onPanStart: _drawing && !_cutting
                            ? (d) => setState(() {
                                  _start = d.localPosition;
                                  _draft = Rect.fromPoints(d.localPosition, d.localPosition);
                                })
                            : null,
                        onPanUpdate: _drawing && !_cutting
                            ? (d) {
                                final s = _start;
                                if (s == null) return;
                                final p = Offset(d.localPosition.dx.clamp(0, frame.size.width),
                                    d.localPosition.dy.clamp(0, frame.size.height));
                                setState(() => _draft = Rect.fromPoints(s, p));
                              }
                            : null,
                        onPanEnd: _drawing && !_cutting ? (_) => _finishDraft(frame) : null,
                        child: Stack(
                          fit: StackFit.expand,
                          children: [
                            Image.memory(model.preview, fit: BoxFit.fill, gaplessPlayback: true),
                            CustomPaint(
                              painter:
                                  _BoxesPainter(model, frame, theme.colorScheme, _draft, Directionality.of(context)),
                            ),
                            if (_cutting) const Center(child: CircularProgressIndicator()),
                          ],
                        ),
                      ),
                    ),
                  ),
                ),
              );
            }),
          ),
        ),
        Padding(
          padding: const EdgeInsets.fromLTRB(20, 8, 16, 8),
          child: Row(
            children: [
              Expanded(
                child: Text(l.pinchToZoom,
                    style: theme.textTheme.bodySmall?.copyWith(color: theme.colorScheme.onSurfaceVariant)),
              ),
              _drawing
                  ? TextButton(onPressed: () => setState(() => _drawing = false), child: Text(l.cancel))
                  : FilledButton.tonalIcon(
                      onPressed: model.selected.length < model.capacity || model.items.length < model.capacity
                          ? () => setState(() => _drawing = true)
                          : null,
                      icon: const Icon(Icons.crop_free),
                      label: Text(l.cutOneMore),
                    ),
            ],
          ),
        ),
      ],
    );
  }
}

/// One sticker up close, on a chat background, with what to do about it.
class StickerDetailPage extends StatefulWidget {
  const StickerDetailPage({super.key, required this.model, required this.initial});

  final SheetReviewModel model;
  final int initial;

  @override
  State<StickerDetailPage> createState() => _StickerDetailPageState();
}

class _StickerDetailPageState extends State<StickerDetailPage> {
  late final PageController _pages = PageController(initialPage: widget.initial);
  late int _index = widget.initial;

  @override
  void initState() {
    super.initState();
    widget.model.addListener(_changed);
  }

  @override
  void dispose() {
    widget.model.removeListener(_changed);
    _pages.dispose();
    super.dispose();
  }

  void _changed() {
    if (mounted) setState(() {});
  }

  void _go(int delta) {
    final target = (_index + delta).clamp(0, widget.model.items.length - 1);
    _pages.animateToPage(target, duration: const Duration(milliseconds: 260), curve: Curves.easeOutCubic);
  }

  @override
  Widget build(BuildContext context) {
    final l = AppLocalizations.of(context)!;
    final model = widget.model;
    final theme = Theme.of(context);
    return Scaffold(
      appBar: AppBar(title: Text(l.detailTitle(_index + 1, model.items.length))),
      body: Column(
        children: [
          Expanded(
            child: PageView.builder(
              controller: _pages,
              itemCount: model.items.length,
              onPageChanged: (i) => setState(() => _index = i),
              itemBuilder: (context, i) => _DetailBody(model: model, index: i),
            ),
          ),
          SafeArea(
            top: false,
            child: Padding(
              padding: const EdgeInsets.fromLTRB(8, 0, 8, 8),
              child: Column(
                mainAxisSize: MainAxisSize.min,
                children: [
                  Row(
                    children: [
                      TextButton.icon(
                        onPressed: _index > 0 ? () => _go(-1) : null,
                        icon: const Icon(Icons.chevron_left),
                        label: Text(l.previousSticker),
                      ),
                      const Spacer(),
                      TextButton.icon(
                        onPressed: _index < model.items.length - 1 ? () => _go(1) : null,
                        icon: const Icon(Icons.chevron_right),
                        label: Text(l.nextSticker),
                        iconAlignment: IconAlignment.end,
                      ),
                    ],
                  ),
                  Text(l.swipeHint,
                      style: theme.textTheme.bodySmall?.copyWith(color: theme.colorScheme.onSurfaceVariant)),
                ],
              ),
            ),
          ),
        ],
      ),
    );
  }
}

class _DetailBody extends StatefulWidget {
  const _DetailBody({required this.model, required this.index});

  final SheetReviewModel model;
  final int index;

  @override
  State<_DetailBody> createState() => _DetailBodyState();
}

class _DetailBodyState extends State<_DetailBody> {
  PieceFlag? _shownFlag;

  @override
  void initState() {
    super.initState();
    final item = widget.model.items[widget.index];
    // Keep showing why it was flagged while the person looks at it.
    _shownFlag = item.needsLook ? mainFlag(item.piece) : null;
    WidgetsBinding.instance.addPostFrameCallback((_) => widget.model.markReviewed(widget.index));
  }

  Future<void> _adjust() async {
    await Navigator.of(context).push(MaterialPageRoute(
      builder: (_) => AdjustPiecePage(model: widget.model, index: widget.index),
    ));
    if (mounted) setState(() => _shownFlag = null);
  }

  @override
  Widget build(BuildContext context) {
    final l = AppLocalizations.of(context)!;
    final theme = Theme.of(context);
    final model = widget.model;
    final item = model.items[widget.index];
    final selected = model.selected.contains(widget.index);
    final flag = _shownFlag;
    final dark = model.background == ReviewBackground.chatDark;
    return ListView(
      padding: const EdgeInsets.fromLTRB(16, 8, 16, 8),
      children: [
        AspectRatio(
          aspectRatio: 1,
          child: StickerBackdrop(
            background: model.background,
            radius: 24,
            child: Stack(
              children: [
                if (model.background != ReviewBackground.checker)
                  Positioned(
                    top: 20,
                    right: 16,
                    child: Container(
                      padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 10),
                      decoration: BoxDecoration(
                        color: dark ? const Color(0xFF005C4B) : const Color(0xFFD9FDD3),
                        borderRadius: BorderRadius.circular(14),
                      ),
                      child: Text("👀", style: TextStyle(fontSize: 18, color: dark ? Colors.white : Colors.black)),
                    ),
                  ),
                Center(
                  child: FractionallySizedBox(
                    widthFactor: 0.62,
                    heightFactor: 0.62,
                    child: AnimatedOpacity(
                      duration: const Duration(milliseconds: 160),
                      opacity: selected ? 1 : 0.4,
                      child: Image.memory(item.png, gaplessPlayback: true, filterQuality: FilterQuality.medium),
                    ),
                  ),
                ),
                Positioned(
                  left: 12,
                  bottom: 12,
                  child: PopupMenuButton<ReviewBackground>(
                    tooltip: l.reviewBackground,
                    onSelected: model.setBackground,
                    itemBuilder: (_) => [
                      PopupMenuItem(value: ReviewBackground.checker, child: Text(l.bgChecker)),
                      PopupMenuItem(value: ReviewBackground.chatLight, child: Text(l.bgChatLight)),
                      PopupMenuItem(value: ReviewBackground.chatDark, child: Text(l.bgChatDark)),
                    ],
                    child: Container(
                      padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 6),
                      decoration: BoxDecoration(color: Colors.black54, borderRadius: BorderRadius.circular(16)),
                      child: Row(
                        mainAxisSize: MainAxisSize.min,
                        children: [
                          Text(
                            switch (model.background) {
                              ReviewBackground.checker => l.bgChecker,
                              ReviewBackground.chatLight => l.bgChatLight,
                              ReviewBackground.chatDark => l.bgChatDark,
                            },
                            style: const TextStyle(color: Colors.white, fontSize: 13),
                          ),
                          const Icon(Icons.arrow_drop_down, color: Colors.white, size: 18),
                        ],
                      ),
                    ),
                  ),
                ),
              ],
            ),
          ),
        ),
        if (flag != null) ...[
          const SizedBox(height: 12),
          Container(
            padding: const EdgeInsets.all(16),
            decoration: BoxDecoration(color: _onAttention, borderRadius: BorderRadius.circular(16)),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(flagTitle(l, flag),
                    style: theme.textTheme.titleSmall?.copyWith(color: _attention, fontWeight: FontWeight.w700)),
                const SizedBox(height: 4),
                Text(flagBody(l, flag), style: theme.textTheme.bodySmall?.copyWith(color: const Color(0xFFFFE3A3))),
              ],
            ),
          ),
        ],
        const SizedBox(height: 12),
        _ActionRow(
          title: l.adjustOnSheet,
          subtitle: l.adjustOnSheetHint,
          icon: Icons.crop,
          primary: true,
          onTap: _adjust,
        ),
        const SizedBox(height: 8),
        _ActionRow(
          title: selected ? l.removeFromPack : l.putBack,
          subtitle: selected ? l.removeFromPackHint : l.putBackHint,
          icon: selected ? Icons.remove_circle_outline : Icons.add_circle_outline,
          onTap: () {
            if (!model.toggle(widget.index)) {
              ScaffoldMessenger.of(context)
                ..hideCurrentSnackBar()
                ..showSnackBar(SnackBar(content: Text(l.sheetMaxReached(model.capacity))));
            }
          },
        ),
      ],
    );
  }
}

class _ActionRow extends StatelessWidget {
  const _ActionRow(
      {required this.title, required this.subtitle, required this.icon, required this.onTap, this.primary = false});

  final String title;
  final String subtitle;
  final IconData icon;
  final VoidCallback onTap;
  final bool primary;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final fg = primary ? theme.colorScheme.onPrimaryContainer : theme.colorScheme.onSurface;
    final fgSoft = primary ? theme.colorScheme.onPrimaryContainer : theme.colorScheme.onSurfaceVariant;
    return Material(
      color: primary ? theme.colorScheme.primaryContainer : theme.colorScheme.surfaceContainer,
      borderRadius: BorderRadius.circular(16),
      clipBehavior: Clip.antiAlias,
      child: InkWell(
        onTap: onTap,
        child: Padding(
          padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 12),
          child: Row(
            children: [
              Icon(icon, color: fgSoft),
              const SizedBox(width: 16),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(title, style: theme.textTheme.titleSmall?.copyWith(color: fg, fontWeight: FontWeight.w700)),
                    Text(subtitle, style: theme.textTheme.bodySmall?.copyWith(color: fgSoft)),
                  ],
                ),
              ),
              Icon(Icons.chevron_right, color: fgSoft),
            ],
          ),
        ),
      ),
    );
  }
}

enum _Handle { tl, t, tr, r, br, b, bl, l, move }

/// Moves the box of one sticker over the sheet; the sticker is cut again from
/// the new box.
class AdjustPiecePage extends StatefulWidget {
  const AdjustPiecePage({super.key, required this.model, required this.index});

  final SheetReviewModel model;
  final int index;

  @override
  State<AdjustPiecePage> createState() => _AdjustPiecePageState();
}

class _AdjustPiecePageState extends State<AdjustPiecePage> {
  /// Box in sheet pixels.
  late Rect _box;
  late final Rect _initial;
  _Handle? _handle;
  Offset? _finger;
  bool _cutting = false;
  final TransformationController _zoom = TransformationController();

  @override
  void initState() {
    super.initState();
    final p = widget.model.items[widget.index].piece;
    final pad = math.max(p.width, p.height) * 0.06;
    _initial = Rect.fromLTWH(p.x - pad, p.y - pad, p.width + 2 * pad, p.height + 2 * pad)
        .intersect(Rect.fromLTWH(0, 0, widget.model.sheetWidth.toDouble(), widget.model.sheetHeight.toDouble()));
    _box = _initial;
  }

  @override
  void dispose() {
    _zoom.dispose();
    super.dispose();
  }

  _Handle? _hit(Rect view, Offset p) {
    const t = 28.0;
    bool near(Offset a) => (a - p).distance <= t;
    if (near(view.topLeft)) return _Handle.tl;
    if (near(view.topRight)) return _Handle.tr;
    if (near(view.bottomLeft)) return _Handle.bl;
    if (near(view.bottomRight)) return _Handle.br;
    if (near(view.topCenter)) return _Handle.t;
    if (near(view.bottomCenter)) return _Handle.b;
    if (near(view.centerLeft)) return _Handle.l;
    if (near(view.centerRight)) return _Handle.r;
    if (view.contains(p)) return _Handle.move;
    return null;
  }

  void _drag(Offset delta, double scale) {
    final d = delta / scale;
    final sheet = Rect.fromLTWH(0, 0, widget.model.sheetWidth.toDouble(), widget.model.sheetHeight.toDouble());
    final min = 16 / scale;
    var l = _box.left, t = _box.top, r = _box.right, b = _box.bottom;
    switch (_handle) {
      case _Handle.tl:
        l += d.dx;
        t += d.dy;
      case _Handle.t:
        t += d.dy;
      case _Handle.tr:
        r += d.dx;
        t += d.dy;
      case _Handle.r:
        r += d.dx;
      case _Handle.br:
        r += d.dx;
        b += d.dy;
      case _Handle.b:
        b += d.dy;
      case _Handle.bl:
        l += d.dx;
        b += d.dy;
      case _Handle.l:
        l += d.dx;
      case _Handle.move:
        final w = r - l, h = b - t;
        l = (l + d.dx).clamp(0, sheet.width - w);
        t = (t + d.dy).clamp(0, sheet.height - h);
        r = l + w;
        b = t + h;
      case null:
        return;
    }
    l = l.clamp(0, sheet.width);
    t = t.clamp(0, sheet.height);
    r = r.clamp(0, sheet.width);
    b = b.clamp(0, sheet.height);
    if (r - l < min || b - t < min) return;
    setState(() => _box = Rect.fromLTRB(l, t, r, b));
  }

  Future<void> _done() async {
    final l = AppLocalizations.of(context)!;
    if (_box == _initial) {
      Navigator.of(context).pop();
      return;
    }
    setState(() => _cutting = true);
    try {
      final result = await widget.model.cut(_box);
      if (!mounted) return;
      if (result == null) {
        setState(() => _cutting = false);
        ScaffoldMessenger.of(context)
          ..hideCurrentSnackBar()
          ..showSnackBar(SnackBar(content: Text(l.cutNothing)));
        return;
      }
      widget.model.replace(widget.index, result.$1, result.$2);
      Navigator.of(context).pop();
    } catch (e) {
      debugPrint("Adjusting failed: $e");
      if (!mounted) return;
      setState(() => _cutting = false);
      ScaffoldMessenger.of(context)
        ..hideCurrentSnackBar()
        ..showSnackBar(SnackBar(content: Text(l.cutNothing)));
    }
  }

  @override
  Widget build(BuildContext context) {
    final l = AppLocalizations.of(context)!;
    final theme = Theme.of(context);
    final model = widget.model;
    final accent = theme.colorScheme.primary;
    return Scaffold(
      appBar: AppBar(title: Text(l.adjustTitle(widget.index + 1))),
      body: Column(
        children: [
          Expanded(
            child: LayoutBuilder(builder: (context, constraints) {
              final frame = _SheetFrame(model, constraints);
              return Center(
                child: SizedBox.fromSize(
                  size: frame.size,
                  child: InteractiveViewer(
                    transformationController: _zoom,
                    maxScale: 6,
                    panEnabled: false,
                    child: Builder(builder: (context) {
                      final view = Rect.fromLTRB(_box.left * frame.scale, _box.top * frame.scale,
                          _box.right * frame.scale, _box.bottom * frame.scale);
                      final zoom = _zoom.value.getMaxScaleOnAxis();
                      return GestureDetector(
                        onPanStart: _cutting
                            ? null
                            : (d) => setState(() {
                                  _handle = _hit(view, d.localPosition);
                                  _finger = d.localPosition;
                                }),
                        onPanUpdate: _cutting
                            ? null
                            : (d) {
                                _drag(d.delta, frame.scale);
                                setState(() => _finger = d.localPosition);
                              },
                        onPanEnd: (_) => setState(() {
                          _handle = null;
                          _finger = null;
                        }),
                        child: Stack(
                          clipBehavior: Clip.none,
                          fit: StackFit.expand,
                          children: [
                            Image.memory(model.preview, fit: BoxFit.fill, gaplessPlayback: true),
                            CustomPaint(painter: _AdjustPainter(view, accent, 1 / zoom)),
                            if (_cutting) const Center(child: CircularProgressIndicator()),
                            // A loupe above the finger while a handle is dragged.
                            if (_finger != null && _handle != null && _handle != _Handle.move)
                              Positioned(
                                left: _finger!.dx - 50 / zoom,
                                top: _finger!.dy - 130 / zoom,
                                child: IgnorePointer(
                                  child: Transform.scale(
                                    scale: 1 / zoom,
                                    alignment: Alignment.topLeft,
                                    child: RawMagnifier(
                                      size: const Size(100, 100),
                                      magnificationScale: 2,
                                      focalPointOffset: const Offset(0, 80),
                                      decoration: MagnifierDecoration(
                                        shape: CircleBorder(side: BorderSide(color: accent, width: 3)),
                                      ),
                                    ),
                                  ),
                                ),
                              ),
                          ],
                        ),
                      );
                    }),
                  ),
                ),
              );
            }),
          ),
          Padding(
            padding: const EdgeInsets.fromLTRB(20, 12, 20, 4),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(_cutting ? l.cutting : l.adjustHint, style: theme.textTheme.bodyLarge),
                Text(l.adjustHint2,
                    style: theme.textTheme.bodySmall?.copyWith(color: theme.colorScheme.onSurfaceVariant)),
              ],
            ),
          ),
          SafeArea(
            top: false,
            child: Padding(
              padding: const EdgeInsets.fromLTRB(16, 8, 16, 12),
              child: Row(
                children: [
                  Expanded(
                    child: OutlinedButton(
                      style: OutlinedButton.styleFrom(minimumSize: const Size.fromHeight(48)),
                      onPressed: _cutting || _box == _initial ? null : () => setState(() => _box = _initial),
                      child: Text(l.undo),
                    ),
                  ),
                  const SizedBox(width: 12),
                  Expanded(
                    child: FilledButton(
                      style: FilledButton.styleFrom(minimumSize: const Size.fromHeight(48)),
                      onPressed: _cutting ? null : _done,
                      child: Text(l.done),
                    ),
                  ),
                ],
              ),
            ),
          ),
        ],
      ),
    );
  }
}

class _AdjustPainter extends CustomPainter {
  _AdjustPainter(this.box, this.color, this.unit);

  final Rect box;
  final Color color;

  /// Undoes the zoom so lines and handles keep their size.
  final double unit;

  @override
  void paint(Canvas canvas, Size size) {
    final shade = Path()
      ..fillType = PathFillType.evenOdd
      ..addRect(Offset.zero & size)
      ..addRect(box);
    canvas.drawPath(shade, Paint()..color = Colors.black.withValues(alpha: 0.45));
    canvas.drawRect(
        box,
        Paint()
          ..style = PaintingStyle.stroke
          ..strokeWidth = 2.5 * unit
          ..color = color);
    final fill = Paint()..color = Colors.white;
    final ring = Paint()
      ..style = PaintingStyle.stroke
      ..strokeWidth = 2.5 * unit
      ..color = color;
    for (final c in [box.topLeft, box.topRight, box.bottomLeft, box.bottomRight]) {
      canvas.drawCircle(c, 9 * unit, fill);
      canvas.drawCircle(c, 9 * unit, ring);
    }
    for (final c in [box.topCenter, box.bottomCenter, box.centerLeft, box.centerRight]) {
      final horizontal = c == box.topCenter || c == box.bottomCenter;
      final r = RRect.fromRectAndRadius(
          Rect.fromCenter(center: c, width: (horizontal ? 22 : 9) * unit, height: (horizontal ? 9 : 22) * unit),
          Radius.circular(5 * unit));
      canvas.drawRRect(r, fill);
      canvas.drawRRect(r, ring);
    }
  }

  @override
  bool shouldRepaint(_AdjustPainter old) => old.box != box || old.unit != unit;
}
