package org.vehicoule.desktop.probe

import java.util.concurrent.CompletableFuture
import java.util.concurrent.TimeUnit
import org.vehicoule.desktop.main as launchDesktop
import org.vehicoule.ffi.FfiSnapshotKind
import org.vehicoule.ffi.FfiUniverse
import org.vehicoule.ffi.SnapshotObserver
import org.vehicoule.ffi.VehicouleHost

fun main(args: Array<String>) {
    if (!args.contentEquals(arrayOf("--verify-ffi"))) {
        launchDesktop(args)
        return
    }

    val libraryChanged = CompletableFuture<ULong>()
    VehicouleHost().use { host ->
        host.attachSnapshotObserver(object : SnapshotObserver {
            override fun onSnapshotChanged(kind: FfiSnapshotKind, version: ULong) {
                if (kind == FfiSnapshotKind.LIBRARY) {
                    libraryChanged.complete(version)
                }
            }
        })
        try {
            val expectedVersion = host.refreshLibrary(FfiUniverse.MUSIC).version
            val observedVersion = libraryChanged.get(5, TimeUnit.SECONDS)
            check(observedVersion == expectedVersion) {
                "Expected Library snapshot $expectedVersion, received $observedVersion"
            }
            println("Library snapshot $expectedVersion observed through UniFFI")
        } finally {
            host.detachSnapshotObserver()
        }
    }
}
