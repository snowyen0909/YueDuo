package com.yueduo.reader.core

class NativeError(m: String) : Exception(m)

/** Rust 寫的兩個元件：去廣告引擎（Brave）與 wasm 執行器。原始碼在 android/native */
object Native {
  init { System.loadLibrary("ydnative") }
  @JvmStatic external fun adBuild(lists: Array<ByteArray>): ByteArray
  @JvmStatic external fun adOpen(d: ByteArray): Long
  @JvmStatic external fun adClose(p: Long)
  @JvmStatic external fun adCheck(p: Long, url: String, page: String, kind: String): Int
  @JvmStatic external fun adPage(p: Long, url: String): ByteArray
  @JvmStatic external fun adHidden(p: Long, classes: String, ids: String, except: String): ByteArray

  @JvmStatic external fun wasmInfo(d: ByteArray): ByteArray
  @JvmStatic external fun wasmOpen(d: ByteArray, host: Any): Long
  @JvmStatic external fun wasmClose(p: Long)
  @JvmStatic external fun wasmView(p: Long): Long
  @JvmStatic external fun wasmCall(p: Long, name: String, args: IntArray): Int
  @JvmStatic external fun wasmSize(view: Long): Int
  @JvmStatic external fun wasmRead(view: Long, at: Int, n: Int): ByteArray
  @JvmStatic external fun wasmWrite(view: Long, at: Int, d: ByteArray, n: Int)
}
