package io.github.wmuxandroid

import io.github.wmuxandroid.data.PairLink
import io.github.wmuxandroid.data.PairLink.Parsed
import org.junit.Assert.assertEquals
import org.junit.Test

class PairLinkTest {
    @Test fun qrPayload() {
        assertEquals(
            Parsed.Phone("https://mac.tail1234.ts.net", "ABCD2345"),
            PairLink.parse("https://mac.tail1234.ts.net/pair?code=ABCD2345"),
        )
    }

    @Test fun qrWithPortAndLowercase() {
        assertEquals(
            Parsed.Phone("http://100.64.1.2:7681", "ABCD2345"),
            PairLink.parse(" http://100.64.1.2:7681/pair?code=abcd2345 \n"),
        )
    }

    @Test fun bareHostNoCode() {
        assertEquals(Parsed.Phone("https://mac.ts.net", null), PairLink.parse("mac.ts.net"))
    }

    @Test fun bareCode() {
        assertEquals(Parsed.Phone(null, "ABCD2345"), PairLink.parse("abcd 2345"))
    }

    @Test fun badCodeDropped() {
        assertEquals(Parsed.Phone("https://h", null), PairLink.parse("https://h/pair?code=ABCD0O1I"))
    }

    @Test fun computerLinkRefused() {
        assertEquals(Parsed.ComputerLink, PairLink.parse("https://h.ts.net/pair#wmux-desktop-code=ABCD2345"))
    }

    @Test fun filterInput() {
        assertEquals("ABCD2345", PairLink.filterCodeInput("ab-cd 2345 99"))
        assertEquals("A2", PairLink.filterCodeInput("a0O1I2"))
    }
}
