package com.atamsphrow.musync

import android.app.Activity
import android.app.AlarmManager
import android.app.NotificationChannel
import android.app.NotificationManager
import android.app.PendingIntent
import android.content.ContentUris
import android.content.Context
import android.content.Intent
import android.media.MediaScannerConnection
import android.net.ConnectivityManager
import android.net.NetworkCapabilities
import android.net.Uri
import android.os.Build
import android.os.Bundle
import android.provider.MediaStore
import android.provider.Settings
import android.view.WindowManager
import androidx.core.app.NotificationCompat
import com.ryanheise.audioservice.AudioServiceActivity
import io.flutter.embedding.engine.FlutterEngine
import io.flutter.plugin.common.MethodChannel
import java.io.File
import java.io.PrintWriter
import java.io.StringWriter
import java.util.concurrent.atomic.AtomicBoolean

/// Must extend `AudioServiceActivity`, never `FlutterActivity`.
///
/// `audio_service` — pulled in by `just_audio_background` — runs the media
/// session in a FlutterEngine that it caches itself, so that playback survives
/// the UI being destroyed. `AudioServiceActivity` hands that same cached engine
/// to the Activity, which leaves exactly one engine, with an Activity attached
/// to it.
///
/// With a plain `FlutterActivity` there are two engines and the Activity's one
/// is not the one `audio_service` configured. That failed twice at launch, and
/// the app never got past its splash screen:
///
///  * `JustAudioBackground.init()` threw "The Activity class declared in your
///    AndroidManifest.xml is wrong or has not provided the correct
///    FlutterEngine", so `main()` aborted before the notification channel and
///    the background handler were installed;
///  * `permission_handler` found no Activity to attach its request to ("Unable
///    to detect current Activity"), so the startup permission prompt never
///    appeared — `READ_MEDIA_AUDIO` stayed denied and the library had nothing
///    to scan.
class MainActivity : AudioServiceActivity() {

    /// Paths handed over by a share or an "open with", waiting for Dart to
    /// collect them.
    ///
    /// Queued rather than pushed: the intent that started the app is available
    /// long before Dart is ready to receive anything, so the Dart side asks for
    /// them once it has a navigator to act with.
    private val pendingSharedAudio = mutableListOf<String>()

    /// URIs that arrived via share but could not be resolved to file paths
    /// (e.g. content:// from a third-party provider). Reported to Dart so the
    /// user knows files were skipped, instead of silently dropping them.
    private var pendingSharedDropped = 0

    /// Held so a later intent can reach Dart without waiting to be asked.
    private var channel: MethodChannel? = null
    private var screenChannel: MethodChannel? = null

    /// Ids des actions planifiées dont l'alarme vient de sonner, en attente
    /// que Dart les draine (`takeScheduledAction`). L'intent d'alarme arrive
    /// bien avant que le moteur Dart soit prêt : on ne peut pas les pousser.
    ///
    /// File, pas un seul slot : deux alarmes avant le drain écrasaient la
    /// première (`pendingScheduledActionId = id`). Dart draine une par une,
    /// dans l'ordre d'arrivée.
    private val pendingScheduledActionIds = ArrayDeque<String>()

    /// Réponse du dialogue système « Autoriser Musync à modifier ce
    /// fichier ? » (`MediaStore.createWriteRequest`).
    ///
    /// `AudioServiceActivity` hérite de `FlutterActivity` (pas de
    /// `ComponentActivity`), donc `registerForActivityResult` n'est pas
    /// disponible ici. On utilise le résultat natif `onActivityResult`
    /// avec un code de requête dédié. Le `MethodChannel.Result` statique
    /// ([pendingWriteAccessResult]) survit à une recréation de l'Activity
    /// tant que le processus Android reste actif.

    /// Réessais de l'ouverture de la revue de lot (démarrage à froid par
    /// la notification de fin de lot). Voir [configureFlutterEngine].
    private val batchReviewHandler =
        android.os.Handler(android.os.Looper.getMainLooper())
    private var batchReviewAttempts = 0
    private var batchReviewDelivered = false
    private val batchReviewRetry = object : Runnable {
        override fun run() {
            if (batchReviewDelivered || isDestroyed) return
            batchReviewAttempts++
            channel?.invokeMethod(
                "openBatchReview",
                null,
                object : MethodChannel.Result {
                    override fun success(result: Any?) {
                        batchReviewDelivered = true
                    }

                    override fun error(
                        code: String,
                        message: String?,
                        details: Any?,
                    ) {
                        scheduleNext()
                    }

                    override fun notImplemented() {
                        scheduleNext()
                    }
                },
            ) ?: scheduleNext()
        }

        private fun scheduleNext() {
            // Sans handler Dart installé, l'appel platform→Dart n'est pas
            // bufferisé : le moteur répond vide, ce qui arrive ici en
            // notImplemented. Dart installe son handler dans main() ; sur
            // démarrage lent il n'est pas encore là à 1200 ms, d'où la
            // réessaie toutes les 500 ms jusqu'à ~10 s, puis l'abandon :
            // la notification a déjà été consommée (extra retiré) et
            // rouvrir la revue n'aurait plus de sens.
            if (batchReviewAttempts < 20 && !batchReviewDelivered &&
                !isDestroyed
            ) {
                batchReviewHandler.postDelayed(this, 500)
            }
        }
    }

    override fun onCreate(savedInstanceState: Bundle?) {
        installCrashHandler()
        super.onCreate(savedInstanceState)
        // Démarrage à froid par une alarme setAlarmClock : l'id attendra que
        // Dart le draine dans AutomationRunner.init().
        handleScheduledActionIntent(intent)
    }

    @Suppress("DEPRECATION")
    override fun onActivityResult(requestCode: Int, resultCode: Int, data: Intent?) {
        // Laisse Flutter et ses plugins recevoir leurs propres résultats.
        super.onActivityResult(requestCode, resultCode, data)
        if (requestCode == WRITE_ACCESS_REQUEST_CODE) {
            val pending = pendingWriteAccessResult
            pendingWriteAccessResult = null
            pending?.success(resultCode == Activity.RESULT_OK)
        }
    }

