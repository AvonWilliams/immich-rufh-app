package app.alextran.immich.upload

import android.app.ActivityManager
import android.app.Notification
import android.app.NotificationChannel
import android.app.NotificationManager
import android.app.PendingIntent
import android.app.Service
import android.content.Context
import android.content.Intent
import android.content.pm.ServiceInfo.FOREGROUND_SERVICE_TYPE_DATA_SYNC
import android.content.pm.ServiceInfo.FOREGROUND_SERVICE_TYPE_NONE
import android.net.ConnectivityManager
import android.net.Network
import android.net.NetworkCapabilities
import android.os.Build
import android.os.Handler
import android.os.IBinder
import android.os.Looper
import android.os.PowerManager
import android.util.Log
import androidx.core.app.NotificationCompat
import androidx.core.app.ServiceCompat
import app.alextran.immich.R
import java.util.concurrent.TimeUnit

private const val TAG = "UploadSessionService"
private val WAKE_LOCK_TIMEOUT_MS = TimeUnit.HOURS.toMillis(6)

class UploadSession(
  var notification: UploadSessionNotification,
  private var onStarted: ((Boolean) -> Unit)?,
  val onStopRequested: () -> Unit,
  val onMeteredChanged: (Boolean) -> Unit
) {
  private var wakeLock: PowerManager.WakeLock? = null

  fun holdWakeLock(lock: PowerManager.WakeLock) {
    wakeLock = lock.apply { setReferenceCounted(false) }
    renewWakeLock()
  }

  fun renewWakeLock() {
    wakeLock?.acquire(WAKE_LOCK_TIMEOUT_MS)
  }

  fun releaseWakeLock() {
    wakeLock?.takeIf { it.isHeld }?.release()
    wakeLock = null
  }

  fun reportStarted(isStarted: Boolean) {
    onStarted?.invoke(isStarted)
    onStarted = null
  }
}

class UploadSessionService : Service() {
  private var promotedSession: UploadSession? = null
  private var networkCallback: ConnectivityManager.NetworkCallback? = null

  companion object {
    private const val CHANNEL_ID = "immich::upload_session::notif"
    private const val NOTIFICATION_ID = 101
    private const val ACTION_STOP = "app.alextran.immich.upload.STOP"

    private var session: UploadSession? = null

    fun start(ctx: Context, newSession: UploadSession) {
      stop(ctx)
      session = newSession
      try {
        ctx.startService(Intent(ctx, UploadSessionService::class.java))
      } catch (error: IllegalStateException) {
        Log.w(TAG, "Android refused to start the upload session", error)
        takeSession()?.reportStarted(false)
      }
    }

    fun update(ctx: Context, notification: UploadSessionNotification) {
      val current = session ?: return
      current.notification = notification
      current.renewWakeLock()
      notificationManager(ctx).notify(NOTIFICATION_ID, buildNotification(ctx, notification))
    }

    fun stop(ctx: Context) {
      takeSession()?.reportStarted(false)
      ctx.stopService(Intent(ctx, UploadSessionService::class.java))
      notificationManager(ctx).cancel(NOTIFICATION_ID)
    }

    private fun takeSession(): UploadSession? = session.also {
      it?.releaseWakeLock()
      session = null
    }

    private fun notificationManager(ctx: Context) =
      ctx.getSystemService(Context.NOTIFICATION_SERVICE) as NotificationManager

    private fun buildNotification(ctx: Context, content: UploadSessionNotification): Notification {
      val openApp = ctx.packageManager.getLaunchIntentForPackage(ctx.packageName)?.let {
        PendingIntent.getActivity(ctx, 0, it, PendingIntent.FLAG_IMMUTABLE)
      }
      val stop = PendingIntent.getService(
        ctx,
        0,
        Intent(ctx, UploadSessionService::class.java).setAction(ACTION_STOP),
        PendingIntent.FLAG_IMMUTABLE
      )
      return NotificationCompat.Builder(ctx, CHANNEL_ID)
        .setSmallIcon(R.drawable.notification_icon)
        .setContentTitle(content.title)
        .setContentText(content.text)
        .setProgress(100, content.progressPercent.toInt(), false)
        .setContentIntent(openApp)
        .addAction(0, content.stopLabel, stop)
        .setOnlyAlertOnce(true)
        .setOngoing(true)
        .setForegroundServiceBehavior(NotificationCompat.FOREGROUND_SERVICE_IMMEDIATE)
        .build()
    }
  }

