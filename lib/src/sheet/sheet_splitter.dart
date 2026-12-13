// Splits a sheet of stickers (one image holding many stickers, usually in a
// grid) into separate stickers.
//
// Pure Dart (package:image only), so it can run in a background isolate and be
// unit tested without a device.
//
// How it works:
//  1. If the sheet has no transparent background, the background colour is
//     estimated from the image border and flood-filled away from the edges.
//  2. The opaque pixels are projected onto both axes; valleys in those
//     profiles give the rows and columns of the grid. Cells that are much
//     larger than the others get an extra cut at their weakest point, which
//     handles stickers whose outlines touch.
//  3. Connected regions of opaque pixels are labelled. A region that lies
//     mostly inside one cell goes to that cell whole, so loose bits (hearts,
//     speech text) stay with their sticker and thin slivers of a neighbour's
//     outline go back to their owner. A region that really spans several
//     cells (touching stickers) is divided by a geodesic flood from the parts
//     deep inside each cell.
//  4. Each cell is cropped to its content and returned as a trimmed RGBA
//     image, in reading order.

import 'dart:math' as math;
import 'dart:typed_data';

import 'package:image/image.dart' as img;

/// Alpha above which a pixel counts as part of a sticker.
const int _alphaThreshold = 40;

/// Largest side used for analysis. Bigger sheets are analysed on a scaled
/// copy and cut from the full resolution image.
const int _analysisMaxSide = 1200;

/// Why a cut-out sticker may deserve a second look.
enum PieceFlag {
  /// It touched a neighbour and was divided from it: a piece may be missing
  /// or a bit of the neighbour may have stayed.
  touching,

  /// It touches the edge of the image, so it may be cut off.
  border,

  /// Much smaller than the others: maybe a loose bit, not a sticker.
  small,

  /// Few pixels: it will look blurry at WhatsApp's 512×512.
  lowRes,
}

/// Where one sticker sits on the sheet, in pixels of the (orientation
/// corrected) sheet, and why it may deserve a second look.
class SheetPiece {
  final int x, y, width, height;
  final List<PieceFlag> flags;

  const SheetPiece(this.x, this.y, this.width, this.height, this.flags);
}

class SheetSplitResult {
  /// Trimmed RGBA images, one per sticker, in reading order.
  final List<img.Image> stickers;

  /// Where each sticker came from, in the same order as [stickers].
  final List<SheetPiece> pieces;
  final int rows;
  final int columns;

  /// Size of the sheet the pieces refer to.
  final int sheetWidth, sheetHeight;

  /// True when the background had to be removed by colour.
  final bool removedBackground;

  const SheetSplitResult(this.stickers, this.rows, this.columns, this.removedBackground,
      {this.pieces = const [], this.sheetWidth = 0, this.sheetHeight = 0});
}

