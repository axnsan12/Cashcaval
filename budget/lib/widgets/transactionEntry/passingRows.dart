import 'dart:math';
import 'dart:ui' as ui;

import 'package:budget/colors.dart';
import 'package:budget/database/tables.dart';
import 'package:budget/functions.dart';
import 'package:budget/struct/compositeTransactions.dart';
import 'package:budget/struct/dateFormats.dart';
import 'package:budget/struct/listGrouping.dart';
import 'package:budget/struct/privateMode.dart';
import 'package:budget/struct/settings.dart';
import 'package:budget/struct/transactionDays.dart';
import 'package:budget/widgets/openBottomSheet.dart';
import 'package:budget/widgets/textWidgets.dart';
import 'package:budget/widgets/transactionEntry/transactionEntryAmount.dart';
import 'package:budget/widgets/transactionEntry/transactionEntryTypeButton.dart' show isTransactionActionDealtWith;
import 'package:budget/widgets/transactionEntry/transferPairHeader.dart' show transferPairTitles;
import 'package:budget/widgets/util/skippingList.dart';
import 'package:easy_localization/easy_localization.dart';
import 'package:flutter/material.dart';
import 'package:provider/provider.dart';

/// The days that fly by on the way to an end of a list: the next ones first, then some from all over the way.
///
/// A row shows for a few frames, which is too short for the widgets of a real one: they take a slow phone most of a frame
/// each. So the rows are drawn here, in the places and colors of the real ones, without what nobody can make out. A section
/// is one row, the first one of a day with its heading. A transfer is one row, and so is a receipt or a purchase.
class PassingDays implements PassingSections {
  PassingDays(
    this._context, {
    required this.days,
    required this.pages,
    required this.composites,
    required int from,
    required int to,
  })
      : _step = to > from ? 1 : -1 {
    int way = (to - from).abs();
    double rowsInDay = days.count / max(1, days.days.length);
    // A day with its heading, and rows that fill the longest flight.
    int farDays = (_mostHeight / (35 + 60 * min(rowsInDay, _mostRows))).round();
    _daysInRead = (_rowsInRead / rowsInDay).round().clamp(2, 40);
    _near = [for (int i = 1; i <= min(way, _nearDays); i++) days.days[from + i * _step].date];
    Set<int> far = {
      for (int i = 1; i <= farDays; i++)
        from + _step * (_near.length + ((way - _near.length) * (1 - exp(-3 * i / farDays))).round()),
    };
    _far = [for (int i in far) if (i >= 0 && i < days.days.length) days.days[i].date];
    _readFar();
  }

  static const int _nearDays = 40;
  // About twenty screens of a phone.
  static const double _mostHeight = 16000;
  // A read turns its rows into objects on the UI thread, so each has only a few days.
  static const int _rowsInRead = 40;
  static const int _mostRows = 9;

  final BuildContext _context;
  final TransactionDays days;
  final TransactionPages pages;
  final AllComposites composites;
  final int _step;
  late final int _daysInRead;
  late final List<DateTime> _near;
  late final List<DateTime> _far;
  final List<(DateTime, List<TransactionWithCategory>)> _read = [];
  // The rows of the day that is flying by, the next one first, and the date for the one below the heading.
  final List<(_Row, DateTime?)> _rows = [];
  late final _RowDrawer _drawer = _RowDrawer(_context);
  int _nextNear = 0;
  int _nextFar = 0;
  // The transactions of the days in _read.
  int _waiting = 0;
  bool _reading = false;
  bool _disposed = false;

  // Reads the next days from farther away while less than two reads of them wait. Those that wait for long would make the
  // garbage collector stop the page for a few frames.
  Future<void> _readFar() async {
    if (_reading) return;
    _reading = true;
    while (_nextFar < _far.length && !_disposed && _waiting < 2 * _rowsInRead) {
      List<DateTime> dates = _far.sublist(_nextFar, min(_nextFar + _daysInRead, _far.length));
      _nextFar += dates.length;
      RowsByDay rows = await pages.read(dates);
      for (DateTime date in dates) {
        if (rows[date] case List<TransactionWithCategory> entries) {
          _read.add((date, entries));
          _waiting += entries.length;
        }
      }
    }
    _reading = false;
  }

