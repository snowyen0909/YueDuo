//! 安卓版用到的兩個 Rust 元件：去廣告引擎與 wasm 執行器。Kotlin 端在 core/Native.kt

mod ads;
mod wasm;

use jni::objects::JByteArray;
use jni::JNIEnv;
use std::panic::{catch_unwind, AssertUnwindSafe};

/// 出錯就丟 Kotlin 例外，不讓整個 App 停掉
pub fn guard<R: Default>(env: &mut JNIEnv, f: impl FnOnce(&mut JNIEnv) -> Result<R, String>) -> R {
    let e = match catch_unwind(AssertUnwindSafe(|| f(env))) {
        Ok(Ok(v)) => return v,
        Ok(Err(e)) => e,
        Err(_) => "native panic".into(),
    };
    // Kotlin 那邊丟出來的例外原樣往上傳
    if !env.exception_check().unwrap_or(true) {
        let _ = env.throw_new("com/yueduo/reader/core/NativeError", e);
    }
    R::default()
}
pub fn say(e: impl std::fmt::Display) -> String {
    e.to_string()
}
/// 已經有例外時不能再呼叫別的 JNI 函式
pub fn bytes<'a>(env: &mut JNIEnv<'a>, d: &[u8]) -> JByteArray<'a> {
    if env.exception_check().unwrap_or(true) {
        return Default::default();
    }
    env.byte_array_from_slice(d).unwrap_or_default()
}
