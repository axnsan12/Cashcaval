package me.cvjd.cashcaval

import android.appwidget.AppWidgetManager
import android.content.Context
import android.content.SharedPreferences
import android.graphics.Color
import android.net.Uri
import android.os.Bundle
import android.view.View
import android.widget.RemoteViews
import es.antonborri.home_widget.HomeWidgetPlugin
import es.antonborri.home_widget.HomeWidgetProvider

/**
 * Accounts Overview: up to three accounts with their balances. Short widgets list them in rows;
 * taller ones show a tinted card per account.
 */
class AccountsListWidgetProvider : HomeWidgetProvider() {

    private class Slot(
        val container: Int,
        val dot: Int,
        val name: Int,
        val amount: Int,
        val amountFog: Int,
        val amountFogImage: Int,
        val connector: Int,
        val card: Int,
    )

    private val slots = listOf(
        Slot(R.id.account_1, R.id.account_1_dot, R.id.account_1_name, R.id.account_1_amount,
            R.id.account_1_amount_fog, R.id.account_1_amount_fog_image,
            R.id.account_1_connector, R.id.account_1_background),
        Slot(R.id.account_2, R.id.account_2_dot, R.id.account_2_name, R.id.account_2_amount,
            R.id.account_2_amount_fog, R.id.account_2_amount_fog_image,
            R.id.account_2_connector, R.id.account_2_background),
        Slot(R.id.account_3, R.id.account_3_dot, R.id.account_3_name, R.id.account_3_amount,
            R.id.account_3_amount_fog, R.id.account_3_amount_fog_image,
            R.id.account_3_connector, R.id.account_3_background),
    )

    override fun onUpdate(
        context: Context,
        appWidgetManager: AppWidgetManager,
        appWidgetIds: IntArray,
        widgetData: SharedPreferences,
    ) {
        appWidgetIds.forEach { widgetId ->
            appWidgetManager.updateAppWidget(
                widgetId,
                render(context, widgetData, CashcavalWidgets.heightDp(appWidgetManager, widgetId)),
            )
        }
    }

    override fun onAppWidgetOptionsChanged(
        context: Context,
        appWidgetManager: AppWidgetManager,
        appWidgetId: Int,
        newOptions: Bundle,
    ) {
        super.onAppWidgetOptionsChanged(context, appWidgetManager, appWidgetId, newOptions)
        val prefs = HomeWidgetPlugin.getData(context)
        appWidgetManager.updateAppWidget(
            appWidgetId,
            render(context, prefs, CashcavalWidgets.heightDp(appWidgetManager, appWidgetId)),
        )
    }

    private fun render(context: Context, prefs: SharedPreferences, heightDp: Int): RemoteViews {
        val tall = heightDp >= TALL_HEIGHT_DP
        val views = RemoteViews(
            context.packageName,
            if (tall) R.layout.accounts_list_widget_layout_tall else R.layout.accounts_list_widget_layout,
        )
        CashcavalWidgets.applyBackground(views, prefs)
        val text = CashcavalWidgets.textColor(prefs)
        val track = CashcavalWidgets.color(prefs, CashcavalWidgets.KEY_TRACK, Color.argb(31, 0, 0, 0))
        val stored = prefs.getString("accountsListData", null)
        val accounts = CashcavalWidgets.jsonObjects(prefs, "accountsListData")

        views.setViewVisibility(R.id.accounts_empty, if (accounts.isEmpty()) View.VISIBLE else View.GONE)
        views.setTextViewText(
            R.id.accounts_empty,
            context.getString(
                if (stored == null) R.string.widget_open_app_to_load else R.string.accounts_widget_no_accounts,
            ),
        )
        views.setTextColor(R.id.accounts_empty, text)
        views.setOnClickPendingIntent(R.id.widget_container, CashcavalWidgets.launch(context, "openAppWidget"))

        slots.forEachIndexed { index, slot ->
            val account = accounts.getOrNull(index)
            if (account == null) {
                views.setViewVisibility(slot.container, View.GONE)
                return@forEachIndexed
            }
            views.setViewVisibility(slot.container, View.VISIBLE)
            val color = try {
                Color.parseColor(account.optString("color"))
            } catch (e: Exception) {
                text
            }
            views.setTextViewText(slot.name, account.optString("name"))
            WidgetFog.setText(
                context, views, slot.amount, slot.amountFog, slot.amountFogImage,
                account.optString("amount"), text, sizeSp = if (tall) 18f else 14f, bold = true,
            )
            views.setTextColor(slot.name, text)
            views.setInt(slot.dot, "setColorFilter", color)
            if (tall) {
                val card = try {
                    Color.parseColor(account.optString("card"))
                } catch (e: Exception) {
                    track
                }
                CashcavalWidgets.tint(views, slot.card, card)
            } else {
                CashcavalWidgets.tint(views, slot.connector, track)
            }
            views.setOnClickPendingIntent(
                slot.container,
                CashcavalWidgets.launch(context, "accountWidget?walletPk=" + Uri.encode(account.optString("pk"))),
            )
        }
        return views
    }

    private companion object {
        // Below this height the cards would be too cramped, so the rows layout is used.
        const val TALL_HEIGHT_DP = 130
    }
}
