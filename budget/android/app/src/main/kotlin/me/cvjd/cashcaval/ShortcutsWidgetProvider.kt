package me.cvjd.cashcaval

import android.appwidget.AppWidgetManager
import android.content.Context
import android.content.SharedPreferences
import android.graphics.Color
import android.widget.RemoteViews
import es.antonborri.home_widget.HomeWidgetProvider

/** Shortcuts: add transaction, transfer, search and All Spending buttons in a row. */
class ShortcutsWidgetProvider : HomeWidgetProvider() {

    private class Shortcut(val button: Int, val background: Int, val icon: Int, val uri: String)

    private val shortcuts = listOf(
        Shortcut(R.id.shortcut_add, R.id.shortcut_add_background, R.id.shortcut_add_icon,
            "addTransactionWidget"),
        Shortcut(R.id.shortcut_transfer, R.id.shortcut_transfer_background, R.id.shortcut_transfer_icon,
            "transferTransactionWidget"),
        Shortcut(R.id.shortcut_search, R.id.shortcut_search_background, R.id.shortcut_search_icon,
            "searchTransactionsWidget"),
        Shortcut(R.id.shortcut_summary, R.id.shortcut_summary_background, R.id.shortcut_summary_icon,
            "allSpendingWidget"),
    )

    override fun onUpdate(
        context: Context,
        appWidgetManager: AppWidgetManager,
        appWidgetIds: IntArray,
        widgetData: SharedPreferences,
    ) {
        appWidgetIds.forEach { widgetId ->
            appWidgetManager.updateAppWidget(widgetId, render(context, widgetData))
        }
    }

    private fun render(context: Context, prefs: SharedPreferences): RemoteViews {
        val views = RemoteViews(context.packageName, R.layout.shortcuts_widget_layout)
        CashcavalWidgets.applyBackground(views, prefs)
        val text = CashcavalWidgets.textColor(prefs)
        val button = CashcavalWidgets.color(prefs, CashcavalWidgets.KEY_BUTTON, Color.argb(36, 0, 0, 0))
        shortcuts.forEach { shortcut ->
            CashcavalWidgets.tint(views, shortcut.background, button)
            views.setInt(shortcut.icon, "setColorFilter", text)
            views.setOnClickPendingIntent(shortcut.button, CashcavalWidgets.launch(context, shortcut.uri))
        }
        return views
    }
}
