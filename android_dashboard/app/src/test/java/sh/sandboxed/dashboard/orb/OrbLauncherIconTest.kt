package sh.sandboxed.dashboard.orb

import org.junit.Assert.assertTrue
import org.junit.Test
import java.io.ByteArrayOutputStream
import java.io.File
import java.nio.ByteBuffer
import java.util.zip.Inflater

/**
 * Regression guard for the Android adaptive launcher icon and shared debug signing keystore:
 * 1) Keeps the Orb emblem cleanly framed on a pure black background (effective visible fill
 *    within the 72/108dp adaptive mask stays ~60-78%, never reverting to an edge-to-edge icon).
 * 2) Ensures the shared debug.keystore is present and wired into build.gradle.kts so
 *    `adb install -r` updates in place without wiping AndroidKeyStore credentials.
 */
class OrbLauncherIconTest {
    private fun appDir(): File {
        val cwd = File(System.getProperty("user.dir") ?: ".")
        return when {
            File(cwd, "src/main/res").isDirectory -> cwd
            File(cwd, "app/src/main/res").isDirectory -> File(cwd, "app")
            else -> error("Could not locate android_dashboard/app from $cwd")
        }
    }

    private fun measurePngAlphaFill(file: File): Double {
        val bytes = file.readBytes()
        val buf = ByteBuffer.wrap(bytes)
        buf.position(8) // skip PNG signature
        var w = 0
        var h = 0
        var colorType = 0
        val idat = ByteArrayOutputStream()
        while (buf.remaining() >= 12) {
            val len = buf.int
            val type = ByteArray(4).also { buf.get(it) }.decodeToString()
            val chunk = ByteArray(len).also { buf.get(it) }
            buf.int // CRC
            when (type) {
                "IHDR" -> {
                    val ihdr = ByteBuffer.wrap(chunk)
                    w = ihdr.int
                    h = ihdr.int
                    ihdr.get() // bit depth
                    colorType = ihdr.get().toInt() and 0xFF
                }
                "IDAT" -> idat.write(chunk)
                "IEND" -> break
            }
        }
        val bpp = if (colorType == 6) 4 else 3
        val stride = w * bpp
        val inflater = Inflater()
        inflater.setInput(idat.toByteArray())
        val raw = ByteArray(h * (stride + 1))
        var off = 0
        while (!inflater.finished() && off < raw.size) {
            val n = inflater.inflate(raw, off, raw.size - off)
            if (n == 0) break
            off += n
        }
        inflater.end()

        val recon = ByteArray(h * stride)
        for (y in 0 until h) {
            val filter = raw[y * (stride + 1)].toInt() and 0xFF
            val rowOff = y * (stride + 1) + 1
            val outOff = y * stride
            for (x in 0 until stride) {
                val a = if (x >= bpp) recon[outOff + x - bpp].toInt() and 0xFF else 0
                val b = if (y > 0) recon[outOff - stride + x].toInt() and 0xFF else 0
                val c = if (x >= bpp && y > 0) recon[outOff - stride + x - bpp].toInt() and 0xFF else 0
                val v = raw[rowOff + x].toInt() and 0xFF
                val pred = when (filter) {
                    0 -> 0
                    1 -> a
                    2 -> b
                    3 -> (a + b) ushr 1
                    4 -> {
                        val p = a + b - c
                        val pa = kotlin.math.abs(p - a)
                        val pb = kotlin.math.abs(p - b)
                        val pc = kotlin.math.abs(p - c)
                        when {
                            pa <= pb && pa <= pc -> a
                            pb <= pc -> b
                            else -> c
                        }
                    }
                    else -> 0
                }
                recon[outOff + x] = ((v + pred) and 0xFF).toByte()
            }
        }

        var minX = w
        var minY = h
        var maxX = -1
        var maxY = -1
        for (y in 0 until h) {
            for (x in 0 until w) {
                val i = y * stride + x * bpp
                val alpha = if (bpp == 4) recon[i + 3].toInt() and 0xFF else 255
                if (alpha > 10) {
                    if (x < minX) minX = x
                    if (x > maxX) maxX = x
                    if (y < minY) minY = y
                    if (y > maxY) maxY = y
                }
            }
        }
        return maxOf((maxX - minX + 1).toDouble() / w, (maxY - minY + 1).toDouble() / h)
    }

    @Test fun adaptiveIconUsesBlackBackgroundAndInsetForeground() {
        val res = File(appDir(), "src/main/res")
        for (name in listOf("ic_launcher.xml", "ic_launcher_round.xml")) {
            val xml = File(res, "mipmap-anydpi/$name").readText()
            assertTrue("$name must use pure black background", xml.contains("@android:color/black"))
            assertTrue(
                "$name must use @drawable/ic_launcher_foreground (inset) instead of raw orb_app_icon",
                xml.contains("@drawable/ic_launcher_foreground")
            )
        }

        val fgXml = File(res, "drawable/ic_launcher_foreground.xml").readText()
        assertTrue("ic_launcher_foreground.xml must wrap @drawable/orb_app_icon", fgXml.contains("@drawable/orb_app_icon"))
        val insetMatch = Regex("""android:inset="(\d+(?:\.\d+)?)%"""").find(fgXml)
        assertTrue("ic_launcher_foreground.xml must specify percentage android:inset", insetMatch != null)
        val insetPct = insetMatch!!.groupValues[1].toDouble()
        assertTrue("Expected inset in 12%..18%, got $insetPct%", insetPct in 12.0..18.0)

        val rawFill = measurePngAlphaFill(File(res, "drawable-nodpi/orb_app_icon.png"))
        val scale = 1.0 - 2.0 * (insetPct / 100.0)
        // Android adaptive icon visible mask is 72dp out of 108dp (66.67%).
        val visibleMaskFill = (rawFill * scale) / (72.0 / 108.0)
        assertTrue(
            "Effective visible launcher fill should be 0.60..0.78 (framed on black), got %.3f".format(visibleMaskFill),
            visibleMaskFill in 0.60..0.78
        )
    }

    @Test fun debugSigningUsesSharedDeterministicKeystore() {
        val app = appDir()
        val root = app.parentFile
        val ks = File(root, "debug.keystore")
        assertTrue("Shared debug.keystore must exist at ${ks.path}", ks.isFile && ks.length() > 500)
        val gradle = File(app, "build.gradle.kts").readText()
        assertTrue(
            "build.gradle.kts must wire debug.keystore into signingConfigs",
            gradle.contains("""rootProject.file("debug.keystore")""")
        )
    }
}
