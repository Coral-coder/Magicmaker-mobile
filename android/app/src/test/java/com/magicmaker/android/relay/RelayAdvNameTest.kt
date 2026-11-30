package com.magicmaker.android.relay

import org.junit.Assert.assertFalse
import org.junit.Assert.assertTrue
import org.junit.Test

class RelayAdvNameTest {
    private val tag: Int = 8 // "MM_AND" + two group bytes

    @Test
    fun shortNameGoesOutWithTheTag() {
        assertTrue(RelayAdvName.nameFits(8))
        assertTrue(RelayAdvName.tagFits(8, tag))
        // 2 + 15 name, 2 + 4 + 8 tag = 31 exactly.
        assertTrue(RelayAdvName.tagFits(15, tag))
    }

    @Test
    fun longerNameDropsTheTagButStaysWhole() {
        assertTrue(RelayAdvName.nameFits(16))
        assertFalse(RelayAdvName.tagFits(16, tag))
        assertTrue(RelayAdvName.nameFits(29))
    }

    @Test
    fun nameThatCannotFitIsLeftOutAndTheTagStays() {
        assertFalse(RelayAdvName.nameFits(30))
        assertTrue(RelayAdvName.tagFits(30, tag))
        assertFalse(RelayAdvName.nameFits(0))
        assertTrue(RelayAdvName.tagFits(0, tag))
    }
}
