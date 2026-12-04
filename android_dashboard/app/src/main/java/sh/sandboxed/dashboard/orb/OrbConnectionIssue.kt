package sh.sandboxed.dashboard.orb

import java.net.URI

/**
 * What the home screen shows when Orb cannot reach its server, and which way
 * out it offers. Pure logic (no Android types) so it is unit tested.
 */
data class OrbConnectionIssue(
    /** Plain-language headline, e.g. "Can't reach your Orb server". */
    val title: String,
    /** One or two sentences explaining what to do. */
    val message: String,
    /** The server URL that failed, shown verbatim so the user can spot a stale address. */
    val serverURL: String,
    /** Offer "Use default" (the saved URL is not already the default). */
    val offerUseDefault: Boolean,
    /** The saved URL is a private/LAN address while the default server answers: recommend switching. */
    val recommendDefault: Boolean,
    /** Raw error, kept for the copy button and log tail. */
    val technicalDetail: String,
    /** A device HTTP proxy ("host:port") that the failed connection went through, if any. */
    val proxy: String? = null,
    /** Label of the button that opens the server/sign-in page. */
    val actionLabel: String = "Change server"
)

object OrbConnection {
    const val DEFAULT_BASE_URL = "https://orbcore.thomas.md"
    const val ORBCORE_BASE_URL = "https://orbcore.thomas.md"
    const val CLOUDFLARE_EDGE_BASE_URL = "https://agent-backend.thomas.md"
    const val KNOWN_DIRECT_BASE_URL = "https://agent-backend.nico-best-pc-ever.ovh"

    fun normalize(url: String): String = url.trim().trimEnd('/')

    /**
     * Core refused to renew the session (docs/specs/session-refresh.md): the URL and the
     * username are kept and prefilled on the sign-in page.
     */
    fun sessionExpired(serverURL: String): OrbConnectionIssue = OrbConnectionIssue(
        title = "Session expired — sign in again",
        message = "Your sign-in to this server ended. Sign in again to keep using Orb; your server and username are filled in.",
        serverURL = normalize(serverURL),
        offerUseDefault = false,
        recommendDefault = false,
        technicalDetail = "",
        actionLabel = "Sign in"
    )

    fun isDefault(url: String): Boolean = normalize(url).equals(DEFAULT_BASE_URL, ignoreCase = true)

    /**
     * Ordered candidate origins for 3-way Edge-diverse multi-path failover (mirrors Desktop/Tauri/iOS).
     * Prefers Cloudflare Edge BBR (`CLOUDFLARE_EDGE_BASE_URL`) before direct OVH (`KNOWN_DIRECT_BASE_URL`) so lossy/high-RTT
     * links avoid transatlantic CUBIC collapse when `orbcore` degrades.
     */
    fun candidateEndpoints(primary: String): List<String> {
        val clean = normalize(primary)
        if (clean.isEmpty()) return emptyList()
        val lower = clean.lowercase()
        if (lower == ORBCORE_BASE_URL) {
            return listOf(clean, CLOUDFLARE_EDGE_BASE_URL, KNOWN_DIRECT_BASE_URL)
        }
        if (lower == KNOWN_DIRECT_BASE_URL) {
            return listOf(clean, CLOUDFLARE_EDGE_BASE_URL, ORBCORE_BASE_URL)
        }
        if (lower == CLOUDFLARE_EDGE_BASE_URL) {
            return listOf(clean, ORBCORE_BASE_URL, KNOWN_DIRECT_BASE_URL)
        }
        // Dev and custom instances never share credentials or writes with prod.
        return listOf(clean)
    }

    /** Whether a mutating `/api/...` JSON request should automatically carry an `Idempotency-Key`. */
    fun shouldAttachIdempotencyKey(method: String, path: String): Boolean {
        val upper = method.uppercase()
        if (upper !in setOf("POST", "PUT", "PATCH", "DELETE")) return false
        if (!path.startsWith("/api/")) return false
        val excluded = listOf("/api/auth/login", "/api/voice/", "/api/uploads", "/api/fs/upload")
        return excluded.none { path.startsWith(it) }
    }

    fun isFastRetryableStatus(status: Int): Boolean = status in setOf(502, 503, 504, 520, 521, 522, 523, 524)

    /** Host of [url] or null when it does not parse. */
    fun host(url: String): String? = try {
        val withScheme = if ("://" in url) url.trim() else "http://${url.trim()}"
        URI(withScheme).host?.trim('[', ']')?.lowercase()
    } catch (_: Exception) {
        null
    }