/// Splits [source] into stickers. [source] is not modified.
SheetSplitResult splitSheet(img.Image source) {
  img.Image full = img.bakeOrientation(source).convert(numChannels: 4);
  if (identical(full, source)) full = source.clone();

  bool removedBackground = false;
  if (_transparentBorderFraction(full) < 0.5) {
    removeBackground(full);
    removedBackground = true;
  }

  // Analysis copy.
  final scale = math.min(1.0, _analysisMaxSide / math.max(full.width, full.height));
  final img.Image ana = scale < 1.0
      ? img.copyResize(full,
          width: math.max(1, (full.width * scale).round()),
          height: math.max(1, (full.height * scale).round()),
          interpolation: img.Interpolation.average)
      : full;
  final w = ana.width, h = ana.height;
  final mask = Uint8List(w * h);
  for (final p in ana) {
    if (p.a > _alphaThreshold) mask[p.y * w + p.x] = 1;
  }

  // Grid.
  final colProfile = List<double>.filled(w, 0);
  final rowProfile = List<double>.filled(h, 0);
  for (var y = 0; y < h; y++) {
    for (var x = 0; x < w; x++) {
      if (mask[y * w + x] == 1) {
        colProfile[x]++;
        rowProfile[y]++;
      }
    }
  }
  final colEdges = gridEdges(colProfile);
  final rowEdges = gridEdges(rowProfile);
  final nCols = colEdges.length - 1, nRows = rowEdges.length - 1;
  final cellOfX = Int32List(w), cellOfY = Int32List(h);
  for (var c = 0; c < nCols; c++) {
    for (var x = colEdges[c]; x < colEdges[c + 1]; x++) {
      cellOfX[x] = c;
    }
  }
  for (var r = 0; r < nRows; r++) {
    for (var y = rowEdges[r]; y < rowEdges[r + 1]; y++) {
      cellOfY[y] = r;
    }
  }
  final nCells = nCols * nRows;
  int cellAt(int x, int y) => cellOfY[y] * nCols + cellOfX[x];

  // Connected regions (8-connected).
  final labels = Int32List(w * h)..fillRange(0, w * h, -1);
  final regionCellCounts = <Map<int, int>>[];
  final stack = <int>[];
  for (var start = 0; start < w * h; start++) {
    if (mask[start] == 0 || labels[start] != -1) continue;
    final id = regionCellCounts.length;
    final counts = <int, int>{};
    labels[start] = id;
    stack.add(start);
    while (stack.isNotEmpty) {
      final i = stack.removeLast();
      final x = i % w, y = i ~/ w;
      final cell = cellAt(x, y);
      counts[cell] = (counts[cell] ?? 0) + 1;
      for (var dy = -1; dy <= 1; dy++) {
        final ny = y + dy;
        if (ny < 0 || ny >= h) continue;
        for (var dx = -1; dx <= 1; dx++) {
          final nx = x + dx;
          if (nx < 0 || nx >= w) continue;
          final j = ny * w + nx;
          if (mask[j] == 1 && labels[j] == -1) {
            labels[j] = id;
            stack.add(j);
          }
        }
      }
    }
    regionCellCounts.add(counts);
  }

  // Decide where each region goes. owner == -2 means "cut at the grid".
  final owner = Int32List(regionCellCounts.length);
  for (var id = 0; id < regionCellCounts.length; id++) {
    final counts = regionCellCounts[id];
    var total = 0, best = -1, bestCount = -1;
    counts.forEach((cell, n) {
      total += n;
      if (n > bestCount) {
        bestCount = n;
        best = cell;
      }
    });
    owner[id] = bestCount >= total * 0.8 ? best : -2;
  }

  // Assign pixels to cells. A region that lies in one cell goes there whole.
  // A region that spans cells (stickers whose outlines touch) is divided by a
  // geodesic flood from the parts that sit deep inside each cell, so the
  // division follows the thin point of contact instead of the straight grid
  // line, and no strip of a neighbour stays attached.
  final assigned = Int32List(w * h)..fillRange(0, w * h, -1);
  final cellArea = List<int>.filled(nCells, 0);
  final regionTotals = [for (final c in regionCellCounts) c.values.fold<int>(0, (a, b) => a + b)];
  final queue = <int>[];
  for (var i = 0; i < w * h; i++) {
    final id = labels[i];
    if (id < 0) continue;
    if (owner[id] >= 0) {
      assigned[i] = owner[id];
      cellArea[owner[id]]++;
      continue;
    }
    // Seed: a pixel far enough from every border of its cell.
    final x = i % w, y = i ~/ w;
    final cx = cellOfX[x], cy = cellOfY[y];
    final x0 = colEdges[cx], x1 = colEdges[cx + 1], y0 = rowEdges[cy], y1 = rowEdges[cy + 1];
    final depth = (math.min(x1 - x0, y1 - y0) * 0.12).round();
    final inner = (cx == 0 || x - x0 >= depth) &&
        (cx == nCols - 1 || x1 - 1 - x >= depth) &&
        (cy == 0 || y - y0 >= depth) &&
        (cy == nRows - 1 || y1 - 1 - y >= depth);
    final cellHere = cellAt(x, y);
    final share = regionCellCounts[id][cellHere] ?? 0;
    final total = regionTotals[id];
    // A cell that holds only a small part of the region is a neighbour's
    // overhang, not a sticker of its own: no seeds there.
    if (inner && share >= total * 0.15) {
      final cell = cellHere;
      assigned[i] = cell;
      cellArea[cell]++;
      queue.add(i);
    }
  }
  for (var head = 0; head < queue.length; head++) {
    final i = queue[head];
    final cell = assigned[i], id = labels[i];
    final x = i % w, y = i ~/ w;
    for (var dy = -1; dy <= 1; dy++) {
      final ny = y + dy;
      if (ny < 0 || ny >= h) continue;
      for (var dx = -1; dx <= 1; dx++) {
        final nx = x + dx;
        if (nx < 0 || nx >= w) continue;
        final j = ny * w + nx;
        if (labels[j] == id && assigned[j] == -1) {
          assigned[j] = cell;
          cellArea[cell]++;
          queue.add(j);
        }
      }
    }
  }
  // Pixels of a spanning region that no seed reached (no deep part anywhere):
  // fall back to the grid cell they are in.
  for (var i = 0; i < w * h; i++) {
    final id = labels[i];
    if (id >= 0 && assigned[i] == -1) {
      final cell = cellAt(i % w, i ~/ w);
      assigned[i] = cell;
      cellArea[cell]++;
    }
  }

  _reattachOverhangs(labels, owner, assigned, cellArea, w, h, cellAt);

  // Ignore near-empty cells (stray specks).
  final cellPixels = List<int>.generate(nCells, (c) {
    final r = c ~/ nCols, k = c % nCols;
    return (colEdges[k + 1] - colEdges[k]) * (rowEdges[r + 1] - rowEdges[r]);
  });
  final maxArea = cellArea.fold<int>(0, math.max);

  // Pixels that came from a region spanning several cells: the sticker was
  // divided from a neighbour it touched.
  final spanPixels = List<int>.filled(nCells, 0);
  for (var i = 0; i < w * h; i++) {
    final id = labels[i];
    if (id >= 0 && owner[id] == -2 && assigned[i] >= 0) spanPixels[assigned[i]]++;
  }

  final kept = <int>[
    for (var cell = 0; cell < nCells; cell++)
      if (cellArea[cell] >= math.max(cellPixels[cell] * 0.01, maxArea * 0.05)) cell
  ];
  final areas = [for (final c in kept) cellArea[c]]..sort();
  final median = areas.isEmpty ? 0 : areas[areas.length ~/ 2];

  final stickers = <img.Image>[];
  final pieces = <SheetPiece>[];
  for (final cell in kept) {
    final cut = _extractCell(full, assigned, w, h, scale, cell);
    if (cut == null) continue;
    final (sticker, x, y, touchesEdge) = cut;
    final flags = <PieceFlag>[
      if (spanPixels[cell] >= cellArea[cell] * 0.2) PieceFlag.touching,
      if (touchesEdge) PieceFlag.border,
      if (areas.length >= 3 && cellArea[cell] < median * 0.3) PieceFlag.small,
      if (math.max(sticker.width, sticker.height) < 160) PieceFlag.lowRes,
    ];
    stickers.add(sticker);
    pieces.add(SheetPiece(x, y, sticker.width, sticker.height, flags));
  }

  return SheetSplitResult(stickers, nRows, nCols, removedBackground,
      pieces: pieces, sheetWidth: full.width, sheetHeight: full.height);
}

