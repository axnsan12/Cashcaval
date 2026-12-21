package me.cvjd.cashcaval

import android.appwidget.AppWidgetManager
import android.content.Context
import android.content.SharedPreferences
import android.os.Bundle
import es.antonborri.home_widget.HomeWidgetPlugin
import es.antonborri.home_widget.HomeWidgetProvider

/** Budget: one budget's name, amount, progress bar, dates and daily allowance. */
open class BudgetWidgetProvider : HomeWidgetProvider() {

    protected open val compact = false

    override fun onUpdate(
        context: Context,
        appWidgetManager: AppWidgetManager,
        appWidgetIds: IntArray,
        widgetData: SharedPreferences,
    ) {
        appWidgetIds.forEach { widgetId ->
            appWidgetManager.updateAppWidget(
                widgetId,
                BudgetWidgets.render(context, appWidgetManager, widgetId, widgetData, compact),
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
        appWidgetManager.updateAppWidget(
            appWidgetId,
            BudgetWidgets.render(
                context, appWidgetManager, appWidgetId, HomeWidgetPlugin.getData(context), compact,
            ),
        )
    }

    override fun onDeleted(context: Context, appWidgetIds: IntArray) {
        super.onDeleted(context, appWidgetIds)
        BudgetWidgets.forget(context, appWidgetIds)
    }
}
