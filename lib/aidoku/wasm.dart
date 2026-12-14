// 純 Dart 的 WebAssembly 直譯器。
//
// 為什麼自己寫：Aidoku 書源是 WebAssembly 程式，呼叫 App 提供的函式（網路、HTML 解析…）時
// 是「同步」等結果的；Dart 的網路是非同步的。這個直譯器把執行狀態（值堆疊、呼叫框）放在物件裡，
// 遇到需要等待的 host 函式就暫停、await 完再從原處繼續，所以書源看起來像同步呼叫。
//
// 支援：WebAssembly 1.0（MVP）＋ sign-extension、non-trapping float-to-int、bulk memory、
// multi-value、reference types（funcref 表格）——也就是 Rust 編譯 wasm32 預設會用到的功能。
// 數值一律以 64 位元整數存在 Int64List：i32 以有號 32 位元、i64 原值、f32/f64 存位元樣式。

import 'dart:async';
import 'dart:convert';
import 'dart:math' as math;
import 'dart:typed_data';

class WasmTrap implements Exception {
  final String message;
  WasmTrap(this.message);
  @override
  String toString() => 'WasmTrap: $message';
}

class WasmFormatError implements Exception {
  final String message;
  WasmFormatError(this.message);
  @override
  String toString() => 'WasmFormatError: $message';
}

/// Host 函式：參數是 wasm 值（i32 有號、i64、浮點數為位元），
/// 回傳 null（沒有回傳值）、int，或 Future（直譯器會暫停等它）。
typedef HostFunction = Object? Function(WasmInstance inst, List<int> args);

class FuncType {
  final List<int> params; // 0x7f i32, 0x7e i64, 0x7d f32, 0x7c f64, 0x70 funcref, 0x6f externref
  final List<int> results;
  FuncType(this.params, this.results);
  late final String sig = '${params.join(',')}>${results.join(',')}';
  @override
  String toString() => '(${params.map(_vt).join(' ')}) -> (${results.map(_vt).join(' ')})';
  static String _vt(int t) => switch (t) { 0x7f => 'i32', 0x7e => 'i64', 0x7d => 'f32', 0x7c => 'f64', _ => 'ref' };
}

class WasmImport {
  final String module, name;
  final int kind; // 0 func 1 table 2 mem 3 global
  final int typeIndex;
  WasmImport(this.module, this.name, this.kind, this.typeIndex);
}

class _Global {
  final int type;
  final bool mutable;
  final List<int> init; // const expr 編譯後的碼
  _Global(this.type, this.mutable, this.init);
}

class _Elem {
  final int mode; // 0 active 1 passive 2 declarative
  final int table;
  final List<int>? offset;
  final List<List<int>> items; // 每個項目是 const expr
  _Elem(this.mode, this.table, this.offset, this.items);
}

class _Data {
  final bool active;
  final List<int>? offset;
  final Uint8List bytes;
  _Data(this.active, this.offset, this.bytes);
}

// ───────────────────────── 內部指令編號 ─────────────────────────
// 0x00–0xff 沿用 wasm 原本的 opcode；控制流程與 0xFC 前綴另外編號。
const _opBrUnless = 0x100; // if：條件為 0 跳到 else
const _opJmp = 0x101; // else：跳到 end
const _opFc = 0x200; // 0xFC 前綴：0x200 + 子編號

/// 解析後的模組（可重複建立多個 instance）。
class WasmModule {
  final types = <FuncType>[];
  final imports = <WasmImport>[];
  final funcTypes = <int>[]; // 所有函式（含 import）的型別索引
  int importedFuncs = 0;
  final tables = <(int min, int? max)>[];
  int memMin = 0;
  int? memMax;
  bool hasMemory = false;
  final globals = <_Global>[];
  final exports = <String, (int kind, int index)>{};
  int? start;
  final elems = <_Elem>[];
  final datas = <_Data>[];

  // 編譯後的程式碼（所有函式接在一起）
  late Int32List code;
  late Int32List funcEntry; // 內部函式的進入點
  late Int32List funcLocals; // 內部函式的 locals 總數（含參數）
  late Int32List nParams, nResults, sigOfFunc, sigOfType; // 依函式索引／型別索引預先算好

  WasmModule(Uint8List bytes) {
    _parse(bytes);
  }

  FuncType typeOfFunc(int f) => types[funcTypes[f]];

  void _parse(Uint8List b) {
    if (b.length < 8 || b[0] != 0 || b[1] != 0x61 || b[2] != 0x73 || b[3] != 0x6d) {
      throw WasmFormatError('不是 wasm 檔');
    }
    final r = _Reader(b, 8);
    final bodies = <(int, int)>[];
    while (!r.done) {
      final id = r.byte();
      final size = r.u32();
      final end = r.pos + size;
      switch (id) {
        case 0: // custom
          break;
        case 1:
          final n = r.u32();
          for (var i = 0; i < n; i++) {
            if (r.byte() != 0x60) throw WasmFormatError('型別格式錯誤');
            final p = List.generate(r.u32(), (_) => r.byte());
            final res = List.generate(r.u32(), (_) => r.byte());
            types.add(FuncType(p, res));
          }
        case 2:
          final n = r.u32();
          for (var i = 0; i < n; i++) {
            final m = r.name(), nm = r.name();
            final kind = r.byte();
            switch (kind) {
              case 0:
                final t = r.u32();
                imports.add(WasmImport(m, nm, 0, t));
                funcTypes.add(t);
                importedFuncs++;
              case 1:
                r.byte();
                final (mn, mx) = r.limits();
                tables.add((mn, mx));
                imports.add(WasmImport(m, nm, 1, 0));
              case 2:
                final (mn, mx) = r.limits();
                memMin = mn;
                memMax = mx;
                hasMemory = true;
                imports.add(WasmImport(m, nm, 2, 0));
              case 3:
                final t = r.byte();
                final mut = r.byte() == 1;
                globals.add(_Global(t, mut, const []));
                imports.add(WasmImport(m, nm, 3, t));
              default:
                throw WasmFormatError('未知的 import 類型 $kind');
            }
          }
        case 3:
          final n = r.u32();
          for (var i = 0; i < n; i++) {
            funcTypes.add(r.u32());
          }
        case 4:
          final n = r.u32();
          for (var i = 0; i < n; i++) {
            r.byte();
            tables.add(r.limits());
          }
        case 5:
          final n = r.u32();
          if (n > 0) {
            final (mn, mx) = r.limits();
            memMin = mn;
            memMax = mx;
            hasMemory = true;
          }
        case 6:
          final n = r.u32();
          for (var i = 0; i < n; i++) {
            final t = r.byte();
            final mut = r.byte() == 1;
            globals.add(_Global(t, mut, _constExpr(r)));
          }
        case 7:
          final n = r.u32();
          for (var i = 0; i < n; i++) {
            final nm = r.name();
            final kind = r.byte();
            exports[nm] = (kind, r.u32());
          }
        case 8:
          start = r.u32();
        case 9:
          final n = r.u32();
          for (var i = 0; i < n; i++) {
            elems.add(_elem(r));
          }
        case 10:
          final n = r.u32();
          for (var i = 0; i < n; i++) {
            final sz = r.u32();
            bodies.add((r.pos, r.pos + sz));
            r.pos += sz;
          }
        case 11:
          final n = r.u32();
          for (var i = 0; i < n; i++) {
            final flag = r.u32();
            List<int>? off;
            if (flag == 0) {
              off = _constExpr(r);
            } else if (flag == 2) {
              r.u32();
              off = _constExpr(r);
            }
            final len = r.u32();
            datas.add(_Data(flag != 1, off, Uint8List.sublistView(b, r.pos, r.pos + len)));
            r.pos += len;
          }
        case 12: // data count
          r.u32();
        default:
          break;
      }
      r.pos = end;
    }
    _compile(b, bodies);
  }

  _Elem _elem(_Reader r) {
    final flag = r.u32();
    List<int>? offset;
    var table = 0;
    var mode = 0;
    final items = <List<int>>[];
    switch (flag) {
      case 0:
        offset = _constExpr(r);
        final n = r.u32();
        for (var i = 0; i < n; i++) {
          items.add([0xd2, r.u32()]);
        }
      case 1 || 3:
        mode = flag == 1 ? 1 : 2;
        r.byte(); // elemkind
        final n = r.u32();
        for (var i = 0; i < n; i++) {
          items.add([0xd2, r.u32()]);
        }
      case 2:
        table = r.u32();
        offset = _constExpr(r);
        r.byte();
        final n = r.u32();
        for (var i = 0; i < n; i++) {
          items.add([0xd2, r.u32()]);
        }
      case 4:
        offset = _constExpr(r);
        final n = r.u32();
        for (var i = 0; i < n; i++) {
          items.add(_constExpr(r));
        }
      case 5 || 7:
        mode = flag == 5 ? 1 : 2;
        r.byte(); // reftype
        final n = r.u32();
        for (var i = 0; i < n; i++) {
          items.add(_constExpr(r));
        }
      case 6:
        table = r.u32();
        offset = _constExpr(r);
        r.byte();
        final n = r.u32();
        for (var i = 0; i < n; i++) {
          items.add(_constExpr(r));
        }
      default:
        throw WasmFormatError('未知的 element 格式 $flag');
    }
    return _Elem(mode, table, offset, items);
  }

