package io.github.wmuxandroid.ui.fleet

import io.github.wmuxandroid.net.SessionRow
import org.junit.Assert.assertEquals
import org.junit.Assert.assertNull
import org.junit.Test

class SelectionTest {
    private val rows = listOf(SessionRow(id = "s1"), SessionRow(id = "s2"))

    @Test fun keepsListedSelection() = assertEquals("s2", validSelection("s2", rows))

    @Test fun dropsVanishedSelection() = assertNull(validSelection("gone", rows))

    @Test fun noSelectionStaysNone() = assertNull(validSelection(null, rows))

    @Test fun emptyListDropsSelection() = assertNull(validSelection("s1", emptyList()))
}
