import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import '../store.dart';
import '../ui/widgets.dart';
import '../ui/theme.dart';

/// 自訂配色：挑主色、背景、卡片、文字四種顏色（日間／夜間各一組，夜間可交給系統自動推算）。
class PaletteEditorPage extends StatefulWidget {
  const PaletteEditorPage({super.key});

  @override
  State<PaletteEditorPage> createState() => _PaletteEditorPageState();
}

const _keys = ['accent', 'bg', 'card', 'ink', 'nav', 'hero'];
const _labels = {'accent': '主色', 'bg': '背景', 'card': '卡片', 'ink': '文字', 'nav': '下方導覽列', 'hero': '繼續閱讀卡片'};
const _hints = {
  'accent': '按鈕、進度條、選取狀態',
  'bg': '整個畫面的底色',
  'card': '書籍卡片、設定群組',
  'ink': '標題與內文',
  'nav': '書架、發現、訂閱…那排膠囊',
  'hero': '書架最上方的大卡片',
};

/// 這兩項預設跟著文字色（深色膠囊），可以另外指定
const _optional = {'nav', 'hero'};

class _PaletteEditorPageState extends State<PaletteEditorPage> {
  late Map<String, int> _m;
  bool _night = false;

  @override
  void initState() {
    super.initState();
    final saved = AppStore.instance.get<Map?>('customPalette');
    if (saved != null) {
      _m = saved.map((k, v) => MapEntry('$k', (v as num).toInt()));
    } else {
      _startFrom(palettes.first);
    }
  }

  void _startFrom(Palette p) {
    _m = {
      'accent': p.accent.toARGB32(),
      'bg': p.bg.toARGB32(),
      'card': p.card.toARGB32(),
      'ink': p.ink.toARGB32(),
    };
  }

  Palette get _palette => paletteFromMap(_m);

  Color _colorOf(String key, {required bool night}) {
    final p = _palette;
    if (!night) {
      return switch (key) {
        'accent' => p.accent,
        'bg' => p.bg,
        'card' => p.card,
        'nav' => p.nav ?? p.ink,
        'hero' => p.hero ?? p.ink,
        _ => p.ink
      };
    }
    return switch (key) {
      'accent' => p.nAccent,
      'bg' => p.nBg,
      'card' => p.nCard,
      'nav' => p.nNav ?? p.nInk,
      'hero' => p.nHero ?? p.nInk,
      _ => p.nInk
    };
  }

  String _nKey(String k) => 'n${k[0].toUpperCase()}${k.substring(1)}';

  Future<void> _pick(String key) async {
    final storeKey = _night ? _nKey(key) : key;
    final picked = await showColorPicker(context, _colorOf(key, night: _night), title: '${_night ? '夜間' : '日間'}${_labels[key]}');
    if (picked != null) setState(() => _m[storeKey] = picked.toARGB32());
  }

  Future<void> _save() async {
    final store = AppStore.instance;
    await store.set('customPalette', Map<String, int>.of(_m));
    await store.set('useCustomPalette', true);
    if (mounted) Navigator.pop(context);
  }

