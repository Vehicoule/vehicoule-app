---
name: android-jni-security
description: Review hand-written Android JNI or native interop for ownership, bounds and callback lifetime defects.
---

Identify the managed caller, native entry point and owner of each handle. Vehicoule normally uses generated UniFFI Kotlin/JNA bindings. For that path, review the Rust facade and Android caller, regenerate bindings when needed, and run the [binding verification gate](../../../AGENTS.md#pull-requests-and-verification).

For hand-written JNI:

- Validate lengths, offsets and conversions before accessing a buffer. Pair acquired array/string pointers with their release on every exit.
- Bind checks and reads to the same open file descriptor. Document who owns and closes it.
- Keep thread-local JNI references on their thread. Bound global references to the session lifetime, attach native threads correctly and handle pending JVM exceptions before further calls.
- Keep credentials in Android Keystore and enforce trust and egress decisions in Rust. Check teardown against in-flight callbacks.

Trace each finding to its caller and verify the fix across the boundary. [JNI reference lifetimes](references/android/ndk/guides/jni-tips.md) · [Native code risks](references/android/privacy-and-security/risks/use-of-native-code.md) · [Key storage](references/android/privacy-and-security/risks/hardcoded-cryptographic-secrets.md)
