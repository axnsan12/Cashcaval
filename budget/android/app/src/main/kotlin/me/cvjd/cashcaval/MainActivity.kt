package me.cvjd.cashcaval

import io.flutter.embedding.android.FlutterFragmentActivity
import io.flutter.embedding.engine.FlutterEngine

class MainActivity: FlutterFragmentActivity() {
    private var drivePicker: DrivePicker? = null
    private var scheduledAlarms: ScheduledAlarms? = null
    private var notifications: CashcavalNotifications? = null
    private var keystore: KeystoreSigner? = null
    private var backgroundSchedule: CashcavalBackgroundSchedule? = null
    private var cashewApp: CashewApp? = null

    override fun configureFlutterEngine(flutterEngine: FlutterEngine) {
        super.configureFlutterEngine(flutterEngine)
        AutomationQueue.attach(this, flutterEngine.dartExecutor.binaryMessenger)
        drivePicker = DrivePicker(this, flutterEngine.dartExecutor.binaryMessenger)
        cashewApp = CashewApp(this, flutterEngine.dartExecutor.binaryMessenger)
        scheduledAlarms = ScheduledAlarms(this, flutterEngine.dartExecutor.binaryMessenger)
        notifications = CashcavalNotifications(this, flutterEngine.dartExecutor.binaryMessenger, withEvents = true)
        keystore = KeystoreSigner(this, flutterEngine.dartExecutor.binaryMessenger)
        backgroundSchedule = CashcavalBackgroundSchedule(this, flutterEngine.dartExecutor.binaryMessenger)
        // The UI's Dart isolate lives as long as this engine, also while the activity is stopped, and
        // it drains the queue itself. Background jobs leave the database alone meanwhile.
        CashcavalBackground.uiActive = true
    }

    override fun cleanUpFlutterEngine(flutterEngine: FlutterEngine) {
        AutomationQueue.detach(flutterEngine.dartExecutor.binaryMessenger)
        drivePicker?.detach()
        drivePicker = null
        cashewApp?.detach()
        cashewApp = null
        scheduledAlarms?.detach()
        scheduledAlarms = null
        notifications?.detach()
        notifications = null
        keystore?.detach()
        keystore = null
        backgroundSchedule?.detach()
        backgroundSchedule = null
        CashcavalBackground.uiActive = false
        super.cleanUpFlutterEngine(flutterEngine)
    }
}
