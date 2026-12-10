package sh.sandboxed.dashboard.orb

import android.content.Context
import android.graphics.Bitmap
import android.graphics.BitmapFactory
import android.graphics.Canvas
import android.graphics.Paint
import android.graphics.Rect
import android.graphics.RectF
import android.graphics.Typeface
import sh.sandboxed.dashboard.R

/** The Orb image with a small coloured state badge, used as the notification large icon. */
object OrbNotificationArt {
    private const val SIZE = 192
    private val cache = mutableMapOf<OrbNotificationBadge, Bitmap>()
    private var base: Bitmap? = null

    @Synchronized
    fun icon(context: Context, badge: OrbNotificationBadge): Bitmap? = cache[badge] ?: runCatching {
        val orb = base ?: BitmapFactory.decodeResource(context.resources, R.drawable.orb_app_icon).also { base = it }
        val out = Bitmap.createBitmap(SIZE, SIZE, Bitmap.Config.ARGB_8888)
        val canvas = Canvas(out)
        val paint = Paint(Paint.ANTI_ALIAS_FLAG or Paint.FILTER_BITMAP_FLAG)
        val inset = SIZE * 0.06f
        canvas.drawBitmap(orb, Rect(0, 0, orb.width, orb.height), RectF(-inset, -inset, SIZE + inset, SIZE + inset), paint)

        val r = SIZE * 0.19f
        val cx = SIZE - r - SIZE * 0.02f
        val cy = SIZE - r - SIZE * 0.02f
        paint.color = 0xFF111214.toInt()
        canvas.drawCircle(cx, cy, r + SIZE * 0.025f, paint)
        paint.color = badge.color.toInt()
        canvas.drawCircle(cx, cy, r, paint)

        paint.color = 0xFF111214.toInt()
        paint.textAlign = Paint.Align.CENTER
        paint.typeface = Typeface.DEFAULT_BOLD
        paint.textSize = r * 1.45f
        val bounds = Rect()
        paint.getTextBounds(badge.symbol, 0, badge.symbol.length, bounds)
        canvas.drawText(badge.symbol, cx, cy - bounds.exactCenterY(), paint)
        out
    }.getOrNull()?.also { cache[badge] = it }
}