  /// 常數運算式：只支援 *.const、global.get、ref.func、ref.null（以及 extended-const 的 i32/i64 add/sub/mul）
  List<int> _constExpr(_Reader r) {
    final out = <int>[];
    while (true) {
      final op = r.byte();
      switch (op) {
        case 0x0b:
          return out;
        case 0x41:
          out..add(0x41)..add(r.s32());
        case 0x42:
          out..add(0x42)..add(r.s64());
        case 0x43:
          out..add(0x43)..add(r.u32le());
        case 0x44:
          out..add(0x44)..add(r.u64le());
        case 0x23:
          out..add(0x23)..add(r.u32());
        case 0xd2:
          out..add(0xd2)..add(r.u32());
        case 0xd0:
          r.byte();
          out..add(0xd0)..add(0);
        case 0x6a || 0x6b || 0x6c || 0x7c || 0x7d || 0x7e:
          out..add(op)..add(0);
        default:
          throw WasmFormatError('常數運算式不支援 0x${op.toRadixString(16)}');
      }
    }
  }

  // ───────────────────────── 編譯 ─────────────────────────

  void _compile(Uint8List b, List<(int, int)> bodies) {
    final out = _CodeBuf();
    final entries = <int>[], locals = <int>[];
    for (var fi = 0; fi < bodies.length; fi++) {
      final (start, end) = bodies[fi];
      final r = _Reader(b, start);
      final type = types[funcTypes[importedFuncs + fi]];
      var nLocals = type.params.length;
      final nGroups = r.u32();
      for (var g = 0; g < nGroups; g++) {
        nLocals += r.u32();
        r.byte();
      }
      entries.add(out.length);
      locals.add(nLocals);
      _compileBody(r, end, out, nLocals, type);
    }
    code = out.toList();
    funcEntry = Int32List.fromList(entries);
    funcLocals = Int32List.fromList(locals);
    final sigIds = <String, int>{};
    sigOfType = Int32List.fromList([for (final t in types) sigIds.putIfAbsent(t.sig, () => sigIds.length)]);
    nParams = Int32List.fromList([for (final t in funcTypes) types[t].params.length]);
    nResults = Int32List.fromList([for (final t in funcTypes) types[t].results.length]);
    sigOfFunc = Int32List.fromList([for (final t in funcTypes) sigOfType[t]]);
  }

  (int, int) _blockType(_Reader r) {
    // 回傳 (參數數, 結果數)
    final t = r.s33();
    if (t == -64) return (0, 0); // 0x40 空
    if (t < 0) return (0, 1); // 單一值型別
    final ft = types[t];
    return (ft.params.length, ft.results.length);
  }

  void _compileBody(_Reader r, int end, _CodeBuf out, int nLocals, FuncType type) {
    // 堆疊高度以「frame 起點」計算（含 locals）
    var h = nLocals;
    var unreachable = false;
    final ctrl = <_Ctrl>[_Ctrl(0, nLocals, 0, type.results.length, -1)];

    void pop(int n) {
      h -= n;
      final floor = ctrl.last.height;
      if (h < floor) {
        if (!unreachable) throw WasmFormatError('堆疊不平衡');
        h = floor;
      }
    }

    void push(int n) => h += n;

    void emitBranch(int depth) {
      final c = ctrl[ctrl.length - 1 - depth];
      if (c.kind == 1) {
        // loop：跳回開頭，帶參數
        out..add(c.loopPc)..add(c.params)..add(c.height);
      } else {
        out.add(-1);
        c.patches.add(out.length - 1);
        out..add(c.results)..add(c.height);
      }
    }

    void setUnreachable() {
      unreachable = true;
      h = ctrl.last.height;
    }

    while (r.pos < end) {
      final op = r.byte();
      switch (op) {
        case 0x00: // unreachable
          out.add(0x00);
          setUnreachable();
        case 0x01:
          break;
        case 0x02 || 0x03: // block / loop
          final (p, res) = _blockType(r);
          final c = _Ctrl(op == 0x03 ? 1 : 0, h - p, p, res, out.length);
          c.wasUnreachable = unreachable;
          ctrl.add(c);
        case 0x04: // if
          final (p, res) = _blockType(r);
          pop(1);
          final c = _Ctrl(2, h - p, p, res, -1);
          c.wasUnreachable = unreachable;
          out..add(_opBrUnless)..add(-1);
          c.elsePatch = out.length - 1;
          ctrl.add(c);
        case 0x05: // else
          final c = ctrl.last;
          out..add(_opJmp)..add(-1);
          c.patches.add(out.length - 1);
          out.patch(c.elsePatch!, out.length);
          c.elsePatch = null;
          h = c.height + c.params;
          unreachable = c.wasUnreachable;
        case 0x0b: // end
          final c = ctrl.removeLast();
          if (c.elsePatch != null) out.patch(c.elsePatch!, out.length);
          for (final p in c.patches) {
            out.patch(p, out.length);
          }
          if (ctrl.isEmpty) {
            out.add(0x0f);
            return;
          }
          h = c.height + c.results;
          unreachable = c.wasUnreachable;
        case 0x0c: // br
          out.add(0x0c);
          emitBranch(r.u32());
          setUnreachable();
        case 0x0d: // br_if
          pop(1);
          out.add(0x0d);
          emitBranch(r.u32());
        case 0x0e: // br_table
          pop(1);
          final n = r.u32();
          out..add(0x0e)..add(n);
          for (var i = 0; i <= n; i++) {
            emitBranch(r.u32());
          }
          setUnreachable();
        case 0x0f:
          out.add(0x0f);
          setUnreachable();
        case 0x10: // call
          final f = r.u32();
          final ft = typeOfFunc(f);
          pop(ft.params.length);
          push(ft.results.length);
          out..add(0x10)..add(f);
        case 0x11: // call_indirect
          final ti = r.u32();
          final table = r.u32();
          final ft = types[ti];
          pop(1 + ft.params.length);
          push(ft.results.length);
          out..add(0x11)..add(ti)..add(table);
        case 0x1a:
          pop(1);
          out.add(0x1a);
        case 0x1b:
          pop(2);
          out.add(0x1b);
        case 0x1c:
          final n = r.u32();
          for (var i = 0; i < n; i++) {
            r.byte();
          }
          pop(2);
          out.add(0x1b);
        case 0x20:
          push(1);
          out..add(op)..add(r.u32());
        case 0x21:
          pop(1);
          out..add(op)..add(r.u32());
        case 0x22:
          out..add(op)..add(r.u32());
        case 0x23:
          push(1);
          out..add(op)..add(r.u32());
        case 0x24:
          pop(1);
          out..add(op)..add(r.u32());
        case 0x25: // table.get
          out..add(op)..add(r.u32());
        case 0x26: // table.set
          pop(2);
          out..add(op)..add(r.u32());
        case >= 0x28 && <= 0x35: // loads
          r.u32();
          out..add(op)..add(r.u32());
        case >= 0x36 && <= 0x3e: // stores
          r.u32();
          pop(2);
          out..add(op)..add(r.u32());
        case 0x3f:
          r.byte();
          push(1);
          out.add(op);
        case 0x40:
          r.byte();
          out.add(op);
        case 0x41:
          push(1);
          out..add(op)..add(r.s32());
        case 0x42:
          push(1);
          final v = r.s64();
          out..add(op)..add(v.toSigned(32))..add((v >> 32).toSigned(32));
        case 0x43:
          push(1);
          out..add(op)..add(r.u32le().toSigned(32));
        case 0x44:
          push(1);
          final v = r.u64le();
          out..add(op)..add(v.toSigned(32))..add((v >> 32).toSigned(32));
        case 0x45 || 0x50: // eqz
          out.add(op);
        case (>= 0x46 && <= 0x4f) || (>= 0x51 && <= 0x66): // 比較
          pop(1);
          out.add(op);
        case (>= 0x67 && <= 0x69) || (>= 0x79 && <= 0x7b) || (>= 0x8b && <= 0x91) || (>= 0x99 && <= 0x9f) || (>= 0xa7 && <= 0xc4):
          out.add(op); // 一元運算與型別轉換
        case (>= 0x6a && <= 0x78) || (>= 0x7c && <= 0x8a) || (>= 0x92 && <= 0x98) || (>= 0xa0 && <= 0xa6):
          pop(1);
          out.add(op); // 二元運算
        case 0xd0:
          r.byte();
          push(1);
          out.add(0xd0);
        case 0xd1:
          out.add(0xd1);
        case 0xd2:
          push(1);
          out..add(0xd2)..add(r.u32());
        case 0xfc:
          final sub = r.u32();
          switch (sub) {
            case >= 0 && <= 7:
              out.add(_opFc + sub);
            case 8: // memory.init
              final d = r.u32();
              r.byte();
              pop(3);
              out..add(_opFc + 8)..add(d);
            case 9:
              out..add(_opFc + 9)..add(r.u32());
            case 10:
              r.byte();
              r.byte();
              pop(3);
              out.add(_opFc + 10);
            case 11:
              r.byte();
              pop(3);
              out.add(_opFc + 11);
            case 12: // table.init
              final e = r.u32(), t = r.u32();
              pop(3);
              out..add(_opFc + 12)..add(e)..add(t);
            case 13:
              out..add(_opFc + 13)..add(r.u32());
            case 14:
              final d = r.u32(), s = r.u32();
              pop(3);
              out..add(_opFc + 14)..add(d)..add(s);
            case 15: // table.grow
              pop(1);
              out..add(_opFc + 15)..add(r.u32());
            case 16:
              push(1);
              out..add(_opFc + 16)..add(r.u32());
            case 17:
              pop(3);
              out..add(_opFc + 17)..add(r.u32());
            default:
              throw WasmFormatError('不支援 0xFC $sub');
          }
        default:
          throw WasmFormatError('不支援的指令 0x${op.toRadixString(16)}');
      }
    }
    throw WasmFormatError('函式沒有正確結束');
  }
}

