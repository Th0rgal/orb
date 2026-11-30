package sh.sandboxed.dashboard.orb

/**
 * Special cyber access of a subscription account as Core reports it in `cyber_access` on
 * `GET /api/ai/providers`: Daybreak on a Codex/ChatGPT login, CVP on a Claude login.
 * Mirrors `accountCyberAccessView` in `orb/src/accountCyberAccess.ts` and iOS
 * `OrbAccountCyberAccess`, checked against `shared/orb-spec/fixtures/account-cyber-access.json`.
 * See `docs/specs/subscription-cyber-access.md`.
 */
object OrbAccountCyberAccess {
    const val RULE =
        "Kept for missions that ask for it; other missions use this account only when no other account is available."
    const val RESERVED_RULE =
        "Only missions that ask for it use this account; other missions never fall back to it."

    data class View(
        /** False when the account's provider has no special access to mark. */
        val offered: Boolean,
        /** Text of the account badge, "" for none. */
        val badge: String,
        val title: String,
        val on: Boolean,
        val detail: String,
        /** The account is kept only for missions that ask for the access. */
        val reserved: Boolean,
        /** Title of the reserve switch, "" when the account is not marked. */
        val reserveTitle: String,
    )

    private val labels = mapOf("daybreak" to "Daybreak", "cvp" to "CVP")
    private val none = View(false, "", "", false, "", false, "")
    private val day = Regex("^\\d{4}-\\d{2}-\\d{2}")

    fun accountCyberAccessView(value: Any?): View {
        val v = OrbJSON.dict(value) ?: return none
        val available = v["available"] as? String
        val name = labels[available] ?: return none
        val title = "$name access"
        if (v["access"] != available) {
            return View(true, "", title, false,
                "Turn on if this account has $name. Orb then keeps it for missions that ask for $name and uses your other accounts first.",
                false, "")
        }
        val date = day.find((v["updated_at"] as? String).orEmpty())?.value
        val learned = (if (v["source"] == "detected") "Detected" else "Set manually") + (date?.let { " on $it" } ?: "") + "."
        val reserved = v["reserved"] == true
        return View(true, name, title, true, "$learned ${if (reserved) RESERVED_RULE else RULE}",
            reserved, "Keep for $name missions")
    }

    /** Words added to the account subtitle in Inference: the badge, and that it is kept. */
    fun subtitleBadge(value: Any?): String {
        val view = accountCyberAccessView(value)
        if (view.badge.isEmpty()) return ""
        return if (view.reserved) "${view.badge} only" else view.badge
    }
}