  @override
  Widget build(BuildContext context) {
    final cs = Theme.of(context).colorScheme;
    final p = _palette;
    return Scaffold(
      appBar: AppBar(
        title: const Text('自訂配色'),
        actions: [
          Padding(
            padding: const EdgeInsets.only(right: 12),
            child: FilledButton(onPressed: _save, child: const Text('套用')),
          ),
        ],
      ),
      body: MaxWidth(child: ListView(padding: const EdgeInsets.fromLTRB(16, 4, 16, 32), children: [
        Row(children: [
          Expanded(child: _Preview(palette: p, night: false, active: !_night, onTap: () => setState(() => _night = false))),
          const SizedBox(width: 12),
          Expanded(child: _Preview(palette: p, night: true, active: _night, onTap: () => setState(() => _night = true))),
        ]),
        const SizedBox(height: 16),
        SegmentedButton<bool>(
          showSelectedIcon: false,
          segments: const [
            ButtonSegment(value: false, icon: Icon(Icons.light_mode_outlined), label: Text('日間')),
            ButtonSegment(value: true, icon: Icon(Icons.dark_mode_outlined), label: Text('夜間')),
          ],
          selected: {_night},
          onSelectionChanged: (v) => setState(() => _night = v.first),
        ),
        const SizedBox(height: 12),
        Card(
          child: Column(children: [
            for (final k in _keys)
              ListTile(
                onTap: () => _pick(k),
                leading: _Dot(color: _colorOf(k, night: _night)),
                title: Text(_labels[k]!),
                subtitle: Text(
                  _optional.contains(k) && _m[_night ? _nKey(k) : k] == null
                      ? '${_hints[k]}（自動：跟文字色一樣）'
                      : _night && _m[_nKey(k)] == null
                          ? '自動（依日間配色推算）'
                          : _hints[k]!,
                  style: TextStyle(fontSize: 12, color: cs.onSurfaceVariant),
                ),
                trailing: Row(mainAxisSize: MainAxisSize.min, children: [
                  Text(hexOf(_colorOf(k, night: _night)), style: TextStyle(fontFamily: monoFamily, fontFamilyFallback: monoFallback, fontSize: 13, color: cs.onSurfaceVariant)),
                  if ((_night || _optional.contains(k)) && _m[_night ? _nKey(k) : k] != null)
                    IconButton(
                      tooltip: '改回自動',
                      icon: const Icon(Icons.restart_alt, size: 20),
                      onPressed: () => setState(() => _m.remove(_night ? _nKey(k) : k)),
                    )
                  else
                    const Icon(Icons.chevron_right),
                ]),
              ),
          ]),
        ),
        const SizedBox(height: 20),
        Text('從範本開始', style: sectionLabelStyle(context)),
        const SizedBox(height: 10),
        Wrap(spacing: 8, runSpacing: 8, children: [
          for (final pal in palettes)
            ActionChip(
              avatar: _Dot(color: pal.accent, size: 16),
              label: Text(pal.name),
              onPressed: () => setState(() => _startFrom(pal)),
            ),
        ]),
        const SizedBox(height: 8),
        Text('小提醒：文字和背景的對比要夠，長時間閱讀才不累。', style: TextStyle(fontSize: 12, color: cs.onSurfaceVariant)),
      ])),
    );
  }
}

TextStyle sectionLabelStyle(BuildContext context) => TextStyle(
    fontSize: 12, fontWeight: FontWeight.w700, letterSpacing: 2, color: Theme.of(context).colorScheme.onSurfaceVariant);

String hexOf(Color c) => '#${(c.toARGB32() & 0xFFFFFF).toRadixString(16).padLeft(6, '0').toUpperCase()}';

class _Dot extends StatelessWidget {
  final Color color;
  final double size;
  const _Dot({required this.color, this.size = 32});

  @override
  Widget build(BuildContext context) => Container(
        width: size,
        height: size,
        decoration: BoxDecoration(
          color: color,
          shape: BoxShape.circle,
          border: Border.all(color: Theme.of(context).colorScheme.outlineVariant),
        ),
      );
}

/// 迷你書架預覽
class _Preview extends StatelessWidget {
  final Palette palette;
  final bool night;
  final bool active;
  final VoidCallback onTap;
  const _Preview({required this.palette, required this.night, required this.active, required this.onTap});

