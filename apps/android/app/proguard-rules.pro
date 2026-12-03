# Keep UniFFI JNA bindings intact if minification is enabled later.
-keep class com.sun.jna.** { *; }
-keep class * implements com.sun.jna.** { *; }
-keep class org.vehicoule.ffi.** { *; }