/// After touching stickers were divided, a small piece of one sticker can
/// still end up on the wrong side. Such a piece is part of a spanning region,
/// touches pixels of another cell and is small next to the rest of its cell:
/// it is moved to the cell it touches most.
void _reattachOverhangs(Int32List labels, Int32List owner, Int32List assigned, List<int> cellArea, int w, int h,
    int Function(int, int) cellAt) {
  final seen = Uint8List(w * h);
  final pieces = <List<int>>[];
  final pieceCell = <int>[];
  final stack = <int>[];
  for (var s = 0; s < w * h; s++) {
    final id = labels[s];
    if (id < 0 || owner[id] != -2 || seen[s] == 1) continue;
    final cell = assigned[s];
    final pixels = <int>[];
    seen[s] = 1;
    stack.add(s);
    while (stack.isNotEmpty) {
      final i = stack.removeLast();
      pixels.add(i);
      final x = i % w, y = i ~/ w;
      for (var dy = -1; dy <= 1; dy++) {
        final ny = y + dy;
        if (ny < 0 || ny >= h) continue;
        for (var dx = -1; dx <= 1; dx++) {
          final nx = x + dx;
          if (nx < 0 || nx >= w) continue;
          final j = ny * w + nx;
          if (seen[j] == 0 && labels[j] == id && assigned[j] == cell) {
            seen[j] = 1;
            stack.add(j);
          }
        }
      }
    }
    pieces.add(pixels);
    pieceCell.add(cell);
  }
  for (var k = 0; k < pieces.length; k++) {
    final cell = pieceCell[k];
    if (pieces[k].length >= cellArea[cell] * 0.06) continue;
    final touching = <int, int>{};
    for (final i in pieces[k]) {
      final x = i % w, y = i ~/ w;
      for (var dy = -1; dy <= 1; dy++) {
        final ny = y + dy;
        if (ny < 0 || ny >= h) continue;
        for (var dx = -1; dx <= 1; dx++) {
          final nx = x + dx;
          if (nx < 0 || nx >= w) continue;
          final other = assigned[ny * w + nx];
          if (other >= 0 && other != cell) touching[other] = (touching[other] ?? 0) + 1;
        }
      }
    }
    if (touching.isEmpty) continue;
    final target = touching.entries.reduce((a, b) => a.value >= b.value ? a : b).key;
    for (final i in pieces[k]) {
      assigned[i] = target;
    }
    cellArea[cell] -= pieces[k].length;
    cellArea[target] += pieces[k].length;
  }
}

