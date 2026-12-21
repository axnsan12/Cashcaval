package me.cvjd.cashcaval

import android.app.Activity
import android.appwidget.AppWidgetManager
import android.content.Intent
import android.os.Bundle
import android.view.View
import android.widget.ArrayAdapter
import android.widget.Button
import android.widget.ListView
import android.widget.TextView
import es.antonborri.home_widget.HomeWidgetPlugin

/**
 * Asks which budget a Budget or Budget (Compact) widget shows. Android opens it when the widget is
 * placed, and again from the widget's settings on Android 12+. It lists the budgets the app last
 * wrote, so it works without starting Flutter.
 */
class BudgetWidgetConfigureActivity : Activity() {

    private var appWidgetId = AppWidgetManager.INVALID_APPWIDGET_ID

    override fun onCreate(savedInstanceState: Bundle?) {
        super.onCreate(savedInstanceState)
        // Backing out without a choice cancels placing the widget.
        setResult(RESULT_CANCELED)
        appWidgetId = intent?.extras?.getInt(
            AppWidgetManager.EXTRA_APPWIDGET_ID,
            AppWidgetManager.INVALID_APPWIDGET_ID,
        ) ?: AppWidgetManager.INVALID_APPWIDGET_ID
        if (appWidgetId == AppWidgetManager.INVALID_APPWIDGET_ID) {
            finish()
            return
        }

        setContentView(R.layout.budget_widget_configure)
        val prefs = HomeWidgetPlugin.getData(this)
        val budgets = BudgetWidgets.budgets(prefs)
        val list = findViewById<ListView>(R.id.budget_list)
        val empty = findViewById<View>(R.id.budget_list_empty)

        if (budgets.isEmpty()) {
            list.visibility = View.GONE
            empty.visibility = View.VISIBLE
            findViewById<TextView>(R.id.budget_list_empty_message).setText(
                if (prefs.contains(BudgetWidgets.KEY_BUDGETS)) R.string.budget_widget_no_budgets_message
                else R.string.widget_open_app_to_load,
            )
            findViewById<Button>(R.id.budget_list_open_app).setOnClickListener {
                startActivity(
                    Intent(this, MainActivity::class.java).addFlags(Intent.FLAG_ACTIVITY_NEW_TASK),
                )
                finish()
            }
            return
        }

        list.adapter = ArrayAdapter(
            this,
            android.R.layout.simple_list_item_single_choice,
            budgets.map { it.optString("name") },
        )
        list.choiceMode = ListView.CHOICE_MODE_SINGLE
        val current = BudgetWidgets.budgetFor(prefs, appWidgetId, budgets)
        val currentIndex = budgets.indexOf(current)
        if (prefs.contains(BudgetWidgets.widgetKey(appWidgetId)) && currentIndex >= 0) {
            list.setItemChecked(currentIndex, true)
        }
        list.setOnItemClickListener { _, _, position, _ ->
            choose(budgets[position].optString("pk"))
        }
    }

    private fun choose(budgetPk: String) {
        HomeWidgetPlugin.getData(this).edit()
            .putString(BudgetWidgets.widgetKey(appWidgetId), budgetPk)
            .apply()
        BudgetWidgets.update(this, appWidgetId)
        setResult(
            RESULT_OK,
            Intent().putExtra(AppWidgetManager.EXTRA_APPWIDGET_ID, appWidgetId),
        )
        finish()
    }
}
