package com.hoshizora.xpenzes.feature.groups

import kotlinx.coroutines.runBlocking
import org.junit.Assert.assertEquals
import org.junit.Assert.assertNull
import org.junit.Test
import java.io.IOException

/** specs/group-detail.md rule 9. */
class GroupGoneTest {
    @Test fun tellsDeletedFromRemoved() = runBlocking {
        assertEquals(GroupGone.Deleted, goneReason(GroupNotVisibleException()) { true })
        assertEquals(GroupGone.NoAccess, goneReason(GroupNotVisibleException()) { false })
    }

    /** An expired sign-in sees no groups either, and then the second question fails too. */
    @Test fun cannotTell() = runBlocking {
        assertNull(goneReason(GroupNotVisibleException()) { throw IOException("offline") })
        assertNull(goneReason(IOException("offline")) { true })
    }
}