/// Crops one cell's pixels out of the full resolution image. Returns the
/// trimmed image, its top left corner on the sheet and whether it touches the
/// edge of the sheet.
(img.Image, int, int, bool)? _extractCell(img.Image full, Int32List assigned, int w, int h, double scale, int cell) {
  // Grow the cell's mask by one analysis pixel so the soft (anti-aliased)
  // outer edge of the outline survives.
  final keep = Uint8List(w * h);
  var minX = w, minY = h, maxX = -1, maxY = -1;
  for (var y = 0; y < h; y++) {
    for (var x = 0; x < w; x++) {
      if (assigned[y * w + x] != cell) continue;
      for (var dy = -1; dy <= 1; dy++) {
        final ny = y + dy;
        if (ny < 0 || ny >= h) continue;
        for (var dx = -1; dx <= 1; dx++) {
          final nx = x + dx;
          if (nx < 0 || nx >= w) continue;
          final j = ny * w + nx;
          final other = assigned[j];
          if (other == -1 || other == cell) keep[j] = 1;
        }
      }
      if (x < minX) minX = x;
      if (y < minY) minY = y;
      if (x > maxX) maxX = x;
      if (y > maxY) maxY = y;
    }
  }
  if (maxX < 0) return null;

  final inv = 1 / scale;
  final x0 = math.max(0, ((minX - 1) * inv).floor());
  final y0 = math.max(0, ((minY - 1) * inv).floor());
  final x1 = math.min(full.width - 1, ((maxX + 2) * inv).ceil());
  final y1 = math.min(full.height - 1, ((maxY + 2) * inv).ceil());

  final out = img.Image(width: x1 - x0 + 1, height: y1 - y0 + 1, numChannels: 4);
  var tx0 = out.width, ty0 = out.height, tx1 = -1, ty1 = -1;
  for (var y = y0; y <= y1; y++) {
    final ay = math.min(h - 1, (y * scale).floor());
    for (var x = x0; x <= x1; x++) {
      final ax = math.min(w - 1, (x * scale).floor());
      if (keep[ay * w + ax] == 0) continue;
      final p = full.getPixel(x, y);
      if (p.a == 0) continue;
      out.setPixelRgba(x - x0, y - y0, p.r, p.g, p.b, p.a);
      if (p.a > 8) {
        if (x - x0 < tx0) tx0 = x - x0;
        if (y - y0 < ty0) ty0 = y - y0;
        if (x - x0 > tx1) tx1 = x - x0;
        if (y - y0 > ty1) ty1 = y - y0;
      }
    }
  }
  if (tx1 < 0) return null;
  final touchesEdge = minX <= 0 || minY <= 0 || maxX >= w - 1 || maxY >= h - 1;
  return (
    img.copyCrop(out, x: tx0, y: ty0, width: tx1 - tx0 + 1, height: ty1 - ty0 + 1),
    x0 + tx0,
    y0 + ty0,
    touchesEdge,
  );
}

