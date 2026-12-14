// postcard（Rust serde 的精簡二進位格式）編解碼，Aidoku 書源與 App 之間傳資料用。
// 規則：u8/i8/bool 一個位元組；其他整數用 varint（有號整數先 zigzag）；
// f32/f64 小端序；字串、陣列、Map 先寫長度 varint；Option 用 0/1 開頭；enum 先寫變體編號 varint。

import 'dart:convert';
import 'dart:typed_data';

class PostcardWriter {
  final _b = BytesBuilder(copy: false);

  Uint8List toBytes() => _b.toBytes();

  void u8(int v) => _b.addByte(v & 0xff);
  void boolean(bool v) => _b.addByte(v ? 1 : 0);

  void varint(int v) {
    // 無號 LEB128（v 視為 64 位元無號）
    while (true) {
      final byte = v & 0x7f;
      v = v >>> 7;
      if (v == 0) {
        _b.addByte(byte);
        return;
      }
      _b.addByte(byte | 0x80);
    }
  }

  void i32(int v) => varint(((v << 1) ^ (v >> 31)) & 0xFFFFFFFF);
  void i64(int v) => varint((v << 1) ^ (v >> 63));
  void u32(int v) => varint(v);

  void f32(double v) {
    final d = ByteData(4)..setFloat32(0, v, Endian.little);
    _b.add(d.buffer.asUint8List());
  }

  void f64(double v) {
    final d = ByteData(8)..setFloat64(0, v, Endian.little);
    _b.add(d.buffer.asUint8List());
  }

  void string(String s) {
    final bytes = utf8.encode(s);
    varint(bytes.length);
    _b.add(bytes);
  }

  void option<T>(T? v, void Function(T) write) {
    if (v == null) {
      u8(0);
    } else {
      u8(1);
      write(v);
    }
  }

  void list<T>(List<T> v, void Function(T) write) {
    varint(v.length);
    for (final x in v) {
      write(x);
    }
  }

  void stringList(List<String> v) => list(v, string);

  void stringMap(Map<String, String> m) {
    varint(m.length);
    m.forEach((k, v) {
      string(k);
      string(v);
    });
  }
}

class PostcardReader {
  final Uint8List b;
  int pos = 0;
  PostcardReader(this.b);

  bool get done => pos >= b.length;

  int u8() {
    if (pos >= b.length) throw const FormatException('postcard：資料不足');
    return b[pos++];
  }

  bool boolean() => u8() != 0;

  int varint() {
    var result = 0, shift = 0;
    while (true) {
      final x = u8();
      if (shift < 64) result |= (x & 0x7f) << shift;
      if (x < 0x80) return result;
      shift += 7;
    }
  }

  int i32() {
    final v = varint() & 0xFFFFFFFF;
    return ((v >>> 1) ^ -(v & 1)).toSigned(32);
  }

  int i64() {
    final v = varint();
    return (v >>> 1) ^ -(v & 1);
  }

  int u32() => varint();

  double f32() {
    final d = ByteData.sublistView(b, pos, pos + 4);
    pos += 4;
    return d.getFloat32(0, Endian.little);
  }

  double f64() {
    final d = ByteData.sublistView(b, pos, pos + 8);
    pos += 8;
    return d.getFloat64(0, Endian.little);
  }

  String string() {
    final n = varint();
    if (pos + n > b.length) throw const FormatException('postcard：字串長度錯誤');
    final s = utf8.decode(Uint8List.sublistView(b, pos, pos + n), allowMalformed: true);
    pos += n;
    return s;
  }

  T? option<T>(T Function() read) => u8() == 0 ? null : read();

  List<T> list<T>(T Function() read) {
    final n = varint();
    return [for (var i = 0; i < n; i++) read()];
  }

  List<String> stringList() => list(string);

  Map<String, String> stringMap() {
    final n = varint();
    return {for (var i = 0; i < n; i++) string(): string()};
  }
}
