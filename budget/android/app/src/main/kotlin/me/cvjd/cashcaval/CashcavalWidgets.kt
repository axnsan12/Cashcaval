package me.cvjd.cashcaval

import android.app.PendingIntent
import android.appwidget.AppWidgetManager
import android.content.Context
import android.content.SharedPreferences
import android.graphics.Color
import android.net.Uri
import android.widget.RemoteViews
import es.antonborri.home_widget.HomeWidgetLaunchIntent
import org.json.JSONArray
import org.json.JSONObject

/**
 * Shared helpers for Cashcaval's home-screen widgets. The app writes every value as a string into the
 * home_widget preferences (see lib/struct/homeScreenWidgets.dart); colours are `#RRGGBB` or
 * `#AARRGGBB`.
 */
object CashcavalWidgets {
    const val KEY_BACKGROUND = "widgetColorBackground"
    const val KEY_ALPHA = "widgetAlpha"
    const val KEY_TEXT = "widgetColorText"
    const val KEY_SUBTEXT = "widgetColorSubtext"
    const val KEY_PRIMARY = "widgetColorPrimary"
    const val KEY_TRACK = "widgetColorTrack"
    const val KEY_BUTTON = "widgetColorButton"
    const val KEY_INCOME = "widgetColorIncome"
    const val KEY_EXPENSE = "widgetColorExpense"

    /** Returns the colour stored under [key], or [fallback] when it is missing or unreadable. */
    fun color(prefs: SharedPreferences, key: String, fallback: Int): Int {
        return try {
            prefs.getString(key, null)?.let { Color.parseColor(it) } ?: fallback
        } catch (e: Exception) {
            fallback
        }
    }

    fun textColor(prefs: SharedPreferences): Int = color(prefs, KEY_TEXT, Color.BLACK)

    fun subtextColor(prefs: SharedPreferences): Int =
        color(prefs, KEY_SUBTEXT, Color.argb(179, 0, 0, 0))

    fun backgroundColor(prefs: SharedPreferences): Int = color(prefs, KEY_BACKGROUND, Color.WHITE)

    /** Tints the widget background and applies the Background Opacity setting. */
    fun applyBackground(views: RemoteViews, prefs: SharedPreferences) {
        views.setInt(R.id.widget_background, "setColorFilter", backgroundColor(prefs))
        val alpha = prefs.getString(KEY_ALPHA, null)?.toIntOrNull()?.coerceIn(0, 255) ?: 255
        views.setInt(R.id.widget_background, "setImageAlpha", alpha)
    }

    /**
     * Tints the white drawable of the ImageView [viewId] with [argb]. The colour filter takes the
     * opaque colour and the image alpha takes its alpha, so a translucent tint stays translucent
     * instead of mixing with the drawable's white.
     */
    fun tint(views: RemoteViews, viewId: Int, argb: Int) {
        views.setInt(viewId, "setColorFilter", argb or 0xFF000000.toInt())
        views.setInt(viewId, "setImageAlpha", Color.alpha(argb))
    }

    /** Returns an intent that opens Cashcaval with [uri], which CheckWidgetLaunch in Dart handles. */
    fun launch(context: Context, uri: String): PendingIntent =
        HomeWidgetLaunchIntent.getActivity(context, MainActivity::class.java, Uri.parse(uri))

    /** Returns the widget's height in portrait, in dp, or 0 when the launcher has not said. */
    fun heightDp(manager: AppWidgetManager, appWidgetId: Int): Int =
        manager.getAppWidgetOptions(appWidgetId)
            .getInt(AppWidgetManager.OPTION_APPWIDGET_MAX_HEIGHT, 0)

    /** Parses the JSON object stored under [key], or returns null. */
    fun jsonObject(prefs: SharedPreferences, key: String): JSONObject? {
        return try {
            prefs.getString(key, null)?.let { JSONObject(it) }
        } catch (e: Exception) {
            null
        }
    }

    /** Parses the JSON list of objects stored under [key]; returns an empty list when missing. */
    fun jsonObjects(prefs: SharedPreferences, key: String): List<JSONObject> {
        return try {
            val array = JSONArray(prefs.getString(key, null) ?: return emptyList())
            (0 until array.length()).mapNotNull { array.optJSONObject(it) }
        } catch (e: Exception) {
            emptyList()
        }
    }
}
