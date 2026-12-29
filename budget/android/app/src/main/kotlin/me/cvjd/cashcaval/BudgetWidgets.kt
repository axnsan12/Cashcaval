package me.cvjd.cashcaval

import android.appwidget.AppWidgetManager
import android.content.Context
import android.content.SharedPreferences
import android.graphics.Bitmap
import android.graphics.Canvas
import android.graphics.Color
import android.graphics.Paint
import android.graphics.RectF
import android.net.Uri
import android.view.View
import android.widget.RemoteViews
import es.antonborri.home_widget.HomeWidgetPlugin
import org.json.JSONObject
import kotlin.math.cos
import kotlin.math.sin

/**
 * Draws the Budget and Budget (Compact) widgets. The app writes one entry per budget under
 * [KEY_BUDGETS]; each widget shows the budget its configure dialog stored under [widgetKey], the
 * default budget when that one is gone, or the first budget.
 */
object BudgetWidgets {
    const val KEY_BUDGETS = "budgetWidgetBudgets"
    const val KEY_DEFAULT = "widgetDefaultBudgetPk"

    // Taller Budget widgets switch to the layout with larger text.
    private const val TALL_HEIGHT_DP = 110

    // The compact widget's arc runs clockwise from just below the left edge to just below the
    // right edge.
    private const val ARC_START = 170f
    private const val ARC_SWEEP = 200f

    fun widgetKey(appWidgetId: Int) = "budgetWidget_$appWidgetId"

    fun budgets(prefs: SharedPreferences): List<JSONObject> =
        CashcavalWidgets.jsonObjects(prefs, KEY_BUDGETS)

    /** Returns the budget the widget shows: its own, else the default budget, else the first. */
    fun budgetFor(prefs: SharedPreferences, appWidgetId: Int, budgets: List<JSONObject>): JSONObject? {
        val own = prefs.getString(widgetKey(appWidgetId), null)
        val fallback = prefs.getString(KEY_DEFAULT, null)
        return budgets.firstOrNull { it.optString("pk") == own }
            ?: budgets.firstOrNull { it.optString("pk") == fallback }
            ?: budgets.firstOrNull()
    }

    /** Redraws one budget widget of either size, for example after its budget was chosen. */
    fun update(context: Context, appWidgetId: Int) {
        val manager = AppWidgetManager.getInstance(context)
        val compact = manager.getAppWidgetInfo(appWidgetId)?.provider?.className
            ?.endsWith(BudgetSquareCompactWidgetProvider::class.java.simpleName) == true
        manager.updateAppWidget(
            appWidgetId,
            render(context, manager, appWidgetId, HomeWidgetPlugin.getData(context), compact),
        )
    }

    /** Removes the stored budgets of deleted widgets. */
    fun forget(context: Context, appWidgetIds: IntArray) {
        val editor = HomeWidgetPlugin.getData(context).edit()
        appWidgetIds.forEach { editor.remove(widgetKey(it)) }
        editor.apply()
    }

    /** Returns where today falls in the budget's period, 0 to 100, or null outside it. */
    fun todayPercent(budget: JSONObject, now: Long = System.currentTimeMillis()): Double? {
        val start = budget.optLong("periodStart", 0)
        val end = budget.optLong("periodEnd", 0)
        if (end <= start) return null
        val percent = (now - start).toDouble() / (end - start) * 100
        return if (percent > 0 && percent < 100) percent else null
    }

