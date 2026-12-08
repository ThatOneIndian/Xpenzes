package com.hoshizora.xpenzes.core.l10n

import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertTrue
import org.junit.Test
import java.time.Duration
import java.time.Instant
import java.time.ZoneOffset

class RelativeTimeTest {
    private val now = Instant.parse("2026-12-08T12:00:00Z")
    private fun ago(d: Duration) = RelativeTime.format(now.minus(d), now, ZoneOffset.UTC)

    @Test fun underAMinuteIsJustNow() {
        assertEquals("just now", ago(Duration.ZERO))
        assertEquals("just now", ago(Duration.ofSeconds(59)))
        // Clock skew: a timestamp slightly in the future must not crash or show "-1 min ago".
        assertEquals("just now", RelativeTime.format(now.plusSeconds(30), now, ZoneOffset.UTC))
    }

    @Test fun minutes() {
        assertEquals("1 min ago", ago(Duration.ofSeconds(60)))
        assertEquals("59 min ago", ago(Duration.ofMinutes(59).plusSeconds(59)))
    }

    @Test fun hours() {
        assertEquals("1 h ago", ago(Duration.ofHours(1)))
        assertEquals("23 h ago", ago(Duration.ofHours(23).plusMinutes(59)))
    }

    @Test fun days() {
        assertEquals("1 d ago", ago(Duration.ofHours(24)))
        assertEquals("6 d ago", ago(Duration.ofDays(6).plusHours(23)))
    }

    @Test fun aWeekOrMoreShowsTheDate() {
        val s = ago(Duration.ofDays(7))
        assertFalse(s, s.contains("ago"))
        assertTrue(s, s.contains("2026") && s.contains("1"))
        assertFalse(ago(Duration.ofDays(400)).contains("ago"))
    }
}
