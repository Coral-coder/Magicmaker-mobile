package com.magicmaker.android.core

import org.junit.Assert.assertArrayEquals
import org.junit.Assert.assertEquals
import org.junit.Assert.assertNotNull
import org.junit.Assert.assertTrue
import org.junit.Test

class MagicBandDirectProtocolTest {

    @Test
    fun animagictotlEncodeDecodeRoundTrip() {
        val frames = listOf(
            AnimagictotlFrame(
                durationMs = 150,
                leds = listOf(
                    RGB8(0, 210, 255),
                    RGB8(255, 40, 80),
                    RGB8(40, 255, 110),
                    RGB8(160, 40, 255),
                    RGB8(255, 210, 0),
                ),
            ),
            AnimagictotlFrame(
                durationMs = 300,
                leds = listOf(
                    RGB8(10, 20, 30),
                    RGB8(40, 50, 60),
                    RGB8(70, 80, 90),
                    RGB8(100, 110, 120),
                    RGB8(130, 140, 150),
                ),
            ),
        )
        val encoded: ByteArray = Animagictotl.encode(frames)
        assertEquals(Animagictotl.HEADER_SIZE + 2 * Animagictotl.FRAME_SIZE, encoded.size)
        val decoded: List<AnimagictotlFrame> = Animagictotl.decode(encoded)
        assertEquals(frames, decoded)
    }

    @Test
    fun everyPaletteAndStyleFitsCustomizeAssetLimit() {
        assertTrue(MagicBandDirectProtocol.PALETTES.size >= 18)
        for (palette in MagicBandDirectProtocol.PALETTES) {
            for (style in MagicBandDirectProtocol.SequenceStyle.entries) {
                val frames = MagicBandDirectProtocol.generateSequence(palette, style, speedMs = 120)
                assertTrue("${palette.id}/${style.name} non-empty", frames.isNotEmpty())
                assertTrue(
                    "${palette.id}/${style.name} <= 31 frames",
                    frames.size <= Animagictotl.MAX_CUSTOM_ASSET_FRAMES,
                )
                val bytes = Animagictotl.encode(frames)
                assertTrue(
                    "${palette.id}/${style.name} <= 750 bytes (was ${bytes.size})",
                    bytes.size <= Animagictotl.MAX_CUSTOM_ASSET_BYTES,
                )
                assertEquals(frames, Animagictotl.decode(bytes))
            }
        }
    }

    @Test
    fun labHexConvertsToValidAnimagictotlSequence() {
        val sampleHexes = listOf(
            PacketBuilder.preset(PacketBuilder.Color.CYAN),
            PacketBuilder.dual(PacketBuilder.Color.BRIGHT_PURPLE, PacketBuilder.Color.PINK),
            PacketBuilder.rainbow5(),
        )
        for (hex in sampleHexes) {
            val frames = MagicBandDirectProtocol.framesFromLabHex(hex)
            assertNotNull("timeline decoded for $hex", frames)
            assertTrue("non-empty frames for $hex", frames!!.isNotEmpty())
            val bytes = Animagictotl.encode(frames)
            assertTrue("<= 750B for $hex", bytes.size <= Animagictotl.MAX_CUSTOM_ASSET_BYTES)
            assertEquals(frames, Animagictotl.decode(bytes))
        }
    }

    @Test
    fun setPersonalizedColorDirectiveRoundTrip() {
        val pal = MagicBandDirectProtocol.PALETTES.first { it.id == "figment" }
        val env = MagicBandDirectProtocol.buildSetPersonalizedColorDirective(pal, messageId = "test-1")
        val parsed = MagicBandDirectProtocol.parseEnvelope(env)
        assertNotNull(parsed)
        assertEquals(MagicBandDirectProtocol.NS_IN_PARK, parsed!!.namespace)
        assertEquals(MagicBandDirectProtocol.DIR_SET_PERSONALIZED_COLOR, parsed.name)
        val colors = MagicBandDirectProtocol.parsePersonalizedColorStatus(parsed.innerProtobuf)
        assertNotNull(colors)
        assertEquals(listOf(pal.primary, pal.secondary, pal.accent), colors)
    }