  @override
  PassingSection? next() {
    if (!_context.mounted) return null;
    if (_rows.isEmpty) _startDay();
    if (_rows.isEmpty) return null;
    var (_Row row, DateTime? date) = _rows.removeAt(0);
    return _drawer.draw(row, date);
  }

  void _startDay() {
    // The list goes on with the days that really follow, until those from farther away are read.
    if (_nextNear >= 2 && _read.isNotEmpty) {
      var (DateTime date, List<TransactionWithCategory> entries) = _read.removeAt(0);
      _waiting -= entries.length;
      _readFar();
      return _addDay(date, entries);
    }
    while (_nextNear < _near.length && _rows.isEmpty) {
      DateTime date = _near[_nextNear++];
      _addDay(date, pages.rowsOf(date) ?? const []);
    }
  }

  void _addDay(DateTime date, List<TransactionWithCategory> entries) {
    List<_Row> day = _rowsOf(entries).take(_mostRows).toList();
    List<(_Row, DateTime?)> rows = [for (int i = 0; i < day.length; i++) (day[i], i == 0 ? date : null)];
    _rows.addAll(_step > 0 ? rows : rows.reversed);
  }

  // Groups the transactions of a day as the list does (TransactionRows.groupDay).
  Iterable<_Row> _rowsOf(List<TransactionWithCategory> entries) sync* {
    for (ListGroupedEntry<TransactionWithCategory> entry in groupListEntries<TransactionWithCategory>(
      entries,
      (item) => item.transaction,
      composites,
      groupTransfers: appStateSettings["balanceTransferGroupTransfers"] != false,
    )) {
      TransactionWithCategory item = entry.item;
      switch (entry.role) {
        case ListEntryRole.transferFirst:
          yield _Row(item, other: entry.partner);
        case ListEntryRole.transferSecond:
        case ListEntryRole.compositeItem:
          break;
        case ListEntryRole.compositeHeader:
          double amount = entry.listedItems.fold(0, (sum, listed) => sum + listed.transaction.amount);
          yield _Row(
            TransactionWithCategory(
              category: composites.categoryByComposite[entry.compositePk] ?? item.category,
              objectiveLoan: item.objectiveLoan,
              transaction: item.transaction.copyWith(
                name: composites.titleOf(entry.compositePk) ?? item.transaction.name,
                amount: amount,
                income: amount > 0,
              ),
            ),
          );
        case ListEntryRole.single:
        case ListEntryRole.transferLinked:
        case ListEntryRole.compositeLeg:
        case ListEntryRole.linkedChild:
          yield _Row(item);
      }
    }
  }

  @override
  void dispose() {
    _disposed = true;
    _drawer.dispose();
  }
}

/// A row that flies by: a transaction, or the two sides of a transfer.
class _Row {
  const _Row(this.entry, {this.other});
  final TransactionWithCategory entry;
  final TransactionWithCategory? other;
}

/// Draws rows. What many of them share is laid out once.
class _RowDrawer {
  _RowDrawer(this.context)
      : padding = getHorizontalPaddingConstrained(context),
        width = MediaQuery.sizeOf(context).width,
        scaler = MediaQuery.textScalerOf(context),
        mirrored = Directionality.of(context) == ui.TextDirection.rtl,
        light = getColor(context, "textLight"),
        dark = getColor(context, "black"),
        primary = Theme.of(context).colorScheme.primary,
        typeColor = dynamicPastel(context, Theme.of(context).colorScheme.primary, amount: 0.3),
        typeCircle = Theme.of(context).colorScheme.secondaryContainer.withValues(alpha: 0.6),
        background = Theme.of(context).colorScheme.surface,
        line = getColor(context, "lightDarkAccentHeavy"),
        titleSize = getIsFullScreen(context) ? 16.5 : 15.5,
        family = textFontFamily(),
        wallets = Provider.of<AllWallets>(context, listen: false);