class _Ctrl {
  final int kind; // 0 block, 1 loop, 2 if
  final int height;
  final int params;
  final int results;
  final int loopPc;
  final patches = <int>[];
  int? elsePatch;
  bool wasUnreachable = false;
  _Ctrl(this.kind, this.height, this.params, this.results, this.loopPc);
}

class _CodeBuf {
  var _data = Int32List(1 << 16);
  int length = 0;
  void add(int v) {
    if (length == _data.length) {
      final n = Int32List(_data.length * 2)..setRange(0, length, _data);
      _data = n;
    }
    _data[length++] = v;
  }

  void patch(int at, int v) => _data[at] = v;
  Int32List toList() => Int32List.fromList(Int32List.sublistView(_data, 0, length));
}

class _Reader {
  final Uint8List b;
  int pos;
  _Reader(this.b, this.pos);
  bool get done => pos >= b.length;
  int byte() => b[pos++];
  int u32() {
    var result = 0, shift = 0;
    while (true) {
      final x = b[pos++];
      result |= (x & 0x7f) << shift;
      if (x < 0x80) return result;
      shift += 7;
    }
  }

  int s32() => _sleb(32);
  int s64() => _sleb(64);
  int s33() => _sleb(33);

  int _sleb(int bits) {
    var result = 0, shift = 0, x = 0;
    do {
      x = b[pos++];
      if (shift < 64) result |= (x & 0x7f) << shift;
      shift += 7;
    } while (x >= 0x80);
    if (shift < 64 && (x & 0x40) != 0) result |= -1 << shift;
    return bits == 32 ? result.toSigned(32) : result;
  }

  int u32le() {
    final v = b[pos] | (b[pos + 1] << 8) | (b[pos + 2] << 16) | (b[pos + 3] << 24);
    pos += 4;
    return v;
  }

  int u64le() {
    final lo = u32le();
    final hi = u32le();
    return (hi << 32) | lo;
  }

  String name() {
    final n = u32();
    final s = utf8.decode(Uint8List.sublistView(b, pos, pos + n), allowMalformed: true);
    pos += n;
    return s;
  }

  (int, int?) limits() {
    final flag = byte();
    final mn = u32();
    final mx = (flag & 1) != 0 ? u32() : null;
    return (mn, mx);
  }
}

// ───────────────────────── 執行 ─────────────────────────

const _mask32 = 0xFFFFFFFF;
const _minI64 = -9223372036854775807 - 1;
const _two64 = 18446744073709551616.0;
const _maxStack = 1 << 18; // 值堆疊格數（256K × 8 bytes）
const _maxDepth = 20000;

class WasmInstance {
  final WasmModule module;
  final Map<String, Map<String, HostFunction>> _importMap;
  late final List<HostFunction?> _hostFuncs;
  late Uint8List mem;
  late ByteData memView;
  late int memPages;
  final globals = <int>[];
  final tables = <List<int>>[]; // funcref：函式索引，-1 = null
  final _droppedData = <int>{};
  final _droppedElem = <int>{};

  final _st = Int64List(_maxStack);
  final _frames = <int>[]; // 每個呼叫框 3 格：回傳 pc、fp、函式
  int _pc = 0, _sp = 0, _fp = 0, _cur = 0;
  bool _busy = false;

  final _scratch = ByteData(8);

  WasmInstance(this.module, this._importMap) {
    _hostFuncs = [
      for (final imp in module.imports.where((i) => i.kind == 0))
        _importMap[imp.module]?[imp.name] ?? ((_, __) => throw WasmTrap('缺少 import ${imp.module}.${imp.name}')),
    ];
    memPages = module.memMin;
    mem = Uint8List(memPages * 65536);
    memView = ByteData.sublistView(mem);
    for (final g in module.globals) {
      globals.add(g.init.isEmpty ? 0 : _evalConst(g.init));
    }
    for (final (mn, _) in module.tables) {
      tables.add(List<int>.filled(mn, -1, growable: true));
    }
    for (var i = 0; i < module.elems.length; i++) {
      final e = module.elems[i];
      if (e.mode == 0) {
        final off = _evalConst(e.offset!) & _mask32;
        final t = tables[e.table];
        for (var j = 0; j < e.items.length; j++) {
          if (off + j >= t.length) throw WasmTrap('element 超出表格');
          t[off + j] = _evalConst(e.items[j]);
        }
        _droppedElem.add(i);
      } else if (e.mode == 2) {
        _droppedElem.add(i);
      }
    }
    for (var i = 0; i < module.datas.length; i++) {
      final d = module.datas[i];
      if (d.active) {
        final off = _evalConst(d.offset!) & _mask32;
        if (off + d.bytes.length > mem.length) throw WasmTrap('data 超出記憶體');
        mem.setRange(off, off + d.bytes.length, d.bytes);
        _droppedData.add(i);
      }
    }
  }

  int _evalConst(List<int> e) {
    final s = <int>[];
    for (var i = 0; i < e.length; i += 2) {
      final op = e[i], v = e[i + 1];
      switch (op) {
        case 0x41 || 0x42 || 0x43 || 0x44:
          s.add(v);
        case 0x23:
          s.add(globals[v]);
        case 0xd2:
          s.add(v);
        case 0xd0:
          s.add(-1);
        case 0x6a || 0x6b || 0x6c:
          final b = s.removeLast(), a = s.removeLast();
          s.add((op == 0x6a ? a + b : (op == 0x6b ? a - b : a * b)).toSigned(32));
        case 0x7c || 0x7d || 0x7e:
          final b = s.removeLast(), a = s.removeLast();
          s.add(op == 0x7c ? a + b : (op == 0x7d ? a - b : a * b));
      }
    }
    return s.last;
  }

  /// 匯出的函式是否存在
  bool hasExport(String name) => module.exports[name]?.$1 == 0;

  // 記憶體工具（給 host 函式用）
  Uint8List readBytes(int ptr, int len) => Uint8List.fromList(Uint8List.sublistView(mem, ptr & _mask32, (ptr & _mask32) + len));
  String readString(int ptr, int len) => utf8.decode(Uint8List.sublistView(mem, ptr & _mask32, (ptr & _mask32) + len), allowMalformed: true);
  void writeBytes(int ptr, List<int> data) => mem.setRange(ptr & _mask32, (ptr & _mask32) + data.length, data);
  int readU32(int ptr) => memView.getUint32(ptr & _mask32, Endian.little);
  void writeI32(int ptr, int v) => memView.setInt32(ptr & _mask32, v, Endian.little);

  static int f64Bits(double v) {
    final b = ByteData(8)..setFloat64(0, v, Endian.little);
    return b.getInt64(0, Endian.little);
  }

  static double bitsF64(int v) {
    final b = ByteData(8)..setInt64(0, v, Endian.little);
    return b.getFloat64(0, Endian.little);
  }

  static int f32Bits(double v) {
    final b = ByteData(4)..setFloat32(0, v, Endian.little);
    return b.getUint32(0, Endian.little);
  }

  static double bitsF32(int v) {
    final b = ByteData(4)..setUint32(0, v & _mask32, Endian.little);
    return b.getFloat32(0, Endian.little);
  }

  /// 呼叫匯出函式。參數與回傳值都是 wasm 值（見檔案開頭說明）。
  Future<List<int>> call(String name, [List<int> args = const []]) async {
    final ex = module.exports[name];
    if (ex == null || ex.$1 != 0) throw WasmTrap('找不到匯出函式 $name');
    return invoke(ex.$2, args);
  }

