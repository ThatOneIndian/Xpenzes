package com.hoshizora.xpenzes.feature.friends

import org.junit.Assert.assertEquals
import org.junit.Test

class FriendsTest {
    @Test fun searchTextCannotChangeTheFilter() {
        assertEquals("darsh", FriendsApi.sanitizedQuery("  darsh "))
        assertEquals("aborid.eq.1", FriendsApi.sanitizedQuery("a,b)or(id.eq.1"))
        assertEquals("50", FriendsApi.sanitizedQuery("50%*"))
        assertEquals("xy", FriendsApi.sanitizedQuery("\"x\":y"))
    }
}