/// Returns the cell boundaries along one axis, including 0 and the length.
///
/// Valleys of the (smoothed) opaque-pixel profile are separators. Afterwards,
/// a cell much longer than the typical one is cut again at its weakest point,
/// for rows or columns of stickers that touch.
List<int> gridEdges(List<double> profile) {
  final n = profile.length;
  if (n < 8) return [0, n];
  final smooth = _smooth(profile, math.max(1, n ~/ 150));
  final maxV = smooth.reduce(math.max);
  if (maxV <= 0) return [0, n];

  // Content range: ignore empty margins.
  var lo = 0, hi = n - 1;
  while (lo < n && smooth[lo] <= maxV * 0.02) {
    lo++;
  }
  while (hi > lo && smooth[hi] <= maxV * 0.02) {
    hi--;
  }
  final span = hi - lo + 1;
  final minCell = math.max(8, (span * 0.07).round());

  // Candidate valleys: lowest point of each run below half of its neighbours.
  final candidates = <int>[];
  var x = lo + minCell ~/ 2;
  while (x <= hi - minCell ~/ 2) {
    final v = smooth[x];
    final leftPeak = _maxIn(smooth, math.max(lo, x - minCell), x);
    final rightPeak = _maxIn(smooth, x, math.min(hi, x + minCell));
    if (v <= _minIn(smooth, x - minCell ~/ 2, x + minCell ~/ 2) && v < 0.55 * math.min(leftPeak, rightPeak)) {
      // Centre of a flat bottom.
      var end = x;
      while (end + 1 <= hi && smooth[end + 1] == v) {
        end++;
      }
      candidates.add((x + end) ~/ 2);
      x = end + minCell ~/ 2;
    } else {
      x++;
    }
  }

  // Keep separators at least minCell apart, the lower one wins.
  final seps = <int>[];
  for (final c in candidates) {
    if (c - lo < minCell * 0.6 || hi - c < minCell * 0.6) continue;
    if (seps.isNotEmpty && c - seps.last < minCell) {
      if (smooth[c] < smooth[seps.last]) seps[seps.length - 1] = c;
    } else {
      seps.add(c);
    }
  }

  // Merge cells that are much shorter than the typical one: those come from
  // gaps inside a sticker (between a caption and the drawing), not between
  // stickers. The weaker of the two separators around such a cell goes.
  var edges = [lo, ...seps, hi + 1];
  while (edges.length > 2) {
    final sizes = [for (var i = 0; i + 1 < edges.length; i++) edges[i + 1] - edges[i]];
    final sorted = [...sizes]..sort();
    final median = sorted[sorted.length ~/ 2];
    var worst = -1;
    for (var i = 0; i < sizes.length; i++) {
      if (sizes[i] < median * 0.6 && (worst == -1 || sizes[i] < sizes[worst])) worst = i;
    }
    if (worst == -1) break;
    // Inner separators are edges[1 .. length-2]. Cell i lies between
    // edges[i] and edges[i+1].
    final leftSep = worst >= 1 ? worst : -1;
    final rightSep = worst + 1 <= edges.length - 2 ? worst + 1 : -1;
    int remove;
    if (leftSep == -1) {
      remove = rightSep;
    } else if (rightSep == -1) {
      remove = leftSep;
    } else {
      remove = smooth[edges[leftSep]] >= smooth[edges[rightSep]] ? leftSep : rightSep;
    }
    if (remove == -1) break;
    edges.removeAt(remove);
  }

  // Split oversized cells (touching stickers).
  for (var pass = 0; pass < 4 && edges.length > 2; pass++) {
    final sizes = [for (var i = 0; i + 1 < edges.length; i++) edges[i + 1] - edges[i]]..sort();
    final median = sizes[sizes.length ~/ 2];
    final next = <int>[edges.first];
    var changed = false;
    for (var i = 0; i + 1 < edges.length; i++) {
      final a = edges[i], b = edges[i + 1];
      final len = b - a;
      final parts = (len / median).round();
      if (len > median * 1.6 && parts >= 2) {
        for (var k = 1; k < parts; k++) {
          final target = a + len * k ~/ parts;
          final r = median ~/ 4;
          var best = target, bestV = double.infinity;
          for (var p = math.max(a + 1, target - r); p <= math.min(b - 1, target + r); p++) {
            if (smooth[p] < bestV) {
              bestV = smooth[p];
              best = p;
            }
          }
          next.add(best);
        }
        changed = true;
      }
      next.add(b);
    }
    edges = next;
    if (!changed) break;
  }

  // Stretch the outer cells to the image borders.
  edges[0] = 0;
  edges[edges.length - 1] = n;
  return edges;
}

List<double> _smooth(List<double> v, int radius) {
  final n = v.length;
  final prefix = List<double>.filled(n + 1, 0);
  for (var i = 0; i < n; i++) {
    prefix[i + 1] = prefix[i] + v[i];
  }
  return List<double>.generate(n, (i) {
    final a = math.max(0, i - radius), b = math.min(n, i + radius + 1);
    return (prefix[b] - prefix[a]) / (b - a);
  });
}

double _maxIn(List<double> v, int a, int b) {
  var m = 0.0;
  for (var i = math.max(0, a); i <= math.min(v.length - 1, b); i++) {
    if (v[i] > m) m = v[i];
  }
  return m;
}

double _minIn(List<double> v, int a, int b) {
  var m = double.infinity;
  for (var i = math.max(0, a); i <= math.min(v.length - 1, b); i++) {
    if (v[i] < m) m = v[i];
  }
  return m;
}

double _transparentBorderFraction(img.Image im) {
  var total = 0, clear = 0;
  void check(int x, int y) {
    total++;
    if (im.getPixel(x, y).a <= _alphaThreshold) clear++;
  }

  for (var x = 0; x < im.width; x++) {
    check(x, 0);
    check(x, im.height - 1);
  }
  for (var y = 1; y < im.height - 1; y++) {
    check(0, y);
    check(im.width - 1, y);
  }
  return total == 0 ? 1 : clear / total;
}