  Future<List<int>> invoke(int func, List<int> args) async {
    if (_busy) throw WasmTrap('書源正在執行中');
    _busy = true;
    try {
      final ft = module.typeOfFunc(func);
      if (func < module.importedFuncs) {
        var r = _hostFuncs[func]!(this, args);
        if (r is Future) r = await r;
        return r == null ? const [] : [r as int];
      }
      _sp = 0;
      for (final a in args) {
        _st[_sp++] = a;
      }
      _frames.clear();
      _frames..add(-1)..add(0)..add(-1); // 哨兵框
      _enter(func);
      while (true) {
        final pending = _run();
        if (pending == null) break;
        final (res, nResults) = pending;
        final v = await res;
        if (nResults > 0) _st[_sp++] = v is int ? v : 0;
      }
      final n = ft.results.length;
      return List<int>.generate(n, (i) => _st[_sp - n + i]);
    } finally {
      _busy = false;
    }
  }

  void _enter(int f) {
    final m = module;
    final li = f - m.importedFuncs;
    final ft = m.typeOfFunc(f);
    final fp = _sp - ft.params.length;
    final nLocals = m.funcLocals[li];
    if (fp + nLocals + 1024 >= _maxStack) throw WasmTrap('堆疊溢位');
    for (var i = fp + ft.params.length; i < fp + nLocals; i++) {
      _st[i] = 0;
    }
    _fp = fp;
    _sp = fp + nLocals;
    _cur = f;
    _pc = m.funcEntry[li];
  }

  double _f32(int bits) {
    _scratch.setUint32(0, bits & _mask32);
    return _scratch.getFloat32(0);
  }

  int _fromF32(double v) {
    _scratch.setFloat32(0, v);
    return _scratch.getUint32(0);
  }

  double _f64(int bits) {
    _scratch.setInt64(0, bits);
    return _scratch.getFloat64(0);
  }

  int _fromF64(double v) {
    _scratch.setFloat64(0, v);
    return _scratch.getInt64(0);
  }

