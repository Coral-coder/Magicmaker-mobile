package com.magicmaker.android.core

import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertNull
import org.junit.Assert.assertTrue
import org.junit.Test

class RecentTxTest {
    private val effect = "8301E100E9050102030405"

    @Test
    fun keyDropsFramingSpacesCaseAndGuardMarkers() {
        val key = RecentTx.keyOf(effect)
        assertEquals("E9050102030405", key)
        assertEquals(key, RecentTx.keyOf("83 01 e2 00 e9 05 01 02 03 04 05"))
        assertEquals(key, RecentTx.keyOf("E300E9050102030405"))
        assertEquals(key, RecentTx.keyOf("8301E000E9050102030405"))
        assertEquals(key, RecentTx.keyOf("8301E9050102030405"))
        // A whole advertising structure: length, FF, company id.
        assertEquals(key, RecentTx.keyOf("0CFF8301E100E9050102030405"))
    }

    @Test
    fun keyMatchesEveryRotationOfTheSendFilter() {
        val keys = (0..3).map { RecentTx.keyOf(PacketFilters.rotatingGuard(effect, it)) }.toSet()
        assertEquals(setOf("E9050102030405"), keys)
    }

    @Test
    fun keyKeepsRecordsThatAreNotMarkers() {
        // CC03 before the marker stays; a different effect byte is a different key.
        assertEquals("CC03000100E9050102030405", RecentTx.keyOf("8301CC03000100E100E9050102030405"))
        assertFalse(RecentTx.keyOf(effect) == RecentTx.keyOf("8301E100E9050102030406"))
        // E1 with a value is not a marker.
        assertEquals("E101AAE90100", RecentTx.keyOf("8301E101AAE90100"))
        // A record that runs past the end is kept as it is, as is a trailing odd byte.
        assertEquals("E9", RecentTx.keyOf("8301E100E9"))
        assertEquals("E90501", RecentTx.keyOf("8301E90501"))
        assertEquals("", RecentTx.keyOf(""))
        assertEquals("", RecentTx.keyOf("8301"))
    }

    @Test
    fun matchesInsideTheWindowOnly() {
        val ring = RecentTx()
        ring.note(effect, nowMs = 10_000, durationMs = 2_000, source = "local")
        val other = PacketFilters.rotatingGuard(effect, 2)
        assertFalse(ring.matches(other, 9_499))
        assertTrue(ring.matches(other, 9_500))
        assertTrue(ring.matches(other, 11_000))
        assertTrue(ring.matches(other, 13_500))
        assertFalse(ring.matches(other, 13_501))
        assertFalse(ring.matches("8301E100E9050102030499", 11_000))
        assertEquals("local", ring.sourceOf(effect, 11_000))
        assertNull(ring.sourceOf(effect, 20_000))
    }

    @Test
    fun emptyHexIsNeverNotedOrMatched() {
        val ring = RecentTx()
        ring.note("", 0, 1000, "local")
        ring.note("8301", 0, 1000, "local")
        assertEquals(0, ring.size())
        assertFalse(ring.matches("", 10))
        assertFalse(ring.matches("8301", 10))
    }

    @Test
    fun touchingBurstsOfOnePacketAreOneEntry() {
        val ring = RecentTx()
        // A keep-awake stream: 600 ms slices with a 150 ms settle between them.
        var t = 0L
        repeat(100) {
            ring.note(PacketBuilder.WAKEUP_PING, t, 600, "wake")
            t += 750
        }
        assertEquals(1, ring.size())
        val snap = ring.snapshot(t)
        assertEquals(1, snap.size)
        assertEquals(t, snap[0].agoMs)
        assertEquals(99 * 750L + 600, snap[0].durationMs)
        // After a pause longer than the merge gap it is a new entry.
        ring.note(PacketBuilder.WAKEUP_PING, t + 5_000, 600, "wake")
        assertEquals(2, ring.size())
        // Another source is its own entry.
        ring.note(PacketBuilder.WAKEUP_PING, t + 5_100, 600, "esp32", remote = true)
        assertEquals(3, ring.size())
    }

    @Test
    fun ringIsCappedAndPruned() {
        val ring = RecentTx(capacity = 8)
        for (i in 0 until 20) ring.note("8301E90100%02X".format(i), i * 10L, 100, "local")
        assertEquals(8, ring.size())
        assertFalse(ring.matches("8301E9010000", 200))
        assertTrue(ring.matches("8301E9010013", 200))
        // Older than 60 s after the end: gone.
        ring.matches("8301E9010013", 60_300)
        assertEquals(0, ring.size())
    }

    @Test
    fun snapshotIsNewestFirstAndRecent() {
        val ring = RecentTx()
        for (i in 0 until 20) ring.note("8301E90100%02X".format(i), i * 1_000L, 500, if (i % 2 == 0) "auto" else "loop")
        val now = 40_000L
        val snap = ring.snapshot(now)
        // Ended less than 30 s ago: started after 9.5 s, so entries 10..19; at most 12.
        assertEquals(10, snap.size)
        assertEquals("8301E9010013", snap.first().hex)
        assertEquals(21_000L, snap.first().agoMs)
        assertEquals(500L, snap.first().durationMs)
        assertEquals("loop", snap.first().source)
        assertEquals("8301E901000A", snap.last().hex)
        assertTrue(RecentTx().snapshot(0).isEmpty())
        val many = RecentTx()
        for (i in 0 until 30) many.note("8301E90100%02X".format(i), i * 10L, 100, "local")
        assertEquals(RecentTx.SNAPSHOT_MAX, many.snapshot(400).size)
    }

    @Test
    fun concurrentUseIsSafe() {
        val ring = RecentTx()
        val threads = (0 until 4).map { n ->
            Thread {
                for (i in 0 until 2_000) {
                    ring.note("8301E90100%02X".format((i + n) and 0xFF), i.toLong(), 50, "t$n")
                    ring.matches("8301E9010001", i.toLong())
                    ring.snapshot(i.toLong())
                }
            }
        }
        threads.forEach { it.start() }
        threads.forEach { it.join() }
        assertTrue(ring.size() <= RecentTx.CAPACITY)
    }
}
