package com.jazzproxy.kasita

import io.flutter.embedding.android.FlutterActivity
import io.flutter.embedding.engine.FlutterEngine

/** Google Play updates the Play build itself: no in-app updater (the real one is in src/github). */
object Updates {
    fun register(activity: FlutterActivity, flutterEngine: FlutterEngine) {}
}
