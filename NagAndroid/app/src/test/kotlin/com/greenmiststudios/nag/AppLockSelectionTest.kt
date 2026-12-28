package com.greenmiststudios.nag

import org.junit.Assert.assertEquals
import org.junit.Test

class AppLockSelectionTest {
    @Test
    fun checkboxChangesFromOneRenderUseTheLatestSelection() {
        val selection = AppLockSelection(setOf("example.games"))
        val onCheckedChange = selection::update

        assertEquals(setOf("example.games", "example.social"), onCheckedChange("example.social", true))
        assertEquals(setOf("example.games", "example.social", "example.video"), onCheckedChange("example.video", true))
        assertEquals(setOf("example.social", "example.video"), onCheckedChange("example.games", false))
        assertEquals(setOf("example.social", "example.video"), selection.selected)
    }
}
