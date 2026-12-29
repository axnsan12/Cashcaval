package me.cvjd.cashcaval

import android.content.Context
import android.graphics.Bitmap
import android.graphics.BlurMaskFilter
import android.graphics.Canvas
import android.graphics.Color
import android.graphics.Paint
import android.graphics.Path
import android.graphics.PorterDuff
import android.graphics.PorterDuffXfermode
import android.graphics.Typeface
import android.util.TypedValue
import android.view.View
import android.widget.RemoteViews
import kotlin.math.ceil

/**
 * Draws the amounts that private mode hides as fog over digits, as fogText.dart does in the app. A widget can't blur its
 * text, so it shows a picture of the line in place of the text. The app marks a hidden amount in the text itself.
 */
object WidgetFog {
    // The mark of privateMode.dart, around the dots that stand for the digits.
    private const val MARK = "\u2063"
    private const val HIDDEN = MARK + "•••" + MARK
    private const val DIGITS = "285.40"

    // How far along the digits a puff stands, how far down from their top, and its radius in font sizes.
    private val puffs = arrayOf(
        floatArrayOf(0.06f, 0.60f, 0.30f),
        floatArrayOf(0.16f, 0.40f, 0.42f),
        floatArrayOf(0.27f, 0.60f, 0.50f),
        floatArrayOf(0.40f, 0.34f, 0.44f),
        floatArrayOf(0.52f, 0.62f, 0.52f),
        floatArrayOf(0.66f, 0.42f, 0.50f),
        floatArrayOf(0.79f, 0.60f, 0.42f),
        floatArrayOf(0.87f, 0.42f, 0.38f),
        floatArrayOf(0.94f, 0.58f, 0.26f),
    )

    /**
     * Shows [text] in the TextView [textId] with the colour [color], or as a picture in the ImageView [imageId] when it
     * has a hidden amount. The picture stands in the layout [fogId], which takes the place of the TextView. [sizeSp] is
     * the size of the text in the layout, the largest one where it sizes itself.
     */
    fun setText(
        context: Context,
        views: RemoteViews,
        textId: Int,
        fogId: Int,
        imageId: Int,
        text: String,
        color: Int,
        sizeSp: Float,
        bold: Boolean,
    ) {
        val hidden = text.contains(MARK)
        views.setTextViewText(textId, if (hidden) "" else text)
        views.setTextColor(textId, color)
        views.setViewVisibility(textId, if (hidden) View.GONE else View.VISIBLE)
        views.setViewVisibility(fogId, if (hidden) View.VISIBLE else View.GONE)
        if (!hidden) return
        views.setImageViewBitmap(imageId, draw(context, text, color or 0xFF000000.toInt(), sizeSp, bold))
        views.setInt(imageId, "setImageAlpha", Color.alpha(color))
        // A screen reader names the dots, not the digits in the picture.
        views.setContentDescription(imageId, text.replace(MARK, ""))
    }

    private fun draw(context: Context, text: String, color: Int, sizeSp: Float, bold: Boolean): Bitmap {
        val metrics = context.resources.displayMetrics
        val size = TypedValue.applyDimension(TypedValue.COMPLEX_UNIT_SP, sizeSp, metrics)
        val paint = Paint(Paint.ANTI_ALIAS_FLAG).apply {
            this.color = color
            textSize = size
            typeface = if (bold) Typeface.DEFAULT_BOLD else Typeface.DEFAULT
        }
        val parts = text.split(HIDDEN)
        // The fog fades out beyond the digits, and may not be cut off at the end of the line.
        val fade = size * 0.3f
        val digits = paint.measureText(DIGITS)
        val width = parts.sumOf { paint.measureText(it).toDouble() }.toFloat() +
            (parts.size - 1) * digits + (if (parts.last().isEmpty()) fade else 0f)
        val font = paint.fontMetrics
        val bitmap = Bitmap.createBitmap(
            ceil(width).toInt().coerceAtLeast(1),
            ceil(font.descent - font.ascent).toInt().coerceAtLeast(1),
            Bitmap.Config.ARGB_8888,
        )
        bitmap.density = metrics.densityDpi
        val canvas = Canvas(bitmap)
        var x = 0f
        parts.forEachIndexed { index, part ->
            if (index > 0) {
                drawFog(canvas, x, -font.ascent, digits, paint, metrics.density)
                x += digits
            }
            canvas.drawText(part, x, -font.ascent, paint)
            x += paint.measureText(part)
        }
        return bitmap
    }

    private fun drawFog(canvas: Canvas, x: Float, baseline: Float, width: Float, text: Paint, density: Float) {
        val size = text.textSize
        val height = size * 0.71f
        val cloud = Path()
        for ((along, down, radius) in puffs) {
            cloud.addCircle(x + along * width, baseline - height + down * height, radius * size, Path.Direction.CW)
        }
        val haze = Paint(Paint.ANTI_ALIAS_FLAG).apply {
            color = text.color
            alpha = 77
            maskFilter = blur(size * 0.14f)
        }
        canvas.drawPath(cloud, haze)
        canvas.saveLayer(null, null)
        val digits = Paint(text).apply { maskFilter = blur(size * 0.14f + 0.3f * density) }
        // Drawn twice, because the blur makes thin digits faint.
        repeat(2) { canvas.drawText(DIGITS, x, baseline, digits) }
        // Keeps the digits only as far as the cloud covers them.
        canvas.saveLayer(null, Paint().apply { xfermode = PorterDuffXfermode(PorterDuff.Mode.DST_IN) })
        canvas.drawPath(cloud, Paint(Paint.ANTI_ALIAS_FLAG).apply { maskFilter = blur(size * 0.11f) })
        canvas.restore()
        canvas.restore()
    }

    // Skia turns the radius of a mask filter into a sigma of 0.57735 * radius + 0.5.
    private fun blur(sigma: Float) =
        BlurMaskFilter(((sigma - 0.5f) / 0.57735f).coerceAtLeast(0.1f), BlurMaskFilter.Blur.NORMAL)
}
