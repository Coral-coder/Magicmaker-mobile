package com.magicmaker.android.relay

import com.magicmaker.android.core.RecentTx
import org.json.JSONArray
import org.json.JSONObject
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertTrue
import org.junit.Test

class RelayCommandsTest {
    private class Calls {
        val notices = ArrayList<Triple<String, Int, String>>()
        val transmits = ArrayList<String>()
    }

    private fun handlers(calls: Calls) = RelayCommands.Handlers(
        transmit = { calls.transmits.add(it) },
        vibrate = {},
        interrogate = {},
        setScan = {},
        setAuto = {},
        setRecording = {},
        clearLive = {},
        setStarlightLoop = { _, _, _ -> },
        setTxLoop = { _, _, _ -> },
        setWakeupPreamble = {},
        setCommandBurst = {},
        setStarlightBurst = {},
        saveCustomPreset = { _, _ -> },
        removeLive = {},
        removeRawLive = { _, _ -> },
        deleteWandColor = {},
        clearWandLibrary = {},
        addAutoRule = { _, _, _, _ -> },
        deleteAutoRule = {},
        setAutoRuleEnabled = { _, _ -> },
        catalogJson = { JSONObject() },
        statusJson = { JSONObject().put("running", true) },
        liveJson = { JSONObject() },
        pairingJson = { JSONObject() },
        mbleTap = { _, _ -> },
        txNotice = { hex, ms, source -> calls.notices.add(Triple(hex, ms, source)) },
    )

    private fun run(calls: Calls, json: String): JSONObject = RelayCommands.execute(RelayCommands.parseBody(json)!!, handlers(calls))

    @Test
    fun txNoticeIsRecordedAndNeverTransmitted() {
        val calls = Calls()
        val reply = run(calls, """{"action":"tx_notice","hex":"83 01 e1 00 e9 05 01 02 03 04 05","durationMs":2500,"source":"esp32"}""")
        assertTrue(reply.getBoolean("ok"))
        assertEquals(listOf(Triple("8301E100E9050102030405", 2500, "esp32")), calls.notices)
        assertTrue(calls.transmits.isEmpty())
    }

    @Test
    fun txNoticeDefaultsAndLimits() {
        val calls = Calls()
        assertTrue(run(calls, """{"action":"TX_NOTICE","hex":"E9050102030405"}""").getBoolean("ok"))
        assertTrue(run(calls, """{"action":"tx_notice","hex":"8301E90100","durationMs":99999999,"source":"a-very-long-source-name"}""").getBoolean("ok"))
        assertTrue(run(calls, """{"action":"tx_notice","hex":"8301E90100","durationMs":-5,"source":"iphone"}""").getBoolean("ok"))
        assertEquals(
            listOf(
                Triple("8301E9050102030405", 2000, "remote"),
                Triple("8301E90100", 600_000, "a-very-long-"),
                Triple("8301E90100", 0, "iphone"),
            ),
            calls.notices,
        )
    }

    @Test
    fun txNoticeWithoutHexFails() {
        val calls = Calls()
        assertFalse(run(calls, """{"action":"tx_notice","durationMs":100}""").getBoolean("ok"))
        assertFalse(run(calls, """{"action":"tx_notice","hex":"  "}""").getBoolean("ok"))
        assertFalse(run(calls, """{"action":"tx_notice","hex":"8301"}""").getBoolean("ok"))
        assertTrue(calls.notices.isEmpty())
    }

    @Test
    fun txNoticeFeedsTheEchoFilter() {
        val ring = RecentTx()
        val h = handlers(Calls()).copy(txNotice = { hex, ms, source -> ring.note(hex, 1_000, ms.toLong(), source, remote = true) })
        RelayCommands.execute(JSONObject().put("action", "tx_notice").put("hex", "8301E100E9050102030405").put("durationMs", 2000).put("source", "esp32"), h)
        assertEquals("esp32", ring.sourceOf("8301E300E9050102030405", 2_000))
        assertTrue(ring.snapshot(2_000).single().remote)
    }

    @Test
    fun onlyTxNoticeHasABriefReply() {
        assertTrue(RelayCommands.isBriefReply(JSONObject().put("action", "tx_notice")))
        assertFalse(RelayCommands.isBriefReply(JSONObject().put("action", "transmit")))
        assertFalse(RelayCommands.isBriefReply(null))
    }

    // ---- Status layout (512-byte GATT value) ----

    private fun status(statusText: String = "Scanning", loops: Boolean = false, auto: Boolean = false): List<Pair<String, Any>> = listOf(
        "txPowerLevel" to 3, "txInterleave" to false, "showControlOnly" to true,
        "running" to true, "status" to statusText, "relayMode" to "BLE_GATT", "relayLinked" to true,
        "scanActive" to true, "autoEnabled" to auto, "recordSessionActive" to false, "keepAwake" to false,
        "packetsHeard" to 123456, "autoResponsesSent" to (if (auto) 120 else 0), "lightsHeard" to 1200,
        "wandDisplayColorIndex" to 27, "storeRevision" to 1234,
        "wakeupPreambleMs" to 520, "commandBurstMs" to 2000, "starlightBurstMs" to 500,
        "starlightLoopEnabled" to false, "txLoopEnabled" to loops,
        "starlightLoopPacketId" to -1L, "starlightIntervalMs" to 3000L,
        "txLoopPacketId" to (if (loops) 123456789L else -1L), "txLoopIntervalMs" to (if (loops) 4500L else 3000L),
        "httpPort" to 8765, "relayIp" to "", "hotspotSsid" to "", "hotspotPassword" to "",
        "activeSessionName" to "scan_2026-12-01_10-00-00.jsonl",
        "lastLightHex" to "8301E100E9150F0102030405060708090A0B0C0D0E0F101112131415",
        "lastHeardHex" to "8301CC03000100", "lastTransmitHex" to "",
        "lastLightLabel" to "Rainbow", "lastHeardLabel" to "Ping", "starlightLoopLabel" to "", "txLoopLabel" to "",
    )