    /**
     * True for addresses only reachable on a local network: RFC 1918 IPv4,
     * loopback, link-local, CGNAT/Tailscale (100.64/10), IPv6 ULA/link-local,
     * and `.local` / `.lan` / `.home.arpa` / single-label names.
     */
    fun isPrivateAddress(url: String): Boolean {
        val h = host(url) ?: return false
        if (h == "localhost" || h.endsWith(".local") || h.endsWith(".lan") ||
            h.endsWith(".home.arpa") || h.endsWith(".internal")) return true
        val parts = h.split('.')
        if (parts.size == 4 && parts.all { p -> p.toIntOrNull()?.let { it in 0..255 } == true }) {
            val (a, b) = parts[0].toInt() to parts[1].toInt()
            return a == 10 || a == 127 || (a == 172 && b in 16..31) || (a == 192 && b == 168) ||
                (a == 169 && b == 254) || (a == 100 && b in 64..127)
        }
        if (':' in h) {
            return h == "::1" || h.startsWith("fc") || h.startsWith("fd") || h.startsWith("fe80")
        }
        return !h.contains('.')
    }

    /**
     * True when [error] means the server could not be reached at all (as
     * opposed to an HTTP error from a server that answered).
     */
    fun isUnreachable(error: String?): Boolean {
        val e = error?.lowercase() ?: return false
        return listOf(
            "failed to connect", "unable to resolve host", "connection refused", "timeout",
            "timed out", "no route to host", "network is unreachable", "unknownhost",
            "connect exception", "connection reset", "host unreachable", "could not connect",
            "cannot connect", "offline", "not connected to the internet", "software caused connection abort",
            "ssl handshake", "cleartext"
        ).any { it in e }
    }

    /**
     * Builds the card for a failed refresh, or null when [error] is not a
     * connection problem (those keep the generic notice).
     * [defaultReachable] is the result of probing [DEFAULT_BASE_URL]: null while unknown.
     */
    fun issue(
        serverURL: String,
        error: String?,
        defaultReachable: Boolean?,
        proxy: String? = null
    ): OrbConnectionIssue? {
        val unreach = isUnreachable(error)
        val url = normalize(serverURL)
        val usingDefault = isDefault(url)
        val private = isPrivateAddress(url)
        val proxyHost = proxy?.substringBeforeLast(':')?.trim()?.takeIf { it.isNotEmpty() }
        val hasExternalProxy = proxyHost != null && error.orEmpty().contains(proxyHost) && host(url) != proxyHost
        val verdict = OrbKernel.connectionIssueClassify(
            isUnreachable = unreach,
            isUsingDefault = usingDefault,
            isPrivateAddr = private,
            defaultReachable = defaultReachable == true,
            hasExternalProxy = hasExternalProxy
        )
        if (!verdict.showIssue) return null
        if (verdict.messageKind == 1) {
            return OrbConnectionIssue(
                title = "Can't reach your Orb server",
                message = "Your phone sends web traffic through a proxy at $proxy, and that proxy isn't answering. Remove the proxy in your Wi-Fi or network settings, then try again.",
                serverURL = url,
                offerUseDefault = verdict.offerUseDefault,
                recommendDefault = verdict.recommendDefault,
                technicalDetail = error.orEmpty(),
                proxy = proxy
            )
        }
        val message = when (verdict.messageKind) {
            2 ->
                "This looks like a local network address and it isn't answering, but the default Orb server is online. Switch to the default server, or change the address."
            3 ->
                "This is a local network address. Make sure your phone is on the same network and the server is running, or change the address."
            4 ->
                "Check your internet connection and try again."
            else ->
                "Check the address and your connection, or switch to the default server."
        }
        return OrbConnectionIssue(
            title = "Can't reach your Orb server",
            message = message,
            serverURL = url,
            offerUseDefault = verdict.offerUseDefault,
            recommendDefault = verdict.recommendDefault,
            technicalDetail = error.orEmpty()
        )
    }

    /** Probe the default server only when it could change the advice. */
    fun shouldProbeDefault(serverURL: String, error: String?): Boolean =
        OrbKernel.connectionIssueClassify(
            isUnreachable = isUnreachable(error),
            isUsingDefault = isDefault(serverURL),
            isPrivateAddr = isPrivateAddress(serverURL),
            defaultReachable = false,
            hasExternalProxy = false
        ).shouldProbeDefault
}