  /// 執行到結束（回傳 null）或遇到要等待的 host 函式（回傳 (Future, 回傳值個數)）
  (Future<Object?>, int)? _run() {
    final m = module;
    final code = m.code;
    final st = _st;
    final frames = _frames;
    var pc = _pc, sp = _sp, fp = _fp, cur = _cur;
    var mv = memView;
    var mb = mem;
    final nParams = m.nParams, nResults = m.nResults, funcLocals = m.funcLocals, funcEntry = m.funcEntry;
    final sigOfFunc = m.sigOfFunc, sigOfType = m.sigOfType;

    void save() {
      _pc = pc;
      _sp = sp;
      _fp = fp;
      _cur = cur;
    }

    while (true) {
      final op = code[pc++];
      switch (op) {
        case 0x00:
          throw WasmTrap('unreachable');
        case 0x0c: // br
          final target = code[pc], keep = code[pc + 1], dest = fp + code[pc + 2];
          if (keep > 0 && dest != sp - keep) {
            st.setRange(dest, dest + keep, st, sp - keep);
          }
          sp = dest + keep;
          pc = target;
        case 0x0d: // br_if
          if (st[--sp] != 0) {
            final target = code[pc], keep = code[pc + 1], dest = fp + code[pc + 2];
            if (keep > 0 && dest != sp - keep) {
              st.setRange(dest, dest + keep, st, sp - keep);
            }
            sp = dest + keep;
            pc = target;
          } else {
            pc += 3;
          }
        case _opBrUnless:
          if (st[--sp] == 0) {
            pc = code[pc];
          } else {
            pc++;
          }
        case _opJmp:
          pc = code[pc];
        case 0x0e: // br_table
          final n = code[pc];
          var i = st[--sp] & _mask32;
          if (i > n) i = n;
          final at = pc + 1 + i * 3;
          final target = code[at], keep = code[at + 1], dest = fp + code[at + 2];
          if (keep > 0 && dest != sp - keep) {
            st.setRange(dest, dest + keep, st, sp - keep);
          }
          sp = dest + keep;
          pc = target;
        case 0x0f: // return
          final nr = nResults[cur];
          if (nr > 0 && fp != sp - nr) st.setRange(fp, fp + nr, st, sp - nr);
          sp = fp + nr;
          final fl = frames.length;
          final rcur = frames[fl - 1], rfp = frames[fl - 2], rpc = frames[fl - 3];
          frames.length = fl - 3;
          if (rpc < 0) {
            save();
            _sp = sp;
            return null;
          }
          pc = rpc;
          fp = rfp;
          cur = rcur;
        case 0x10: // call
          final f = code[pc++];
          if (f < m.importedFuncs) {
            final np = nParams[f];
            final args = List<int>.generate(np, (i) => st[sp - np + i]);
            sp -= np;
            final r = _hostFuncs[f]!(this, args);
            mv = memView;
            mb = mem;
            if (r is Future) {
              save();
              return (r, nResults[f]);
            }
            if (nResults[f] > 0) st[sp++] = r is int ? r : 0;
          } else {
            if (frames.length > _maxDepth * 3) throw WasmTrap('呼叫層數太深');
            frames..add(pc)..add(fp)..add(cur);
            final li = f - m.importedFuncs;
            final nfp = sp - nParams[f];
            final nl = funcLocals[li];
            if (nfp + nl + 1024 >= _maxStack) throw WasmTrap('堆疊溢位');
            for (var i = sp; i < nfp + nl; i++) {
              st[i] = 0;
            }
            fp = nfp;
            sp = nfp + nl;
            cur = f;
            pc = funcEntry[li];
          }
        case 0x11: // call_indirect
          final ti = code[pc], tbl = code[pc + 1];
          pc += 2;
          final idx = st[--sp] & _mask32;
          final t = tables[tbl];
          if (idx >= t.length) throw WasmTrap('call_indirect 索引超出範圍');
          final f = t[idx];
          if (f < 0) throw WasmTrap('call_indirect 呼叫空項目');
          if (sigOfFunc[f] != sigOfType[ti]) throw WasmTrap('call_indirect 型別不符');
          if (f < m.importedFuncs) {
            final np = nParams[f];
            final args = List<int>.generate(np, (i) => st[sp - np + i]);
            sp -= np;
            final r = _hostFuncs[f]!(this, args);
            mv = memView;
            mb = mem;
            if (r is Future) {
              save();
              return (r, nResults[f]);
            }
            if (nResults[f] > 0) st[sp++] = r is int ? r : 0;
          } else {
            if (frames.length > _maxDepth * 3) throw WasmTrap('呼叫層數太深');
            frames..add(pc)..add(fp)..add(cur);
            final li = f - m.importedFuncs;
            final nfp = sp - nParams[f];
            final nl = funcLocals[li];
            if (nfp + nl + 1024 >= _maxStack) throw WasmTrap('堆疊溢位');
            for (var i = sp; i < nfp + nl; i++) {
              st[i] = 0;
            }
            fp = nfp;
            sp = nfp + nl;
            cur = f;
            pc = funcEntry[li];
          }
        case 0x1a:
          sp--;
        case 0x1b: // select
          final c = st[--sp];
          sp--;
          if (c == 0) st[sp - 1] = st[sp];
        case 0x20:
          st[sp++] = st[fp + code[pc++]];
        case 0x21:
          st[fp + code[pc++]] = st[--sp];
        case 0x22:
          st[fp + code[pc++]] = st[sp - 1];
        case 0x23:
          st[sp++] = globals[code[pc++]];
        case 0x24:
          globals[code[pc++]] = st[--sp];
        case 0x25: // table.get
          final t = tables[code[pc++]];
          final i = st[sp - 1] & _mask32;
          if (i >= t.length) throw WasmTrap('table.get 超出範圍');
          st[sp - 1] = t[i];
        case 0x26:
          final t = tables[code[pc++]];
          final v = st[--sp];
          final i = st[--sp] & _mask32;
          if (i >= t.length) throw WasmTrap('table.set 超出範圍');
          t[i] = v;
        // ── loads ──
        case 0x28:
          st[sp - 1] = mv.getInt32((st[sp - 1] & _mask32) + code[pc++], Endian.little);
        case 0x29:
          st[sp - 1] = mv.getInt64((st[sp - 1] & _mask32) + code[pc++], Endian.little);
        case 0x2a:
          st[sp - 1] = mv.getUint32((st[sp - 1] & _mask32) + code[pc++], Endian.little);
        case 0x2b:
          st[sp - 1] = mv.getInt64((st[sp - 1] & _mask32) + code[pc++], Endian.little);
        case 0x2c:
          st[sp - 1] = mv.getInt8((st[sp - 1] & _mask32) + code[pc++]);
        case 0x2d:
          st[sp - 1] = mb[(st[sp - 1] & _mask32) + code[pc++]];
        case 0x2e:
          st[sp - 1] = mv.getInt16((st[sp - 1] & _mask32) + code[pc++], Endian.little);
        case 0x2f:
          st[sp - 1] = mv.getUint16((st[sp - 1] & _mask32) + code[pc++], Endian.little);
        case 0x30:
          st[sp - 1] = mv.getInt8((st[sp - 1] & _mask32) + code[pc++]);
        case 0x31:
          st[sp - 1] = mb[(st[sp - 1] & _mask32) + code[pc++]];
        case 0x32:
          st[sp - 1] = mv.getInt16((st[sp - 1] & _mask32) + code[pc++], Endian.little);
        case 0x33:
          st[sp - 1] = mv.getUint16((st[sp - 1] & _mask32) + code[pc++], Endian.little);
        case 0x34:
          st[sp - 1] = mv.getInt32((st[sp - 1] & _mask32) + code[pc++], Endian.little);
        case 0x35:
          st[sp - 1] = mv.getUint32((st[sp - 1] & _mask32) + code[pc++], Endian.little);
        // ── stores ──
        case 0x36:
          final v = st[--sp];
          mv.setInt32((st[--sp] & _mask32) + code[pc++], v, Endian.little);
        case 0x37:
          final v = st[--sp];
          mv.setInt64((st[--sp] & _mask32) + code[pc++], v, Endian.little);
        case 0x38:
          final v = st[--sp];
          mv.setUint32((st[--sp] & _mask32) + code[pc++], v & _mask32, Endian.little);
        case 0x39:
          final v = st[--sp];
          mv.setInt64((st[--sp] & _mask32) + code[pc++], v, Endian.little);
        case 0x3a:
          final v = st[--sp];
          final a = (st[--sp] & _mask32) + code[pc++];
          if (a >= mb.length) throw WasmTrap('記憶體存取超出範圍');
          mb[a] = v & 0xff;
        case 0x3c:
          final v = st[--sp];
          final a = (st[--sp] & _mask32) + code[pc++];
          if (a >= mb.length) throw WasmTrap('記憶體存取超出範圍');
          mb[a] = v & 0xff;
        case 0x3b:
          final v = st[--sp];
          mv.setUint16((st[--sp] & _mask32) + code[pc++], v & 0xffff, Endian.little);
        case 0x3d:
          final v = st[--sp];
          mv.setUint16((st[--sp] & _mask32) + code[pc++], v & 0xffff, Endian.little);
        case 0x3e:
          final v = st[--sp];
          mv.setUint32((st[--sp] & _mask32) + code[pc++], v & _mask32, Endian.little);
        case 0x3f:
          st[sp++] = memPages;
        case 0x40: // memory.grow
          final delta = st[sp - 1] & _mask32;
          final old = memPages;
          final max = m.memMax ?? 65536;
          if (old + delta > max || old + delta > 32768) {
            st[sp - 1] = -1;
          } else {
            if (delta > 0) {
              final n = Uint8List((old + delta) * 65536)..setRange(0, mem.length, mem);
              mem = n;
              memView = ByteData.sublistView(n);
              memPages = old + delta;
              mv = memView;
              mb = mem;
            }
            st[sp - 1] = old;
          }
        case 0x41:
          st[sp++] = code[pc++];
        case 0x42:
          st[sp++] = (code[pc + 1] << 32) | (code[pc] & _mask32);
          pc += 2;
        case 0x43:
          st[sp++] = code[pc++] & _mask32;
        case 0x44:
          st[sp++] = (code[pc + 1] << 32) | (code[pc] & _mask32);
          pc += 2;
        // ── i32 ──
        case 0x45:
          st[sp - 1] = st[sp - 1] == 0 ? 1 : 0;
        case 0x46:
          sp--;
          st[sp - 1] = st[sp - 1] == st[sp] ? 1 : 0;
        case 0x47:
          sp--;
          st[sp - 1] = st[sp - 1] != st[sp] ? 1 : 0;
        case 0x48:
          sp--;
          st[sp - 1] = st[sp - 1] < st[sp] ? 1 : 0;
        case 0x49:
          sp--;
          st[sp - 1] = (st[sp - 1] & _mask32) < (st[sp] & _mask32) ? 1 : 0;
        case 0x4a:
          sp--;
          st[sp - 1] = st[sp - 1] > st[sp] ? 1 : 0;
        case 0x4b:
          sp--;
          st[sp - 1] = (st[sp - 1] & _mask32) > (st[sp] & _mask32) ? 1 : 0;
        case 0x4c:
          sp--;
          st[sp - 1] = st[sp - 1] <= st[sp] ? 1 : 0;
        case 0x4d:
          sp--;
          st[sp - 1] = (st[sp - 1] & _mask32) <= (st[sp] & _mask32) ? 1 : 0;
        case 0x4e:
          sp--;
          st[sp - 1] = st[sp - 1] >= st[sp] ? 1 : 0;
        case 0x4f:
          sp--;
          st[sp - 1] = (st[sp - 1] & _mask32) >= (st[sp] & _mask32) ? 1 : 0;
        // ── i64 比較 ──
        case 0x50:
          st[sp - 1] = st[sp - 1] == 0 ? 1 : 0;
        case 0x51:
          sp--;
          st[sp - 1] = st[sp - 1] == st[sp] ? 1 : 0;
        case 0x52:
          sp--;
          st[sp - 1] = st[sp - 1] != st[sp] ? 1 : 0;
        case 0x53:
          sp--;
          st[sp - 1] = st[sp - 1] < st[sp] ? 1 : 0;
        case 0x54:
          sp--;
          st[sp - 1] = (st[sp - 1] ^ _minI64) < (st[sp] ^ _minI64) ? 1 : 0;
        case 0x55:
          sp--;
          st[sp - 1] = st[sp - 1] > st[sp] ? 1 : 0;
        case 0x56:
          sp--;
          st[sp - 1] = (st[sp - 1] ^ _minI64) > (st[sp] ^ _minI64) ? 1 : 0;
        case 0x57:
          sp--;
          st[sp - 1] = st[sp - 1] <= st[sp] ? 1 : 0;
        case 0x58:
          sp--;
          st[sp - 1] = (st[sp - 1] ^ _minI64) <= (st[sp] ^ _minI64) ? 1 : 0;
        case 0x59:
          sp--;
          st[sp - 1] = st[sp - 1] >= st[sp] ? 1 : 0;
        case 0x5a:
          sp--;
          st[sp - 1] = (st[sp - 1] ^ _minI64) >= (st[sp] ^ _minI64) ? 1 : 0;
        // ── 浮點比較 ──
        case 0x5b:
          sp--;
          final a = _f32(st[sp - 1]), b = _f32(st[sp]);
          st[sp - 1] = _fcmp(op - 0x5b, a, b);
        case 0x5c:
          sp--;
          final a = _f32(st[sp - 1]), b = _f32(st[sp]);
          st[sp - 1] = _fcmp(op - 0x5b, a, b);
        case 0x5d:
          sp--;
          final a = _f32(st[sp - 1]), b = _f32(st[sp]);
          st[sp - 1] = _fcmp(op - 0x5b, a, b);
        case 0x5e:
          sp--;
          final a = _f32(st[sp - 1]), b = _f32(st[sp]);
          st[sp - 1] = _fcmp(op - 0x5b, a, b);
        case 0x5f:
          sp--;
          final a = _f32(st[sp - 1]), b = _f32(st[sp]);
          st[sp - 1] = _fcmp(op - 0x5b, a, b);
        case 0x60:
          sp--;
          final a = _f32(st[sp - 1]), b = _f32(st[sp]);
          st[sp - 1] = _fcmp(op - 0x5b, a, b);
        case 0x61:
          sp--;
          final a = _f64(st[sp - 1]), b = _f64(st[sp]);
          st[sp - 1] = _fcmp(op - 0x61, a, b);
        // ── i32 運算 ──
        case 0x62:
          sp--;
          final a = _f64(st[sp - 1]), b = _f64(st[sp]);
          st[sp - 1] = _fcmp(op - 0x61, a, b);
        // ── i32 運算 ──
        case 0x63:
          sp--;
          final a = _f64(st[sp - 1]), b = _f64(st[sp]);
          st[sp - 1] = _fcmp(op - 0x61, a, b);
        // ── i32 運算 ──
        case 0x64:
          sp--;
          final a = _f64(st[sp - 1]), b = _f64(st[sp]);
          st[sp - 1] = _fcmp(op - 0x61, a, b);
        // ── i32 運算 ──
        case 0x65:
          sp--;
          final a = _f64(st[sp - 1]), b = _f64(st[sp]);
          st[sp - 1] = _fcmp(op - 0x61, a, b);
        // ── i32 運算 ──
        case 0x66:
          sp--;
          final a = _f64(st[sp - 1]), b = _f64(st[sp]);
          st[sp - 1] = _fcmp(op - 0x61, a, b);
        // ── i32 運算 ──
        case 0x67:
          st[sp - 1] = _clz32(st[sp - 1] & _mask32);
        case 0x68:
          st[sp - 1] = _ctz32(st[sp - 1] & _mask32);
        case 0x69:
          st[sp - 1] = _popcnt(st[sp - 1] & _mask32);
        case 0x6a:
          sp--;
          st[sp - 1] = (st[sp - 1] + st[sp]).toSigned(32);
        case 0x6b:
          sp--;
          st[sp - 1] = (st[sp - 1] - st[sp]).toSigned(32);
        case 0x6c:
          sp--;
          st[sp - 1] = (st[sp - 1] * st[sp]).toSigned(32);
        case 0x6d:
          sp--;
          final b = st[sp], a = st[sp - 1];
          if (b == 0) throw WasmTrap('整數除以零');
          if (a == -2147483648 && b == -1) throw WasmTrap('整數溢位');
          st[sp - 1] = (a ~/ b).toSigned(32);
        case 0x6e:
          sp--;
          final b = st[sp] & _mask32;
          if (b == 0) throw WasmTrap('整數除以零');
          st[sp - 1] = ((st[sp - 1] & _mask32) ~/ b).toSigned(32);
        case 0x6f:
          sp--;
          final b = st[sp];
          if (b == 0) throw WasmTrap('整數除以零');
          st[sp - 1] = st[sp - 1].remainder(b).toSigned(32);
        case 0x70:
          sp--;
          final b = st[sp] & _mask32;
          if (b == 0) throw WasmTrap('整數除以零');
          st[sp - 1] = ((st[sp - 1] & _mask32) % b).toSigned(32);
        case 0x71:
          sp--;
          st[sp - 1] = st[sp - 1] & st[sp];
        case 0x72:
          sp--;
          st[sp - 1] = st[sp - 1] | st[sp];
        case 0x73:
          sp--;
          st[sp - 1] = st[sp - 1] ^ st[sp];
        case 0x74:
          sp--;
          st[sp - 1] = (st[sp - 1] << (st[sp] & 31)).toSigned(32);
        case 0x75:
          sp--;
          st[sp - 1] = st[sp - 1] >> (st[sp] & 31);
        case 0x76:
          sp--;
          st[sp - 1] = ((st[sp - 1] & _mask32) >> (st[sp] & 31)).toSigned(32);
        case 0x77:
          sp--;
          final k = st[sp] & 31, x = st[sp - 1] & _mask32;
          st[sp - 1] = ((x << k) | (x >> ((32 - k) & 31))).toSigned(32);
          if (k == 0) st[sp - 1] = x.toSigned(32);
        case 0x78:
          sp--;
          final k = st[sp] & 31, x = st[sp - 1] & _mask32;
          st[sp - 1] = k == 0 ? x.toSigned(32) : ((x >> k) | (x << (32 - k))).toSigned(32);
        // ── i64 運算 ──
        case 0x79:
          st[sp - 1] = _clz64(st[sp - 1]);
        case 0x7a:
          st[sp - 1] = _ctz64(st[sp - 1]);
        case 0x7b:
          st[sp - 1] = _popcnt(st[sp - 1] & _mask32) + _popcnt((st[sp - 1] >>> 32) & _mask32);
        case 0x7c:
          sp--;
          st[sp - 1] = st[sp - 1] + st[sp];
        case 0x7d:
          sp--;
          st[sp - 1] = st[sp - 1] - st[sp];
        case 0x7e:
          sp--;
          st[sp - 1] = st[sp - 1] * st[sp];
        case 0x7f:
          sp--;
          final b = st[sp], a = st[sp - 1];
          if (b == 0) throw WasmTrap('整數除以零');
          if (a == _minI64 && b == -1) throw WasmTrap('整數溢位');
          st[sp - 1] = a ~/ b;
        case 0x80:
          sp--;
          if (st[sp] == 0) throw WasmTrap('整數除以零');
          st[sp - 1] = _divU64(st[sp - 1], st[sp]);
        case 0x81:
          sp--;
          final b = st[sp], a = st[sp - 1];
          if (b == 0) throw WasmTrap('整數除以零');
          st[sp - 1] = (b == -1) ? 0 : a.remainder(b);
        case 0x82:
          sp--;
          if (st[sp] == 0) throw WasmTrap('整數除以零');
          st[sp - 1] = _remU64(st[sp - 1], st[sp]);
        case 0x83:
          sp--;
          st[sp - 1] = st[sp - 1] & st[sp];
        case 0x84:
          sp--;
          st[sp - 1] = st[sp - 1] | st[sp];
        case 0x85:
          sp--;
          st[sp - 1] = st[sp - 1] ^ st[sp];
        case 0x86:
          sp--;
          st[sp - 1] = st[sp - 1] << (st[sp] & 63);
        case 0x87:
          sp--;
          st[sp - 1] = st[sp - 1] >> (st[sp] & 63);
        case 0x88:
          sp--;
          st[sp - 1] = st[sp - 1] >>> (st[sp] & 63);
        case 0x89:
          sp--;
          final k = st[sp] & 63, x = st[sp - 1];
          st[sp - 1] = k == 0 ? x : (x << k) | (x >>> (64 - k));
        case 0x8a:
          sp--;
          final k = st[sp] & 63, x = st[sp - 1];
          st[sp - 1] = k == 0 ? x : (x >>> k) | (x << (64 - k));
        // ── f32 ──
        case 0x8b:
          st[sp - 1] = _fromF32(_funary(op - 0x8b, _f32(st[sp - 1]), true));
        case 0x8c:
          st[sp - 1] = _fromF32(_funary(op - 0x8b, _f32(st[sp - 1]), true));
        case 0x8d:
          st[sp - 1] = _fromF32(_funary(op - 0x8b, _f32(st[sp - 1]), true));
        case 0x8e:
          st[sp - 1] = _fromF32(_funary(op - 0x8b, _f32(st[sp - 1]), true));
        case 0x8f:
          st[sp - 1] = _fromF32(_funary(op - 0x8b, _f32(st[sp - 1]), true));
        case 0x90:
          st[sp - 1] = _fromF32(_funary(op - 0x8b, _f32(st[sp - 1]), true));
        case 0x91:
          st[sp - 1] = _fromF32(_funary(op - 0x8b, _f32(st[sp - 1]), true));
        case 0x92:
          sp--;
          if (op == 0x98) {
            st[sp - 1] = (st[sp - 1] & 0x7fffffff) | (st[sp] & 0x80000000);
          } else {
            st[sp - 1] = _fromF32(_fbinary(op - 0x92, _f32(st[sp - 1]), _f32(st[sp])));
          }
        // ── f64 ──
        case 0x93:
          sp--;
          if (op == 0x98) {
            st[sp - 1] = (st[sp - 1] & 0x7fffffff) | (st[sp] & 0x80000000);
          } else {
            st[sp - 1] = _fromF32(_fbinary(op - 0x92, _f32(st[sp - 1]), _f32(st[sp])));
          }
        // ── f64 ──
        case 0x94:
          sp--;
          if (op == 0x98) {
            st[sp - 1] = (st[sp - 1] & 0x7fffffff) | (st[sp] & 0x80000000);
          } else {
            st[sp - 1] = _fromF32(_fbinary(op - 0x92, _f32(st[sp - 1]), _f32(st[sp])));
          }
        // ── f64 ──
        case 0x95:
          sp--;
          if (op == 0x98) {
            st[sp - 1] = (st[sp - 1] & 0x7fffffff) | (st[sp] & 0x80000000);
          } else {
            st[sp - 1] = _fromF32(_fbinary(op - 0x92, _f32(st[sp - 1]), _f32(st[sp])));
          }
        // ── f64 ──
        case 0x96:
          sp--;
          if (op == 0x98) {
            st[sp - 1] = (st[sp - 1] & 0x7fffffff) | (st[sp] & 0x80000000);
          } else {
            st[sp - 1] = _fromF32(_fbinary(op - 0x92, _f32(st[sp - 1]), _f32(st[sp])));
          }
        // ── f64 ──
        case 0x97:
          sp--;
          if (op == 0x98) {
            st[sp - 1] = (st[sp - 1] & 0x7fffffff) | (st[sp] & 0x80000000);
          } else {
            st[sp - 1] = _fromF32(_fbinary(op - 0x92, _f32(st[sp - 1]), _f32(st[sp])));
          }
        // ── f64 ──
        case 0x98:
          sp--;
          if (op == 0x98) {
            st[sp - 1] = (st[sp - 1] & 0x7fffffff) | (st[sp] & 0x80000000);
          } else {
            st[sp - 1] = _fromF32(_fbinary(op - 0x92, _f32(st[sp - 1]), _f32(st[sp])));
          }
        // ── f64 ──
        case 0x99:
          st[sp - 1] = _fromF64(_funary(op - 0x99, _f64(st[sp - 1]), false));
        case 0x9a:
          st[sp - 1] = _fromF64(_funary(op - 0x99, _f64(st[sp - 1]), false));
        case 0x9b:
          st[sp - 1] = _fromF64(_funary(op - 0x99, _f64(st[sp - 1]), false));
        case 0x9c:
          st[sp - 1] = _fromF64(_funary(op - 0x99, _f64(st[sp - 1]), false));
        case 0x9d:
          st[sp - 1] = _fromF64(_funary(op - 0x99, _f64(st[sp - 1]), false));
        case 0x9e:
          st[sp - 1] = _fromF64(_funary(op - 0x99, _f64(st[sp - 1]), false));
        case 0x9f:
          st[sp - 1] = _fromF64(_funary(op - 0x99, _f64(st[sp - 1]), false));
        case 0xa0:
          sp--;
          if (op == 0xa6) {
            st[sp - 1] = (st[sp - 1] & 0x7fffffffffffffff) | (st[sp] & _minI64);
          } else {
            st[sp - 1] = _fromF64(_fbinary(op - 0xa0, _f64(st[sp - 1]), _f64(st[sp])));
          }
        // ── 型別轉換 ──
        case 0xa1:
          sp--;
          if (op == 0xa6) {
            st[sp - 1] = (st[sp - 1] & 0x7fffffffffffffff) | (st[sp] & _minI64);
          } else {
            st[sp - 1] = _fromF64(_fbinary(op - 0xa0, _f64(st[sp - 1]), _f64(st[sp])));
          }
        // ── 型別轉換 ──
        case 0xa2:
          sp--;
          if (op == 0xa6) {
            st[sp - 1] = (st[sp - 1] & 0x7fffffffffffffff) | (st[sp] & _minI64);
          } else {
            st[sp - 1] = _fromF64(_fbinary(op - 0xa0, _f64(st[sp - 1]), _f64(st[sp])));
          }
        // ── 型別轉換 ──
        case 0xa3:
          sp--;
          if (op == 0xa6) {
            st[sp - 1] = (st[sp - 1] & 0x7fffffffffffffff) | (st[sp] & _minI64);
          } else {
            st[sp - 1] = _fromF64(_fbinary(op - 0xa0, _f64(st[sp - 1]), _f64(st[sp])));
          }
        // ── 型別轉換 ──
        case 0xa4:
          sp--;
          if (op == 0xa6) {
            st[sp - 1] = (st[sp - 1] & 0x7fffffffffffffff) | (st[sp] & _minI64);
          } else {
            st[sp - 1] = _fromF64(_fbinary(op - 0xa0, _f64(st[sp - 1]), _f64(st[sp])));
          }
        // ── 型別轉換 ──
        case 0xa5:
          sp--;
          if (op == 0xa6) {
            st[sp - 1] = (st[sp - 1] & 0x7fffffffffffffff) | (st[sp] & _minI64);
          } else {
            st[sp - 1] = _fromF64(_fbinary(op - 0xa0, _f64(st[sp - 1]), _f64(st[sp])));
          }
        // ── 型別轉換 ──
        case 0xa6:
          sp--;
          if (op == 0xa6) {
            st[sp - 1] = (st[sp - 1] & 0x7fffffffffffffff) | (st[sp] & _minI64);
          } else {
            st[sp - 1] = _fromF64(_fbinary(op - 0xa0, _f64(st[sp - 1]), _f64(st[sp])));
          }
        // ── 型別轉換 ──
        case 0xa7: // i32.wrap_i64
          st[sp - 1] = st[sp - 1].toSigned(32);
        case 0xa8: // i32.trunc_f32_s
          st[sp - 1] = _truncI32(_f32(st[sp - 1]), true);
        case 0xa9:
          st[sp - 1] = _truncI32(_f32(st[sp - 1]), false);
        case 0xaa:
          st[sp - 1] = _truncI32(_f64(st[sp - 1]), true);
        case 0xab:
          st[sp - 1] = _truncI32(_f64(st[sp - 1]), false);
        case 0xac: // i64.extend_i32_s
          st[sp - 1] = st[sp - 1].toSigned(32);
        case 0xad:
          st[sp - 1] = st[sp - 1] & _mask32;
        case 0xae:
          st[sp - 1] = _truncI64(_f32(st[sp - 1]), true);
        case 0xaf:
          st[sp - 1] = _truncI64(_f32(st[sp - 1]), false);
        case 0xb0:
          st[sp - 1] = _truncI64(_f64(st[sp - 1]), true);
        case 0xb1:
          st[sp - 1] = _truncI64(_f64(st[sp - 1]), false);
        case 0xb2: // f32.convert_i32_s
          st[sp - 1] = _fromF32(st[sp - 1].toSigned(32).toDouble());
        case 0xb3:
          st[sp - 1] = _fromF32((st[sp - 1] & _mask32).toDouble());
        case 0xb4:
          st[sp - 1] = _fromF32(_i64ToF32(st[sp - 1], true));
        case 0xb5:
          st[sp - 1] = _fromF32(_i64ToF32(st[sp - 1], false));
        case 0xb6: // f32.demote_f64
          st[sp - 1] = _fromF32(_f64(st[sp - 1]));
        case 0xb7:
          st[sp - 1] = _fromF64(st[sp - 1].toSigned(32).toDouble());
        case 0xb8:
          st[sp - 1] = _fromF64((st[sp - 1] & _mask32).toDouble());
        case 0xb9:
          st[sp - 1] = _fromF64(st[sp - 1].toDouble());
        case 0xba:
          st[sp - 1] = _fromF64(_u64ToDouble(st[sp - 1]));
        case 0xbb: // f64.promote_f32
          st[sp - 1] = _fromF64(_f32(st[sp - 1]));
        case 0xbc: // i32.reinterpret_f32
          st[sp - 1] = st[sp - 1].toSigned(32);
        case 0xbd: // i64.reinterpret_f64
          break;
        case 0xbe: // f32.reinterpret_i32
          st[sp - 1] = st[sp - 1] & _mask32;
        case 0xbf:
          break;
        case 0xc0:
          st[sp - 1] = st[sp - 1].toSigned(8);
        case 0xc1:
          st[sp - 1] = st[sp - 1].toSigned(16);
        case 0xc2:
          st[sp - 1] = st[sp - 1].toSigned(8);
        case 0xc3:
          st[sp - 1] = st[sp - 1].toSigned(16);
        case 0xc4:
          st[sp - 1] = st[sp - 1].toSigned(32);
        // ── 參照 ──
        case 0xd0:
          st[sp++] = -1;
        case 0xd1:
          st[sp - 1] = st[sp - 1] == -1 ? 1 : 0;
        case 0xd2:
          st[sp++] = code[pc++];
        // ── 0xFC ──
        case 0x200:
          st[sp - 1] = _satI32(_f32(st[sp - 1]), true);
        case 0x201:
          st[sp - 1] = _satI32(_f32(st[sp - 1]), false);
        case 0x202:
          st[sp - 1] = _satI32(_f64(st[sp - 1]), true);
        case 0x203:
          st[sp - 1] = _satI32(_f64(st[sp - 1]), false);
        case 0x204:
          st[sp - 1] = _satI64(_f32(st[sp - 1]), true);
        case 0x205:
          st[sp - 1] = _satI64(_f32(st[sp - 1]), false);
        case 0x206:
          st[sp - 1] = _satI64(_f64(st[sp - 1]), true);
        case 0x207:
          st[sp - 1] = _satI64(_f64(st[sp - 1]), false);
        case 0x208: // memory.init
          final di = code[pc++];
          final n = st[--sp] & _mask32, s = st[--sp] & _mask32, d = st[--sp] & _mask32;
          final data = _droppedData.contains(di) ? Uint8List(0) : m.datas[di].bytes;
          if (s + n > data.length || d + n > mb.length) throw WasmTrap('memory.init 超出範圍');
          mb.setRange(d, d + n, data, s);
        case 0x209:
          _droppedData.add(code[pc++]);
        case 0x20a: // memory.copy
          final n = st[--sp] & _mask32, s = st[--sp] & _mask32, d = st[--sp] & _mask32;
          if (s + n > mb.length || d + n > mb.length) throw WasmTrap('memory.copy 超出範圍');
          if (n > 0) mb.setRange(d, d + n, Uint8List.sublistView(mb, s, s + n).toList(growable: false));
        case 0x20b: // memory.fill
          final n = st[--sp] & _mask32, v = st[--sp] & 0xff, d = st[--sp] & _mask32;
          if (d + n > mb.length) throw WasmTrap('memory.fill 超出範圍');
          mb.fillRange(d, d + n, v);
        case 0x20c: // table.init
          final ei = code[pc], ti = code[pc + 1];
          pc += 2;
          final n = st[--sp] & _mask32, s = st[--sp] & _mask32, d = st[--sp] & _mask32;
          final items = _droppedElem.contains(ei) ? const <List<int>>[] : m.elems[ei].items;
          final t = tables[ti];
          if (s + n > items.length || d + n > t.length) throw WasmTrap('table.init 超出範圍');
          for (var i = 0; i < n; i++) {
            t[d + i] = _evalConst(items[s + i]);
          }
        case 0x20d:
          _droppedElem.add(code[pc++]);
        case 0x20e: // table.copy
          final dt = tables[code[pc]], stb = tables[code[pc + 1]];
          pc += 2;
          final n = st[--sp] & _mask32, s = st[--sp] & _mask32, d = st[--sp] & _mask32;
          if (s + n > stb.length || d + n > dt.length) throw WasmTrap('table.copy 超出範圍');
          final tmp = stb.sublist(s, s + n);
          dt.setRange(d, d + n, tmp);
        case 0x20f: // table.grow
          final t = tables[code[pc++]];
          final n = st[--sp] & _mask32;
          final init = st[sp - 1];
          final old = t.length;
          if (old + n > 10000000) {
            st[sp - 1] = -1;
          } else {
            t.addAll(List.filled(n, init));
            st[sp - 1] = old;
          }
        case 0x210:
          st[sp++] = tables[code[pc++]].length;
        case 0x211: // table.fill
          final t = tables[code[pc++]];
          final n = st[--sp] & _mask32, v = st[--sp], d = st[--sp] & _mask32;
          if (d + n > t.length) throw WasmTrap('table.fill 超出範圍');
          t.fillRange(d, d + n, v);
        default:
          throw WasmTrap('未實作的指令 0x${op.toRadixString(16)}');
      }
    }
  }

