package com.hoshizora.xpenzes.core.l10n

import org.junit.Assert.assertEquals
import org.junit.Test
import java.util.Locale

/** What AppRoot does with the session state (localization.md rule 14). */
class LocaleSyncDecisionTest {
    @Test fun savesOnlyWhenFullySignedIn() {
        assertEquals(LocaleSync.Action.Save, LocaleSync.decide(isMain = true, userId = "u1"))
    }

    @Test fun waitsWhileProfileIsNotCreatedYet() {
        assertEquals(LocaleSync.Action.None, LocaleSync.decide(isMain = false, userId = "u1"))
    }

    @Test fun resetsWhenSignedOut() {
        assertEquals(LocaleSync.Action.Reset, LocaleSync.decide(isMain = false, userId = null))
        assertEquals(LocaleSync.Action.Reset, LocaleSync.decide(isMain = true, userId = null))
    }

    @Test fun systemDefaultResolvesToAShippedTag() {
        // "System default" on a phone set to an unshipped language saves English; never null/"system".
        assertEquals("en", AppLanguage.effective(Locale.FRANCE).tag)
        assertEquals("zh-Hant", AppLanguage.effective(Locale.forLanguageTag("zh-TW")).tag)
        assertEquals("ja", AppLanguage.effective(Locale.JAPAN).tag)
    }
}
