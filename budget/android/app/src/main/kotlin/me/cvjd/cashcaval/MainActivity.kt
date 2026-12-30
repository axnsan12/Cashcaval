package me.cvjd.cashcaval

import android.content.Intent
import android.content.res.Configuration
import android.graphics.Color
import android.os.Build
import android.os.Bundle
import android.view.View
import android.view.ViewGroup
import android.view.WindowInsetsController
import io.flutter.embedding.android.FlutterFragmentActivity
import io.flutter.embedding.android.FlutterView
import io.flutter.embedding.engine.FlutterEngine
import io.flutter.plugin.common.BinaryMessenger

class MainActivity: FlutterFragmentActivity() {
    private var drivePicker: DrivePicker? = null
    private var scheduledAlarms: ScheduledAlarms? = null
    private var notifications: CashcavalNotifications? = null
    private var keystore: KeystoreSigner? = null
    private var backgroundSchedule: CashcavalBackgroundSchedule? = null
    private var cashewApp: CashewApp? = null
    private var diagnosticsMail: DiagnosticsMail? = null
    private var scrollCapture: ScrollCapture? = null
    private var scanBridge: CashcavalScanBridge? = null
    private var accessibilityTree: AccessibilityTree? = null
    private var appRestart: AppRestart? = null
    private var localNetworkAccess: LocalNetworkAccess? = null
    private var wifiWatch: WifiWatch? = null
    private var syncLock: SyncLock? = null
    private var openFile: OpenFile? = null
    private var userFolders: UserFolders? = null
    private var messenger: BinaryMessenger? = null

    // From Android 15 the system forces dark navigation icons on a window that starts with a light
    // background, whatever the app asks for. Setting a navigation bar colour ends that. The colour and
    // the icons set here fit the splash screen, and hold until Flutter sets the app's own style.
    @Suppress("DEPRECATION")
    override fun onCreate(savedInstanceState: Bundle?) {
        super.onCreate(savedInstanceState)
        // A restored activity still has the intent that first started it.
        if (savedInstanceState == null) SharedFiles.receive(this, intent)
        if (Build.VERSION.SDK_INT < Build.VERSION_CODES.VANILLA_ICE_CREAM) return
        val night = resources.configuration.uiMode and Configuration.UI_MODE_NIGHT_MASK ==
            Configuration.UI_MODE_NIGHT_YES
        window.navigationBarColor = if (night) Color.BLACK else Color.WHITE
        val lightBar = WindowInsetsController.APPEARANCE_LIGHT_NAVIGATION_BARS
        window.insetsController?.setSystemBarsAppearance(if (night) 0 else lightBar, lightBar)
    }

    override fun onNewIntent(intent: Intent) {
        super.onNewIntent(intent)
        SharedFiles.receive(this, intent)
    }

    override fun configureFlutterEngine(flutterEngine: FlutterEngine) {
        super.configureFlutterEngine(flutterEngine)
        AutomationQueue.attach(this, flutterEngine.dartExecutor.binaryMessenger)
        SharedFiles.attach(this, flutterEngine.dartExecutor.binaryMessenger)
        drivePicker = DrivePicker(this, flutterEngine.dartExecutor.binaryMessenger)
        cashewApp = CashewApp(this, flutterEngine.dartExecutor.binaryMessenger)
        diagnosticsMail = DiagnosticsMail(this, flutterEngine.dartExecutor.binaryMessenger)
        scheduledAlarms = ScheduledAlarms(this, flutterEngine.dartExecutor.binaryMessenger)
        notifications = CashcavalNotifications(this, flutterEngine.dartExecutor.binaryMessenger, withEvents = true)
        keystore = KeystoreSigner(this, flutterEngine.dartExecutor.binaryMessenger)
        backgroundSchedule = CashcavalBackgroundSchedule(this, flutterEngine.dartExecutor.binaryMessenger)
        scanBridge = CashcavalScanBridge(this, flutterEngine.dartExecutor.binaryMessenger)
        accessibilityTree = AccessibilityTree(
            this, flutterEngine.accessibilityChannel, flutterEngine.dartExecutor.binaryMessenger)
        appRestart = AppRestart(this, flutterEngine.dartExecutor.binaryMessenger)
        localNetworkAccess = LocalNetworkAccess(this, flutterEngine.dartExecutor.binaryMessenger)
        wifiWatch = WifiWatch(this, flutterEngine.dartExecutor.binaryMessenger)
        syncLock = SyncLock(flutterEngine.dartExecutor.binaryMessenger)
        openFile = OpenFile(this, flutterEngine.dartExecutor.binaryMessenger)
        userFolders = UserFolders(this, flutterEngine.dartExecutor.binaryMessenger)
        messenger = flutterEngine.dartExecutor.binaryMessenger
        // The UI's Dart isolate lives as long as this engine, also while the activity is stopped, and
        // it drains the queue itself. Background jobs leave the database alone meanwhile.
        CashcavalBackground.uiActive = true
    }

    override fun cleanUpFlutterEngine(flutterEngine: FlutterEngine) {
        AutomationQueue.detach(flutterEngine.dartExecutor.binaryMessenger)
        SharedFiles.detach(flutterEngine.dartExecutor.binaryMessenger)
        drivePicker?.detach()
        drivePicker = null
        cashewApp?.detach()
        cashewApp = null
        diagnosticsMail?.detach()
        diagnosticsMail = null
        scheduledAlarms?.detach()
        scheduledAlarms = null
        notifications?.detach()
        notifications = null
        keystore?.detach()
        keystore = null
        backgroundSchedule?.detach()
        backgroundSchedule = null
        scanBridge?.detach()
        scanBridge = null
        accessibilityTree?.detach()
        accessibilityTree = null
        appRestart?.detach()
        appRestart = null
        localNetworkAccess?.detach()
        localNetworkAccess = null
        wifiWatch?.detach()
        wifiWatch = null
        syncLock?.detach()
        syncLock = null
        openFile?.detach()
        openFile = null
        userFolders?.detach()
        userFolders = null
        detachScrollCapture()
        messenger = null
        CashcavalBackground.uiActive = false
        super.cleanUpFlutterEngine(flutterEngine)
    }

    // The FlutterFragment creates the FlutterView after the engine is configured, so the scroll
    // capture callback attaches once the activity resumes. The view also turns the accessibility tree on.
    override fun onResume() {
        super.onResume()
        attachScrollCapture()
        accessibilityTree?.update()
        ServicesProcess.start(this)
    }

    private fun attachScrollCapture() {
        if (Build.VERSION.SDK_INT < Build.VERSION_CODES.S || scrollCapture != null) return
        val messenger = messenger ?: return
        val view = findFlutterView(window.decorView) ?: return
        scrollCapture = ScrollCapture(this, view, messenger)
    }

    private fun detachScrollCapture() {
        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.S) {
            scrollCapture?.detach()
        }
        scrollCapture = null
    }

    private fun findFlutterView(view: View): FlutterView? {
        if (view is FlutterView) return view
        if (view is ViewGroup) {
            for (index in 0 until view.childCount) {
                findFlutterView(view.getChildAt(index))?.let { return it }
            }
        }
        return null
    }
}
