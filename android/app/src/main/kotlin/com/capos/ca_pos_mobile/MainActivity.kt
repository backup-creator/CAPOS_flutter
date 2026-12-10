package com.capos.ca_pos_mobile

import android.Manifest
import android.bluetooth.BluetoothAdapter
import android.content.pm.PackageManager
import android.os.Build
import io.flutter.embedding.android.FlutterActivity
import io.flutter.embedding.engine.FlutterEngine
import io.flutter.plugin.common.MethodChannel
import java.util.UUID
import kotlin.concurrent.thread

class MainActivity : FlutterActivity() {
    private val channelName = "ca_pos_mobile/printer"
    private val bluetoothPermissionRequest = 4172
    private var pendingBluetoothResult: MethodChannel.Result? = null
    private var pendingBluetoothOperation: (() -> Unit)? = null

    override fun configureFlutterEngine(flutterEngine: FlutterEngine) {
        super.configureFlutterEngine(flutterEngine)
        MethodChannel(flutterEngine.dartExecutor.binaryMessenger, channelName)
            .setMethodCallHandler { call, result ->
                when (call.method) {
                    "listBluetoothPrinters" ->
                        withBluetoothPermission(result) {
                            listBluetoothPrinters(result)
                        }
                    "printBytes" -> {
                        val arguments = call.arguments as? Map<*, *>
                        val target = arguments?.get("target") as? String
                        val bytes = arguments?.get("bytes") as? ByteArray
                        if (target.isNullOrBlank() || bytes == null) {
                            result.error(
                                "invalid_arguments",
                                "A printer address and print bytes are required.",
                                null,
                            )
                        } else {
                            withBluetoothPermission(result) {
                                printBluetoothBytes(target, bytes, result)
                            }
                        }
                    }
                    else -> result.notImplemented()
                }
            }
    }

    private fun withBluetoothPermission(
        result: MethodChannel.Result,
        operation: () -> Unit,
    ) {
        if (
            Build.VERSION.SDK_INT < Build.VERSION_CODES.S ||
            checkSelfPermission(Manifest.permission.BLUETOOTH_CONNECT) ==
            PackageManager.PERMISSION_GRANTED
        ) {
            operation()
            return
        }
        pendingBluetoothResult = result
        pendingBluetoothOperation = operation
        requestPermissions(
            arrayOf(Manifest.permission.BLUETOOTH_CONNECT),
            bluetoothPermissionRequest,
        )
    }

    @Deprecated("Deprecated in Android 13; retained for current permission callback compatibility.")
    override fun onRequestPermissionsResult(
        requestCode: Int,
        permissions: Array<out String>,
        grantResults: IntArray,
    ) {
        super.onRequestPermissionsResult(requestCode, permissions, grantResults)
        if (requestCode != bluetoothPermissionRequest) return
        val result = pendingBluetoothResult
        val operation = pendingBluetoothOperation
        pendingBluetoothResult = null
        pendingBluetoothOperation = null
        if (result == null) return
        if (grantResults.firstOrNull() == PackageManager.PERMISSION_GRANTED) {
            operation?.invoke()
        } else {
            result.error(
                "bluetooth_permission_denied",
                "Allow Bluetooth access to use a paired thermal printer.",
                null,
            )
        }
    }

    @Suppress("MissingPermission")
    private fun listBluetoothPrinters(result: MethodChannel.Result) {
        val adapter = BluetoothAdapter.getDefaultAdapter()
        if (adapter == null) {
            result.error("bluetooth_unavailable", "Bluetooth is not available.", null)
            return
        }
        try {
            result.success(
                adapter.bondedDevices.map { device ->
                    mapOf(
                        "name" to (device.name ?: "Bluetooth printer"),
                        "address" to device.address,
                    )
                },
            )
        } catch (error: SecurityException) {
            result.error(
                "bluetooth_access_failed",
                error.message ?: "Could not read paired Bluetooth devices.",
                null,
            )
        }
    }

    @Suppress("MissingPermission")
    private fun printBluetoothBytes(
        address: String,
        bytes: ByteArray,
        result: MethodChannel.Result,
    ) {
        val adapter = BluetoothAdapter.getDefaultAdapter()
        if (adapter == null) {
            result.error("bluetooth_unavailable", "Bluetooth is not available.", null)
            return
        }
        thread(name = "ca-pos-bluetooth-print") {
            try {
                val device = adapter.getRemoteDevice(address)
                val socket = device.createRfcommSocketToServiceRecord(
                    UUID.fromString("00001101-0000-1000-8000-00805F9B34FB"),
                )
                socket.use {
                    it.connect()
                    it.outputStream.use { output ->
                        output.write(bytes)
                        output.flush()
                    }
                }
                runOnUiThread { result.success(null) }
            } catch (error: Exception) {
                runOnUiThread {
                    result.error(
                        "bluetooth_print_failed",
                        error.message ?: "Could not send data to the Bluetooth printer.",
                        null,
                    )
                }
            }
        }
    }
}
