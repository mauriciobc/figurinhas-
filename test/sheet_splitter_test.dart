import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:image/image.dart' as img;
import 'package:stickers/src/sheet/sheet_splitter.dart';

/// Builds a synthetic sticker sheet: [cols]×[rows] stickers on a transparent
/// canvas. Each sticker is a round figure with a caption bar under it (with a
/// gap in between, like real sticker art), a white outline and, on some, a
/// small floating heart. Two neighbours touch, as they often do on real sheets.
img.Image syntheticSheet({int cols = 4, int rows = 5, int cell = 240}) {
  final sheet = img.Image(width: cols * cell, height: rows * cell, numChannels: 4);
  final palette = [
    img.ColorRgba8(233, 87, 63, 255),
    img.ColorRgba8(59, 130, 246, 255),
    img.ColorRgba8(16, 185, 129, 255),
    img.ColorRgba8(245, 158, 11, 255),
    img.ColorRgba8(139, 92, 246, 255),
  ];
  final white = img.ColorRgba8(255, 255, 255, 255);
  for (var r = 0; r < rows; r++) {
    for (var c = 0; c < cols; c++) {
      final x0 = c * cell, y0 = r * cell;
      final color = palette[(r * cols + c) % palette.length];
      final cx = x0 + cell ~/ 2, cy = y0 + (cell * 0.40).round();
      final radius = (cell * 0.30).round();
      img.fillCircle(sheet, x: cx, y: cy, radius: radius + 4, color: white);
      img.fillCircle(sheet, x: cx, y: cy, radius: radius, color: color);
      // Caption bar below the figure, separated by a small gap.
      final top = cy + radius + 10;
      img.fillRect(sheet, x1: x0 + 40, y1: top, x2: x0 + cell - 40, y2: top + 28, color: white, radius: 8);
      img.fillRect(sheet, x1: x0 + 44, y1: top + 4, x2: x0 + cell - 44, y2: top + 24, color: color, radius: 6);
      if ((r + c).isEven) {
        img.fillCircle(sheet, x: x0 + cell - 38, y: y0 + 34, radius: 9, color: palette[0]);
      }
    }
  }
  // Make the first two stickers of the second row touch.
  img.fillRect(sheet,
      x1: cell - 40, y1: cell + 80, x2: cell + 40, y2: cell + 96, color: palette[2]);
  return sheet;
}

void main() {
  final outDir = Platform.environment['SHEET_OUT'];

  void dump(String name, List<img.Image> stickers) {
    if (outDir == null) return;
    Directory('$outDir/$name').createSync(recursive: true);
    for (var i = 0; i < stickers.length; i++) {
      File('$outDir/$name/${(i + 1).toString().padLeft(2, '0')}.png')
          .writeAsBytesSync(img.encodePng(fitToSquare(stickers[i])));
    }
  }

  test('transparent 4x5 sheet gives 20 stickers', () {
    final r = splitSheet(syntheticSheet());
    dump('transparent', r.stickers);
    expect(r.removedBackground, isFalse);
    expect(r.columns, 4);
    expect(r.rows, 5);
    expect(r.stickers.length, 20);
  });

  test('same sheet on a solid background gives 20 stickers', () {
    final sheet = syntheticSheet();
    final bg = img.Image(width: sheet.width, height: sheet.height, numChannels: 4);
    img.fill(bg, color: img.ColorRgba8(120, 200, 230, 255));
    img.compositeImage(bg, sheet);
    final r = splitSheet(bg);
    dump('solid', r.stickers);
    expect(r.removedBackground, isTrue);
    expect(r.stickers.length, 20);
  });

  test('a single sticker stays one sticker', () {
    final one = img.copyCrop(syntheticSheet(), x: 0, y: 0, width: 240, height: 240);
    expect(splitSheet(one).stickers.length, 1);
  });

  test('stickers fit WhatsApp size', () {
    final s = fitToSquare(splitSheet(syntheticSheet()).stickers.first);
    expect(s.width, 512);
    expect(s.height, 512);
  });

  test('review keeps where each sticker is and flags the touching ones', () {
    final sheet = syntheticSheet();
    // Join the first two figures of the second row for real.
    img.fillRect(sheet, x1: 150, y1: 330, x2: 330, y2: 346, color: img.ColorRgba8(16, 185, 129, 255));
    final r = splitSheetForReview(img.encodePng(sheet));
    expect(r.pngs.length, 20);
    expect(r.pieces.length, 20);
    expect(r.sheetWidth, sheet.width);
    expect(r.sheetHeight, sheet.height);
    for (final p in r.pieces) {
      expect(p.x, inInclusiveRange(0, sheet.width));
      expect(p.y, inInclusiveRange(0, sheet.height));
      expect(p.x + p.width, lessThanOrEqualTo(sheet.width));
      expect(p.y + p.height, lessThanOrEqualTo(sheet.height));
    }
    // The two neighbours that touch on the second row are flagged.
    expect(r.pieces.where((p) => p.flags.contains(PieceFlag.touching)).length, greaterThanOrEqualTo(1));
    final preview = img.decodeJpg(r.preview)!;
    expect(preview.width, sheet.width);
  });

  test('cutting a box by hand gives the sticker inside it', () {
    final sheet = syntheticSheet();
    final white = img.Image(width: sheet.width, height: sheet.height, numChannels: 4);
    img.fill(white, color: img.ColorRgba8(255, 255, 255, 255));
    img.compositeImage(white, sheet);
    for (final bytes in [img.encodePng(sheet), img.encodeJpg(white)]) {
      // Third sticker of the first row, with a margin that reaches its neighbours.
      final cut = cutRegion(CutRequest(bytes, 470, 0, 260, 240));
      expect(cut, isNotNull);
      final (png, piece) = cut!;
      final out = img.decodePng(png)!;
      expect(out.width, 512);
      expect(piece.x, inInclusiveRange(500, 540));
      expect(piece.width, inInclusiveRange(120, 200));
    }
    // An empty corner gives nothing.
    expect(cutRegion(CutRequest(img.encodePng(sheet), 0, 0, 10, 10)), isNull);
  });

  final realSheet = Platform.environment['SHEET_FILE'];
  test('a shared sheet is recognised as a sheet', () {
    final sheet = syntheticSheet();
    final white = img.Image(width: sheet.width, height: sheet.height, numChannels: 4);
    img.fill(white, color: img.ColorRgba8(255, 255, 255, 255));
    img.compositeImage(white, sheet);
    expect(looksLikeSheet(img.encodePng(sheet)), isTrue);
    expect(looksLikeSheet(img.encodeJpg(white)), isTrue);
  });

  test('a single sticker or a photo is not a sheet', () {
    final one = img.copyCrop(syntheticSheet(), x: 0, y: 0, width: 240, height: 240);
    expect(looksLikeSheet(img.encodePng(one)), isFalse);
    final photo = img.Image(width: 800, height: 600);
    for (final p in photo) {
      p
        ..r = (p.x * 255 ~/ 800)
        ..g = (p.y * 255 ~/ 600)
        ..b = ((p.x * 7 + p.y * 13) % 256);
    }
    expect(looksLikeSheet(img.encodeJpg(photo)), isFalse);
  });

  test('a real sheet from SHEET_FILE splits into stickers', () {
    final sheet = img.decodeImage(File(realSheet!).readAsBytesSync())!;
    final r = splitSheet(sheet);
    dump('real', r.stickers);
    expect(r.stickers, isNotEmpty);
  }, skip: realSheet == null ? 'Set SHEET_FILE to test a real sheet' : false);
}