  // ───────────────────────── 數學工具 ─────────────────────────

  static int _fcmp(int k, double a, double b) {
    final r = switch (k) { 0 => a == b, 1 => a != b, 2 => a < b, 3 => a > b, 4 => a <= b, _ => a >= b };
    return r ? 1 : 0;
  }

  static double _funary(int k, double x, bool f32) {
    switch (k) {
      case 0:
        return x.isNaN ? x : (x < 0 || (x == 0 && x.isNegative) ? -x : x);
      case 1:
        return -x;
      case 2:
        return x.isNaN || x.isInfinite ? x : (x.ceilToDouble() == 0 && x < 0 ? -0.0 : x.ceilToDouble());
      case 3:
        return x.isNaN || x.isInfinite ? x : x.floorToDouble();
      case 4:
        return x.isNaN || x.isInfinite ? x : (x.truncateToDouble() == 0 && x.isNegative ? -0.0 : x.truncateToDouble());
      case 5:
        return _nearest(x);
      default:
        return x == 0 ? x : math.sqrt(x);
    }
  }

  static double _nearest(double x) {
    if (x.isNaN || x.isInfinite || x == 0) return x;
    final r = x.roundToDouble();
    if ((r - x).abs() == 0.5) {
      // 四捨六入五成雙
      final t = x.truncateToDouble();
      final res = (t % 2 == 0) ? t : r;
      return res == 0 && x < 0 ? -0.0 : res;
    }
    return r == 0 && x < 0 ? -0.0 : r;
  }