  final BuildContext context;
  final double padding;
  final double width;
  final TextScaler scaler;
  final bool mirrored;
  final Color light;
  final Color dark;
  final Color primary;
  final Color typeColor;
  final Color typeCircle;
  final Color background;
  final Color line;
  final double titleSize;
  final String? family;
  final AllWallets wallets;

  final Map<(String, int), TextPainter> _titles = {};
  final Map<String, (TextPainter, Color)> _accounts = {};
  final Map<String, TextPainter> _emojis = {};
  final Map<(IconData, double, Color), TextPainter> _glyphs = {};
  final Map<String, Color> _circles = {};
  final Map<String, ImageInfo?> _icons = {};
  final List<(ImageStream, ImageStreamListener)> _listeners = [];

  // The places of a row of the list (TransactionEntry): its padding, its icon, and where its title starts.
  static const double _start = 21;
  static const double _icon = 47;
  static const double _title = 81;
  static const double _end = 23;

  double _left(double start, double width) => mirrored ? this.width - padding - start - width : padding + start;

  TextPainter _layOut(String text, double size, Color color, {double maxWidth = double.infinity, bool bold = false}) =>
      TextPainter(
        text: TextSpan(
          text: text,
          style: TextStyle(
            fontSize: size,
            color: color,
            fontFamily: family,
            fontFamilyFallback: const ["Inter"],
            fontWeight: bold ? FontWeight.bold : FontWeight.normal,
          ),
        ),
        textDirection: mirrored ? ui.TextDirection.rtl : ui.TextDirection.ltr,
        textScaler: scaler,
        maxLines: 1,
        ellipsis: "…",
      )..layout(maxWidth: max(0, maxWidth));

  /// Draws [row], under the heading of [date] when there is one.
  PassingSection draw(_Row row, DateTime? date) {
    ui.PictureRecorder recorder = ui.PictureRecorder();
    Canvas canvas = Canvas(recorder);
    double y = 0;
    if (date != null) {
      String label = formatDateLabel(
        date,
        now: DateTime.now(),
        style: dateFormatStyleOf(appStateSettings),
        order: dateOrderOf(appStateSettings),
        locale: context.locale.toString(),
      );
      TextPainter heading = _layOut(label, 14, light, maxWidth: width - 2 * padding - 32);
      heading.paint(canvas, Offset(_left(16, heading.width), 5));
      y = heading.height + 10;
      heading.dispose();
    }
    y += row.other == null ? _single(canvas, row.entry, y) : _transfer(canvas, row.entry, row.other!, y);
    return PassingSection(recorder.endRecording(), y);
  }

  // Draws a transaction at the height [y]. Returns the height that it takes.
  double _single(Canvas canvas, TransactionWithCategory entry, double y) {
    Transaction transaction = entry.transaction;
    double height = max(60, 24 + scaler.scale(27));
    double middle = y + height / 2;
    _circle(canvas, entry.category, middle);
    double start = _title;
    if (transaction.type != null) {
      _type(canvas, transaction, _title - 5, middle, 35, 23);
      start += 38;
    }
    double end = _amount(canvas, transaction, middle, 19);
    // The room of a title beside an amount of usual length.
    double room = width - 2 * padding - _end - start - 125;
    String name = transaction.name.trim() == "" ? entry.category.name : transaction.name;
    TextPainter title = _titleOf(name, room);
    bool cut = start + title.width > end - 4;
    if (cut) {
      canvas.save();
      double wide = max(0, end - 4 - start);
      canvas.clipRect(Rect.fromLTWH(_left(start, wide), y, wide, height));
    }
    title.paint(canvas, Offset(_left(start, title.width), middle - title.height + 1));
    if (cut) canvas.restore();
    _account(canvas, transaction, start, middle + 11, min(room, end - start));
    return height;
  }

