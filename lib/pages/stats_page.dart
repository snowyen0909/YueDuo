// 閱讀統計（洞察）：連續天數、每日熱度圖、今年的章數／頁數／作品／時數、讀最久的書。

import 'dart:math';

import 'package:flutter/material.dart';

import '../models/book.dart';
import '../services/reading_stats.dart';
import '../ui/widgets.dart';

class StatsPage extends StatefulWidget {
  const StatsPage({super.key});
  @override
  State<StatsPage> createState() => _StatsPageState();
}

enum _Metric { chapters, pages, books, hours }

class _StatsPageState extends State<StatsPage> {
  final stats = ReadingStats.instance;
  late int _year = DateTime.now().year;
  _Metric _metric = _Metric.chapters;

  @override
  void initState() {
    super.initState();
    stats.load().then((_) {
      if (mounted) setState(() {});
    });
  }

  String _hours(int secs) {
    final h = secs / 3600;
    if (h == 0) return '0';
    if (h < 10) return h.toStringAsFixed(1);
    return '${h.round()}';
  }

  String _duration(int secs) {
    final m = secs ~/ 60;
    if (m < 60) return '$m 分鐘';
    return '${m ~/ 60} 小時 ${m % 60} 分';
  }

  /// 每個月的數值
  List<double> _monthly(_Metric m) {
    final out = List<double>.filled(12, 0);
    final books = List.generate(12, (_) => <String>{});
    for (final e in stats.year(_year)) {
      final mo = int.parse(e.key.substring(5, 7)) - 1;
      final d = e.value;
      switch (m) {
        case _Metric.chapters:
          out[mo] += d.chapters;
        case _Metric.pages:
          out[mo] += d.pages;
        case _Metric.hours:
          out[mo] += d.seconds / 3600;
        case _Metric.books:
          books[mo].addAll(d.books.keys);
      }
    }
    if (m == _Metric.books) {
      for (var i = 0; i < 12; i++) {
        out[i] = books[i].length.toDouble();
      }
    }
    return out;
  }

  @override
  Widget build(BuildContext context) {
    final cs = Theme.of(context).colorScheme;
    final yearDays = stats.year(_year).toList();
    final chapters = yearDays.fold<int>(0, (a, e) => a + e.value.chapters);
    final pages = yearDays.fold<int>(0, (a, e) => a + e.value.pages);
    final secs = yearDays.fold<int>(0, (a, e) => a + e.value.seconds);
    final perBook = <String, int>{};
    for (final e in yearDays) {
      e.value.books.forEach((k, v) => perBook[k] = (perBook[k] ?? 0) + v);
    }
    final years = {DateTime.now().year, ...stats.days.keys.map((k) => int.parse(k.substring(0, 4)))}.toList()..sort();
    final history = stats.history();

    final (bigValue, bigUnit) = switch (_metric) {
      _Metric.chapters => ('$chapters', '章'),
      _Metric.pages => ('$pages', '頁'),
      _Metric.books => ('${perBook.length}', '作品'),
      _Metric.hours => (_hours(secs), '小時'),
    };

    return Scaffold(
      appBar: AppBar(title: const Text('閱讀統計')),
      body: MaxWidth(child: ListView(padding: const EdgeInsets.only(bottom: 32), children: [
        const SectionTitle('連續閱讀天數'),
        _card(cs, _streakCard(cs)),
        const SizedBox(height: 12),
        _card(cs, _Heatmap(stats: stats), padding: const EdgeInsets.fromLTRB(14, 14, 14, 10)),
        SectionTitle('統計資料', trailing: _yearPicker(years)),
        _card(
          cs,
          SizedBox(
            height: 132,
            child: Row(crossAxisAlignment: CrossAxisAlignment.end, children: [
              SizedBox(
                width: 104,
                child: Column(mainAxisAlignment: MainAxisAlignment.end, crossAxisAlignment: CrossAxisAlignment.start, children: [
                  FittedBox(child: Text(bigValue, style: const TextStyle(fontSize: 52, fontWeight: FontWeight.w800, height: 1))),
                  const SizedBox(height: 4),
                  Text(bigUnit, style: const TextStyle(fontSize: 18, fontWeight: FontWeight.w700)),
                ]),
              ),
              const SizedBox(width: 12),
              Expanded(child: _MonthBars(values: _monthly(_metric), color: cs.primary)),
            ]),
          ),
        ),
        const SizedBox(height: 12),
        Padding(
          padding: const EdgeInsets.symmetric(horizontal: 16),
          child: Row(children: [
            for (final (m, v, unit) in [
              (_Metric.chapters, '$chapters', '章'),
              (_Metric.pages, '$pages', '頁'),
              (_Metric.books, '${perBook.length}', '作品'),
              (_Metric.hours, _hours(secs), '小時'),
            ]) ...[
              if (m != _Metric.chapters) const SizedBox(width: 10),
              Expanded(child: _tile(cs, v, unit, m)),
            ],
          ]),
        ),
        SectionTitle('閱讀紀錄',
            trailing: stats.names.isEmpty && stats.days.isEmpty
                ? null
                : TextButton(onPressed: _clearAll, child: const Text('全部清除'))),
        if (history.isEmpty)
          Padding(
            padding: const EdgeInsets.fromLTRB(24, 4, 24, 0),
            child: Text('還沒有紀錄', style: TextStyle(color: cs.onSurfaceVariant)),
          )
        else
          GroupCard(children: [
            for (final (url, secs, last) in history)
              Dismissible(
                key: ValueKey('h-$url'),
                direction: DismissDirection.endToStart,
                background: Container(
                  color: cs.error,
                  alignment: Alignment.centerRight,
                  padding: const EdgeInsets.only(right: 20),
                  child: Icon(Icons.delete_outline, color: cs.onError),
                ),
                confirmDismiss: (_) => _confirmRemove(url),
                child: ListTile(
                  leading: BookCover(
                    book: Book(origin: stats.names[url]?.$4 ?? '', name: stats.names[url]?.$1 ?? '', author: stats.names[url]?.$2 ?? '', bookUrl: url,
                        coverUrl: stats.names[url]?.$3 ?? ''),
                    width: 36,
                    radius: 4,
                  ),
                  title: Text(stats.names[url]?.$1 ?? url, maxLines: 1, overflow: TextOverflow.ellipsis),
                  subtitle: Text('${_when(last)}・共 ${_duration(secs)}', maxLines: 1, style: const TextStyle(fontSize: 12)),
                  trailing: IconButton(
                    tooltip: '刪除這本的紀錄',
                    icon: const Icon(Icons.close, size: 20),
                    onPressed: () => _confirmRemove(url),
                  ),
                ),
              ),
          ]),
      ])),
    );
  }

