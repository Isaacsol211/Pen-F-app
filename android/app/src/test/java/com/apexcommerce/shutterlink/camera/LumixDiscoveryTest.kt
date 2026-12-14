package com.apexcommerce.shutterlink.camera

import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertNotNull
import org.junit.Assert.assertNull
import org.junit.Assert.assertTrue
import org.junit.Test

/** The LX100 report: phone on a home router (192.168.18.x), camera never at 192.168.54.1. */
class LumixDiscoveryTest {

    // MARK: Subnet check

    @Test fun discoversOnlyOffTheLumixAccessPoint() {
        assertTrue(LumixDiscovery.shouldDiscover("192.168.18.127"))   // the tester's phone
        assertTrue(LumixDiscovery.shouldDiscover("10.0.0.23"))
        assertTrue(LumixDiscovery.shouldDiscover("192.168.0.40"))     // a home router on 192.168.0.x
        assertFalse(LumixDiscovery.shouldDiscover("192.168.54.10"))   // on the camera's own Wi-Fi
        assertFalse(LumixDiscovery.shouldDiscover(null))              // not on Wi-Fi
        assertTrue(LumixDiscovery.shouldDiscover("192.168.154.2"))   // not fooled by a longer octet…
        assertTrue(LumixDiscovery.shouldDiscover("192.168.5.4"))      // …or a shorter one
    }

    @Test fun otherNetworkNamesTheCameraSubnet() {
        assertEquals("192.168.54", CameraNetwork.otherNetwork("192.168.18.127", "192.168.54.1"))
        assertNull(CameraNetwork.otherNetwork("192.168.54.2", "192.168.54.1"))
        assertNull(CameraNetwork.otherNetwork("192.168.18.127", "192.168.18.40"))   // Via Network: same router
        assertNull(CameraNetwork.otherNetwork("192.168.18.127", "10.0.2.2:8082"))   // emulator mock
    }

    @Test fun homeRouterAddressMatchesNoCameraBrand() {
        assertEquals(CameraBrand.entries, BrandDetector.candidates("192.168.18.127"))
        assertEquals(listOf(CameraBrand.PANASONIC), BrandDetector.candidates("192.168.54.3"))
    }

    // MARK: SSDP

    @Test fun mSearchIsWellFormed() {
        val m = Ssdp.mSearch("urn:schemas-upnp-org:device:MediaServer:1")
        assertTrue(m.startsWith("M-SEARCH * HTTP/1.1\r\n"))
        assertTrue(m.contains("HOST: 239.255.255.250:1900\r\n"))
        assertTrue(m.contains("MAN: \"ssdp:discover\"\r\n"))
        assertTrue(m.contains("ST: urn:schemas-upnp-org:device:MediaServer:1\r\n"))
        assertTrue(m.endsWith("\r\n\r\n"))
    }

    @Test fun parsesASearchReply() {
        val reply = "HTTP/1.1 200 OK\r\n" +
            "CACHE-CONTROL: max-age=1800\r\n" +
            "EXT:\r\n" +
            "Location: http://192.168.18.40:60606/Server0/ddd\r\n" +
            "SERVER: Panasonic-UPnP-MW/1.0 UPnP/1.0\r\n" +
            "ST: urn:schemas-upnp-org:device:MediaServer:1\r\n" +
            "USN: uuid:4D454930-0100-1000-8001-A0CC2B000000::urn:schemas-upnp-org:device:MediaServer:1\r\n\r\n"
        val r = Ssdp.parseResponse(reply)
        assertNotNull(r)
        r!!
        assertEquals("http://192.168.18.40:60606/Server0/ddd", r.location)
        assertEquals("urn:schemas-upnp-org:device:MediaServer:1", r.st)
        assertTrue(r.server!!.contains("Panasonic"))
        assertEquals("192.168.18.40", Ssdp.hostOf(r.location))
    }

    @Test fun parsesANotifyWithBareNewlines() {
        val notify = "NOTIFY * HTTP/1.1\nHOST: 239.255.255.250:1900\nNT: upnp:rootdevice\nLOCATION: http://192.168.18.41:60606/Lumix/Server0/ddd\n\n"
        val r = Ssdp.parseResponse(notify)!!
        assertEquals("upnp:rootdevice", r.st)
        assertEquals("192.168.18.41", Ssdp.hostOf(r.location))
    }