    @Test
    fun customizeAssetAndPlayCustomDirectivesParseCleanly() {
        val pal = MagicBandDirectProtocol.PALETTES.first { it.id == "sorcerer" }
        val frames = MagicBandDirectProtocol.generateSequence(pal, MagicBandDirectProtocol.SequenceStyle.SWIRL)
        val assetEnv = MagicBandDirectProtocol.buildCustomizeAssetDirective(3, frames, "a-1")
        val parsedAsset = MagicBandDirectProtocol.parseEnvelope(assetEnv)
        assertNotNull(parsedAsset)
        assertEquals(MagicBandDirectProtocol.NS_ASSET, parsedAsset!!.namespace)
        assertEquals(MagicBandDirectProtocol.DIR_CUSTOMIZE_ASSET, parsedAsset.name)
        assertTrue(parsedAsset.innerProtobuf.size > 100)

        val playEnv = MagicBandDirectProtocol.buildPlayCustomAnimationDirective(frames, loopCount = 2, messageId = "p-1")
        val parsedPlay = MagicBandDirectProtocol.parseEnvelope(playEnv)
        assertNotNull(parsedPlay)
        assertEquals(MagicBandDirectProtocol.NS_ANIMATION, parsedPlay!!.namespace)
        assertEquals(MagicBandDirectProtocol.DIR_PLAY_CUSTOM_ANIMATION, parsedPlay.name)
    }

    @Test
    fun amaStream6FramingAndReassemblyAcrossSmallAndLargeMtu() {
        val pal = MagicBandDirectProtocol.PALETTES.first { it.id == "haunted" }
        val frames = MagicBandDirectProtocol.generateSequence(pal, MagicBandDirectProtocol.SequenceStyle.SWIRL)
        val env = MagicBandDirectProtocol.buildCustomizeAssetDirective(4, frames, "mtu-test")
        assertTrue("large multi-packet payload", env.size > 300)

        for (mtu in listOf(20, 64, 185)) {
            val packets = MagicBandDirectProtocol.frameAmaGadget(env, txnId = 5, maxWriteBytes = mtu)
            assertTrue("at least one packet for mtu=$mtu", packets.isNotEmpty())
            assertEquals(6, MagicBandDirectProtocol.AMA_STREAM_GADGET)
            // Verify stream 6 & txnId on byte 0 and INITIAL/CONTINUE/FINAL on byte 1.
            packets.forEachIndexed { i, pkt ->
                assertTrue("packet within mtu=$mtu", pkt.size <= mtu)
                val b0 = pkt[0].toInt() and 0xFF
                val b1 = pkt[1].toInt() and 0xFF
                assertEquals(MagicBandDirectProtocol.AMA_STREAM_GADGET, (b0 ushr 4) and 0x0F)
                assertEquals(i and 0x0F, (b1 ushr 4) and 0x0F)
                val expectedType = when {
                    i == 0 -> 0x00
                    i == packets.lastIndex -> 0x08
                    else -> 0x04
                }
                assertEquals("txnType at pkt $i (mtu=$mtu)", expectedType, b1 and 0x0C)
            }
            val reassembler = MagicBandDirectProtocol.AmaStreamReassembler()
            var assembled: MagicBandDirectProtocol.AmaFrame? = null
            for (pkt in packets) {
                val res = reassembler.feed(pkt)
                if (res != null) assembled = res
            }
            assertNotNull("reassembled payload for mtu=$mtu", assembled)
            assertEquals(MagicBandDirectProtocol.AMA_STREAM_GADGET, assembled!!.streamId)
            assertArrayEquals("exact payload match for mtu=$mtu", env, assembled.payload)
        }
    }

