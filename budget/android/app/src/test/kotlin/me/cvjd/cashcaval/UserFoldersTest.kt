package me.cvjd.cashcaval

import org.junit.Assert.assertEquals
import org.junit.Test

class UserFoldersTest {
    private fun name(documentId: String) = UserFolders.nameOnStorage(documentId) {
        mapOf("primary" to "Internal storage", "1234-5678" to "SD card")[it]
    }

    @Test
    fun `a folder of the phone is named by its path`() {
        assertEquals("Documents", name("primary:Documents"))
        assertEquals("Documents/Bank", name("primary:Documents/Bank"))
        assertEquals("Internal storage", name("primary:"))
    }

    @Test
    fun `a folder of another storage starts with the storage`() {
        assertEquals("SD card/Backups", name("1234-5678:Backups"))
        assertEquals("SD card", name("1234-5678:"))
        assertEquals("9ABC-DEF0/Backups", name("9ABC-DEF0:Backups"))
    }

    @Test
    fun `the shortcut of older phones stands for Documents`() {
        assertEquals("Documents/Bank", name("home:Bank"))
    }
}
