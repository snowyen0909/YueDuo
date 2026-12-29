use crate::{bytes, guard, say};
use adblock::lists::{parse_filter, FilterSet, ParseOptions};
use adblock::request::Request;
use adblock::Engine;
use jni::objects::{JByteArray, JClass, JObjectArray, JString};
use jni::sys::{jint, jlong};
use jni::JNIEnv;
use std::collections::HashSet;

fn text(env: &mut JNIEnv, s: &JString) -> Result<String, String> {
    env.get_string(s).map(|s| s.into()).map_err(say)
}
fn lines(s: &str) -> impl Iterator<Item = &str> {
    s.split('\n').filter(|x| !x.is_empty())
}

/// 規則文字 → 整理好的二進位；下次直接載入。前面 4 位元組一個，是每份清單能用的條數
#[no_mangle]
pub extern "system" fn Java_com_yueduo_reader_core_Native_adBuild<'a>(mut env: JNIEnv<'a>, _: JClass<'a>, lists: JObjectArray<'a>) -> JByteArray<'a> {
    let d = guard(&mut env, |env| {
        let mut set = FilterSet::new(false);
        let mut out = Vec::new();
        for i in 0..env.get_array_length(&lists).map_err(say)? {
            let b: JByteArray = env.get_object_array_element(&lists, i).map_err(say)?.into();
            let t = String::from_utf8_lossy(&env.convert_byte_array(&b).map_err(say)?).into_owned();
            env.delete_local_ref(b).map_err(say)?;
            let n = t.lines().filter(|l| parse_filter(l, false, ParseOptions::default()).is_ok()).count() as u32;
            out.extend_from_slice(&n.to_be_bytes());
            set.add_filter_list(t, ParseOptions::default());
        }
        out.extend(Engine::new_with_filter_set(set).serialize());
        Ok(out)
    });
    bytes(&mut env, &d)
}

#[no_mangle]
pub extern "system" fn Java_com_yueduo_reader_core_Native_adOpen<'a>(mut env: JNIEnv<'a>, _: JClass<'a>, d: JByteArray<'a>) -> jlong {
    guard(&mut env, |env| {
        let mut e = Engine::default();
        e.deserialize(&env.convert_byte_array(&d).map_err(say)?).map_err(|e| format!("{e:?}"))?;
        Ok(Box::into_raw(Box::new(e)) as jlong)
    })
}
#[no_mangle]
pub extern "system" fn Java_com_yueduo_reader_core_Native_adClose(_: JNIEnv, _: JClass, p: jlong) {
    if p != 0 {
        drop(unsafe { Box::from_raw(p as *mut Engine) });
    }
}

/// 0 不擋、1 擋、2 規則指明放行
#[no_mangle]
pub extern "system" fn Java_com_yueduo_reader_core_Native_adCheck<'a>(mut env: JNIEnv<'a>, _: JClass<'a>, p: jlong, url: JString<'a>, page: JString<'a>, kind: JString<'a>) -> jint {
    guard(&mut env, |env| {
        let (u, s, k) = (text(env, &url)?, text(env, &page)?, text(env, &kind)?);
        let Ok(r) = Request::new(&u, &s, &k, "get") else { return Ok(0) };
        let r = unsafe { &*(p as *const Engine) }.check_network_request(&r);
        Ok(if r.should_block() { 1 } else if r.exception.is_some() { 2 } else { 0 })
    })
}

/// 第一行：1＝不套用通用規則；第二行：例外（用 \u{1} 隔開）；其餘每行一個要藏起來的選擇器
#[no_mangle]
pub extern "system" fn Java_com_yueduo_reader_core_Native_adPage<'a>(mut env: JNIEnv<'a>, _: JClass<'a>, p: jlong, url: JString<'a>) -> JByteArray<'a> {
    let d = guard(&mut env, |env| {
        let r = unsafe { &*(p as *const Engine) }.url_cosmetic_resources(&text(env, &url)?);
        let mut o = String::from(if r.generichide { "1\n" } else { "0\n" });
        o.push_str(&r.exceptions.into_iter().collect::<Vec<_>>().join("\u{1}"));
        for s in r.hide_selectors {
            if !s.contains('\n') {
                o.push('\n');
                o.push_str(&s);
            }
        }
        Ok(o.into_bytes())
    });
    bytes(&mut env, &d)
}

/// 網頁上出現的 class 和 id → 要藏起來的選擇器
#[no_mangle]
pub extern "system" fn Java_com_yueduo_reader_core_Native_adHidden<'a>(mut env: JNIEnv<'a>, _: JClass<'a>, p: jlong, classes: JString<'a>, ids: JString<'a>, except: JString<'a>) -> JByteArray<'a> {
    let d = guard(&mut env, |env| {
        let (c, i, x) = (text(env, &classes)?, text(env, &ids)?, text(env, &except)?);
        let x: HashSet<String> = x.split('\u{1}').filter(|s| !s.is_empty()).map(String::from).collect();
        Ok(unsafe { &*(p as *const Engine) }.hidden_class_id_selectors(lines(&c), lines(&i), &x).join("\n").into_bytes())
    });
    bytes(&mut env, &d)
}

/// 網頁元件會從好幾條執行緒同時來問
const _: fn() = || {
    fn both<T: Send + Sync>() {}
    both::<Engine>();
};
