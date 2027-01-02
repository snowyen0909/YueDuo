-dontwarn org.jspecify.annotations.**
-dontwarn com.google.re2j.**
-keepattributes SourceFile,LineNumberTable
# bridge.c 用名字找這兩個
-keep class com.yueduo.reader.core.QuickJs { *; }
# android/native 用名字找
-keep class com.yueduo.reader.core.Native { *; }
-keep class com.yueduo.reader.core.NativeError { *; }
-keep class com.yueduo.reader.core.AidokuRuntime$Bridge { *; }

# 由原生元件用名稱找
-keep class ai.onnxruntime.** { *; }
