package sh.sandboxed.dashboard.orb

import androidx.compose.runtime.mutableStateOf
import androidx.compose.ui.test.junit4.createComposeRule
import androidx.test.core.app.ApplicationProvider
import kotlinx.coroutines.runBlocking
import org.junit.Assert.*
import org.junit.Rule
import org.junit.Test
import org.junit.rules.TemporaryFolder
import org.junit.runner.RunWith
import org.robolectric.RobolectricTestRunner
import org.robolectric.annotation.Config

@RunWith(RobolectricTestRunner::class)
@Config(sdk = [35])
class OrbTransferOwnerTest {
    @get:Rule val compose = createComposeRule()
    @get:Rule val temp = TemporaryFolder()

    @Test fun dismissalRetainsAcknowledgedChildWithoutAuthorizingAnotherRequest() {
        val core = OrbCore.getInstance(ApplicationProvider.getApplicationContext())
        val account = core.accountKey
        val journal = OrbTransferJournal(temp.root, account, "source")
        val visible = mutableStateOf(true)
        lateinit var current: () -> Boolean
        compose.setContent { current = rememberTransferOwner(visible.value, journal, account, core) }
        val original = compose.runOnIdle { current }
        val requests = mutableListOf<String>()
        var child = ""
        val error = runCatching {
            runBlocking {
                journal.transfer("codex", "model", { id, suffix, body ->
                    if (!original()) throw OrbRequestSuperseded()
                    requests.add(id + suffix)
                    when (suffix) {
                        "" -> mapOf("id" to id, "status" to "paused", "state_revision" to 3L, "run_generation" to 2L)
                        "/fork" -> {
                            child = body!!["id"] as String
                            compose.runOnIdle { visible.value = false }
                            compose.waitForIdle()
                            mapOf("id" to child, "forked_from" to "source")
                        }
                        else -> error("unexpected mutation")
                    }
                }) {}
            }
        }.exceptionOrNull()
        assertTrue(error.toString(), error is OrbRequestSuperseded)
        assertEquals(listOf("source", "source/fork"), requests)
        val saved = runBlocking { journal.load()!! }
        assertEquals(OrbTransferReceipt.Stage.Starting, saved.stage)
        assertEquals(child, saved.id)
        compose.runOnIdle { visible.value = true }
        compose.runOnIdle {
            assertTrue(current())
            assertFalse(original())
        }
    }

    @Test fun changingEndpointOrUserInvalidatesTheLiveOwner() {
        val core = OrbCore.getInstance(ApplicationProvider.getApplicationContext())
        val account = core.accountKey
        val journal = OrbTransferJournal(temp.root, account, "source")
        val endpoint = core.baseURL
        val token = core.token
        lateinit var active: () -> Boolean
        compose.setContent { active = rememberTransferOwner(true, journal, account, core) }
        try {
            compose.runOnIdle { assertTrue(active()) }
            core.baseURL = "http://127.0.0.1:1"
            assertFalse(active())
            core.baseURL = endpoint
            core.token = "synthetic-other-user"
            assertFalse(active())
        } finally {
            core.baseURL = endpoint
            core.token = token
        }
    }
}