    @Test
    fun amaHandshakeVersionControlAndDiscoverRoundTrip() {
        // 1. 20-byte AMA Version Packet sent by band on CCCD subscribe (0x36740)
        val verPkt = byteArrayOf(
            0xFE.toByte(), 0x03, 0x03, 0x00,
            0x00, 0xB9.toByte(), // packetSize = 185
            0x04, 0x00,          // maxTransactionSize = 1024
            0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0,
        )
        val ver = MagicBandDirectProtocol.parseAmaVersionPacket(verPkt)
        assertNotNull(ver)
        assertEquals(3, ver!!.major)
        assertEquals(0, ver.minor)
        assertEquals(185, ver.packetSize)
        assertEquals(1024, ver.maxTransactionSize)

        // 2. Stream 0 GET_DEVICE_INFORMATION (20) & GET_DEVICE_FEATURES (28)
        val devInfoCtrl = MagicBandDirectProtocol.buildGetDeviceInformationControl()
        val parsedInfo = MagicBandDirectProtocol.parseControlEnvelope(devInfoCtrl)
        assertNotNull(parsedInfo)
        assertEquals(MagicBandDirectProtocol.CMD_GET_DEVICE_INFORMATION, parsedInfo!!.command)
        assertEquals(false, parsedInfo.isResponse)

        val devFeatCtrl = MagicBandDirectProtocol.buildGetDeviceFeaturesControl()
        val parsedFeat = MagicBandDirectProtocol.parseControlEnvelope(devFeatCtrl)
        assertNotNull(parsedFeat)
        assertEquals(MagicBandDirectProtocol.CMD_GET_DEVICE_FEATURES, parsedFeat!!.command)

        // 3. Stream 6 Alexa.Discovery / Discover directive.
        // Must equal Amazon's Alexa Gadgets reference Discover directive byte-for-byte (31 bytes):
        // DirectiveParserProto{ directive{ header{ namespace="Alexa.Discovery", name="Discover" } } }.
        val discover = MagicBandDirectProtocol.buildDiscoverDirective("disc-1")
        val discoverRef = byteArrayOf(
            0x0a, 0x1d, 0x0a, 0x1b, 0x0a, 0x0f,
            0x41, 0x6c, 0x65, 0x78, 0x61, 0x2e, 0x44, 0x69, 0x73, 0x63, 0x6f, 0x76, 0x65, 0x72, 0x79,
            0x12, 0x08, 0x44, 0x69, 0x73, 0x63, 0x6f, 0x76, 0x65, 0x72,
        )
        assertArrayEquals("Discover directive matches Amazon's Alexa Gadgets reference bytes", discoverRef, discover)
        val parsedDisc = MagicBandDirectProtocol.parseEnvelope(discover)
        assertNotNull(parsedDisc)
        assertEquals(MagicBandDirectProtocol.NS_DISCOVERY, parsedDisc!!.namespace)
        assertEquals(MagicBandDirectProtocol.DIR_DISCOVER, parsedDisc.name)

        // 4. Stream 0 GET_CENTRAL_INFORMATION (103) response with CentralInformation
        val centralResp = MagicBandDirectProtocol.buildCentralInformationResponse("MagicMaker", MagicBandDirectProtocol.PLATFORM_IOS)
        val parsedCentral = MagicBandDirectProtocol.parseControlEnvelope(centralResp)
        assertNotNull(parsedCentral)
        assertEquals(MagicBandDirectProtocol.CMD_GET_CENTRAL_INFORMATION, parsedCentral!!.command)
        assertEquals(true, parsedCentral.isResponse)
        assertEquals(0, parsedCentral.errorCode)

        // 5. Interleaved Stream 0 & Stream 6 reassembly
        val s0Pkts = MagicBandDirectProtocol.frameAmaControl(centralResp, txnId = 2, maxWriteBytes = 20)
        val s6Pkts = MagicBandDirectProtocol.frameAmaGadget(discover, txnId = 3, maxWriteBytes = 20)
        assertTrue(s6Pkts.size >= 2)
        val reassembler = MagicBandDirectProtocol.AmaStreamReassembler()
        var got0: ByteArray? = null
        var got6: ByteArray? = null
        val maxLen = maxOf(s0Pkts.size, s6Pkts.size)
        for (i in 0 until maxLen) {
            if (i < s6Pkts.size) {
                reassembler.feed(s6Pkts[i])?.let {
                    assertEquals(MagicBandDirectProtocol.AMA_STREAM_GADGET, it.streamId)
                    got6 = it.payload
                }
            }
            if (i < s0Pkts.size) {
                reassembler.feed(s0Pkts[i])?.let {
                    assertEquals(MagicBandDirectProtocol.AMA_STREAM_CONTROL, it.streamId)
                    got0 = it.payload
                }
            }
        }
        assertArrayEquals(centralResp, got0)
        assertArrayEquals(discover, got6)
    }
}
