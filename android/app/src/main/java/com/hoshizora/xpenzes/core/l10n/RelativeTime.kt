package com.hoshizora.xpenzes.core.l10n

import com.hoshizora.xpenzes.R
import java.time.Duration
import java.time.Instant
import java.time.ZoneId

/** "just now" / "5 min ago" / "3 h ago" / "2 d ago", then the date after a week. Shared by notifications and comments. */
object RelativeTime {
    private const val DAYS_BEFORE_DATE = 7L

    fun format(instant: Instant, now: Instant = Instant.now(), zone: ZoneId = ZoneId.systemDefault()): String {
        val d = Duration.between(instant, now)
        return when {
            d.toMinutes() < 1 -> str(R.string.just_now)
            d.toHours() < 1 -> str(R.string.n_min_ago, d.toMinutes())
            d.toDays() < 1 -> str(R.string.n_h_ago, d.toHours())
            d.toDays() < DAYS_BEFORE_DATE -> str(R.string.n_d_ago, d.toDays())
            else -> dateFormatter().format(instant.atZone(zone))
        }
    }
}
