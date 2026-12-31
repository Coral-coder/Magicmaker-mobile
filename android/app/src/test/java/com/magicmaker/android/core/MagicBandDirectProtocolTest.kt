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
        val env = MagicBandDirectProtocol.buildSetPersonalizedColorDirective(pal, serial = "test-1")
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

        val playEnv = MagicBandDirectProtocol.buildPlayCustomAnimationDirective(frames, serial = "p-1", loopCount = 2)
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
            val packets = MagicBandDirectProtocol.frameAmaGadget(env, maxWriteBytes = mtu)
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

        // 3. Stream 6 Alexa.Discovery / Discover directive (decompiled MDE layout): header (field 1),
        // NO endpoint (no field 2), payload (field 3) = { 1: { 1: { 1: token } } } with a 32-hex token.
        val discover = MagicBandDirectProtocol.buildDiscoverDirective()
        val discFields = pbFieldNumbers(discover)
        assertTrue("Discover has a header (field 1)", discFields.contains(1))
        assertTrue("Discover has NO endpoint (no field 2)", !discFields.contains(2))
        assertTrue("Discover has a payload (field 3)", discFields.contains(3))
        val discToken = pbBytes(pbBytes(pbBytes(pbBytes(discover, 3)!!, 1)!!, 1)!!, 1)!!
        assertEquals("Discover token is 32 hex chars", 32, discToken.size)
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
        val s0Pkts = MagicBandDirectProtocol.frameAmaControl(centralResp, maxWriteBytes = 20)
        val s6Pkts = MagicBandDirectProtocol.frameAmaGadget(discover, maxWriteBytes = 20)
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

    @Test
    fun directProtocolByteLayoutMatchesDecompiledSpec() {
        val p = MagicBandDirectProtocol
        // Control requests: field 1 only, no empty submessage (08 14 / 08 1C / 08 5A).
        assertArrayEquals(byteArrayOf(0x08, 0x14), p.buildGetDeviceInformationControl())
        assertArrayEquals(byteArrayOf(0x08, 0x1C), p.buildGetDeviceFeaturesControl())
        assertArrayEquals(byteArrayOf(0x08, 0x5A), p.buildGetFirmwareInformationControl())
        assertArrayEquals(byteArrayOf(0x08, 0x14), p.buildControlCommand(20))

        // Framing byte 0 = stream<<4 | appId<<2 | transaction.
        fun byte0(stream: Int, appId: Int, txn: Int): Int =
            p.frameAmaPacket(stream, byteArrayOf(0x01), appId = appId, transaction = txn, maxWriteBytes = 244)[0][0].toInt() and 0xFF
        assertEquals(0x00, byte0(p.AMA_STREAM_CONTROL, 0, 0))
        assertEquals(0x60, byte0(p.AMA_STREAM_GADGET, 0, 0))
        assertEquals(0x6B, byte0(p.AMA_STREAM_GADGET, 2, 3))
        assertEquals(0x06, byte0(p.AMA_STREAM_CONTROL, 1, 2))

        // Custom directive: { 1: header, 2: endpoint{1:serial}, 3: {"data":base64} }.
        val serial = "ABC123XYZ"
        val getDir = p.buildGetPersonalizedColorDirective(serial)
        assertTrue("header", pbFieldNumbers(getDir).contains(1))
        assertTrue("endpoint", pbFieldNumbers(getDir).contains(2))
        assertEquals(serial, String(pbBytes(pbBytes(getDir, 2)!!, 1)!!, Charsets.UTF_8))
        val header = pbBytes(getDir, 1)!!
        assertEquals(32, pbBytes(header, 3)!!.size)   // messageId
        assertEquals(32, pbBytes(header, 4)!!.size)   // correlationToken
        assertEquals("3.0", String(pbBytes(header, 5)!!, Charsets.UTF_8))

        // The JSON data payload wraps the inner protobuf (base64 unquoted) and round-trips.
        val knownInner = byteArrayOf(0x08, 0x2A, 0x10, 0x01, 0x18, 0x7F)
        val env = p.buildDirectiveEnvelope(p.NS_ANIMATION, p.DIR_PLAY_CUSTOM_ANIMATION, serial, knownInner)
        val payloadText = String(pbBytes(env, 3)!!, Charsets.UTF_8)
        assertTrue("data payload object", payloadText.startsWith("{\"data\":") && payloadText.endsWith("}"))
        assertTrue("base64 is not quoted", !payloadText.startsWith("{\"data\":\""))
        val parsed = p.parseEnvelope(env)!!
        assertEquals(p.NS_ANIMATION, parsed.namespace)
        assertEquals(p.DIR_PLAY_CUSTOM_ANIMATION, parsed.name)
        assertArrayEquals(knownInner, parsed.innerProtobuf)

        // The parser also accepts a quoted {"data":"base64"} form.
        val quotedPayload = ("{\"data\":\"" + java.util.Base64.getEncoder().encodeToString(knownInner) + "\"}").toByteArray(Charsets.UTF_8)
        val quotedEnv = pbWireField(1, pbBytes(env, 1)!!) + pbWireField(2, pbBytes(env, 2)!!) + pbWireField(3, quotedPayload)
        assertArrayEquals(knownInner, p.parseEnvelope(quotedEnv)!!.innerProtobuf)

        // base64Mime wraps at 76 characters and ends with a newline.
        val probe = ByteArray(90) { it.toByte() }
        val mime = p.base64Mime(probe)
        assertTrue("ends with newline", mime.endsWith("\n"))
        assertTrue("wraps at 76", mime.split("\n").all { it.length <= 76 })

        // Central information: { 1: 103, 9: { 1: 0, 13: { 1: name, 2: platform } } }.
        val central = p.buildCentralInformationResponse("MagicMaker", p.PLATFORM_ANDROID)
        assertEquals(103L, pbVarint(central, 1))
        val resp = pbBytes(central, 9)!!
        assertEquals(0L, pbVarint(resp, 1))
        val info = pbBytes(resp, 13)!!
        assertEquals("MagicMaker", String(pbBytes(info, 1)!!, Charsets.UTF_8))
        assertEquals(2L, pbVarint(info, 2))   // Android platform

        // AppId event parses its app id from payload field 1.
        assertEquals(5, p.parseAppId(byteArrayOf(0x08, 0x05)))
    }

    // --- Minimal protobuf field scanner (top level) for the byte-level checks ---
    private data class PbField(val field: Int, val wire: Int, val bytes: ByteArray, val varint: Long)

    private fun protoFields(bytes: ByteArray): List<PbField> {
        val out = ArrayList<PbField>()
        var i = 0
        fun readVarint(): Long? {
            var v = 0L
            var shift = 0
            while (i < bytes.size) {
                val b = bytes[i].toInt() and 0xFF; i++
                v = v or ((b.toLong() and 0x7F) shl shift)
                if (b and 0x80 == 0) return v
                shift += 7
                if (shift > 63) return null
            }
            return null
        }
        while (i < bytes.size) {
            val tag = readVarint() ?: break
            val field = (tag ushr 3).toInt()
            val wire = (tag and 7).toInt()
            when (wire) {
                0 -> { val v = readVarint() ?: break; out.add(PbField(field, wire, ByteArray(0), v)) }
                2 -> {
                    val len = (readVarint() ?: break).toInt()
                    if (len < 0 || i + len > bytes.size) break
                    out.add(PbField(field, wire, bytes.copyOfRange(i, i + len), 0L))
                    i += len
                }
                5 -> i += 4
                1 -> i += 8
                else -> break
            }
        }
        return out
    }

    private fun pbFieldNumbers(b: ByteArray): Set<Int> = protoFields(b).map { it.field }.toSet()
    private fun pbBytes(b: ByteArray, field: Int): ByteArray? =
        protoFields(b).firstOrNull { it.field == field && it.wire == 2 }?.bytes
    private fun pbVarint(b: ByteArray, field: Int): Long? =
        protoFields(b).firstOrNull { it.field == field && it.wire == 0 }?.varint

    private fun pbWireField(field: Int, value: ByteArray): ByteArray {
        val out = ArrayList<Byte>()
        var tag = (field.toLong() shl 3) or 2L
        do {
            var bb = (tag and 0x7F).toInt(); tag = tag ushr 7; if (tag != 0L) bb = bb or 0x80; out.add(bb.toByte())
        } while (tag != 0L)
        var len = value.size.toLong()
        do {
            var bb = (len and 0x7F).toInt(); len = len ushr 7; if (len != 0L) bb = bb or 0x80; out.add(bb.toByte())
        } while (len != 0L)
        value.forEach { out.add(it) }
        return out.toByteArray()
    }
}
