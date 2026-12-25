use crate::{bytes, guard, say};
use jni::objects::{GlobalRef, JByteArray, JClass, JIntArray, JMethodID, JObject, JString, JValue};
use jni::signature::{Primitive, ReturnType};
use jni::sys::{jint, jlong, jvalue};
use jni::{JNIEnv, JavaVM};
use std::sync::atomic::{AtomicPtr, AtomicUsize, Ordering::Relaxed};
use std::sync::Arc;
use wasmi::{CompilationMode, Config, Engine, ExternType, Func, Instance, Linker, Memory, Module, Store, Val, ValType};

/// 書源記憶體目前的位置。只在書源自己的執行緒上用；執行中呼叫回 Kotlin 時記憶體不會變動
#[derive(Default)]
struct View {
    ptr: AtomicPtr<u8>,
    len: AtomicUsize,
}
struct Run {
    store: Store<Option<Memory>>,
    instance: Instance,
    view: Arc<View>,
}

fn load(d: &[u8]) -> Result<Module, String> {
    let mut c = Config::default();
    c.set_max_recursion_depth(20_000).set_max_stack_height(1 << 22).compilation_mode(CompilationMode::LazyTranslation);
    Module::new(&Engine::new(&c), d).map_err(say)
}
fn letter(t: ValType) -> char {
    match t {
        ValType::I32 => 'i',
        ValType::I64 => 'l',
        ValType::F32 => 'f',
        ValType::F64 => 'd',
        _ => '?',
    }
}
fn bits(v: &Val) -> i64 {
    match v {
        Val::I32(x) => *x as i64,
        Val::I64(x) => *x,
        Val::F32(x) => x.to_bits() as i64,
        Val::F64(x) => x.to_bits() as i64,
        _ => 0,
    }
}
fn value(t: ValType, v: i64) -> Val {
    match t {
        ValType::I64 => Val::I64(v),
        ValType::F32 => Val::F32(wasmi::F32::from_bits(v as u32)),
        ValType::F64 => Val::F64(wasmi::F64::from_bits(v as u64)),
        _ => Val::I32(v as i32),
    }
}

/// 一行一個：「i 模組.名稱」要 App 提供的、「e 名稱」書源提供的
#[no_mangle]
pub extern "system" fn Java_com_yueduo_reader_core_Native_wasmInfo<'a>(mut env: JNIEnv<'a>, _: JClass<'a>, d: JByteArray<'a>) -> JByteArray<'a> {
    let o = guard(&mut env, |env| {
        let m = load(&env.convert_byte_array(&d).map_err(say)?)?;
        let i = m.imports().map(|i| format!("i {}.{}", i.module(), i.name()));
        let e = m.exports().map(|e| format!("e {}", e.name()));
        Ok(i.chain(e).collect::<Vec<_>>().join("\n").into_bytes())
    });
    bytes(&mut env, &o)
}

/// [host] 要有 define(編號, 名稱, 參數與回傳型別) 和 call(編號, 參數) 兩個方法
#[no_mangle]
pub extern "system" fn Java_com_yueduo_reader_core_Native_wasmOpen<'a>(mut env: JNIEnv<'a>, _: JClass<'a>, d: JByteArray<'a>, host: JObject<'a>) -> jlong {
    guard(&mut env, |env| {
        let module = load(&env.convert_byte_array(&d).map_err(say)?)?;
        let mut store = Store::new(module.engine(), None::<Memory>);
        let mut linker = Linker::new(module.engine());
        let view = Arc::new(View::default());
        let host: Arc<GlobalRef> = Arc::new(env.new_global_ref(&host).map_err(say)?);
        let class = env.get_object_class(host.as_obj()).map_err(say)?;
        let call: JMethodID = env.get_method_id(class, "call", "(I[J)J").map_err(say)?;
        for (n, i) in module.imports().enumerate() {
            let ExternType::Func(ty) = i.ty() else { continue };
            let sign: String = ty.params().iter().copied().map(letter).chain(['>']).chain(ty.results().iter().copied().map(letter)).collect();
            let (name, sign) = (env.new_string(format!("{}.{}", i.module(), i.name())).map_err(say)?, env.new_string(sign).map_err(say)?);
            env.call_method(host.as_obj(), "define", "(ILjava/lang/String;Ljava/lang/String;)V", &[JValue::Int(n as jint), JValue::Object(&name), JValue::Object(&sign)]).map_err(say)?;
            env.delete_local_ref(name).map_err(say)?;
            env.delete_local_ref(sign).map_err(say)?;
            let vm: JavaVM = env.get_java_vm().map_err(say)?;
            let (host, view, back) = (host.clone(), view.clone(), ty.results().first().copied());
            let f = Func::new(&mut store, ty.clone(), move |mut c, a, r| {
                let m = match *c.data() {
                    Some(m) => m,
                    None => {
                        let m = c.get_export("memory").and_then(|e| e.into_memory());
                        *c.data_mut() = m;
                        m.ok_or_else(|| wasmi::Error::new("no memory"))?
                    }
                };
                view.ptr.store(m.data_ptr(&c), Relaxed);
                view.len.store(m.data_size(&c), Relaxed);
                let bad = |e: jni::errors::Error| wasmi::Error::new(e.to_string());
                let mut env = vm.get_env().map_err(bad)?;
                let l: Vec<i64> = a.iter().map(bits).collect();
                let arr = env.new_long_array(l.len() as i32).map_err(bad)?;
                env.set_long_array_region(&arr, 0, &l).map_err(bad)?;
                let v = unsafe { env.call_method_unchecked(host.as_obj(), call, ReturnType::Primitive(Primitive::Long), &[jvalue { i: n as jint }, jvalue { l: arr.as_raw() }]) }.and_then(|v| v.j()).map_err(bad)?;
                // 一次執行可能回來好幾萬次，用完就放掉
                env.delete_local_ref(arr).map_err(bad)?;
                if let Some(t) = back {
                    r[0] = value(t, v);
                }
                Ok(())
            });
            linker.define(i.module(), i.name(), f).map_err(say)?;
        }
        let instance = linker.instantiate_and_start(&mut store, &module).map_err(say)?;
        let m = instance.get_memory(&store, "memory").ok_or("no memory")?;
        *store.data_mut() = Some(m);
        let mut r = Box::new(Run { store, instance, view });
        refresh(&mut r);
        Ok(Box::into_raw(r) as jlong)
    })
}
fn refresh(r: &mut Run) {
    if let Some(m) = *r.store.data() {
        r.view.ptr.store(m.data_ptr(&r.store), Relaxed);
        r.view.len.store(m.data_size(&r.store), Relaxed);
    }
}

