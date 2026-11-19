package com.hoshizora.xpenzes

import android.app.Application
import com.hoshizora.xpenzes.core.Backend

class XpenzesApplication : Application() {
    override fun onCreate() {
        super.onCreate()
        Backend.init(this)
    }
}
