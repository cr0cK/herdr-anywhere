package io.github.cr0ck.herdr_anywhere

import io.flutter.embedding.android.FlutterActivity
import io.flutter.embedding.engine.FlutterEngine
import io.flutter.plugin.common.MethodChannel

class MainActivity : FlutterActivity() {
    override fun configureFlutterEngine(flutterEngine: FlutterEngine) {
        super.configureFlutterEngine(flutterEngine)
        val preferences = getSharedPreferences("terminal", MODE_PRIVATE)
        MethodChannel(flutterEngine.dartExecutor.binaryMessenger, "herdr_anywhere/terminal")
            .setMethodCallHandler { call, result ->
                when (call.method) {
                    "readSize" -> result.success(preferences.getInt("textSize", 11))
                    "writeSize" -> {
                        val size = call.arguments as? Int
                        if (size == null || size !in setOf(11, 13, 15)) {
                            result.error("invalid_size", "Invalid terminal text size", null)
                        } else {
                            preferences.edit().putInt("textSize", size).apply()
                            result.success(null)
                        }
                    }
                    else -> result.notImplemented()
                }
            }
    }
}
