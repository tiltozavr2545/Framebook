package com.github.tiltozavr2545.framebook

import android.net.ConnectivityManager
import android.net.Network
import android.net.NetworkCapabilities
import android.os.Build
import io.flutter.embedding.android.FlutterActivity
import io.flutter.embedding.android.FlutterSurfaceView
import io.flutter.embedding.engine.FlutterEngine
import io.flutter.plugin.common.EventChannel

class MainActivity : FlutterActivity() {
    private var networkChannel: EventChannel? = null
    private var networkCallback: ConnectivityManager.NetworkCallback? = null
    private val connectivity by lazy { getSystemService(ConnectivityManager::class.java) }

    override fun configureFlutterEngine(flutterEngine: FlutterEngine) {
        super.configureFlutterEngine(flutterEngine)
        networkChannel = EventChannel(
            flutterEngine.dartExecutor.binaryMessenger,
            "framebook/network_changes",
        ).also { channel ->
            channel.setStreamHandler(object : EventChannel.StreamHandler {
                override fun onListen(arguments: Any?, events: EventChannel.EventSink) {
                    stopNetworkCallback()
                    val manager = connectivity ?: return
                    val callback = object : ConnectivityManager.NetworkCallback() {
                        private var current = manager.activeNetwork
                        private var validated: Boolean? = null

                        override fun onAvailable(network: Network) {
                            if (network == current) return
                            current = network
                            validated = null
                            notifyChange()
                        }

                        override fun onLost(network: Network) {
                            if (network == current) {
                                current = null
                                validated = null
                            }
                        }

                        override fun onCapabilitiesChanged(
                            network: Network,
                            capabilities: NetworkCapabilities,
                        ) {
                            if (network != current) return
                            val ready = capabilities.hasCapability(
                                NetworkCapabilities.NET_CAPABILITY_VALIDATED,
                            )
                            if (ready && validated == false) notifyChange()
                            validated = ready
                        }

                        private fun notifyChange() {
                            runOnUiThread {
                                if (networkCallback === this) events.success(null)
                            }
                        }
                    }
                    try {
                        manager.registerDefaultNetworkCallback(callback)
                        networkCallback = callback
                    } catch (_: RuntimeException) {
                        events.error("network_callback", "Network callback unavailable", null)
                    }
                }

                override fun onCancel(arguments: Any?) = stopNetworkCallback()
            })
        }
    }

    private fun stopNetworkCallback() {
        networkCallback?.let { connectivity?.unregisterNetworkCallback(it) }
        networkCallback = null
    }

    override fun cleanUpFlutterEngine(flutterEngine: FlutterEngine) {
        networkChannel?.setStreamHandler(null)
        networkChannel = null
        stopNetworkCallback()
        super.cleanUpFlutterEngine(flutterEngine)
    }

    private var flutterSurface: FlutterSurfaceView? = null
    private var resumed = false
    private val needsSurfaceRelayout: Boolean
        get() = Build.VERSION.SDK_INT == 34 &&
            Build.MANUFACTURER.equals("samsung", ignoreCase = true)

    private val relayoutSurface = Runnable {
        if (resumed && hasWindowFocus()) {
            flutterSurface?.takeIf { it.isAttachedToWindow }?.requestLayout()
        }
    }

    override fun onFlutterSurfaceViewCreated(surfaceView: FlutterSurfaceView) {
        super.onFlutterSurfaceViewCreated(surfaceView)
        flutterSurface?.removeCallbacks(relayoutSurface)
        flutterSurface = surfaceView
        scheduleSurfaceRelayout()
    }

    override fun onResume() {
        super.onResume()
        resumed = true
        scheduleSurfaceRelayout()
    }

    override fun onWindowFocusChanged(hasFocus: Boolean) {
        super.onWindowFocusChanged(hasFocus)
        if (hasFocus) scheduleSurfaceRelayout()
    }

    private fun scheduleSurfaceRelayout() {
        val surface = flutterSurface ?: return
        surface.removeCallbacks(relayoutSurface)
        if (needsSurfaceRelayout && resumed) {
            // Samsung Android 14 can lose the SurfaceView after a long pause.
            // Run after focus/visibility changes have settled, on the surface itself.
            // https://github.com/flutter/flutter/issues/139630#issuecomment-1858465706
            surface.postDelayed(relayoutSurface, 100L)
        }
    }

    override fun onPause() {
        resumed = false
        flutterSurface?.removeCallbacks(relayoutSurface)
        super.onPause()
    }

    override fun onDestroy() {
        flutterSurface?.removeCallbacks(relayoutSurface)
        flutterSurface = null
        super.onDestroy()
    }
}
