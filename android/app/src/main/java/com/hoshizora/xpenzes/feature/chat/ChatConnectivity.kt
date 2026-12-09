package com.hoshizora.xpenzes.feature.chat

import android.content.Context
import android.net.ConnectivityManager
import android.net.Network
import android.net.NetworkCapabilities
import kotlinx.coroutines.channels.awaitClose
import kotlinx.coroutines.flow.Flow
import kotlinx.coroutines.flow.callbackFlow
import kotlinx.coroutines.flow.distinctUntilChanged

/** True while the device has a network that can reach the internet (spec: ConnectivityManager callback). */
object ChatConnectivity {
    fun online(context: Context): Flow<Boolean> = callbackFlow {
        val cm = context.applicationContext.getSystemService(ConnectivityManager::class.java)
        if (cm == null) { trySend(true); awaitClose { }; return@callbackFlow }
        var current: Network? = null
        val callback = object : ConnectivityManager.NetworkCallback() {
            override fun onAvailable(network: Network) { current = network; trySend(true) }
            // Wi-Fi -> mobile can deliver the new network before the old one is lost.
            override fun onLost(network: Network) { if (network == current) { current = null; trySend(false) } }
            override fun onCapabilitiesChanged(network: Network, caps: NetworkCapabilities) {
                if (network == current) trySend(caps.hasCapability(NetworkCapabilities.NET_CAPABILITY_INTERNET))
            }
        }
        // Initial value: a default network that is validated, else offline.
        val active = cm.activeNetwork
        val caps = active?.let(cm::getNetworkCapabilities)
        trySend(caps != null && caps.hasCapability(NetworkCapabilities.NET_CAPABILITY_INTERNET))
        cm.registerDefaultNetworkCallback(callback)
        awaitClose { cm.unregisterNetworkCallback(callback) }
    }.distinctUntilChanged()
}
