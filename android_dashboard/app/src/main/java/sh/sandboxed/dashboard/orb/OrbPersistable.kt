package sh.sandboxed.dashboard.orb

/**
 * What client state may reach a persistent cache (docs/specs/client-persistence.md).
 * Same rule and names as desktop `persistableState.ts` and iOS `OrbPersistable`,
 * checked against shared/orb-spec/fixtures/persistable-missions.json.
 */
object OrbPersistable {
    /** Id prefix of a launch placeholder row: it lives only while its create runs. */
    const val OPTIMISTIC_MISSION_PREFIX = "pending:"

    fun isOptimisticMissionId(id: String?): Boolean = id != null && id.startsWith(OPTIMISTIC_MISSION_PREFIX)

    /** A row the client made up, which Core never listed: a launch placeholder (`pending:` id)
     * or a stand-in parent (`orb_placeholder: true`). Only these explicit markers count. */
    fun isEphemeralMissionRow(row: Any?): Boolean {
        val dict = row as? Map<*, *> ?: return false
        return isOptimisticMissionId(dict["id"] as? String) || dict["orb_placeholder"] == true
    }

    fun <T> persistableMissionRows(rows: List<T>): List<T> =
        if (rows.any(::isEphemeralMissionRow)) rows.filterNot(::isEphemeralMissionRow) else rows

    /** A disk payload with client-made rows removed: a list, or Core's `{ "missions": [...] }` answer. */
    fun persistablePayload(value: Any?): Any? = when (value) {
        is List<*> -> persistableMissionRows(value)
        is Map<*, *> -> {
            val missions = value["missions"]
            if (missions is List<*>) value.entries.associate { (k, v) -> k to if (k == "missions") persistableMissionRows(missions) else v }
            else value
        }
        else -> value
    }
}