/// Makes a solid (or nearly solid) background transparent, starting from the
/// image border, so only pixels connected to the outside are removed.
void removeBackground(img.Image im, {int tolerance = 38}) {
  final w = im.width, h = im.height;
  // Background colour: per-channel median of the border.
  final rs = <int>[], gs = <int>[], bs = <int>[];
  void sample(int x, int y) {
    final p = im.getPixel(x, y);
    rs.add(p.r.toInt());
    gs.add(p.g.toInt());
    bs.add(p.b.toInt());
  }

  for (var x = 0; x < w; x++) {
    sample(x, 0);
    sample(x, h - 1);
  }
  for (var y = 1; y < h - 1; y++) {
    sample(0, y);
    sample(w - 1, y);
  }
  int median(List<int> v) => (v..sort())[v.length ~/ 2];
  final br = median(rs), bg = median(gs), bb = median(bs);

  int dist(img.Pixel p) =>
      math.max((p.r.toInt() - br).abs(), math.max((p.g.toInt() - bg).abs(), (p.b.toInt() - bb).abs()));

  final visited = Uint8List(w * h);
  final stack = <int>[];
  void seed(int x, int y) {
    final i = y * w + x;
    if (visited[i] == 0 && dist(im.getPixel(x, y)) <= tolerance) {
      visited[i] = 1;
      stack.add(i);
    }
  }

  for (var x = 0; x < w; x++) {
    seed(x, 0);
    seed(x, h - 1);
  }
  for (var y = 0; y < h; y++) {
    seed(0, y);
    seed(w - 1, y);
  }
  while (stack.isNotEmpty) {
    final i = stack.removeLast();
    final x = i % w, y = i ~/ w;
    for (final d in const [
      [1, 0],
      [-1, 0],
      [0, 1],
      [0, -1]
    ]) {
      final nx = x + d[0], ny = y + d[1];
      if (nx < 0 || ny < 0 || nx >= w || ny >= h) continue;
      seed(nx, ny);
    }
  }

  // Enclosed pockets of background (between an arm and a body) are not
  // reachable from the border. Clear those that are almost exactly the
  // background colour and not tiny.
  final pocketTolerance = tolerance ~/ 2;
  final minPocket = math.max(24, (w * h * 0.0003).round());
  final inPocket = Uint8List(w * h);
  for (var s = 0; s < w * h; s++) {
    if (visited[s] == 1 || inPocket[s] == 1) continue;
    if (dist(im.getPixel(s % w, s ~/ w)) > pocketTolerance) continue;
    final pocket = <int>[s];
    inPocket[s] = 1;
    for (var k = 0; k < pocket.length; k++) {
      final i = pocket[k];
      final x = i % w, y = i ~/ w;
      for (final d in const [
        [1, 0],
        [-1, 0],
        [0, 1],
        [0, -1]
      ]) {
        final nx = x + d[0], ny = y + d[1];
        if (nx < 0 || ny < 0 || nx >= w || ny >= h) continue;
        final j = ny * w + nx;
        if (visited[j] == 0 && inPocket[j] == 0 && dist(im.getPixel(nx, ny)) <= pocketTolerance) {
          inPocket[j] = 1;
          pocket.add(j);
        }
      }
    }
    if (pocket.length >= minPocket) {
      for (final i in pocket) {
        visited[i] = 1;
      }
    }
  }

  // Clear the background; soften the pixels right next to it.
  for (var y = 0; y < h; y++) {
    for (var x = 0; x < w; x++) {
      final i = y * w + x;
      final p = im.getPixel(x, y);
      if (visited[i] == 1) {
        p.a = 0;
        continue;
      }
      final nearBg = (x > 0 && visited[i - 1] == 1) ||
          (x < w - 1 && visited[i + 1] == 1) ||
          (y > 0 && visited[i - w] == 1) ||
          (y < h - 1 && visited[i + w] == 1);
      if (nearBg) {
        final d = dist(p);
        if (d < tolerance * 2) {
          p.a = (p.a * (d - tolerance).clamp(0, tolerance) / tolerance).round();
        }
      }
    }
  }
}

