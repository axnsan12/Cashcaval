package me.cvjd.cashcaval

import android.appwidget.AppWidgetManager
import android.content.Context
import android.content.SharedPreferences
import android.widget.RemoteViews
import es.antonborri.home_widget.HomeWidgetProvider

/** Net Total (Wide): the Net Worth title, amount, transaction count and period. */
class NetWorthWideWidgetProvider : HomeWidgetProvider() {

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
        val views = RemoteViews(context.packageName, R.layout.net_worth_wide_widget_layout)
        CashcavalWidgets.applyBackground(views, prefs)
        val text = CashcavalWidgets.textColor(prefs)
        val subtext = CashcavalWidgets.subtextColor(prefs)
        val amount = prefs.getString("netWorthAmount", null)

        views.setTextViewText(
            R.id.net_worth_title,
            prefs.getString("netWorthTitle", null) ?: context.getString(R.string.widget_name_net_total),
        )
        WidgetFog.setText(
            context, views, R.id.net_worth_amount, R.id.net_worth_amount_fog, R.id.net_worth_amount_fog_image,
            amount ?: "", text, sizeSp = 26f, bold = true,
        )
        views.setTextViewText(
            R.id.net_worth_transactions_number,
            if (amount == null) context.getString(R.string.widget_open_app_to_load)
            else prefs.getString("netWorthTransactionsNumber", null) ?: "",
        )
        views.setTextViewText(R.id.net_worth_time_period, prefs.getString("netWorthPeriod", null) ?: "")

        views.setTextColor(R.id.net_worth_title, text)
        views.setTextColor(R.id.net_worth_transactions_number, subtext)
        views.setTextColor(R.id.net_worth_time_period, subtext)
        views.setInt(R.id.net_worth_icon_image, "setColorFilter", text)

        views.setOnClickPendingIntent(
            R.id.widget_container,
            CashcavalWidgets.launch(context, "netWorthLaunchWidget"),
        )
        return views
    }
}