  String _when(int ms) {
    if (ms == 0) return '很久以前';
    final t = DateTime.fromMillisecondsSinceEpoch(ms);
    final now = DateTime.now();
    final days = DateTime(now.year, now.month, now.day).difference(DateTime(t.year, t.month, t.day)).inDays;
    final hm = '${t.hour.toString().padLeft(2, '0')}:${t.minute.toString().padLeft(2, '0')}';
    if (days == 0) return '今天 $hm';
    if (days == 1) return '昨天 $hm';
    if (t.year == now.year) return '${t.month}/${t.day}';
    return '${t.year}/${t.month}/${t.day}';
  }

  Future<bool> _confirmRemove(String url) async {
    final name = stats.names[url]?.$1 ?? '這本書';
    final ok = await showDialog<bool>(
      context: context,
      builder: (d) => AlertDialog(
        title: Text('刪除「$name」的閱讀紀錄？'),
        content: const Text('它的閱讀時間也會從統計裡扣掉。書架和閱讀進度不受影響。'),
        actions: [
          TextButton(onPressed: () => Navigator.pop(d, false), child: const Text('取消')),
          FilledButton(onPressed: () => Navigator.pop(d, true), child: const Text('刪除')),
        ],
      ),
    );
    if (ok == true) {
      await stats.removeBook(url);
      if (mounted) setState(() {});
    }
    return false; // 清單會重畫，不用讓 Dismissible 自己移除
  }

  Future<void> _clearAll() async {
    final ok = await showDialog<bool>(
      context: context,
      builder: (d) => AlertDialog(
        title: const Text('清除全部閱讀紀錄？'),
        content: const Text('所有閱讀時間、連續天數和每日紀錄都會清除，無法復原。書架和閱讀進度不受影響。'),
        actions: [
          TextButton(onPressed: () => Navigator.pop(d, false), child: const Text('取消')),
          FilledButton(onPressed: () => Navigator.pop(d, true), child: const Text('全部清除')),
        ],
      ),
    );
    if (ok == true) {
      await stats.clearAll();
      if (mounted) setState(() {});
    }
  }

  Widget _yearPicker(List<int> years) {
    if (years.length < 2) return Text('$_year 年', style: TextStyle(color: Theme.of(context).colorScheme.onSurfaceVariant));
    return PopupMenuButton<int>(
      initialValue: _year,
      onSelected: (y) => setState(() => _year = y),
      itemBuilder: (_) => [for (final y in years.reversed) PopupMenuItem(value: y, child: Text('$y 年'))],
      child: Row(mainAxisSize: MainAxisSize.min, children: [Text('$_year 年'), const Icon(Icons.arrow_drop_down)]),
    );
  }