/// Fits a trimmed sticker into a [size]×[size] transparent square with a
/// [margin] on each side, as WhatsApp expects (512×512).
img.Image fitToSquare(img.Image sticker, {int size = 512, int margin = 8}) {
  final box = size - 2 * margin;
  final s = math.min(box / sticker.width, box / sticker.height);
  final nw = math.max(1, (sticker.width * s).round());
  final nh = math.max(1, (sticker.height * s).round());
  final resized = img.copyResize(sticker,
      width: nw, height: nh, interpolation: s < 1 ? img.Interpolation.average : img.Interpolation.cubic);
  final canvas = img.Image(width: size, height: size, numChannels: 4);
  img.compositeImage(canvas, resized, dstX: (size - nw) ~/ 2, dstY: (size - nh) ~/ 2, blend: img.BlendMode.direct);
  return canvas;
}

/// Runs [splitSheet] on encoded image bytes and returns each sticker as a
/// 512×512 PNG. Suitable for `compute()`.
List<Uint8List> splitSheetToPngs(Uint8List encoded) {
  final decoded = img.decodeImage(encoded);
  if (decoded == null) throw const FormatException("unreadable image");
  final result = splitSheet(decoded);
  return [for (final s in result.stickers) img.encodePng(fitToSquare(s))];
}

/// Everything the review screen needs from one split: each sticker as a
/// 512×512 PNG, where it came from, and a small copy of the sheet to draw the
/// boxes on.
class SheetReview {
  final List<Uint8List> pngs;
  final List<SheetPiece> pieces;
  final int sheetWidth, sheetHeight;

  /// JPEG of the sheet (orientation corrected, on white), at most
  /// [previewMaxSide] on its longest side.
  final Uint8List preview;

  const SheetReview(this.pngs, this.pieces, this.sheetWidth, this.sheetHeight, this.preview);
}

const int previewMaxSide = 1600;

/// Runs [splitSheet] for the review screen. Suitable for `compute()`.
SheetReview splitSheetForReview(Uint8List encoded) {
  final decoded = img.decodeImage(encoded);
  if (decoded == null) throw const FormatException("unreadable image");
  final sheet = img.bakeOrientation(decoded);
  final result = splitSheet(sheet);
  return SheetReview(
    [for (final s in result.stickers) img.encodePng(fitToSquare(s))],
    result.pieces,
    result.sheetWidth,
    result.sheetHeight,
    _previewJpg(sheet),
  );
}

Uint8List _previewJpg(img.Image sheet) {
  final s = math.min(1.0, previewMaxSide / math.max(sheet.width, sheet.height));
  final small = img.copyResize(sheet,
      width: math.max(1, (sheet.width * s).round()),
      height: math.max(1, (sheet.height * s).round()),
      interpolation: img.Interpolation.average);
  final canvas = img.Image(width: small.width, height: small.height, numChannels: 3)
    ..clear(img.ColorRgb8(255, 255, 255));
  img.compositeImage(canvas, small.convert(numChannels: 4));
  return img.encodeJpg(canvas, quality: 85);
}

/// A rectangle of the sheet to cut by hand, for `compute()`.
class CutRequest {
  final Uint8List encoded;
  final int x, y, width, height;

  const CutRequest(this.encoded, this.x, this.y, this.width, this.height);
}