#[no_mangle]
pub extern "system" fn Java_com_yueduo_reader_core_Native_wasmClose(_: JNIEnv, _: JClass, p: jlong) {
    if p != 0 {
        drop(unsafe { Box::from_raw(p as *mut Run) });
    }
}
/// 讀寫記憶體要用的把手：呼叫途中 Run 本身正在使用，不能碰，所以另外給一個
#[no_mangle]
pub extern "system" fn Java_com_yueduo_reader_core_Native_wasmView(_: JNIEnv, _: JClass, p: jlong) -> jlong {
    Arc::as_ptr(&unsafe { &*(p as *const Run) }.view) as jlong
}

#[no_mangle]
pub extern "system" fn Java_com_yueduo_reader_core_Native_wasmCall<'a>(mut env: JNIEnv<'a>, _: JClass<'a>, p: jlong, name: JString<'a>, args: JIntArray<'a>) -> jint {
    guard(&mut env, |env| {
        let r = unsafe { &mut *(p as *mut Run) };
        let n: String = env.get_string(&name).map_err(say)?.into();
        let mut a = vec![0; env.get_array_length(&args).map_err(say)? as usize];
        env.get_int_array_region(&args, 0, &mut a).map_err(say)?;
        let f = r.instance.get_func(&r.store, &n).ok_or("no such export")?;
        let a: Vec<Val> = a.into_iter().map(Val::I32).collect();
        let mut out = vec![Val::I32(0); f.ty(&r.store).results().len()];
        let x = f.call(&mut r.store, &a, &mut out);
        refresh(r);
        x.map_err(say)?;
        Ok(out.first().map(|v| bits(v) as jint).unwrap_or(0))
    })
}

#[no_mangle]
pub extern "system" fn Java_com_yueduo_reader_core_Native_wasmSize(_: JNIEnv, _: JClass, v: jlong) -> jint {
    unsafe { &*(v as *const View) }.len.load(Relaxed) as jint
}
fn slice<'a>(v: jlong, at: jint, n: usize) -> Result<&'a mut [i8], String> {
    let v = unsafe { &*(v as *const View) };
    let at = at as u32 as usize;
    if at.checked_add(n).is_none_or(|e| e > v.len.load(Relaxed)) {
        return Err("out of range".into());
    }
    Ok(unsafe { std::slice::from_raw_parts_mut(v.ptr.load(Relaxed).add(at) as *mut i8, n) })
}
#[no_mangle]
pub extern "system" fn Java_com_yueduo_reader_core_Native_wasmRead<'a>(mut env: JNIEnv<'a>, _: JClass<'a>, v: jlong, at: jint, n: jint) -> JByteArray<'a> {
    let d: &[i8] = guard(&mut env, |_| slice(v, at, n.max(0) as usize).map(|s| &*s));
    bytes(&mut env, unsafe { std::slice::from_raw_parts(d.as_ptr() as *const u8, d.len()) })
}
#[no_mangle]
pub extern "system" fn Java_com_yueduo_reader_core_Native_wasmWrite<'a>(mut env: JNIEnv<'a>, _: JClass<'a>, v: jlong, at: jint, d: JByteArray<'a>, n: jint) {
    guard(&mut env, |env| env.get_byte_array_region(&d, 0, slice(v, at, n.max(0) as usize)?).map_err(say))
}
