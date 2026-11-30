package com.magicmaker.android.core

/**
 * Where each of the band's five LEDs sits on its square face, as (column, row) in a 3 x 3 grid
 * (0 = left/top, 2 = right/bottom). LED0 is the centre core; LED1…4 are the corners in ring order,
 * clockwise from top-right. The one place the layout lives, parallel to iOS `BandLayout.spot`
 * (ios/MagicMaker/Core/BandFrameGenerator.swift). Confirmed on a real band with one single-LED
 * packet per LED (8301E905000F0F35B0 lights LED0, 8301E905000F0E35B0/55/75/95 light LED1…4).
 *
 * This is the hardware LED order (the index into a decoded `animagictotl` frame's five LEDs). It is
 * not the broadcast-side zone numbering Z1..Z5 that [BandEffectModel.perLed] uses.
 */
object BandLayout {
    /** One grid position: column and row, each 0..2. */
    data class Spot(val col: Int, val row: Int)

    /** LED0 … LED4, in hardware order. */
    val spot: List<Spot> = listOf(
        Spot(1, 1),   // LED0 centre core
        Spot(2, 0),   // LED1 top-right
        Spot(2, 2),   // LED2 bottom-right
        Spot(0, 2),   // LED3 bottom-left
        Spot(0, 0),   // LED4 top-left
    )
}