/// Cuts the sticker inside a rectangle the person drew or adjusted on the
/// sheet. The background goes as in [splitSheet]; bits of neighbours that
/// only poke into the rectangle from its edge go too. Returns null when
/// nothing is left. Suitable for `compute()`.
(Uint8List, SheetPiece)? cutRegion(CutRequest r) {
  final decoded = img.decodeImage(r.encoded);
  if (decoded == null) throw const FormatException("unreadable image");
  img.Image full = img.bakeOrientation(decoded).convert(numChannels: 4);
  final x0 = r.x.clamp(0, full.width - 1), y0 = r.y.clamp(0, full.height - 1);
  final x1 = (r.x + r.width).clamp(x0 + 1, full.width), y1 = (r.y + r.height).clamp(y0 + 1, full.height);
  if (_transparentBorderFraction(full) < 0.5) {
    // Estimate the background from the whole sheet, as the split did, but
    // only clear around the rectangle to keep it quick.
    final pad = math.max(16, ((x1 - x0) + (y1 - y0)) ~/ 8);
    final ax = math.max(0, x0 - pad), ay = math.max(0, y0 - pad);
    final area = img.copyCrop(full,
        x: ax, y: ay, width: math.min(full.width, x1 + pad) - ax, height: math.min(full.height, y1 + pad) - ay);
    removeBackground(area);
    full = img.Image(width: full.width, height: full.height, numChannels: 4);
    img.compositeImage(full, area, dstX: ax, dstY: ay, blend: img.BlendMode.direct);
  }
  final crop = img.copyCrop(full, x: x0, y: y0, width: x1 - x0, height: y1 - y0);
  final w = crop.width, h = crop.height;

  // Connected parts; drop the small ones that come in from the edge.
  final labels = Int32List(w * h)..fillRange(0, w * h, -1);
  final sizes = <int>[];
  final edge = <bool>[];
  final stack = <int>[];
  for (var start = 0; start < w * h; start++) {
    if (labels[start] != -1 || crop.getPixel(start % w, start ~/ w).a <= _alphaThreshold) continue;
    final id = sizes.length;
    var n = 0;
    var touches = false;
    labels[start] = id;
    stack.add(start);
    while (stack.isNotEmpty) {
      final i = stack.removeLast();
      n++;
      final x = i % w, y = i ~/ w;
      if (x == 0 || y == 0 || x == w - 1 || y == h - 1) touches = true;
      for (var dy = -1; dy <= 1; dy++) {
        final ny = y + dy;
        if (ny < 0 || ny >= h) continue;
        for (var dx = -1; dx <= 1; dx++) {
          final nx = x + dx;
          if (nx < 0 || nx >= w) continue;
          final j = ny * w + nx;
          if (labels[j] == -1 && crop.getPixel(nx, ny).a > _alphaThreshold) {
            labels[j] = id;
            stack.add(j);
          }
        }
      }
    }
    sizes.add(n);
    edge.add(touches);
  }
  if (sizes.isEmpty) return null;
  final largest = sizes.reduce(math.max);
  final keep = [for (var id = 0; id < sizes.length; id++) !edge[id] || sizes[id] >= largest * 0.25];

  var tx0 = w, ty0 = h, tx1 = -1, ty1 = -1;
  for (var y = 0; y < h; y++) {
    for (var x = 0; x < w; x++) {
      final i = y * w + x;
      final id = labels[i];
      final p = crop.getPixel(x, y);
      if (id == -1 ? p.a > 0 && !_nearKept(labels, keep, x, y, w, h) : !keep[id]) {
        p.a = 0;
        continue;
      }
      if (id != -1 || p.a > 8) {
        if (p.a <= 8) continue;
        if (x < tx0) tx0 = x;
        if (y < ty0) ty0 = y;
        if (x > tx1) tx1 = x;
        if (y > ty1) ty1 = y;
      }
    }
  }
  if (tx1 < 0) return null;
  final sticker = img.copyCrop(crop, x: tx0, y: ty0, width: tx1 - tx0 + 1, height: ty1 - ty0 + 1);
  final flags = [if (math.max(sticker.width, sticker.height) < 160) PieceFlag.lowRes];
  return (
    img.encodePng(fitToSquare(sticker)),
    SheetPiece(x0 + tx0, y0 + ty0, sticker.width, sticker.height, flags),
  );
}

/// Soft edge pixels (below the threshold) stay only next to a kept part.
bool _nearKept(Int32List labels, List<bool> keep, int x, int y, int w, int h) {
  for (var dy = -1; dy <= 1; dy++) {
    final ny = y + dy;
    if (ny < 0 || ny >= h) continue;
    for (var dx = -1; dx <= 1; dx++) {
      final nx = x + dx;
      if (nx < 0 || nx >= w) continue;
      final id = labels[ny * w + nx];
      if (id >= 0 && keep[id]) return true;
    }
  }
  return false;
}

/// Decides whether a shared image looks like a sticker sheet: it needs at
/// least three separate stickers on a transparent or plain background.
/// Works on a small copy so it stays quick. Suitable for `compute()`.
bool looksLikeSheet(Uint8List encoded) {
  final decoded = img.decodeImage(encoded);
  if (decoded == null) return false;
  final s = math.min(1.0, 900 / math.max(decoded.width, decoded.height));
  final small = s < 1.0
      ? img.copyResize(decoded,
          width: math.max(1, (decoded.width * s).round()),
          height: math.max(1, (decoded.height * s).round()),
          interpolation: img.Interpolation.average)
      : decoded.convert(numChannels: 4);
  final probe = small.convert(numChannels: 4);
  if (_transparentBorderFraction(probe) < 0.5) {
    // A photo has no plain background: little of it disappears.
    final cleared = probe.clone();
    removeBackground(cleared);
    var clear = 0;
    for (final p in cleared) {
      if (p.a <= _alphaThreshold) clear++;
    }
    if (clear < cleared.width * cleared.height * 0.25) return false;
  }
  return splitSheet(probe).stickers.length >= 3;
}
