package com.clashic.android

import android.app.Application

class ClashicApplication : Application() {
    override fun onCreate() {
        super.onCreate()
        // Must run before any native library/thread initializes OpenSSL SSL_CTX.
        SystemCaBundle.ensureInstalled(this)
    }
}