  @override
  Widget build(BuildContext context) {
    final p = palette;
    final bg = night ? p.nBg : p.bg, card = night ? p.nCard : p.card, deep = night ? p.nDeep : p.deep;
    final ink = night ? p.nInk : p.ink, soft = night ? p.nInkSoft : p.inkSoft, accent = night ? p.nAccent : p.accent;
    final cs = Theme.of(context).colorScheme;
    Widget bar(double w, Color c, [double h = 7]) =>
        Container(width: w, height: h, decoration: BoxDecoration(color: c, borderRadius: BorderRadius.circular(4)));
    return GestureDetector(
      onTap: onTap,
      child: AnimatedContainer(
        duration: const Duration(milliseconds: 150),
        height: 210,
        padding: const EdgeInsets.all(12),
        decoration: BoxDecoration(
          color: bg,
          borderRadius: BorderRadius.circular(18),
          border: Border.all(color: active ? cs.primary : cs.outlineVariant, width: active ? 2.5 : 1),
        ),
        child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
          Text(night ? '夜間' : '日間', style: TextStyle(color: soft, fontSize: 10, fontWeight: FontWeight.w700)),
          const SizedBox(height: 4),
          Text('今天讀點什麼？', style: TextStyle(color: ink, fontSize: 13, fontWeight: FontWeight.w800)),
          const SizedBox(height: 8),
          Container(
            padding: const EdgeInsets.all(8),
            decoration: BoxDecoration(color: card, borderRadius: BorderRadius.circular(10)),
            child: Row(children: [
              Container(width: 22, height: 30, decoration: BoxDecoration(color: deep, borderRadius: BorderRadius.circular(3))),
              const SizedBox(width: 8),
              Expanded(
                child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                  bar(54, ink),
                  const SizedBox(height: 5),
                  bar(34, soft, 5),
                  const SizedBox(height: 6),
                  Stack(children: [bar(double.infinity, deep, 3), FractionallySizedBox(widthFactor: 0.4, child: bar(double.infinity, accent, 3))]),
                ]),
              ),
            ]),
          ),
          const Spacer(),
          Row(children: [
            for (var i = 0; i < 3; i++) ...[
              Expanded(child: Container(height: 40, decoration: BoxDecoration(color: deep, borderRadius: BorderRadius.circular(4)))),
              if (i < 2) const SizedBox(width: 6),
            ],
          ]),
          const SizedBox(height: 8),
          Container(
            height: 22,
            alignment: Alignment.center,
            decoration: BoxDecoration(color: accent, borderRadius: BorderRadius.circular(11)),
            child: const Text('開始閱讀', style: TextStyle(color: Colors.white, fontSize: 10, fontWeight: FontWeight.w700)),
          ),
        ]),
      ),
    );
  }
}

// ───────────────────────── 調色盤 ─────────────────────────

const _swatches = [
  0xFFF7F8FA, 0xFFFFFFFF, 0xFFF3EEE5, 0xFFFFF6F7, 0xFFF4F6F2, 0xFFEEF3FA, 0xFFFDF6E3, 0xFFE8E4DA,
  0xFF15181E, 0xFF2B2B2B, 0xFF3C3A36, 0xFF1F2A44, 0xFF0E1014, 0xFF1C1A17, 0xFF26302B, 0xFF4A4458,
  0xFF2F6FED, 0xFF0A84FF, 0xFF2E7D5B, 0xFF34A853, 0xFFDC5A7A, 0xFFE0457B, 0xFF6E56CF, 0xFFAF52DE,
  0xFFB5452F, 0xFFE07A5F, 0xFFF29D38, 0xFFC9A227, 0xFF00A6A6, 0xFF5B8C85, 0xFF8D6E63, 0xFF607D8B,
];

/// 選顏色：常用色、色相／飽和度／亮度滑桿、色碼輸入
Future<Color?> showColorPicker(BuildContext context, Color initial, {String title = '選擇顏色'}) {
  return showModalBottomSheet<Color>(
    context: context,
    isScrollControlled: true,
    showDragHandle: true,
    builder: (_) => _ColorPicker(initial: initial, title: title),
  );
}

class _ColorPicker extends StatefulWidget {
  final Color initial;
  final String title;
  const _ColorPicker({required this.initial, required this.title});

  @override
  State<_ColorPicker> createState() => _ColorPickerState();
}

class _ColorPickerState extends State<_ColorPicker> {
  late HSVColor _hsv = HSVColor.fromColor(widget.initial);
  late final _hex = TextEditingController(text: hexOf(widget.initial));

  void _set(HSVColor v, {bool updateHex = true}) {
    setState(() => _hsv = v);
    if (updateHex) _hex.text = hexOf(v.toColor());
  }

  @override
  void dispose() {
    _hex.dispose();
    super.dispose();
  }