  Widget _card(ColorScheme cs, Widget child, {EdgeInsets padding = const EdgeInsets.all(18)}) => Padding(
        padding: const EdgeInsets.symmetric(horizontal: 16),
        child: Card(margin: EdgeInsets.zero, child: Padding(padding: padding, child: child)),
      );

  Widget _streakCard(ColorScheme cs) {
    final cur = stats.currentStreak, best = stats.longestStreak;
    final today = stats.days[ReadingStats.dayKey(DateTime.now())];
    if (cur == 0) {
      return SizedBox(
        height: 96,
        child: Column(mainAxisAlignment: MainAxisAlignment.center, children: [
          const Text('未連續閱讀', style: TextStyle(fontSize: 20, fontWeight: FontWeight.w700)),
          const SizedBox(height: 4),
          Text(best > 0 ? '最長紀錄 $best 天，每天閱讀來開啟新紀錄。' : '每天閱讀來開啟新紀錄。', style: const TextStyle(fontSize: 15)),
        ]),
      );
    }
    return Row(children: [
      Icon(Icons.local_fire_department, size: 44, color: Colors.orange.shade600),
      const SizedBox(width: 12),
      Expanded(
        child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
          Text.rich(TextSpan(children: [
            TextSpan(text: '$cur', style: const TextStyle(fontSize: 34, fontWeight: FontWeight.w800)),
            const TextSpan(text: ' 天', style: TextStyle(fontSize: 18, fontWeight: FontWeight.w700)),
          ])),
          Text(
            [
              '最長紀錄 $best 天',
              (today?.active ?? false) ? '今天讀了 ${_duration(today!.seconds)}' : '今天還沒讀，讀一下保持紀錄',
            ].join('・'),
            style: TextStyle(color: cs.onSurfaceVariant, fontSize: 13),
          ),
        ]),
      ),
    ]);
  }

  Widget _tile(ColorScheme cs, String value, String unit, _Metric m) {
    final sel = _metric == m;
    return Material(
      color: sel ? cs.primaryContainer : cs.surfaceContainerLowest,
      borderRadius: BorderRadius.circular(16),
      child: InkWell(
        borderRadius: BorderRadius.circular(16),
        onTap: () => setState(() => _metric = m),
        child: Padding(
          padding: const EdgeInsets.symmetric(vertical: 18),
          child: Column(children: [
            FittedBox(child: Text(value, style: TextStyle(fontSize: 28, fontWeight: FontWeight.w800, color: sel ? cs.onPrimaryContainer : null))),
            const SizedBox(height: 2),
            Text(unit, style: TextStyle(fontSize: 14, color: sel ? cs.onPrimaryContainer : cs.onSurfaceVariant)),
          ]),
        ),
      ),
    );
  }
}

/// 每月長條圖
class _MonthBars extends StatelessWidget {
  final List<double> values;
  final Color color;
  const _MonthBars({required this.values, required this.color});

  @override
  Widget build(BuildContext context) {
    final cs = Theme.of(context).colorScheme;
    final maxV = values.fold<double>(0, max);
    final top = maxV <= 0 ? 10.0 : _niceCeil(maxV);
    final nowM = DateTime.now().month - 1;
    return Column(children: [
      Expanded(
        child: Stack(children: [
          // 刻度線
          for (final f in [0.0, 0.5, 1.0])
            Align(
              alignment: Alignment(0, 1 - 2 * f),
              child: Row(children: [
                Expanded(child: Container(height: 1, color: cs.outlineVariant.withValues(alpha: 0.6))),
                SizedBox(
                  width: 30,
                  child: Text(_fmt(top * f), textAlign: TextAlign.right, style: TextStyle(fontSize: 10, color: cs.onSurfaceVariant)),
                ),
              ]),
            ),
          Padding(
            padding: const EdgeInsets.only(right: 34, top: 6, bottom: 6),
            child: Row(crossAxisAlignment: CrossAxisAlignment.end, children: [
              for (var i = 0; i < 12; i++)
                Expanded(
                  child: Align(
                    alignment: Alignment.bottomCenter,
                    child: FractionallySizedBox(
                      heightFactor: values[i] <= 0 ? 0.03 : (values[i] / top).clamp(0.04, 1.0),
                      alignment: Alignment.bottomCenter,
                      child: Container(
                        width: 9,
                        decoration: BoxDecoration(
                          color: values[i] <= 0 ? cs.outlineVariant : (i == nowM ? color : color.withValues(alpha: 0.55)),
                          borderRadius: BorderRadius.circular(3),
                        ),
                      ),
                    ),
                  ),
                ),
            ]),
          ),
        ]),
      ),
      const SizedBox(height: 4),
      Padding(
        padding: const EdgeInsets.only(right: 34),
        child: Row(children: [
          for (var i = 0; i < 12; i++)
            Expanded(
              child: Text(i.isEven ? '${i + 1}月' : '',
                  textAlign: TextAlign.center, softWrap: false, overflow: TextOverflow.visible,
                  style: TextStyle(fontSize: 10, color: cs.onSurfaceVariant)),
            ),
        ]),
      ),
    ]);
  }

