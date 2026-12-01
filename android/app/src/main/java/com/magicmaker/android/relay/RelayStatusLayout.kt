package com.magicmaker.android.relay

import com.magicmaker.android.core.RecentTx
import org.json.JSONArray
import org.json.JSONObject

/**
 * Field order of the relay status the iPhone polls.
 *
 * One GATT value carries at most [GATT_VALUE_BYTES] (512) bytes, and the status JSON is longer
 * than that: the iPhone keeps the complete top-level fields before the cut
 * (AndroidRelayGattClient.leadingFields) and reads every missing field as its default. So order
 * is the budget. This puts `nowMs` and, when there is one, `recentTx` inside the part that
 * arrives, without costing the iPhone a field it reads:
 *
 * - `relayMode` (never read by the iPhone) moves to the end, which pays for `nowMs`.
 * - With transmissions to report, the fields whose value equals the iPhone's own default for a
 *   missing field move behind `recentTx`. Losing those to the cut changes nothing on the iPhone.
 * - `recentTx` holds the newest transmissions, one per packet, at most [MAX_RECENT_TX], and only
 *   as many as end inside the budget. When not even one fits it goes to the end of the status
 *   (still delivered over Wi-Fi, where there is no cut) and nothing else moves.
 */
object RelayStatusLayout {
    const val GATT_VALUE_BYTES = 512
    const val MAX_RECENT_TX = 4

    /** Read first by the iPhone and never moved: the settings, the clock and the relay's state. */
    private val pinned = listOf(
        "txPowerLevel", "txInterleave", "showControlOnly", "nowMs", "running", "status", "relayLinked", "scanActive", "keepAwake",
    )

    /**
     * The fields that can reach the iPhone inside one GATT value, with what the iPhone assumes
     * for each when it is missing (AndroidRemoteStatus.parse). The fields after these in the
     * status (session name, last hex and labels, hotspot) were always past the cut.
     */
    private val iphoneDefaults: Map<String, String> = mapOf(
        "autoEnabled" to "false",
        "recordSessionActive" to "false",
        "packetsHeard" to "0",
        "autoResponsesSent" to "0",
        "lightsHeard" to "0",
        "wandDisplayColorIndex" to "27",
        "storeRevision" to "0",
        "wakeupPreambleMs" to "520",
        "commandBurstMs" to "2000",
        "starlightBurstMs" to "500",
        "starlightLoopEnabled" to "false",
        "txLoopEnabled" to "false",
        "starlightLoopPacketId" to "-1",
        "starlightIntervalMs" to "3000",
        "txLoopPacketId" to "-1",
        "txLoopIntervalMs" to "3000",
    )

    /** Never read by the iPhone: last. */
    private val unread = setOf("relayMode")

    /**
     * `fields` (the status in its usual order) with `nowMs` and `recentTx` added, in the order
     * to serialise. `recent` is newest first; transmissions another device reported
     * (`tx_notice`) are left out, the iPhone already knows those.
     */
    fun layout(fields: List<Pair<String, Any>>, nowMs: Long, recent: List<RecentTx.Snapshot>, budget: Int = GATT_VALUE_BYTES): List<Pair<String, Any>> {
        val all = LinkedHashMap<String, Any>()
        for ((k, v) in fields) if (k != "recentTx") all[k] = v
        all["nowMs"] = nowMs
        val head = pinned.filter { all.containsKey(it) }.map { it to all.getValue(it) }
        val rest = all.entries.filter { it.key !in pinned && it.key !in unread }.map { it.key to it.value }
        val last = all.entries.filter { it.key in unread }.map { it.key to it.value }

        val seen = HashSet<String>()
        val own = recent.filter { !it.remote && seen.add(RecentTx.keyOf(it.hex)) }.take(MAX_RECENT_TX)
        if (own.isEmpty()) return head + rest + last + ("recentTx" to JSONArray())

        val changed = rest.filter { (k, v) -> k in iphoneDefaults && iphoneDefaults[k] != v.toString() }
        val behind = rest.filter { (k, v) -> iphoneDefaults[k] == v.toString() } + rest.filter { (k, _) -> k !in iphoneDefaults }
        for (n in own.size downTo 1) {
            val front = head + changed + ("recentTx" to recentJson(own.take(n)))
            if (bytes(front) <= budget) return front + behind + last
        }
        return head + rest + last + ("recentTx" to recentJson(own))
    }

    fun toJson(fields: List<Pair<String, Any>>): JSONObject = JSONObject().apply { for ((k, v) in fields) put(k, v) }

    /** Size of `fields` as one compact JSON object, in UTF-8 bytes. */
    fun bytes(fields: List<Pair<String, Any>>): Int =
        2 + maxOf(0, fields.size - 1) + fields.sumOf { (k, v) -> JSONObject().put(k, v).toString().toByteArray(Charsets.UTF_8).size - 2 }

    private fun recentJson(list: List<RecentTx.Snapshot>): JSONArray = JSONArray().apply {
        for (s in list) {
            // Built by hand so the keys keep this order on every JSON library.
            put(JSONObject().put("hex", s.hex).put("agoMs", s.agoMs).put("durationMs", s.durationMs).put("source", s.source))
        }
    }
}
