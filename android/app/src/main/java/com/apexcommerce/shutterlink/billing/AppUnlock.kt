package com.apexcommerce.shutterlink.billing

import android.app.Activity
import android.content.Context
import android.util.Log
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.setValue
import com.android.billingclient.api.AcknowledgePurchaseParams
import com.android.billingclient.api.BillingClient
import com.android.billingclient.api.BillingClient.BillingResponseCode
import com.android.billingclient.api.BillingClient.ProductType
import com.android.billingclient.api.BillingClientStateListener
import com.android.billingclient.api.BillingFlowParams
import com.android.billingclient.api.BillingResult
import com.android.billingclient.api.PendingPurchasesParams
import com.android.billingclient.api.ProductDetails
import com.android.billingclient.api.Purchase
import com.android.billingclient.api.PurchasesUpdatedListener
import com.android.billingclient.api.QueryProductDetailsParams
import com.android.billingclient.api.QueryPurchasesParams
import com.apexcommerce.shutterlink.BuildConfig
import com.google.android.gms.auth.blockstore.Blockstore
import com.google.android.gms.auth.blockstore.RetrieveBytesRequest
import com.google.android.gms.auth.blockstore.StoreBytesData
import java.nio.ByteBuffer

/**
 * Shutterlink on Android: a free download with a 30-day free trial, then one Google Play purchase
 * unlocks it for good. Connecting to a camera needs the trial or the unlock (`CameraModel.mayConnect`).
 *
 * Play one-time products have no free trial, so the app keeps it (UnlockRules). The unlock is the
 * one-time product [PRODUCT_ID]: purchases are acknowledged (Play refunds unacknowledged ones after
 * three days), pending ones (cash, slow cards) unlock once paid, and Restore asks Play again. Whether
 * it's bought is remembered on the phone, because Play can't be reached on the camera's Wi-Fi.
 *
 * Every build from Gradle, closed and open testing included, has the same trial and purchase; only a
 * debug build is unlocked (and only it reads the debug override). The trial's start is the earliest of
 * three records, so it doesn't restart: the app's own data (Android backup restores it after a
 * reinstall when backup is on), Play's install time (survives Clear data), and Google Play services'
 * Block Store (kept across a reinstall and Clear data when Backup is on). Without a server it can still
 * restart on a factory reset or a new phone with backup off, or on a rooted phone that edits them.
 */
class AppUnlock private constructor(context: Context) : PurchasesUpdatedListener {
    companion object {
        const val PRODUCT_ID = "shutterlink_unlock"
        private const val TRIAL_KEY = "com.apexcommerce.shutterlink.trialStart"
        private const val TAG = "AppUnlock"

        @Volatile private var instance: AppUnlock? = null
        fun get(context: Context): AppUnlock = instance ?: synchronized(this) {
            instance ?: AppUnlock(context.applicationContext).also { instance = it }
        }
    }

    private val prefs = context.getSharedPreferences("unlock", Context.MODE_PRIVATE)
    private val client = BillingClient.newBuilder(context)
        .setListener(this)
        .enablePendingPurchases(PendingPurchasesParams.newBuilder().enableOneTimeProducts().build())
        .enableAutoServiceReconnection()
        .build()

    private val blockstore = Blockstore.getClient(context)

    /** The trial's start: the earliest of the saved first launch, Play's install time and Block Store (see above). */
    var trialStart: Long by mutableStateOf(run {
        val install = runCatching { context.packageManager.getPackageInfo(context.packageName, 0).firstInstallTime }.getOrNull()
        val saved = prefs.getLong("firstLaunch", 0L).takeIf { it > 0 }
        UnlockRules.trialStart(listOf(saved, install), System.currentTimeMillis()).also {
            if (saved != it) prefs.edit().putLong("firstLaunch", it).apply()
        }
    })
        private set

    var purchased by mutableStateOf(prefs.getBoolean("purchased", false))
        private set
    var pending by mutableStateOf(false)
        private set
    var product by mutableStateOf<ProductDetails?>(null)
        private set
    var busy by mutableStateOf(false)
        private set
    var message by mutableStateOf<String?>(null)

    /** Debug builds are unlocked; `adb shell am start … --es unlock locked|store` pins the store logic (see MainActivity). */
    var debugOverride: String? = if (BuildConfig.DEBUG) prefs.getString("debugOverride", null) else null
        set(value) {
            field = value
            prefs.edit().putString("debugOverride", value).apply()
        }

    val state: UnlockState get() = UnlockRules.evaluate(purchased, trialStart, System.currentTimeMillis())

    val isUnlocked: Boolean get() = when {
        BuildConfig.DEBUG && debugOverride == "locked" -> false
        BuildConfig.DEBUG && debugOverride == null -> true
        else -> state.isUnlocked
    }

    val price: String? get() = product?.oneTimePurchaseOfferDetails?.formattedPrice

    val statusText: String get() = when {
        BuildConfig.DEBUG && debugOverride == null -> "Unlocked (developer build)"
        else -> when (val s = state) {
            UnlockState.Unlocked -> "Unlocked"
            is UnlockState.Trial -> if (s.daysLeft == 1) "Free trial: last day" else "Free trial: ${s.daysLeft} days left"
            UnlockState.TrialEnded -> if (pending) "Payment pending" else "Free trial ended"
        }
    }

