package sh.sandboxed.dashboard.orb

/**
 * What a failed turn's `error` event names when Google asks the owner to verify the
 * Antigravity account the turn used: Orb's provider id, never Google's URL or the email
 * (Core's `turnErrorPayload`; docs/spec-cards/account-verification-action.md).
 * Same model as the desktop `accountAction.ts`, checked against
 * `shared/orb-spec/fixtures/account-verification-action.json`.
 */
data class OrbAccountAction(val providerType: String, val providerId: String) {
    companion object {
        /** Retry sends what desktop's Resume sends (`resumePrompt`). */
        const val RETRY_PROMPT =
            "Your previous turn was interrupted before it finished. Check what is already done, then continue from there. Do not redo finished work."

        fun from(raw: Any?): OrbAccountAction? {
            val a = OrbJSON.dict(raw) ?: return null
            if (OrbJSON.str(a, "kind") != "verify_account" || OrbJSON.str(a, "provider_type") != "antigravity") return null
            val id = OrbJSON.str(a, "provider_id")?.takeIf { it.isNotBlank() } ?: return null
            return OrbAccountAction("antigravity", id)
        }

        /** The action of one event: live sync frames carry it at the top level (or in `data`),
         *  stored history in `metadata`. */
        fun fromEvent(ev: OrbRow): OrbAccountAction? =
            from(ev.raw["account_action"]) ?: from(ev.dict("data")?.get("account_action"))
                ?: from(ev.dict("metadata")?.get("account_action"))

        /** The action of the latest turn's error, if that turn failed on an account to verify. */
        fun latestTurn(events: List<OrbRow>): OrbAccountAction? {
            for (ev in events.asReversed()) {
                val type = (ev.str("event_type", "type", "kind") ?: "").lowercase()
                if (type == "user_message" || type == "user") return null
                if (type == "error") fromEvent(ev)?.let { return it }
            }
            return null
        }

        /** The account, when this viewer manages it: Core lists an account in full
         *  (`added_by_me`, email) only to the member who added it and to admins. */
        fun verifiableAccount(action: OrbAccountAction?, providers: List<OrbDict>, isAdmin: Boolean): OrbDict? {
            if (action == null) return null
            val account = providers.firstOrNull {
                OrbJSON.str(it, "id") == action.providerId && OrbJSON.str(it, "provider_type") == action.providerType
            } ?: return null
            return account.takeIf { isAdmin || OrbJSON.bool(it, "added_by_me") == true }
        }

        /** Human-readable account label shown only to the account owner or an admin (never stored in the transcript). */
        fun accountDisplayLabel(account: OrbDict, isAdmin: Boolean): String {
            val name = OrbJSON.str(account, "name")?.trim().orEmpty()
            val email = OrbJSON.str(account, "account_email")?.trim()?.takeIf { it.isNotEmpty() }
                ?: Regex("\\(([^()]+@[^()]+)\\)").find(name)?.groupValues?.getOrNull(1)?.trim().orEmpty()
            val label = OrbJSON.str(account, "label")?.trim().orEmpty()
            val base = when {
                label.isNotEmpty() && email.isNotEmpty() && !label.equals(email, ignoreCase = true) -> "$label · $email"
                email.isNotEmpty() -> email
                label.isNotEmpty() -> label
                name.isNotEmpty() -> name
                else -> OrbJSON.str(account, "id").orEmpty()
            }
            val owner = if (isAdmin && OrbJSON.bool(account, "added_by_me") != true) {
                OrbJSON.str(account, "created_by_username")?.trim().orEmpty()
            } else ""
            return if (owner.isNotEmpty()) "$base ($owner)" else base
        }

        /** Where "Verify with Google" goes: the page Inference opens for that account. */
        fun verificationUrl(action: OrbAccountAction?, providers: List<OrbDict>, usage: OrbDict?, isAdmin: Boolean): String? {
            val account = verifiableAccount(action, providers, isAdmin) ?: return null
            val email = OrbJSON.str(account, "account_email")?.takeIf { it.isNotEmpty() }
                ?: OrbJSON.str(usage, "account_email")?.takeIf { it.isNotEmpty() }
            return antigravityVerificationUrl(usage, email)
        }
    }
}