  static double _fbinary(int k, double a, double b) {
    switch (k) {
      case 0:
        return a + b;
      case 1:
        return a - b;
      case 2:
        return a * b;
      case 3:
        return a / b;
      case 4: // min
        if (a.isNaN || b.isNaN) return double.nan;
        if (a == 0 && b == 0) return a.isNegative ? a : b;
        return a < b ? a : b;
      default: // max
        if (a.isNaN || b.isNaN) return double.nan;
        if (a == 0 && b == 0) return a.isNegative ? b : a;
        return a > b ? a : b;
    }
  }

  static int _truncI32(double x, bool signed) {
    if (x.isNaN) throw WasmTrap('浮點數轉整數：NaN');
    final t = x.truncateToDouble();
    if (signed) {
      if (t < -2147483648.0 || t > 2147483647.0) throw WasmTrap('浮點數轉整數溢位');
      return t.toInt();
    }
    if (t < 0 || t > 4294967295.0) {
      if (t > -1 && t <= 0) return 0;
      throw WasmTrap('浮點數轉整數溢位');
    }
    return t.toInt().toSigned(32);
  }

  static int _truncI64(double x, bool signed) {
    if (x.isNaN) throw WasmTrap('浮點數轉整數：NaN');
    final t = x.truncateToDouble();
    if (signed) {
      if (t < -9223372036854775808.0 || t >= 9223372036854775808.0) throw WasmTrap('浮點數轉整數溢位');
      return t.toInt();
    }
    if (t < 0) {
      if (t > -1) return 0;
      throw WasmTrap('浮點數轉整數溢位');
    }
    if (t >= _two64) throw WasmTrap('浮點數轉整數溢位');
    if (t >= 9223372036854775808.0) return (t - 9223372036854775808.0).toInt() ^ _minI64;
    return t.toInt();
  }

