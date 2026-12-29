package me.cvjd.cashcaval

import org.junit.Assert.assertFalse
import org.junit.Assert.assertTrue
import org.junit.Test

class AccessibilityTreeTest {
    private val own = "me.cvjd.cashcaval/me.cvjd.cashcaval.CashcavalScanService"
    private val reader = "com.example.reader/.ReaderService"

    private fun onlyOwn(enabled: String?) = AccessibilityTree.hasOnlyServicesOf("me.cvjd.cashcaval", enabled)

    @Test
    fun `only the scan service leaves the tree unread`() {
        assertTrue(onlyOwn(own))
        assertTrue(onlyOwn("$own:"))
        assertFalse(onlyOwn("$own:$reader"))
        assertFalse(onlyOwn("$reader:$own"))
        assertFalse(onlyOwn(reader))
        assertFalse(onlyOwn("me.cvjd.cashcaval.other/.Service"))
    }

    @Test
    fun `accessibility without a service in the setting is a test tool that reads the tree`() {
        assertFalse(onlyOwn(null))
        assertFalse(onlyOwn(""))
    }
}
