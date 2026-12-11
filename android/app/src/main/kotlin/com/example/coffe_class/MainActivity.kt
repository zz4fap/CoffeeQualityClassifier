package com.example.coffe_class

import android.content.Intent
import io.flutter.embedding.android.FlutterActivity
import io.flutter.embedding.engine.FlutterEngine
import io.flutter.plugin.common.MethodChannel

class MainActivity : FlutterActivity() {
    private var coffeeCamera: CoffeeCamera2? = null
    private val logExporter = LogExporter(this)

    override fun configureFlutterEngine(flutterEngine: FlutterEngine) {
        super.configureFlutterEngine(flutterEngine)
        val controller = CoffeeCamera2(this)
        coffeeCamera = controller
        flutterEngine.platformViewsController.registry.registerViewFactory(
            "coffee/camera2_preview", controller.viewFactory
        )
        MethodChannel(flutterEngine.dartExecutor.binaryMessenger, "coffee/camera2").setMethodCallHandler { call, result ->
            controller.invoke(call.method, result)
        }
        MethodChannel(flutterEngine.dartExecutor.binaryMessenger, "coffee/log_export").setMethodCallHandler { call, result ->
            if (call.method == "saveJson") {
                logExporter.save(call.argument<String>("path"), result)
            } else {
                result.notImplemented()
            }
        }
    }

    override fun onActivityResult(requestCode: Int, resultCode: Int, data: Intent?) {
        super.onActivityResult(requestCode, resultCode, data)
        logExporter.onActivityResult(requestCode, resultCode, data)
    }

    override fun onRequestPermissionsResult(
        requestCode: Int,
        permissions: Array<out String>,
        grantResults: IntArray
    ) {
        super.onRequestPermissionsResult(requestCode, permissions, grantResults)
        coffeeCamera?.onPermissionsResult(requestCode, grantResults)
    }

    override fun onDestroy() {
        logExporter.dispose()
        coffeeCamera?.destroy()
        coffeeCamera = null
        super.onDestroy()
    }
}