  static int _satI32(double x, bool signed) {
    if (x.isNaN) return 0;
    final t = x.truncateToDouble();
    if (signed) {
      if (t < -2147483648.0) return -2147483648;
      if (t > 2147483647.0) return 2147483647;
      return t.toInt();
    }
    if (t <= 0) return 0;
    if (t >= 4294967295.0) return -1;
    return t.toInt().toSigned(32);
  }

  static int _satI64(double x, bool signed) {
    if (x.isNaN) return 0;
    final t = x.truncateToDouble();
    if (signed) {
      if (t < -9223372036854775808.0) return _minI64;
      if (t >= 9223372036854775808.0) return 9223372036854775807;
      return t.toInt();
    }
    if (t <= 0) return 0;
    if (t >= _two64) return -1;
    if (t >= 9223372036854775808.0) return (t - 9223372036854775808.0).toInt() ^ _minI64;
    return t.toInt();
  }

  static double _u64ToDouble(int v) => v >= 0 ? v.toDouble() : (v >>> 1 | (v & 1)).toDouble() * 2.0;

  static double _i64ToF32(int v, bool signed) {
    // 直接 toDouble 再轉 f32 會有雙重捨入；用 BigInt 走一次精確轉換避免誤差
    if (signed) {
      if (v.abs() < (1 << 53)) return v.toDouble();
      return _roundToF32(BigInt.from(v));
    }
    if (v >= 0 && v < (1 << 53)) return v.toDouble();
    return _roundToF32(BigInt.from(v).toUnsigned(64));
  }

  static double _roundToF32(BigInt v) {
    final neg = v.isNegative;
    var a = v.abs();
    final bits = a.bitLength;
    if (bits <= 24) return neg ? -a.toDouble() : a.toDouble();
    final shift = bits - 24;
    var mant = a >> shift;
    final rem = a - (mant << shift);
    final half = BigInt.one << (shift - 1);
    if (rem > half || (rem == half && mant.isOdd)) mant += BigInt.one;
    final r = mant.toDouble() * _pow2(shift);
    return neg ? -r : r;
  }

  static double _pow2(int n) {
    var r = 1.0;
    for (var i = 0; i < n; i++) {
      r *= 2;
    }
    return r;
  }

  static int _divU64(int a, int b) {
    if (a >= 0 && b > 0) return a ~/ b;
    return (BigInt.from(a).toUnsigned(64) ~/ BigInt.from(b).toUnsigned(64)).toSigned(64).toInt();
  }

  static int _remU64(int a, int b) {
    if (a >= 0 && b > 0) return a % b;
    return (BigInt.from(a).toUnsigned(64) % BigInt.from(b).toUnsigned(64)).toSigned(64).toInt();
  }

  static int _clz32(int x) {
    if (x == 0) return 32;
    var n = 0;
    if (x <= 0x0000FFFF) {
      n += 16;
      x <<= 16;
    }
    if (x <= 0x00FFFFFF) {
      n += 8;
      x <<= 8;
    }
    if (x <= 0x0FFFFFFF) {
      n += 4;
      x <<= 4;
    }
    if (x <= 0x3FFFFFFF) {
      n += 2;
      x <<= 2;
    }
    if (x <= 0x7FFFFFFF) n += 1;
    return n;
  }

  static int _ctz32(int x) {
    if (x == 0) return 32;
    var n = 0;
    while ((x & 1) == 0) {
      x >>= 1;
      n++;
    }
    return n;
  }

  static int _clz64(int x) {
    final hi = (x >>> 32) & _mask32;
    return hi != 0 ? _clz32(hi) : 32 + _clz32(x & _mask32);
  }

  static int _ctz64(int x) {
    final lo = x & _mask32;
    return lo != 0 ? _ctz32(lo) : 32 + _ctz32((x >>> 32) & _mask32);
  }

  static int _popcnt(int x) {
    var n = 0;
    while (x != 0) {
      x &= x - 1;
      n++;
    }
    return n;
  }
}

