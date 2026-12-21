package me.cvjd.cashcaval

import android.appwidget.AppWidgetManager
import android.content.Context
import android.content.SharedPreferences
import android.graphics.Color
import android.widget.RemoteViews
import es.antonborri.home_widget.HomeWidgetProvider

/** Income & Expense: the expense and income totals of the Income & Expenses sheet's period. */
class IncomeExpenseWidgetProvider : HomeWidgetProvider() {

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
        val views = RemoteViews(context.packageName, R.layout.income_expense_widget_layout)
        CashcavalWidgets.applyBackground(views, prefs)
        val text = CashcavalWidgets.textColor(prefs)
        val subtext = CashcavalWidgets.subtextColor(prefs)
        val expenseColor = CashcavalWidgets.color(prefs, CashcavalWidgets.KEY_EXPENSE, Color.rgb(202, 90, 90))
        val incomeColor = CashcavalWidgets.color(prefs, CashcavalWidgets.KEY_INCOME, Color.rgb(89, 168, 73))
        val data = CashcavalWidgets.jsonObject(prefs, "incomeExpenseData")

        views.setTextViewText(
            R.id.expense_title,
            data?.optString("expenseTitle") ?: context.getString(R.string.widget_preview_expense),
        )
        views.setTextViewText(R.id.expense_amount, data?.optString("expenseAmount") ?: "")
        views.setTextViewText(
            R.id.expense_count,
            data?.optString("expenseCount") ?: context.getString(R.string.widget_open_app_to_load),
        )
        views.setTextViewText(R.id.expense_period, data?.optString("period") ?: "")
        views.setTextViewText(
            R.id.income_title,
            data?.optString("incomeTitle") ?: context.getString(R.string.widget_preview_income),
        )
        views.setTextViewText(R.id.income_amount, data?.optString("incomeAmount") ?: "")
        views.setTextViewText(R.id.income_count, data?.optString("incomeCount") ?: "")
        views.setTextViewText(R.id.income_period, data?.optString("period") ?: "")

        views.setTextColor(R.id.expense_title, text)
        views.setTextColor(R.id.income_title, text)
        views.setTextColor(R.id.expense_amount, expenseColor)
        views.setTextColor(R.id.income_amount, incomeColor)
        listOf(R.id.expense_count, R.id.expense_period, R.id.income_count, R.id.income_period)
            .forEach { views.setTextColor(it, subtext) }
        views.setInt(R.id.expense_icon, "setColorFilter", expenseColor)
        views.setInt(R.id.income_icon, "setColorFilter", incomeColor)
        CashcavalWidgets.tint(
            views,
            R.id.income_expense_divider,
            CashcavalWidgets.color(prefs, CashcavalWidgets.KEY_TRACK, Color.argb(31, 0, 0, 0)),
        )

        views.setOnClickPendingIntent(
            R.id.expense_half,
            CashcavalWidgets.launch(context, "incomeExpenseWidget?type=expense"),
        )
        views.setOnClickPendingIntent(
            R.id.income_half,
            CashcavalWidgets.launch(context, "incomeExpenseWidget?type=income"),
        )
        return views
    }
}
