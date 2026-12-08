package org.vehicoule.desktop.probe

import java.nio.file.Files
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

    val root = Files.createTempDirectory("vehicoule-ffi-probe-")
    val data = root.resolve("data")
    try {
        VehicouleHost.openDesktop(data.toString(), root.resolve("cache").toString()).use { host ->
            check(Files.isRegularFile(data.resolve("library.db")))
            val libraryChanged = CompletableFuture<ULong>()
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
                println("Desktop library snapshot $expectedVersion observed through UniFFI")
            } finally {
                host.detachSnapshotObserver()
            }
        }
    } finally {
        root.toFile().deleteRecursively()
    }
}