  static double _niceCeil(double v) {
    final p = pow(10, (log(v) / ln10).floor()).toDouble();
    for (final m in [1, 2, 5, 10]) {
      if (v <= m * p) return m * p;
    }
    return 10 * p;
  }

  static String _fmt(double v) => v == v.roundToDouble() ? '${v.round()}' : v.toStringAsFixed(1);
}

/// 每日熱度圖：一欄一週，最右邊是這週
class _Heatmap extends StatelessWidget {
  final ReadingStats stats;
  const _Heatmap({required this.stats});

  @override
  Widget build(BuildContext context) {
    final cs = Theme.of(context).colorScheme;
    return LayoutBuilder(builder: (context, c) {
      const gap = 4.0;
      const cell = 18.0;
      final weeks = ((c.maxWidth + gap) / (cell + gap)).floor();
      final size = (c.maxWidth - gap * (weeks - 1)) / weeks;
      final today = DateTime.now();
      final todayD = DateTime(today.year, today.month, today.day);
      // 這週的星期日
      final lastSunday = todayD.subtract(Duration(days: todayD.weekday % 7));
      final firstSunday = lastSunday.subtract(Duration(days: 7 * (weeks - 1)));
      Color colorFor(DateTime d) {
        if (d.isAfter(todayD)) return Colors.transparent;
        final s = stats.days[ReadingStats.dayKey(d)];
        final mins = (s?.seconds ?? 0) / 60;
        if (s == null || !s.active) return cs.surfaceContainerHighest;
        final level = mins < 10 ? 0.3 : mins < 30 ? 0.5 : mins < 60 ? 0.75 : 1.0;
        return cs.primary.withValues(alpha: level);
      }

      // 月份標籤：該週的週六換了月份就標一次，太擠的略過
      final labels = <int>[];
      for (var w = 0; w < weeks; w++) {
        final m = firstSunday.add(Duration(days: 7 * w + 6)).month;
        final pm = w == 0 ? -1 : firstSunday.add(Duration(days: 7 * (w - 1) + 6)).month;
        if (m != pm && (labels.isEmpty || w - labels.last >= 3)) labels.add(w);
      }
      return Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
        SizedBox(
          height: 18,
          child: Stack(children: [
            for (final w in labels)
              Positioned(
                left: w * (size + gap),
                child: Text('${firstSunday.add(Duration(days: 7 * w + 6)).month}月',
                    style: const TextStyle(fontSize: 12, fontWeight: FontWeight.w600)),
              ),
          ]),
        ),
        const SizedBox(height: 6),
        for (var r = 0; r < 7; r++)
          Padding(
            padding: EdgeInsets.only(bottom: r < 6 ? gap : 0),
            child: Row(children: [
              for (var w = 0; w < weeks; w++) ...[
                if (w > 0) const SizedBox(width: gap),
                Container(
                  width: size,
                  height: size,
                  decoration: BoxDecoration(
                    color: colorFor(firstSunday.add(Duration(days: 7 * w + r))),
                    borderRadius: BorderRadius.circular(4),
                    border: firstSunday.add(Duration(days: 7 * w + r)) == todayD ? Border.all(color: cs.primary, width: 1.5) : null,
                  ),
                ),
              ],
            ]),
          ),
        const SizedBox(height: 8),
        Row(mainAxisAlignment: MainAxisAlignment.end, children: [
          Text('少', style: TextStyle(fontSize: 11, color: cs.onSurfaceVariant)),
          const SizedBox(width: 4),
          for (final a in [0.0, 0.3, 0.5, 0.75, 1.0]) ...[
            Container(
              width: 11,
              height: 11,
              decoration: BoxDecoration(
                color: a == 0 ? cs.surfaceContainerHighest : cs.primary.withValues(alpha: a),
                borderRadius: BorderRadius.circular(3),
              ),
            ),
            const SizedBox(width: 3),
          ],
          const SizedBox(width: 1),
          Text('多', style: TextStyle(fontSize: 11, color: cs.onSurfaceVariant)),
        ]),
      ]);
    });
  }
}
