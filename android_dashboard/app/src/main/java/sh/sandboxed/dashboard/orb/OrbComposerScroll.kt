package sh.sandboxed.dashboard.orb

import androidx.compose.ui.Modifier
import androidx.compose.ui.geometry.Offset
import androidx.compose.ui.input.nestedscroll.NestedScrollConnection
import androidx.compose.ui.input.nestedscroll.NestedScrollSource
import androidx.compose.ui.input.nestedscroll.nestedScroll
import androidx.compose.ui.unit.Velocity

/** The text field consumes first. Keep its residual vertical drag and fling
 * from moving an enclosing sheet at either boundary. Horizontal gestures pass through. */
internal object OrbComposerScroll : NestedScrollConnection {
    override fun onPostScroll(consumed: Offset, available: Offset, source: NestedScrollSource) =
        Offset(0f, available.y)

    override suspend fun onPostFling(consumed: Velocity, available: Velocity) =
        Velocity(0f, available.y)
}

internal fun Modifier.containComposerScroll(): Modifier = nestedScroll(OrbComposerScroll)