    @Test fun ignoresSearchesAndRepliesWithoutLocation() {
        assertNull(Ssdp.parseResponse(Ssdp.mSearch("ssdp:all")))   // another phone's search
        assertNull(Ssdp.parseResponse("HTTP/1.1 200 OK\r\nST: ssdp:all\r\n\r\n"))
        assertNull(Ssdp.parseResponse("HTTP/1.1 404 Not Found\r\nLOCATION: http://192.168.18.2/\r\n\r\n"))
        assertNull(Ssdp.parseResponse(""))
    }

    @Test fun onlyLocalPlainHttpLocationsAreUsed() {
        assertEquals("192.168.18.40", Ssdp.hostOf("http://192.168.18.40:60606/Server0/ddd"))
        assertNull(Ssdp.hostOf("http://8.8.8.8:60606/Server0/ddd"))     // not on the local network
        assertNull(Ssdp.hostOf("https://192.168.18.40/desc.xml"))
        assertNull(Ssdp.hostOf("not a url"))
    }

    @Test fun readsALumixDescription() {
        val xml = """<?xml version="1.0"?>
            <root xmlns="urn:schemas-upnp-org:device-1-0" xmlns:pana="urn:schemas-panasonic-com:pana">
              <device>
                <deviceType>urn:schemas-upnp-org:device:MediaServer:1</deviceType>
                <friendlyName>DMC-LX100</friendlyName>
                <manufacturer>Panasonic</manufacturer>
                <modelName>LUMIX</modelName>
                <modelNumber>DMC-LX100</modelNumber>
                <pana:X_CamCapability>X</pana:X_CamCapability>
              </device>
            </root>"""
        val d = Ssdp.parseDescription(xml, "192.168.18.40")!!
        assertTrue(d.isPanasonic)
        assertEquals("DMC-LX100", d.model)
        assertEquals("LUMIX LX100", ModelProfiles.find(CameraBrand.PANASONIC, d.model)?.name)
    }

    @Test fun rejectsOtherMediaServers() {
        val router = "<root><device><manufacturer>TP-Link &amp; Co</manufacturer><modelName>Archer</modelName></device></root>"
        val d = Ssdp.parseDescription(router, "192.168.18.1")!!
        assertFalse(d.isPanasonic)
        assertEquals("TP-Link & Co", d.manufacturer)
        assertNull(Ssdp.parseDescription("<html>nope</html>", "192.168.18.1"))
    }

    // MARK: Model table

    @Test fun lx100BodiesAreInTheTable() {
        for (reported in listOf("DMC-LX100", "LX100", "Panasonic DMC-LX100", "DMC-LX100 (mock)")) {
            assertEquals(reported, "LUMIX LX100", ModelProfiles.find(CameraBrand.PANASONIC, reported)?.name)
        }
        for (reported in listOf("DC-LX100M2", "LX100M2", "LX100 II")) {
            assertEquals(reported, "LUMIX LX100 II", ModelProfiles.find(CameraBrand.PANASONIC, reported)?.name)
        }
        // Same 2014 profile family as the GH4 / GM5 entries: standard or no pairing, both researched.
        val lx100 = ModelProfiles.find(CameraBrand.PANASONIC, "DMC-LX100")!!
        assertEquals(2014, lx100.year)
        assertEquals(LumixPairing.STANDARD, lx100.pairing)
    }

    // MARK: Errors

    @Test fun wrongNetworkErrorTellsTheUserWhatToDo() {
        val text = BrandDetector.notFoundMessage("192.168.18.127", ssid = "HomeWiFi", samsung = true)
        assertTrue(text, text.contains("another Wi-Fi network \"HomeWiFi\" (192.168.18.127)"))
        assertTrue(text, text.contains("192.168.54.x"))
        assertTrue(text, text.contains("Switch to mobile data"))
        assertTrue(text, text.contains("Keep Wi-Fi connection"))
        assertTrue(text, text.contains("Camera address"))
        val other = BrandDetector.notFoundMessage("192.168.18.127")
        assertFalse(other, other.contains("Samsung"))
        // On a camera subnet the old, shorter message stays.
        assertTrue(BrandDetector.notFoundMessage("192.168.54.3").startsWith("No camera answered (this phone is at 192.168.54.3)"))
    }
}