  override fun onBind(intent: Intent?): IBinder? = null

  override fun onStartCommand(intent: Intent?, flags: Int, startId: Int): Int {
    val current = session
    if (current == null) {
      stopSelf()
    } else if (intent?.action == ACTION_STOP) {
      stopFromSystem("the stop button")
    } else {
      promote(current)
    }
    return START_NOT_STICKY
  }

  override fun onTimeout(startId: Int, fgsType: Int) = stopFromSystem("the Android time limit")

  override fun onDestroy() {
    if (promotedSession != null && promotedSession === session) {
      stopFromSystem("Android")
    }
    networkCallback?.let { connectivityManager().unregisterNetworkCallback(it) }
    super.onDestroy()
  }

  private fun promote(current: UploadSession) {
    notificationManager(this).createNotificationChannel(
      NotificationChannel(
        CHANNEL_ID,
        getString(R.string.upload_session_notification_channel_name),
        NotificationManager.IMPORTANCE_LOW
      )
    )
    try {
      ServiceCompat.startForeground(
        this,
        NOTIFICATION_ID,
        buildNotification(this, current.notification),
        FOREGROUND_SERVICE_TYPE_DATA_SYNC
      )
    } catch (error: IllegalStateException) {
      refuse(error)
      return
    } catch (error: SecurityException) {
      refuse(error)
      return
    }
    if (!isPromoted()) {
      refuse()
      return
    }
    promotedSession = current
    current.holdWakeLock(powerManager().newWakeLock(PowerManager.PARTIAL_WAKE_LOCK, "immich:upload-session"))
    watchNetwork(current)
    current.reportStarted(true)
  }

  private fun isPromoted(): Boolean = when {
    Build.VERSION.SDK_INT >= Build.VERSION_CODES.Q -> foregroundServiceType != FOREGROUND_SERVICE_TYPE_NONE
    Build.VERSION.SDK_INT >= Build.VERSION_CODES.P ->
      !(getSystemService(Context.ACTIVITY_SERVICE) as ActivityManager).isBackgroundRestricted
    else -> true
  }

  private fun refuse(error: RuntimeException? = null) {
    Log.w(TAG, "Android refused to promote the upload session", error)
    takeSession()?.reportStarted(false)
    stopSelf()
  }

  private fun stopFromSystem(reason: String) {
    Log.i(TAG, "Upload session stopped by $reason")
    takeSession()?.onStopRequested?.invoke()
    stopSelf()
    notificationManager(this).cancel(NOTIFICATION_ID)
  }

  private fun powerManager() = getSystemService(Context.POWER_SERVICE) as PowerManager

  private fun watchNetwork(current: UploadSession) {
    val callback = object : ConnectivityManager.NetworkCallback() {
      private var isMetered: Boolean? = null

      override fun onCapabilitiesChanged(network: Network, capabilities: NetworkCapabilities) {
        val isNowMetered = !capabilities.hasCapability(NetworkCapabilities.NET_CAPABILITY_NOT_METERED)
        if (isNowMetered != isMetered) {
          isMetered = isNowMetered
          current.onMeteredChanged(isNowMetered)
        }
      }
    }
    try {
      connectivityManager().registerDefaultNetworkCallback(callback, Handler(Looper.getMainLooper()))
      networkCallback = callback
    } catch (error: RuntimeException) {
      Log.w(TAG, "Android refused to report network changes for the upload session", error)
    }
  }

  private fun connectivityManager() = getSystemService(Context.CONNECTIVITY_SERVICE) as ConnectivityManager
}