    override fun onDestroy() {
        batchReviewHandler.removeCallbacks(batchReviewRetry)
        unregisterUnlockReceiver()
        screenStateReceiver?.let {
            try { unregisterReceiver(it) } catch (e: IllegalArgumentException) {}
        }
        screenStateReceiver = null
        super.onDestroy()
    }

    /// Screen off / on, for « Paroles partout » on the screen-off display.
    private var screenStateReceiver: android.content.BroadcastReceiver? = null

    private fun registerScreenStateReceiver() {
        if (screenStateReceiver != null) return
        val receiver = object : android.content.BroadcastReceiver() {
            override fun onReceive(context: Context?, intent: Intent?) {
                when (intent?.action) {
                    Intent.ACTION_SCREEN_OFF ->
                        screenChannel?.invokeMethod("screenOff", null)
                    Intent.ACTION_SCREEN_ON ->
                        screenChannel?.invokeMethod("screenOn", null)
                }
            }
        }
        screenStateReceiver = receiver
        val filter = android.content.IntentFilter().apply {
            addAction(Intent.ACTION_SCREEN_OFF)
            addAction(Intent.ACTION_SCREEN_ON)
        }
        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.TIRAMISU) {
            registerReceiver(receiver, filter, Context.RECEIVER_NOT_EXPORTED)
        } else {
            registerReceiver(receiver, filter)
        }
    }

    private fun ensureScreenOffChannel() {
        if (Build.VERSION.SDK_INT < Build.VERSION_CODES.O) return
        val manager = getSystemService(Context.NOTIFICATION_SERVICE)
            as NotificationManager
        if (manager.getNotificationChannel(SCREEN_OFF_CHANNEL) != null) return
        // High importance so it pops (the band on a screen-off display),
        // but no sound and no vibration: it changes with every line.
        val channel = NotificationChannel(
            SCREEN_OFF_CHANNEL,
            "Paroles sur l'écran éteint",
            NotificationManager.IMPORTANCE_HIGH,
        ).apply {
            description = "La ligne en cours, écran éteint (Paroles partout)"
            setSound(null, null)
            enableVibration(false)
            setShowBadge(false)
            lockscreenVisibility = android.app.Notification.VISIBILITY_PUBLIC
        }
        manager.createNotificationChannel(channel)
    }

    /// [slot] 0 or 1, alternating: each line is a NEW notification (shown
    /// at once), not an update of the previous one (shown late, or not at
    /// all), and the previous one is removed. No title: the band has one
    /// line of text, and it is the lyric's.
    private fun showScreenOffLine(text: String, slot: Int) {
        ensureScreenOffChannel()
        val open = PendingIntent.getActivity(
            this,
            SCREEN_OFF_LINE_ID,
            Intent(this, MainActivity::class.java)
                .addFlags(Intent.FLAG_ACTIVITY_SINGLE_TOP),
            PendingIntent.FLAG_UPDATE_CURRENT or PendingIntent.FLAG_IMMUTABLE,
        )
        val notification = NotificationCompat.Builder(this, SCREEN_OFF_CHANNEL)
            .setSmallIcon(R.drawable.ic_notification)
            .setContentTitle(text)
            .setPriority(NotificationCompat.PRIORITY_HIGH)
            .setVisibility(NotificationCompat.VISIBILITY_PUBLIC)
            .setSilent(false)
            .setOnlyAlertOnce(false)
            .setAutoCancel(true)
            // Gone by itself when nothing replaces it (pause, screen on).
            .setTimeoutAfter(15000)
            .setContentIntent(open)
            .build()
        val manager = getSystemService(Context.NOTIFICATION_SERVICE)
            as NotificationManager
        val id = SCREEN_OFF_LINE_ID + (slot and 1)
        try {
            manager.notify(id, notification)
            manager.cancel(SCREEN_OFF_LINE_ID + ((slot + 1) and 1))
        } catch (e: SecurityException) {
            // Notifications refused: nothing to show.
        }
    }

    /// Veille paroles : fires when the user unlocks the phone.
    private var unlockReceiver: android.content.BroadcastReceiver? = null

    private fun setShowOverLock(on: Boolean) {
        // Show-when-locked only, never turn-screen-on: the mode is always
        // started with the screen on, and turning it on would fight the
        // power button.
        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.O_MR1) {
            setShowWhenLocked(on)
        } else {
            @Suppress("DEPRECATION")
            val flag = WindowManager.LayoutParams.FLAG_SHOW_WHEN_LOCKED
            if (on) window.addFlags(flag) else window.clearFlags(flag)
        }
        // Keep-screen-on stays with ScreenAwake (counted, Dart side): the
        // lyrics pane may hold it too.
        if (on) registerUnlockReceiver() else unregisterUnlockReceiver()
    }

    private fun registerUnlockReceiver() {
        if (unlockReceiver != null) return
        val receiver = object : android.content.BroadcastReceiver() {
            override fun onReceive(context: Context?, intent: Intent?) {
                screenChannel?.invokeMethod("unlocked", null)
            }
        }
        unlockReceiver = receiver
        val filter = android.content.IntentFilter(Intent.ACTION_USER_PRESENT)
        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.TIRAMISU) {
            registerReceiver(receiver, filter, Context.RECEIVER_NOT_EXPORTED)
        } else {
            registerReceiver(receiver, filter)
        }
    }

    private fun unregisterUnlockReceiver() {
        val receiver = unlockReceiver ?: return
        unlockReceiver = null
        try {
            unregisterReceiver(receiver)
        } catch (e: IllegalArgumentException) {
            // Already gone.
        }
    }

    /// Records a crash on the Android side, which Dart structurally cannot see.
    ///
    /// The Dart handlers in `DebugLog.install` catch Flutter's errors and
    /// uncaught Dart exceptions. An uncaught exception on a Java thread is
    /// neither: the default handler kills the process, and the log — which is
    /// flushed to disk on a two-second debounce — loses whatever had not been
    /// written yet, along with any chance of recording the crash itself.
    ///
    /// So it is written here, synchronously, before the process goes away, and
    /// `NativeCrashReport.collect` picks it up on the next launch. `filesDir` is
    /// the app's own private storage, the same tree Dart's
    /// `getApplicationSupportDirectory` lives inside.
    ///
    /// Installé UNE fois par processus (garde statique) : chaque `onCreate`
    /// enveloppait le handler précédent, et la chaîne retenait les anciennes
    /// instances d'Activity. La lambda ne capture que le fichier de crash
    /// (via `applicationContext`, jamais l'Activity) : elle vit tant que le
    /// processus vit, elle ne doit retenir aucune Activity.
    ///
    /// The previous handler is always called afterwards. Swallowing it would
    /// leave a process that has already lost its state running as though nothing
    /// had happened, which is worse than the crash.
    private fun installCrashHandler() {
        if (!crashHandlerInstalled.compareAndSet(false, true)) return
        val previous = Thread.getDefaultUncaughtExceptionHandler()
        val crashFile = File(applicationContext.filesDir, NATIVE_CRASH_FILE)
        Thread.setDefaultUncaughtExceptionHandler { thread, error ->
            try {
                val text = StringWriter().also {
                    it.write("Thread : ${thread.name}\n")
                    error.printStackTrace(PrintWriter(it))
                }.toString()
                crashFile.writeText(text)
            } catch (_: Throwable) {
                // Nothing useful left to do: the process is going down either
                // way, and a failure here must not replace the real crash.
            }
            previous?.uncaughtException(thread, error)
        }
    }

    override fun configureFlutterEngine(flutterEngine: FlutterEngine) {
        super.configureFlutterEngine(flutterEngine)

        queueSharedAudio(intent)

        channel = MethodChannel(
            flutterEngine.dartExecutor.binaryMessenger,
            MEDIA_STORE_CHANNEL,
        )
        // Cold start from the batch-done notification: the tap intent carries
        // the extra, but onNewIntent never fires. Dart needs a moment to
        // install its handler, hence the first attempt at 1200 ms — and
        // retries after that (see batchReviewRetry): without a Dart handler
        // installed, the platform→Dart call is not buffered, it is lost.
        if (intent.getBooleanExtra("musync_open_batch", false)) {
            intent.removeExtra("musync_open_batch")
            batchReviewDelivered = false
            batchReviewAttempts = 0
            batchReviewHandler.postDelayed(batchReviewRetry, 1200)
        }

        // Home-screen widget: Dart pushes the playing track, the widget's
        // buttons call back. On this engine — the one audio_service keeps
        // with the playback — so the widget keeps working with the UI closed.
        WidgetBridge.attach(flutterEngine, this)

        // Keep-screen-on for the lyrics displays (player lyrics pane;
        // the floating bubble sets the same flag on its own overlay
        // window in the vendored overlay plugin). A window flag, not a
        // wakelock: no permission, and Android drops it with the window.
        screenChannel = MethodChannel(
            flutterEngine.dartExecutor.binaryMessenger,
            SCREEN_CHANNEL,
        )
        screenChannel!!.setMethodCallHandler { call, result ->
            when (call.method) {
                "setKeepScreenOn" -> {
                    val on = call.argument<Boolean>("on") ?: false
                    runOnUiThread {
                        if (on) {
                            window.addFlags(
                                WindowManager.LayoutParams.FLAG_KEEP_SCREEN_ON,
                            )
                        } else {
                            window.clearFlags(
                                WindowManager.LayoutParams.FLAG_KEEP_SCREEN_ON,
                            )
                        }
                    }
                    result.success(null)
                }
                // Veille paroles : la page s'affiche par-dessus l'écran
                // verrouillé (comme un réveil ou un appel), et le
                // déverrouillage est signalé à Dart pour la fermer.
                "setShowOverLock" -> {
                    val on = call.argument<Boolean>("on") ?: false
                    runOnUiThread { setShowOverLock(on) }
                    result.success(null)
                }
                // Paroles partout : l'écran éteint n'existe que sur les
                // téléphones à affichage permanent (Always On Display,
                // écrans AMOLED). Réglage AOSP (Pixel…) et Samsung ; null
                // quand le téléphone ne dit rien.
                "alwaysOnDisplay" -> {
                    val keys = listOf(
                        { Settings.Secure.getInt(contentResolver, "doze_always_on", -1) },
                        { Settings.System.getInt(contentResolver, "aod_mode", -1) },
                        { Settings.System.getInt(contentResolver, "aod_show_state", -1) },
                    )
                    val values = keys.map { read ->
                        try { read() } catch (e: Exception) { -1 }
                    }
                    result.success(
                        when {
                            values.any { it == 1 } -> true
                            values.any { it == 0 } -> false
                            else -> null
                        },
                    )
                }
                // Paroles sur l'écran éteint : la ligne en notification
                // contextuelle — le téléphone n'allume que sa bande en haut
                // (Samsung : Edge lighting), le reste de l'écran reste noir.
                "showScreenOffLine" -> {
                    showScreenOffLine(
                        call.argument<String>("text") ?: "",
                        call.argument<Int>("slot") ?: 0,
                    )
                    result.success(null)
                }
                "cancelScreenOffLine" -> {
                    val manager = getSystemService(Context.NOTIFICATION_SERVICE)
                        as NotificationManager
                    manager.cancel(SCREEN_OFF_LINE_ID)
                    manager.cancel(SCREEN_OFF_LINE_ID + 1)
                    result.success(null)
                }
                "isInteractive" -> {
                    val power = getSystemService(Context.POWER_SERVICE)
                        as android.os.PowerManager
                    result.success(power.isInteractive)
                }
                "isSamsung" -> result.success(
                    Build.MANUFACTURER.equals("samsung", ignoreCase = true),
                )
                // La page du canal : c'est là que Samsung (et Android)
                // autorise la notification contextuelle.
                "openScreenOffSettings" -> {
                    ensureScreenOffChannel()
                    try {
                        startActivity(
                            Intent(Settings.ACTION_CHANNEL_NOTIFICATION_SETTINGS)
                                .putExtra(Settings.EXTRA_APP_PACKAGE, packageName)
                                .putExtra(Settings.EXTRA_CHANNEL_ID, SCREEN_OFF_CHANNEL)
                                .addFlags(Intent.FLAG_ACTIVITY_NEW_TASK),
                        )
                        result.success(true)
                    } catch (e: Exception) {
                        result.success(false)
                    }
                }
                "isLocked" -> {
                    val keyguard = getSystemService(Context.KEYGUARD_SERVICE)
                        as android.app.KeyguardManager
                    result.success(keyguard.isKeyguardLocked)
                }
                // Depuis la notification : ramène Musync devant, par-dessus
                // le verrouillage s'il le faut (setShowOverLock d'abord).
                "bringToFront" -> {
                    runOnUiThread {
                        try {
                            startActivity(
                                Intent(this, MainActivity::class.java).addFlags(
                                    Intent.FLAG_ACTIVITY_REORDER_TO_FRONT or
                                        Intent.FLAG_ACTIVITY_NEW_TASK,
                                ),
                            )
                        } catch (e: Exception) {
                            // Lancement refusé (arrière-plan) : rien de plus.
                        }
                    }
                    result.success(null)
                }
                else -> result.notImplemented()
            }
        }

        registerScreenStateReceiver()

        schedulerChannel = MethodChannel(
            flutterEngine.dartExecutor.binaryMessenger,
            SCHEDULER_CHANNEL,
        )
        schedulerChannel!!.setMethodCallHandler { call, result ->
            when (call.method) {
                "scheduleAlarm" -> {
                    val id = call.argument<String>("id")
                    val trigger =
                        (call.argument<Number>("triggerAtMillis"))?.toLong()
                    val daily = call.argument<Boolean>("daily") ?: false
                    if (id == null || trigger == null) {
                        result.error("bad-args", "id/triggerAtMillis requis", null)
                    } else {
                        schedulerPrefs().edit()
                            .putString("label_$id", call.argument<String>("label") ?: id)
                            .apply()
                        if (armAlarm(id, trigger, daily)) result.success(null)
                        else result.error(
                            "no-exact-alarm",
                            "SCHEDULE_EXACT_ALARM non accordée", null,
                        )
                    }
                }
                "cancelAlarm" -> {
                    val id = call.argument<String>("id")
                    if (id == null) {
                        result.error("bad-args", "id requis", null)
                    } else {
                        disarmAlarm(id)
                        result.success(null)
                    }
                }
                "syncAlarms" -> {
                    @Suppress("UNCHECKED_CAST")
                    val alarms =
                        call.argument<List<Map<String, Any?>>>("alarms")
                            ?: emptyList()
                    val wanted =
                        alarms.mapNotNull { it["id"] as? String }.toSet()
                    val prefs = schedulerPrefs()
                    for (key in prefs.all.keys) {
                        if (!key.startsWith("trigger_")) continue
                        val id = key.removePrefix("trigger_")
                        if (id !in wanted) disarmAlarm(id)
                    }
                    var allArmed = true
                    for (alarm in alarms) {
                        val id = alarm["id"] as? String ?: continue
                        val trigger =
                            (alarm["triggerAtMillis"] as? Number)?.toLong()
                                ?: continue
                        val daily = alarm["daily"] as? Boolean ?: false
                        prefs.edit()
                            .putString("label_$id", alarm["label"] as? String ?: id)
                            .apply()
                        if (!armAlarm(id, trigger, daily)) allArmed = false
                    }
                    if (allArmed) result.success(null)
                    else result.error(
                        "no-exact-alarm",
                        "SCHEDULE_EXACT_ALARM non accordée", null,
                    )
                }
                "canScheduleExactAlarms" -> {
                    val alarmManager =
                        getSystemService(ALARM_SERVICE) as AlarmManager
                    result.success(
                        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.S) {
                            alarmManager.canScheduleExactAlarms()
                        } else {
                            true
                        },
                    )
                }
                "openExactAlarmSettings" -> {
                    // Écran système « Alarmes et rappels » pour Musync. Sur les
                    // ROMs qui n'ont pas cet écran, repli sur la fiche app —
                    // vérifié lui aussi par resolveActivity, sinon le repli
                    // n'est qu'une promesse. Le startActivity est dans le
                    // try : sur une ROM exotique sans aucun des deux écrans,
                    // il lèverait ActivityNotFoundException.
                    // Pas de FLAG_ACTIVITY_NEW_TASK : on est déjà dans une
                    // Activity, il est superflu ici.
                    val fallback = Intent(
                        Settings.ACTION_APPLICATION_DETAILS_SETTINGS,
                    ).apply {
                        data = Uri.parse("package:$packageName")
                    }
                    val intent = try {
                        val primary = Intent(
                            Settings.ACTION_REQUEST_SCHEDULE_EXACT_ALARM,
                        ).apply {
                            data = Uri.parse("package:$packageName")
                        }
                        when {
                            primary.resolveActivity(packageManager) != null ->
                                primary
                            fallback.resolveActivity(packageManager) != null ->
                                fallback
                            else -> primary
                        }
                    } catch (_: Exception) {
                        fallback
                    }
                    try {
                        startActivity(intent)
                        result.success(null)
                    } catch (_: Exception) {
                        result.error(
                            "no-settings",
                            "Impossible d'ouvrir les réglages d'alarmes.",
                            null,
                        )
                    }
                }
                "takeScheduledAction" -> {
                    result.success(pendingScheduledActionIds.removeFirstOrNull())
                }
                else -> result.notImplemented()
            }
        }

        channel!!.setMethodCallHandler { call, result ->
                when (call.method) {
                    "rescan" -> rescan(call.argument<String>("path"), result)
                    "sdkInt" -> result.success(android.os.Build.VERSION.SDK_INT)
                    "requestWriteAccess" -> requestWriteAccess(
                        (call.argument<Number>("mediaStoreId"))?.toLong(),
                        call.argument<String>("path"),
                        result,
                    )
                    "shareAudio" -> shareAudio(
                        (call.argument<Number>("mediaStoreId"))?.toLong(),
                        call.argument<String>("title"),
                        call.argument<String>("targetPackage"),
                        result,
                    )
                    "isWifiConnected" -> {
                        // ACCESS_NETWORK_STATE is a normal permission:
                        // granted at install, no runtime prompt.
                        val cm = getSystemService(Context.CONNECTIVITY_SERVICE)
                            as ConnectivityManager
                        val capabilities = cm.activeNetwork?.let(cm::getNetworkCapabilities)
                        result.success(
                            capabilities?.hasTransport(NetworkCapabilities.TRANSPORT_WIFI) == true,
                        )
                    }
                    "takeSharedAudio" -> {
                        // Draining is deliberate: a share is a one-shot event,
                        // and re-serving it would reopen the editor on every
                        // resume.
                        result.success(mapOf(
                            "paths" to pendingSharedAudio.toList(),
                            "dropped" to pendingSharedDropped
                        ))
                        pendingSharedAudio.clear()
                        pendingSharedDropped = 0
                    }
                    "moveTaskToBack" -> {
                        // false: move the whole task back even when this
                        // activity is the task root (the usual case). With
                        // true the call is a silent no-op on the root and
                        // the app would stay in the foreground.
                        moveTaskToBack(false)
                        result.success(null)
                    }
                    "showNotification" -> {
                        showBatchNotification(
                            call.argument<String>("title") ?: "Musync",
                            call.argument<String>("body") ?: "",
                            result,
                        )
                    }
                    else -> result.notImplemented()
                }
        }
    }

    /// A share arriving while Musync is already running.
    ///
    /// `launchMode="singleTask"` routes it here instead of starting a second
    /// copy. Dart is then *told*, rather than left to work out when to ask:
    /// the first version relied on the app-lifecycle callback firing, which it
    /// does not reliably do when the activity was already in the foreground —
    /// so a share into a running Musync simply vanished.
    override fun onNewIntent(intent: Intent) {
        super.onNewIntent(intent)
        setIntent(intent)

        if (intent.getBooleanExtra("musync_open_batch", false)) {
            intent.removeExtra("musync_open_batch")
            runOnUiThread { channel?.invokeMethod("openBatchReview", null) }
        }

        handleScheduledActionIntent(intent)

        val before = pendingSharedAudio.size
        queueSharedAudio(intent)
        if (pendingSharedAudio.size > before) {
            runOnUiThread { channel?.invokeMethod("sharedAudioArrived", null) }
        }
    }

    /// Hands the track to another app through the system share sheet.
    ///
    /// Sends MediaStore's own content URI rather than a file path. A `file://`
    /// URI has been illegal to share since Android 7 — it raises
    /// FileUriExposedException — and the usual answer, a FileProvider, would
    /// mean declaring one and granting it the whole filesystem. None of that is
    /// needed here: the track is already indexed, so it already has a content
    /// URI that the receiving app can read with the audio permission it holds
    /// anyway.
    private fun shareAudio(
        mediaStoreId: Long?,
        title: String?,
        targetPackage: String?,
        result: MethodChannel.Result,
    ) {
        if (mediaStoreId == null || mediaStoreId <= 0) {
            result.error("no_id", "A MediaStore id is required.", null)
            return
        }

        val uri = ContentUris.withAppendedId(
            MediaStore.Audio.Media.EXTERNAL_CONTENT_URI,
            mediaStoreId,
        )

        // ACTION_VIEW when a package is named, ACTION_SEND otherwise.
        //
        // The two are not interchangeable, and that is why Musicolet never
        // appeared in the share sheet: SEND needs the receiving app to declare a
        // share receiver, which a music player has no reason to do. VIEW is what
        // a file manager uses for "open with", and it is the filter Musicolet
        // does declare. Naming the package skips the chooser entirely, which is
        // the point — the loop this app exists for is "write the lyrics, then
        // look at them in Musicolet", and a chooser in the middle of it is one
        // tap of pure friction.
        val intent = if (targetPackage.isNullOrEmpty()) {
            Intent(Intent.ACTION_SEND).apply {
                type = "audio/*"
                putExtra(Intent.EXTRA_STREAM, uri)
                if (!title.isNullOrEmpty()) putExtra(Intent.EXTRA_SUBJECT, title)
                addFlags(Intent.FLAG_GRANT_READ_URI_PERMISSION)
            }
        } else {
            Intent(Intent.ACTION_VIEW).apply {
                setDataAndType(uri, "audio/*")
                setPackage(targetPackage)
                // Without this the receiving app gets a URI it is not allowed
                // to open, which reads to the user as "nothing happened".
                addFlags(Intent.FLAG_GRANT_READ_URI_PERMISSION)
            }
        }

        try {
            startActivity(
                if (targetPackage.isNullOrEmpty()) {
                    Intent.createChooser(intent, title ?: "Partager")
                } else {
                    intent
                }
            )
            result.success(true)
        } catch (e: android.content.ActivityNotFoundException) {
            // Told apart from a general failure: "Musicolet is not installed"
            // is something the user can act on, "share failed" is not.
            result.error("not_installed", targetPackage, null)
        } catch (e: Exception) {
            result.error("share_failed", e.message, null)
        }
    }

    private fun queueSharedAudio(intent: Intent?) {
        if (intent == null) return

        val uris: List<Uri> = when (intent.action) {
            Intent.ACTION_SEND ->
                // A buggy sender can put something else than a Uri in
                // EXTRA_STREAM (a String, …). The unchecked cast inside
                // getParcelableExtra must not crash Musync on receive.
                // API 33+ : l'overload générique est déprécié, la classe
                // doit être explicite — comme getParcelableArrayListCompat
                // ci-dessous.
                try {
                    val uri = if (android.os.Build.VERSION.SDK_INT >= 33) {
                        intent.getParcelableExtra(
                            Intent.EXTRA_STREAM, Uri::class.java,
                        )
                    } else {
                        @Suppress("DEPRECATION")
                        intent.getParcelableExtra<Uri>(Intent.EXTRA_STREAM)
                    }
                    listOfNotNull(uri)
                } catch (_: Exception) {
                    emptyList()
                }
            Intent.ACTION_SEND_MULTIPLE ->
                // Some senders put several files in ClipData instead of
                // EXTRA_STREAM; take both — the dedup below collapses overlaps.
                getParcelableArrayListCompat(intent, Intent.EXTRA_STREAM) +
                    getClipDataUris(intent)
            Intent.ACTION_VIEW ->
                // VIEW can carry multiple items via ClipData (e.g. file managers
                // sharing several files with "open with").
                listOfNotNull(intent.data) + getClipDataUris(intent)
            else -> emptyList()
        }

        var resolved = 0
        var dropped = 0
        for (uri in uris) {
            val path = resolveToFilePath(uri)
            when {
                path == null -> dropped++
                !pendingSharedAudio.contains(path) -> {
                    pendingSharedAudio.add(path)
                    resolved++
                }
                // else: same file shared twice before Dart drained the queue.
                // Already pending — neither a success nor a drop.
            }
        }
        // Track how many were dropped so Dart can tell the user.
        pendingSharedDropped += dropped
    }

    /// API 33+ deprecated the generic getParcelableArrayListExtra; the new
    /// overload needs the class explicitly. This handles both.
    private fun getParcelableArrayListCompat(intent: Intent, name: String): List<Uri> {
        return try {
            if (android.os.Build.VERSION.SDK_INT >= 33) {
                intent.getParcelableArrayListExtra(name, Uri::class.java) ?: emptyList()
            } else {
                @Suppress("DEPRECATION")
                intent.getParcelableArrayListExtra<Uri>(name) ?: emptyList()
            }
        } catch (_: Exception) {
            // Some apps put non-Uri parcelables in EXTRA_STREAM; ignore them
            // rather than crashing the share.
            emptyList()
        }
    }

    /// Extracts URIs from ClipData (used by VIEW intents with multiple items).
    private fun getClipDataUris(intent: Intent): List<Uri> {
        val clip = intent.clipData ?: return emptyList()
        return (0 until clip.itemCount).mapNotNull { clip.getItemAt(it)?.uri }
    }

    /// Turns a shared URI into a path `dart:io` can open, or null.
    ///
    /// Musync edits tags in place, so a stream it cannot reach as a real file
    /// is of no use — copying it somewhere would produce a tagged duplicate the
    /// user never asked for. Returning null lets Dart say so plainly instead.
    private fun resolveToFilePath(uri: Uri): String? {
        if (uri.scheme == "file") {
            return uri.path?.takeIf { File(it).exists() }
        }
        if (uri.scheme != "content") return null

        // MediaColumns.DATA is deprecated because scoped storage usually makes
        // it useless. Musync holds MANAGE_EXTERNAL_STORAGE precisely so that it
        // stays usable — see PermissionService.requestWriteAccess.
        return try {
            contentResolver.query(
                uri,
                arrayOf(MediaStore.MediaColumns.DATA),
                null,
                null,
                null,
            )?.use { cursor ->
                val column = cursor.getColumnIndex(MediaStore.MediaColumns.DATA)
                if (column >= 0 && cursor.moveToFirst()) {
                    cursor.getString(column)?.takeIf { File(it).exists() }
                } else {
                    null
                }
            }
        } catch (_: SecurityException) {
            // A provider that won't grant us a look. Nothing to do but decline.
            null
        } catch (_: IllegalArgumentException) {
            // A malformed URI from a buggy sender. Decline, don't crash.
            null
        } catch (_: UnsupportedOperationException) {
            // An exotic provider that refuses query() outright.
            // Decline, don't crash.
            null
        }
    }

    /// Re-indexes a file whose bytes Musync just rewrote.
    ///
    /// Embedding lyrics replaces the track through a temp file and a `rename`,
    /// which is atomic but hands the path a *new inode*. MediaStore keeps
    /// serving the old row until something tells it otherwise, so players that
    /// read the library through MediaStore — Musicolet among them — end up
    /// pointing at a file that no longer exists: the track goes silent, the
    /// player crash-loops, and the entry vanishes and returns once Android
    /// eventually rescans on its own. Players that walk the filesystem instead,
    /// like VLC, never notice. Hence this call, right after every write.
    /// Shows a simple notification, e.g. when a batch lyrics search finishes
    /// while the user left the batch screen. Tapping it reopens Musync.
    private fun showBatchNotification(
        title: String,
        body: String,
        result: MethodChannel.Result,
    ) {
        try {
            val manager =
                getSystemService(Context.NOTIFICATION_SERVICE) as NotificationManager
            val channelId = "musync_batch"
            if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.O) {
                manager.createNotificationChannel(
                    NotificationChannel(
                        channelId,
                        "Recherche par lot",
                        NotificationManager.IMPORTANCE_DEFAULT,
                    ),
                )
            }
            val openIntent = packageManager.getLaunchIntentForPackage(packageName)
            if (openIntent == null) {
                // `getLaunchIntentForPackage` rend null quand le package n'a
                // pas d'activité de lancement : passé tel quel à
                // `PendingIntent.getActivity` (paramètre non-null), c'était
                // une NPE rattrapée seulement par le try englobant.
                result.error("NOTIFY_FAILED", "Intent de lancement introuvable.", null)
                return
            }
            // Tapping the notification must land on the batch review screen,
            // not just reopen the app wherever it was.
            openIntent.putExtra("musync_open_batch", true)
            // Its own request code: the launcher intent filterEquals the
            // widget's « open the app » one and the alarm clock's show
            // intent, so on a shared code each FLAG_UPDATE_CURRENT
            // refresh of theirs would strip this extra — and the tap would
            // open the library instead of the batch review.
            val pending = PendingIntent.getActivity(
                this,
                BATCH_NOTIFICATION_REQUEST_CODE,
                openIntent,
                PendingIntent.FLAG_UPDATE_CURRENT or PendingIntent.FLAG_IMMUTABLE,
            )
            val notification = NotificationCompat.Builder(this, channelId)
                .setSmallIcon(android.R.drawable.ic_dialog_info)
                .setContentTitle(title)
                .setContentText(body)
                .setContentIntent(pending)
                .setAutoCancel(true)
                .build()
            manager.notify(1001, notification)
            result.success(null)
        } catch (e: Exception) {
            result.error("NOTIFY_FAILED", e.message, null)
        }
    }

    /// Asks Android for permission to modify a media file, the way Musicolet
    /// does before writing tags.
    ///
    /// On Android 11+ (API 30+) this shows the system dialog "Allow Musync to
    /// modify this file?". The answer arrives in [onActivityResult]: true
    /// when the user allowed, false when they refused. A refusal is not an
    /// error — Dart aborts the save silently.
    ///
    /// Below API 30 there is no such request ([MediaStore.createWriteRequest]
    /// does not exist) and plain file access applies, so it answers true
    /// straight away. A track MediaStore doesn't index has no URI the system
    /// could grant write access for, so that answers false — Dart aborts the
    /// save instead of writing without authorisation and failing later.
    private fun requestWriteAccess(
        mediaStoreId: Long?,
        path: String?,
        result: MethodChannel.Result,
    ) {
        if (Build.VERSION.SDK_INT < Build.VERSION_CODES.R) {
            result.success(true)
            return
        }
        val uri = resolveMediaUri(mediaStoreId, path)
        if (uri == null) {
            result.success(false)
            return
        }
        if (pendingWriteAccessResult != null) {
            result.error("busy", "A write-access request is already pending.", null)
            return
        }
        try {
            val request = MediaStore.createWriteRequest(contentResolver, listOf(uri))
            pendingWriteAccessResult = result
            startIntentSenderForResult(
                request.intentSender, WRITE_ACCESS_REQUEST_CODE,
                null, 0, 0, 0,
            )
        } catch (e: Exception) {
            // Clear the pending slot: leaving it set makes every later
            // request answer "busy" until the process restarts.
            pendingWriteAccessResult = null
            result.success(false)
        }
    }

    /// The MediaStore content URI of a track: from its audio id, falling back
    /// to a lookup by file path, or null when MediaStore doesn't index it.
    private fun resolveMediaUri(mediaStoreId: Long?, path: String?): Uri? {
        if (mediaStoreId != null && mediaStoreId > 0) {
            val uri = ContentUris.withAppendedId(
                MediaStore.Audio.Media.EXTERNAL_CONTENT_URI,
                mediaStoreId,
            )
            try {
                contentResolver.query(
                    uri,
                    arrayOf(MediaStore.Audio.Media._ID),
                    null, null, null,
                )?.use { if (it.moveToFirst()) return uri }
            } catch (_: Exception) {
                // Fall through to the path lookup.
            }
        }
        if (path.isNullOrEmpty()) return null
        // Depuis API 30, MediaStore résout lui-même le chemin en content://
        // (`getMediaUri`) : la colonne DATA, dépréciée en API 29, n'est plus
        // consultée — sur les ROMs où elle n'est pas renseignée, la recherche
        // par DATA rendait null et `requestWriteAccess` répondait true.
        // `getMediaUri` rend null quand le fichier n'est pas indexé : on
        // échoue proprement au lieu de répondre sans autorisation.
        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.R) {
            return try {
                MediaStore.getMediaUri(this, Uri.fromFile(File(path)))
            } catch (_: Exception) {
                null
            }
        }
        @Suppress("DEPRECATION")
        return try {
            contentResolver.query(
                MediaStore.Audio.Media.EXTERNAL_CONTENT_URI,
                arrayOf(MediaStore.Audio.Media._ID),
                "${MediaStore.MediaColumns.DATA} = ?",
                arrayOf(path),
                null,
            )?.use { cursor ->
                if (cursor.moveToFirst()) {
                    ContentUris.withAppendedId(
                        MediaStore.Audio.Media.EXTERNAL_CONTENT_URI,
                        cursor.getLong(0),
                    )
                } else {
                    null
                }
            }
        } catch (_: Exception) {
            null
        }
    }

    private fun rescan(path: String?, result: MethodChannel.Result) {
        if (path.isNullOrEmpty()) {
            result.error("no_path", "A file path is required.", null)
            return
        }

        // The callback lands on a binder thread, whereas a MethodChannel result
        // has to be answered on the main thread — and exactly once. It also
        // isn't guaranteed to fire at all for a path the scanner can't read, so
        // the Dart side puts a timeout around this.
        val answered = AtomicBoolean(false)
        MediaScannerConnection.scanFile(applicationContext, arrayOf(path), null) { _, uri ->
            if (answered.compareAndSet(false, true)) {
                runOnUiThread { result.success(uri?.toString()) }
            }
        }
    }

    /// Alarmes exactes des automatisations, via `AlarmManager.setAlarmClock`.
    ///
    /// Pourquoi setAlarmClock et pas setExactAndAllowWhileIdle (documenté aussi
    /// côté Dart dans `scheduler_bridge.dart`) : ponctuel même en Doze,
    /// et le PendingIntent « activity » est le motif canonique des réveils —
    /// le système laisse ouvrir l'app depuis l'arrière-plan. Coût assumé :
    /// l'icône de réveil reste visible tant qu'une automatisation est armée.
    ///
    /// Dart est la source de vérité : chaque changement (et chaque démarrage)
    /// appelle `syncAlarms`, le natif ne fait que réarmer son miroir
    /// (SharedPreferences `musync_scheduler`, relu par [BootReceiver]).
    private fun schedulerPrefs() =
        getSharedPreferences(SCHEDULER_PREFS, Context.MODE_PRIVATE)

    /// Request code stable par id d'action. Le hashCode String de Dart n'est
    /// pas stable entre deux démarrages, d'où ce compteur `next_rc` : sans
    /// stabilité, `cancel` raterait son PendingIntent après un reboot.
    private fun requestCodeFor(id: String): Int {
        val prefs = schedulerPrefs()
        val existing = prefs.getInt("rc_$id", 0)
        if (existing != 0) return existing
        val next = prefs.getInt("next_rc", 1)
        prefs.edit().putInt("rc_$id", next).putInt("next_rc", next + 1).apply()
        return next
    }

    private fun alarmIntent(id: String): Intent =
        Intent(this, MainActivity::class.java).apply {
            action = SCHEDULED_ACTION
            putExtra(EXTRA_SCHEDULED_ACTION_ID, id)
        }

    /// Arme l'alarme [id]. Rend false (sans lever) quand
    /// SCHEDULE_EXACT_ALARM manque : depuis Android 12, setAlarmClock la
    /// refuse malgré le javadoc — constaté sur appareil le 2026-10-14.
    private fun armAlarm(id: String, triggerAtMillis: Long, daily: Boolean): Boolean {
        val alarmManager = getSystemService(ALARM_SERVICE) as AlarmManager
        val pending = PendingIntent.getActivity(
            this, requestCodeFor(id), alarmIntent(id),
            PendingIntent.FLAG_UPDATE_CURRENT or PendingIntent.FLAG_IMMUTABLE,
        )
        // Intent affiché à côté de l'icône de réveil ; null autorisé.
        val showIntent = packageManager.getLaunchIntentForPackage(packageName)
        val showPending = showIntent?.let {
            PendingIntent.getActivity(this, 0, it, PendingIntent.FLAG_IMMUTABLE)
        }
        return try {
            alarmManager.setAlarmClock(
                AlarmManager.AlarmClockInfo(triggerAtMillis, showPending), pending,
            )
            // Miroir écrit SEULEMENT après succès : en cas de
            // SecurityException (SCHEDULE_EXACT_ALARM manquante), le miroir
            // ne doit pas prétendre que l'alarme est armée — BootReceiver
            // et syncAlarms le reliraient comme telle.
            schedulerPrefs().edit()
                .putLong("trigger_$id", triggerAtMillis)
                .putBoolean("daily_$id", daily)
                .apply()
            true
        } catch (_: SecurityException) {
            false
        }
    }

    private fun disarmAlarm(id: String) {
        val prefs = schedulerPrefs()
        val rc = prefs.getInt("rc_$id", 0)
        if (rc != 0) {
            val alarmManager = getSystemService(ALARM_SERVICE) as AlarmManager
            val pending = PendingIntent.getActivity(
                this, rc, alarmIntent(id),
                PendingIntent.FLAG_UPDATE_CURRENT or PendingIntent.FLAG_IMMUTABLE,
            )
            alarmManager.cancel(pending)
            pending.cancel()
        }
        prefs.edit()
            .remove("rc_$id").remove("trigger_$id")
            .remove("label_$id").remove("daily_$id")
            .apply()
    }

    /// L'alarme a sonné : l'id attend que Dart le draine. Si le moteur est
    /// déjà prêt (app ouverte), on le prévient tout de suite ; sinon
    /// `AutomationRunner.init()` drainera au démarrage. File FIFO : une
    /// deuxième alarme n'écrase plus la première en attente.
    private fun queueScheduledAction(id: String) {
        pendingScheduledActionIds.addLast(id)
        schedulerChannel?.invokeMethod("scheduledActionFired", null)
    }

    /// Seule l'alarme posée par Musync porte cette action (`alarmIntent`
    /// et `BootReceiver`). L'activité est exportée (launcher) : sans ce
    /// test, n'importe quelle app pouvait déclencher une automatisation
    /// existante et activée en envoyant un intent explicite avec l'extra
    /// — la recherche d'id côté Dart (`runFired`) ne bloque que les ids
    /// inconnus ou désactivés, pas un déclenchement hors horaire.
    ///
    /// Pas de vérification d'émetteur possible ici : un intent d'activité
    /// ne porte pas d'identité d'appelant fiable (`callingActivity` n'est
    /// renseigné que pour `startActivityForResult`, pas pour une alarme
    /// `AlarmManager`). Un jeton partagé exigerait de toucher
    /// `BootReceiver`, qui reconstruit l'intent d'alarme au boot.
    private fun handleScheduledActionIntent(intent: Intent?) {
        if (intent?.action != SCHEDULED_ACTION) return
        val id = intent.getStringExtra(EXTRA_SCHEDULED_ACTION_ID) ?: return
        intent.removeExtra(EXTRA_SCHEDULED_ACTION_ID)
        queueScheduledAction(id)
    }

    companion object {
        // Identifiant stable réservé au dialogue d'autorisation MediaStore.
        private const val WRITE_ACCESS_REQUEST_CODE = 0x4D53

        /// PendingIntent de la notification « recherche terminée ». Distinct
        /// de 0 (montre du réveil) et du code « ouvrir l'app » du widget :
        /// les trois portent le même intent de lancement au sens de
        /// filterEquals, et un code partagé partage aussi les extras.
        private const val BATCH_NOTIFICATION_REQUEST_CODE = 0x4D42

        const val MEDIA_STORE_CHANNEL = "com.atamsphrow.musync/media_store"

        const val SCHEDULER_CHANNEL = "com.atamsphrow.musync/scheduler"

        const val SCREEN_CHANNEL = "com.atamsphrow.musync/screen"
        const val SCREEN_OFF_CHANNEL = "musync_screen_off_lyrics"
        const val SCREEN_OFF_LINE_ID = 4242

        /// Miroir natif des automatisations, relu par [BootReceiver] au boot.
        /// Clés par action : `rc_<id>`, `trigger_<id>`, `label_<id>`,
        /// `daily_<id>` ; plus le compteur `next_rc`.
        const val SCHEDULER_PREFS = "musync_scheduler"

        /// Action de l'intent qu'une alarme setAlarmClock envoie pour ouvrir
        /// l'app, et son extra (l'id de l'action à exécuter).
        const val SCHEDULED_ACTION = "com.atamsphrow.musync.SCHEDULED_ACTION"
        const val EXTRA_SCHEDULED_ACTION_ID = "musync_scheduled_action"

        /// Le canal Dart des automatisations, posé dans
        /// [configureFlutterEngine]. [MusyncApp] s'en sert pour remonter le
        /// branchement des écouteurs (`headphonesConnected`) ; peut être null
        /// si le moteur n'est pas encore prêt — l'événement est alors perdu
        /// sans bruit, Dart réarme de toute façon à chaque démarrage.
        var schedulerChannel: MethodChannel? = null

        /// Pending result for the system write-access dialog, answered in
        /// [onActivityResult].
        ///
        /// Static, pas un champ d'instance : une recréation d'Activity
        /// (« ne pas conserver les activités », destruction système — la
        /// rotation est exclue par le manifeste) donne une nouvelle instance
        /// au champ null, et le Future Dart restait sans réponse. Un
        /// `MethodChannel.Result` n'est pas Parcelable : `onSaveInstanceState`
        /// ne peut pas le porter ; le statique survit à la recréation dans
        /// le même processus — et une mort du processus tue aussi Dart, il
        /// n'y a alors plus de Future à répondre.
        var pendingWriteAccessResult: MethodChannel.Result? = null

        /// Garde d'installation du crash handler (un seul par processus).
        val crashHandlerInstalled = AtomicBoolean(false)

        /// Must match `NativeCrashReport.fileName` on the Dart side.
        const val NATIVE_CRASH_FILE = "native_crash.txt"
    }
}