    private val longHex = "8301E100E9150F0102030405060708090A0B0C0D0E0F101112131415"

    private fun snaps(n: Int, hex: (Int) -> String = { "8301E90100%02X".format(it) }): List<RecentTx.Snapshot> =
        (0 until n).map { RecentTx.Snapshot(hex(it), 1_000L * (it + 1), 2_000, "auto") }

    /** The keys of `fields` that end inside one GATT value, as the iPhone's leadingFields keeps them. */
    private fun delivered(fields: List<Pair<String, Any>>): List<String> =
        fields.indices.filter { RelayStatusLayout.bytes(fields.take(it + 1)) <= RelayStatusLayout.GATT_VALUE_BYTES }.map { fields[it].first }

    private fun recentCount(fields: List<Pair<String, Any>>): Int = (fields.first { it.first == "recentTx" }.second as JSONArray).length()

    @Test
    fun statusWithoutTransmissionsKeepsItsOrderAndAddsTheClock() {
        val base = status()
        val out = RelayStatusLayout.layout(base, 1_764_583_200_000L, emptyList())
        assertEquals(listOf("txPowerLevel", "txInterleave", "showControlOnly", "nowMs", "running", "status", "relayLinked", "scanActive", "keepAwake"), out.take(9).map { it.first })
        assertEquals("recentTx", out.last().first)
        assertEquals(0, recentCount(out))
        assertEquals("relayMode", out[out.size - 2].first)
        assertEquals(base.map { it.first }.toSet() + setOf("nowMs", "recentTx"), out.map { it.first }.toSet())
        // Nothing that reached the iPhone before is lost to the cut.
        val before = delivered(base).toSet() - "relayMode"
        assertTrue(delivered(out).containsAll(before))
        assertTrue("nowMs" in delivered(out))
        assertTrue("scanActive" in delivered(out))
    }

    @Test
    fun recentTxArrivesInsideTheGattValue() {
        for (base in listOf(status(), status(auto = true), status(loops = true, auto = true), status("Keeping band awake", loops = true))) {
            val out = RelayStatusLayout.layout(base, 1_764_583_200_000L, snaps(6))
            val got = delivered(out)
            assertTrue("recentTx" in got)
            assertTrue(recentCount(out) in 1..RelayStatusLayout.MAX_RECENT_TX)
            assertTrue("nowMs" in got && "scanActive" in got && "running" in got)
            // Every field the iPhone read before still reads the same: it arrives, or it holds
            // the value the iPhone assumes for a missing field.
            val defaults = mapOf(
                "autoEnabled" to "false", "recordSessionActive" to "false", "packetsHeard" to "0", "autoResponsesSent" to "0",
                "lightsHeard" to "0", "wandDisplayColorIndex" to "27", "storeRevision" to "0", "wakeupPreambleMs" to "520",
                "commandBurstMs" to "2000", "starlightBurstMs" to "500", "starlightLoopEnabled" to "false", "txLoopEnabled" to "false",
                "starlightLoopPacketId" to "-1", "starlightIntervalMs" to "3000", "txLoopPacketId" to "-1", "txLoopIntervalMs" to "3000",
            )
            for ((k, v) in base) {
                if (k !in delivered(base) || k == "relayMode") continue
                assertTrue("$k lost", k in got || defaults[k] == v.toString())
            }
            assertEquals(base.size + 2, out.size)
        }
    }

    @Test
    fun recentTxIsNewestFirstOnePerPacketAndOursOnly() {
        val list = listOf(
            RecentTx.Snapshot("8301E100E90100AA", 100, 2000, "auto"),
            RecentTx.Snapshot("8301E90100BB", 200, 500, "esp32", remote = true),
            RecentTx.Snapshot("8301E200E90100AA", 3000, 2000, "loop"),
            RecentTx.Snapshot("8301CC03000100", 4000, 600, "wake"),
        )
        val out = RelayStatusLayout.layout(status(), 5L, list)
        val arr = out.first { it.first == "recentTx" }.second as JSONArray
        assertEquals(2, arr.length())
        val first = arr.getJSONObject(0)
        assertEquals("8301E100E90100AA", first.getString("hex"))
        assertEquals(100L, first.getLong("agoMs"))
        assertEquals(2000L, first.getLong("durationMs"))
        assertEquals("auto", first.getString("source"))
        assertEquals(4, first.length())
        assertEquals("8301CC03000100", arr.getJSONObject(1).getString("hex"))
    }

    @Test
    fun recentTxIsCutToWhatFitsAndDroppedToTheEndWhenNothingFits() {
        // Long packets: fewer entries, never past the budget.
        val out = RelayStatusLayout.layout(status(loops = true, auto = true), 1_764_583_200_000L, snaps(4) { longHex.dropLast(2) + "%02X".format(it) })
        assertTrue("recentTx" in delivered(out))
        assertTrue(recentCount(out) in 1..3)
        // A budget nothing fits in: the usual order, recentTx last.
        val base = status()
        val tight = RelayStatusLayout.layout(base, 1L, snaps(3), budget = 100)
        assertEquals("recentTx", tight.last().first)
        assertEquals(3, recentCount(tight))
        assertEquals(RelayStatusLayout.layout(base, 1L, emptyList()).dropLast(1).map { it.first }, tight.dropLast(1).map { it.first })
    }
}