  // Draws the two sides of a transfer under their title, as TransferPairHeader and the rows below it.
  double _transfer(Canvas canvas, TransactionWithCategory one, TransactionWithCategory other, double y) {
    double scale = max(1, scaler.scale(15) / 15);
    _circle(canvas, one.category, y + 30 * scale);
    List<String> titles =
        transferPairTitles(one.transaction, other.transaction, fallback: one.category.name);
    double room = width - 2 * padding - _title - _end;
    TextPainter title = _titleOf(titles.first, titles.length == 1 ? room : room / 2 - 12);
    title.paint(canvas, Offset(_left(_title - 3, title.width), y + 17 * scale - title.height / 2));
    if (titles.length > 1) {
      _glyph(canvas, Icons.arrow_forward_rounded, titleSize, light, _title - 3 + title.width + 12, y + 17 * scale);
      TextPainter second = _titleOf(titles[1], room / 2 - 12);
      second.paint(canvas, Offset(_left(_title - 3 + title.width + 24, second.width), y + 17 * scale - second.height / 2));
    }
    double middle = y + 46 * scale;
    for (Transaction side in [one.transaction, other.transaction]) {
      double start = _title;
      if (side.type != null) {
        _type(canvas, side, _title - 2, middle, 28, 19);
        start += 34;
      }
      double end = _amount(canvas, side, middle, 15) - 10;
      double chip = start + _account(canvas, side, start, middle, end - start - 24) + 10;
      if (end > chip) {
        canvas.drawLine(
          Offset(_left(chip, 0), middle),
          Offset(_left(end, 0), middle),
          Paint()
            ..color = line
            ..strokeWidth = 1.5,
        );
      }
      middle += 31 * scale;
    }
    return 92 * scale;
  }

  TextPainter _titleOf(String name, double room) =>
      _titles[(name, room.round())] ??= _layOut(name, titleSize, dark, maxWidth: room);

  // Draws an icon of the app, [size] high, with its middle at [x].
  void _glyph(Canvas canvas, IconData icon, double size, Color color, double x, double middle) {
    TextPainter glyph = _glyphs[(icon, size, color)] ??= TextPainter(
      text: TextSpan(
        text: String.fromCharCode(icon.codePoint),
        style: TextStyle(fontSize: size, color: color, fontFamily: icon.fontFamily, package: icon.fontPackage),
      ),
      textDirection: ui.TextDirection.ltr,
    )..layout();
    glyph.paint(canvas, Offset(_left(x, 0) - glyph.width / 2, middle - glyph.height / 2));
  }

  // Draws the circle of a transaction's type (TransactionEntryActionButton), [size] wide.
  void _type(Canvas canvas, Transaction transaction, double start, double middle, double size, double iconSize) {
    bool done = isTransactionActionDealtWith(transaction);
    double x = start + size / 2;
    canvas.drawCircle(
      Offset(_left(x, 0), middle),
      size / 2 * (done ? 0.92 : 1),
      Paint()..color = done ? typeColor.withValues(alpha: 0.7) : typeCircle,
    );
    _glyph(
      canvas,
      getTransactionTypeIcon(transaction.type),
      iconSize,
      done ? background : typeColor.withValues(alpha: 0.8),
      x,
      middle,
    );
  }

  void _circle(Canvas canvas, TransactionCategory category, double middle) {
    Offset center = Offset(_left(_start, _icon) + _icon / 2, middle);
    Color circle = _circles[category.categoryPk] ??= appStateSettings["colorTintCategoryIcon"] == true
        ? dynamicPastel(context, primary, amount: 0.5)
        : dynamicPastel(
            context,
            HexColor(category.colour, defaultColor: primary),
            amountLight: 0.55,
            amountDark: 0.35,
          );
    canvas.drawCircle(center, _icon / 2, Paint()..color = circle);
    ui.Image? picture =
        category.emojiIconName == null && category.iconName != null ? _iconOf(category.iconName!) : null;
    if (picture != null) {
      paintImage(
        canvas: canvas,
        rect: Rect.fromCenter(center: center, width: 27, height: 27),
        image: picture,
        fit: BoxFit.contain,
      );
    } else if (category.emojiIconName case String emoji) {
      TextPainter face = _emojis[emoji] ??= TextPainter(
        text: TextSpan(text: emoji, style: TextStyle(fontSize: 27, fontFamily: family, fontFamilyFallback: const ["Inter"])),
        textDirection: ui.TextDirection.ltr,
      )..layout();
      face.paint(canvas, center - Offset(face.width / 2, face.height / 2));
    }
  }