  Widget _slider(String label, double value, double max, List<Color> track, ValueChanged<double> onChanged) {
    return Padding(
      padding: const EdgeInsets.symmetric(vertical: 6),
      child: Row(children: [
        SizedBox(width: 44, child: Text(label, style: const TextStyle(fontSize: 13))),
        Expanded(
          child: SizedBox(
            height: 32,
            child: Stack(alignment: Alignment.center, children: [
              Container(
                height: 14,
                margin: const EdgeInsets.symmetric(horizontal: 12),
                decoration: BoxDecoration(borderRadius: BorderRadius.circular(7), gradient: LinearGradient(colors: track)),
              ),
              SliderTheme(
                data: SliderTheme.of(context).copyWith(
                  trackHeight: 0,
                  activeTrackColor: Colors.transparent,
                  inactiveTrackColor: Colors.transparent,
                  thumbColor: Colors.white,
                  overlayShape: SliderComponentShape.noOverlay,
                  thumbShape: const RoundSliderThumbShape(enabledThumbRadius: 11, elevation: 3),
                ),
                child: Slider(value: value, max: max, onChanged: onChanged),
              ),
            ]),
          ),
        ),
      ]),
    );
  }

  @override
  Widget build(BuildContext context) {
    final c = _hsv.toColor();
    final cs = Theme.of(context).colorScheme;
    return SafeArea(
      child: Padding(
        padding: EdgeInsets.fromLTRB(20, 0, 20, 16 + MediaQuery.of(context).viewInsets.bottom),
        child: Column(mainAxisSize: MainAxisSize.min, crossAxisAlignment: CrossAxisAlignment.stretch, children: [
          Row(children: [
            Container(
              width: 52,
              height: 52,
              decoration: BoxDecoration(color: c, borderRadius: BorderRadius.circular(14), border: Border.all(color: cs.outlineVariant)),
            ),
            const SizedBox(width: 14),
            Expanded(child: Text(widget.title, style: Theme.of(context).textTheme.titleMedium)),
            SizedBox(
              width: 116,
              child: TextField(
                controller: _hex,
                textAlign: TextAlign.center,
                style: TextStyle(fontFamily: monoFamily, fontFamilyFallback: monoFallback),
                inputFormatters: [FilteringTextInputFormatter.allow(RegExp(r'[#0-9a-fA-F]')), LengthLimitingTextInputFormatter(7)],
                decoration: const InputDecoration(isDense: true),
                onChanged: (v) {
                  final h = v.replaceAll('#', '');
                  if (h.length == 6) _set(HSVColor.fromColor(Color(0xFF000000 | int.parse(h, radix: 16))), updateHex: false);
                },
              ),
            ),
          ]),
          const SizedBox(height: 16),
          Wrap(spacing: 10, runSpacing: 10, children: [
            for (final v in _swatches)
              GestureDetector(
                onTap: () => _set(HSVColor.fromColor(Color(v))),
                child: Container(
                  width: 34,
                  height: 34,
                  decoration: BoxDecoration(
                    color: Color(v),
                    shape: BoxShape.circle,
                    border: Border.all(
                      color: c.toARGB32() == v ? cs.primary : cs.outlineVariant,
                      width: c.toARGB32() == v ? 3 : 1,
                    ),
                  ),
                ),
              ),
          ]),
          const SizedBox(height: 14),
          _slider('色相', _hsv.hue, 360, [for (var h = 0; h <= 360; h += 60) HSVColor.fromAHSV(1, h.toDouble(), 1, 1).toColor()],
              (v) => _set(_hsv.withHue(v))),
          _slider('飽和', _hsv.saturation, 1, [_hsv.withSaturation(0).toColor(), _hsv.withSaturation(1).toColor()],
              (v) => _set(_hsv.withSaturation(v))),
          _slider('亮度', _hsv.value, 1, [Colors.black, _hsv.withValue(1).toColor()], (v) => _set(_hsv.withValue(v))),
          const SizedBox(height: 12),
          FilledButton(onPressed: () => Navigator.pop(context, c), child: const Text('確定')),
        ]),
      ),
    );
  }
}
