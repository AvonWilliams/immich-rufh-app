package app.alextran.immich.upload

import android.content.Context
import app.alextran.immich.background.BackgroundWorker
import app.alextran.immich.background.BackgroundWorkerApiImpl
import app.alextran.immich.background.BackgroundWorkerPreferences
import app.alextran.immich.core.ImmichPlugin
import io.flutter.embedding.engine.plugins.FlutterPlugin

class UploadSessionApiImpl(context: Context) : UploadSessionHostApi, ImmichPlugin() {
  private val ctx: Context = context.applicationContext
  private var flutterApi: UploadSessionFlutterApi? = null
  private var hasSession = false

  override fun start(notification: UploadSessionNotification, callback: (Result<Boolean>) -> Unit) {
    hasSession = true
    UploadSessionService.start(
      ctx,
      UploadSession(
        notification,
        onStarted = { isStarted ->
          hasSession = hasSession && isStarted
          completeWhenActive(callback, Result.success(isStarted))
        },
        onStopRequested = {
          hasSession = false
          flutterApi?.onStopRequested {}
        },
        onMeteredChanged = { isMetered -> flutterApi?.onMeteredChanged(isMetered) {} }
      )
    )
  }

  override fun update(notification: UploadSessionNotification) {
    if (hasSession) {
      UploadSessionService.update(ctx, notification)
    }
  }

  override fun stop(runSkippedBackup: Boolean) {
    hasSession = false
    UploadSessionService.stop(ctx)
    if (runSkippedBackup && BackgroundWorker.takeSkippedRun()) {
      BackgroundWorkerApiImpl.enqueueBackgroundWorkerWhenConnected(ctx)
    }
  }

  override fun onAttachedToEngine(binding: FlutterPlugin.FlutterPluginBinding) {
    super.onAttachedToEngine(binding)
    flutterApi = UploadSessionFlutterApi(binding.binaryMessenger)
    UploadSessionHostApi.setUp(binding.binaryMessenger, this)
  }

  override fun onDetachedFromEngine(binding: FlutterPlugin.FlutterPluginBinding) {
    super.onDetachedFromEngine(binding)
    UploadSessionHostApi.setUp(binding.binaryMessenger, null)
    flutterApi = null
    if (hasSession) {
      hasSession = false
      UploadSessionService.stop(ctx)
      BackgroundWorkerPreferences(ctx).setLocked(false)
      BackgroundWorkerApiImpl.enqueueBackgroundWorkerWhenConnected(ctx)
    }
  }
}