  // Draws the amount of a transaction, with its arrow and the icon of its note. Returns where they start.
  double _amount(Canvas canvas, Transaction transaction, double middle, double size) {
    TransactionWallet? account = wallets.indexedByPk[transaction.walletFk];
    Color color = getTransactionAmountColor(context, transaction);
    double start = width - 2 * padding - _end;
    String money = convertToMoney(
      wallets,
      transaction.amount.abs(),
      decimals: account?.decimals ?? 2,
      currencyKey: account?.currency,
    );
    if (hasHiddenAmount(money)) {
      start -= 60;
      canvas.drawRRect(
        RRect.fromRectAndRadius(Rect.fromLTWH(_left(start, 60), middle - 7, 60, 14), const Radius.circular(7)),
        Paint()..color = light.withValues(alpha: 0.25),
      );
    } else {
      TextPainter amount = _layOut(money, size, color, bold: true);
      start -= amount.width;
      amount.paint(canvas, Offset(_left(start, amount.width), middle - amount.height / 2));
      amount.dispose();
    }
    // The arrow of IncomeOutcomeArrow.
    start -= 15;
    double x = _left(start + 7.5, 0);
    double tip = transaction.income ? -2.5 : 2.5;
    canvas.drawPath(
      Path()
        ..moveTo(x - 5, middle - tip)
        ..lineTo(x + 5, middle - tip)
        ..lineTo(x, middle + tip)
        ..close(),
      Paint()..color = color,
    );
    if (transaction.note.trim() == "") return start;
    _glyph(canvas, noteIcon, 22, typeColor, start - 14, middle);
    return start - 30;
  }

  final IconData noteIcon =
      appStateSettings["outlinedIcons"] == true ? Icons.sticky_note_2_outlined : Icons.sticky_note_2_rounded;

  // Draws the chip of a transaction's account. Returns its width.
  double _account(Canvas canvas, Transaction transaction, double start, double middle, double room) {
    TransactionWallet? account = wallets.indexedByPk[transaction.walletFk];
    if (account == null) return 0;
    var (TextPainter label, Color color) = _accounts[account.walletPk] ??= (
      _layOut(account.name, 11, dark.withValues(alpha: 0.7), maxWidth: 150),
      HexColor(account.colour, defaultColor: primary).withValues(alpha: 0.3),
    );
    double wide = min(label.width + 12, max(0, room));
    double left = _left(start, wide);
    Rect chip = Rect.fromLTWH(left, middle - label.height / 2 - 1.5, wide, label.height + 3);
    canvas.drawRRect(RRect.fromRectAndRadius(chip, const Radius.circular(6)), Paint()..color = color);
    if (wide < label.width + 12) {
      canvas.save();
      canvas.clipRect(chip.deflate(4));
      label.paint(canvas, Offset(left + 6, middle - label.height / 2));
      canvas.restore();
    } else {
      label.paint(canvas, Offset(left + 6, middle - label.height / 2));
    }
    return wide;
  }

  // Returns the picture of a category, or null while it isn't loaded.
  ui.Image? _iconOf(String name) {
    if (!_icons.containsKey(name)) {
      _icons[name] = null;
      ImageStream stream =
          Image.asset("assets/categories/" + name).image.resolve(createLocalImageConfiguration(context));
      ImageStreamListener listener = ImageStreamListener(
        (image, _) {
          _icons[name]?.dispose();
          _icons[name] = image;
        },
        onError: (_, __) {},
      );
      _listeners.add((stream, listener));
      stream.addListener(listener);
    }
    return _icons[name]?.image;
  }

  void dispose() {
    for (var (ImageStream stream, ImageStreamListener listener) in _listeners) stream.removeListener(listener);
    for (ImageInfo? icon in _icons.values) icon?.dispose();
    for (TextPainter text in [..._titles.values, ..._emojis.values, ..._glyphs.values]) text.dispose();
    for (var (TextPainter label, _) in _accounts.values) label.dispose();
  }
}