    fun render(
        context: Context,
        manager: AppWidgetManager,
        appWidgetId: Int,
        prefs: SharedPreferences,
        compact: Boolean,
    ): RemoteViews {
        val layout = when {
            compact -> R.layout.budget_compact_widget_layout
            CashcavalWidgets.heightDp(manager, appWidgetId) >= TALL_HEIGHT_DP -> R.layout.budget_widget_layout_tall
            else -> R.layout.budget_widget_layout
        }
        val views = RemoteViews(context.packageName, layout)
        CashcavalWidgets.applyBackground(views, prefs)
        val text = CashcavalWidgets.textColor(prefs)
        val subtext = CashcavalWidgets.subtextColor(prefs)
        val budgets = budgets(prefs)
        val budget = budgetFor(prefs, appWidgetId, budgets)

        if (budget == null || !budget.has("amount")) {
            renderEmpty(context, views, prefs, budget, text, subtext)
            return views
        }

        views.setViewVisibility(R.id.budget_content, View.VISIBLE)
        views.setViewVisibility(R.id.budget_empty, View.GONE)
        views.setTextViewText(R.id.budget_name, budget.optString("name"))
        views.setTextViewText(R.id.budget_start_date, budget.optString("startLabel"))
        views.setTextViewText(R.id.budget_end_date, budget.optString("endLabel"))
        // The sizes of the three layouts.
        val tall = layout == R.layout.budget_widget_layout_tall
        WidgetFog.setText(
            context, views, R.id.budget_amount, R.id.budget_amount_fog, R.id.budget_amount_fog_image,
            budget.optString("amount"), text, sizeSp = if (compact) 20f else if (tall) 21f else 16f, bold = true,
        )
        WidgetFog.setText(
            context, views, R.id.budget_suffix, R.id.budget_suffix_fog, R.id.budget_suffix_fog_image,
            budget.optString("suffix"), text, sizeSp = if (tall) 14f else 12f, bold = false,
        )
        WidgetFog.setText(
            context, views, R.id.budget_per_day, R.id.budget_per_day_fog, R.id.budget_per_day_fog_image,
            budget.optString("perDay"), subtext, sizeSp = if (compact) 13f else if (tall) 14f else 12f, bold = false,
        )
        views.setTextColor(R.id.budget_name, text)
        views.setTextColor(R.id.budget_start_date, subtext)
        views.setTextColor(R.id.budget_end_date, subtext)

        val primary = CashcavalWidgets.color(prefs, CashcavalWidgets.KEY_PRIMARY, Color.DKGRAY)
        val fill = try {
            Color.parseColor(budget.optString("fill"))
        } catch (e: Exception) {
            primary
        }
        val track = CashcavalWidgets.color(prefs, CashcavalWidgets.KEY_TRACK, Color.argb(31, 0, 0, 0))
        val notch = CashcavalWidgets.backgroundColor(prefs)
        val percent = budget.optDouble("percent", 0.0).let { if (it.isNaN()) 0.0 else it }
        val today = todayPercent(budget)

        if (compact) {
            views.setImageViewBitmap(R.id.budget_arc, arcBitmap(percent, today, fill, track, notch))
        } else {
            views.setViewVisibility(R.id.budget_fill_preview, View.GONE)
            views.setViewVisibility(R.id.budget_fill, View.VISIBLE)
            CashcavalWidgets.tint(views, R.id.budget_track, track)
            views.setInt(R.id.budget_fill, "setColorFilter", fill)
            views.setInt(R.id.budget_fill, "setImageLevel", (percent.coerceIn(0.0, 100.0) * 100).toInt())
            if (today == null) {
                views.setViewVisibility(R.id.budget_today, View.GONE)
            } else {
                views.setViewVisibility(R.id.budget_today, View.VISIBLE)
                views.setInt(R.id.budget_today, "setColorFilter", notch)
                views.setInt(R.id.budget_today, "setImageLevel", (today * 100).toInt())
            }
            views.setTextViewText(R.id.budget_percent, budget.optString("percentText"))
            views.setTextColor(R.id.budget_percent, text)
        }

        views.setOnClickPendingIntent(
            R.id.widget_container,
            CashcavalWidgets.launch(context, "budgetWidget?budgetPk=" + Uri.encode(budget.optString("pk"))),
        )
        return views
    }

    // Shows a title and a message instead of the budget: before the app has written any data, when
    // there are no budgets, or when the chosen budget has no total yet.
    private fun renderEmpty(
        context: Context,
        views: RemoteViews,
        prefs: SharedPreferences,
        budget: JSONObject?,
        text: Int,
        subtext: Int,
    ) {
        val written = prefs.contains(KEY_BUDGETS)
        views.setViewVisibility(R.id.budget_content, View.GONE)
        views.setViewVisibility(R.id.budget_empty, View.VISIBLE)
        views.setTextViewText(
            R.id.budget_empty_title,
            budget?.optString("name")
                ?: context.getString(if (written) R.string.budget_widget_no_budgets else R.string.widget_name_budget),
        )
        views.setTextViewText(
            R.id.budget_empty_message,
            context.getString(
                if (budget != null || !written) R.string.widget_open_app_to_load
                else R.string.budget_widget_create_budget,
            ),
        )
        views.setTextColor(R.id.budget_empty_title, text)
        views.setTextColor(R.id.budget_empty_message, subtext)
        views.setOnClickPendingIntent(
            R.id.widget_container,
            CashcavalWidgets.launch(
                context,
                if (budget != null) "budgetWidget?budgetPk=" + Uri.encode(budget.optString("pk"))
                else "budgetsListWidget",
            ),
        )
    }

    // Draws the compact widget's arc: the track, the filled part for [percent] and a tick in the
    // background colour at [today]. The bitmap has a fixed size; the ImageView scales it to fit.
    private fun arcBitmap(percent: Double, today: Double?, fill: Int, track: Int, notch: Int): Bitmap {
        val width = 420
        val stroke = 38f
        // Leaves room for the today tick, which reaches past the stroke.
        val margin = 6f
        val radius = (width - stroke) / 2f - margin
        val centerX = width / 2f
        val centerY = radius + stroke / 2f + margin
        val height = (centerY + radius * sin(Math.toRadians(10.0)).toFloat() + stroke / 2f + margin).toInt()
        val bitmap = Bitmap.createBitmap(width, height, Bitmap.Config.ARGB_8888)
        val canvas = Canvas(bitmap)
        val oval = RectF(centerX - radius, centerY - radius, centerX + radius, centerY + radius)
        val paint = Paint(Paint.ANTI_ALIAS_FLAG).apply {
            style = Paint.Style.STROKE
            strokeWidth = stroke
            strokeCap = Paint.Cap.ROUND
        }

        paint.color = track
        canvas.drawArc(oval, ARC_START, ARC_SWEEP, false, paint)
        val sweep = ARC_SWEEP * (percent.coerceIn(0.0, 100.0) / 100.0).toFloat()
        if (sweep > 0f) {
            paint.color = fill
            canvas.drawArc(oval, ARC_START, sweep, false, paint)
        }
        if (today != null) {
            val angle = Math.toRadians((ARC_START + ARC_SWEEP * today / 100.0))
            val inner = radius - stroke / 2f - 4f
            val outer = radius + stroke / 2f + 4f
            paint.color = notch
            paint.strokeWidth = 7f
            canvas.drawLine(
                centerX + inner * cos(angle).toFloat(),
                centerY + inner * sin(angle).toFloat(),
                centerX + outer * cos(angle).toFloat(),
                centerY + outer * sin(angle).toFloat(),
                paint,
            )
        }
        return bitmap
    }
}
