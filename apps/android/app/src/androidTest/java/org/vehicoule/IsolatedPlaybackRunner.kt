package org.vehicoule

import android.app.Application
import android.content.Context
import android.content.ContextWrapper
import android.content.SharedPreferences
import androidx.test.runner.AndroidJUnitRunner
import java.io.File
import java.util.UUID

class IsolatedPlaybackRunner : AndroidJUnitRunner() {
    override fun onStart() {
        val app = targetContext.applicationContext as VehicouleApplication
        seedLocalTracks(app.filesDir, app.cacheDir)
        super.onStart()
    }

    override fun newApplication(loader: ClassLoader, name: String, context: Context): Application {
        val storage = File(context.cacheDir, "playback-test-${UUID.randomUUID()}")
        val files = File(storage, "files").apply { check(mkdirs()) }
        val cache = File(storage, "cache").apply { check(mkdirs()) }
        val isolated =
            object : ContextWrapper(context) {
                override fun getFilesDir(): File = files

                override fun getCacheDir(): File = cache

                override fun getSharedPreferences(name: String, mode: Int): SharedPreferences =
                    super.getSharedPreferences("${storage.name}-$name", mode)
            }
        return super.newApplication(loader, name, isolated)
    }
}