    /** Connects to Play, loads the price and reads the purchases. Called once at launch; safe to call again. */
    fun start() {
        syncTrialStart()
        if (client.isReady) {
            loadProduct(); refresh()
            return
        }
        client.startConnection(object : BillingClientStateListener {
            override fun onBillingSetupFinished(result: BillingResult) {
                if (result.responseCode == BillingResponseCode.OK) {
                    loadProduct(); refresh()
                } else {
                    Log.w(TAG, "setup: ${result.debugMessage}")
                }
            }
            override fun onBillingServiceDisconnected() {}   // enableAutoServiceReconnection reconnects on the next call
        })
    }

    /** Reads the start kept in Block Store, keeps the earliest everywhere, and writes it back. */
    private fun syncTrialStart() {
        blockstore.retrieveBytes(RetrieveBytesRequest.Builder().setKeys(listOf(TRIAL_KEY)).build())
            .addOnSuccessListener { response ->
                val kept = response.blockstoreDataMap[TRIAL_KEY]?.bytes?.takeIf { it.size == 8 }?.let { ByteBuffer.wrap(it).long }
                val start = UnlockRules.trialStart(listOf(trialStart, kept), System.currentTimeMillis())
                if (start != trialStart) {
                    trialStart = start
                    prefs.edit().putLong("firstLaunch", start).apply()
                }
                if (kept != start) keepTrialStart(start)
            }
            .addOnFailureListener { Log.w(TAG, "block store: ${it.message}") }
    }

    private fun keepTrialStart(start: Long) {
        // Backed up to the cloud only where it's end-to-end encrypted (a screen lock is set).
        blockstore.isEndToEndEncryptionAvailable.addOnCompleteListener { e2ee ->
            val data = StoreBytesData.Builder()
                .setKey(TRIAL_KEY)
                .setBytes(ByteBuffer.allocate(8).putLong(start).array())
                .setShouldBackupToCloud(e2ee.isSuccessful && e2ee.result == true)
                .build()
            blockstore.storeBytes(data).addOnFailureListener { Log.w(TAG, "block store: ${it.message}") }
        }
    }

    private fun loadProduct() {
        val params = QueryProductDetailsParams.newBuilder().setProductList(listOf(
            QueryProductDetailsParams.Product.newBuilder().setProductId(PRODUCT_ID).setProductType(ProductType.INAPP).build()
        )).build()
        client.queryProductDetailsAsync(params) { result, details ->
            if (result.responseCode == BillingResponseCode.OK) product = details.productDetailsList.firstOrNull()
            else Log.w(TAG, "product: ${result.debugMessage}")
        }
    }

    /** Asks Play which purchases this Google account has, e.g. after a reinstall or on another phone. */
    fun refresh(then: (() -> Unit)? = null) {
        client.queryPurchasesAsync(QueryPurchasesParams.newBuilder().setProductType(ProductType.INAPP).build()) { result, purchases ->
            if (result.responseCode == BillingResponseCode.OK) {
                // Only a successful answer can take an unlock away (a refund); errors keep what's remembered.
                handle(purchases, complete = true)
            } else {
                Log.w(TAG, "purchases: ${result.debugMessage}")
            }
            then?.invoke()
        }
    }

    fun buy(activity: Activity) {
        val details = product
        if (details == null) {
            message = "Google Play isn't answering. Check the internet connection and try again."
            start()
            return
        }
        message = null
        val params = BillingFlowParams.newBuilder().setProductDetailsParamsList(listOf(
            BillingFlowParams.ProductDetailsParams.newBuilder().setProductDetails(details).build()
        )).build()
        busy = true
        val result = client.launchBillingFlow(activity, params)
        if (result.responseCode != BillingResponseCode.OK) {
            busy = false
            if (result.responseCode == BillingResponseCode.ITEM_ALREADY_OWNED) refresh()
            else message = result.debugMessage.ifEmpty { "Google Play couldn't start the purchase." }
        }
    }

    fun restore() {
        busy = true
        message = null
        if (!client.isReady) start()
        refresh {
            busy = false
            message = when {
                purchased -> "Shutterlink is unlocked."
                pending -> "Your payment is still pending. Shutterlink unlocks once it's through."
                else -> "No Shutterlink purchase found for this Google account."
            }
        }
    }

    override fun onPurchasesUpdated(result: BillingResult, purchases: MutableList<Purchase>?) {
        busy = false
        when (result.responseCode) {
            BillingResponseCode.OK -> handle(purchases.orEmpty(), complete = false)
            BillingResponseCode.USER_CANCELED -> {}
            BillingResponseCode.ITEM_ALREADY_OWNED -> refresh()
            else -> message = result.debugMessage.ifEmpty { "The purchase didn't go through." }
        }
    }

    /** `complete`: the list is everything the account owns, so a missing unlock means it was refunded. */
    private fun handle(purchases: List<Purchase>, complete: Boolean) {
        val ours = purchases.filter { PRODUCT_ID in it.products }
        val bought = ours.firstOrNull { it.purchaseState == Purchase.PurchaseState.PURCHASED }
        pending = bought == null && ours.any { it.purchaseState == Purchase.PurchaseState.PENDING }
        if (bought != null && !bought.isAcknowledged) {
            client.acknowledgePurchase(AcknowledgePurchaseParams.newBuilder().setPurchaseToken(bought.purchaseToken).build()) {
                if (it.responseCode != BillingResponseCode.OK) Log.w(TAG, "acknowledge: ${it.debugMessage}")
            }
        }
        if (bought != null || complete) rememberPurchased(bought != null)
        if (pending) message = "Payment pending. Shutterlink unlocks once it's through."
    }

    private fun rememberPurchased(value: Boolean) {
        purchased = value
        prefs.edit().putBoolean("purchased", value).apply()
    }
}
