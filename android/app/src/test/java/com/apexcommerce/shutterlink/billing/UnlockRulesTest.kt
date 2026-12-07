package com.apexcommerce.shutterlink.billing

import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertTrue
import org.junit.Test

class UnlockRulesTest {
    private val start = 1_800_000_000_000L
    private val day = 86_400_000L
    private fun at(days: Double) = start + (days * day).toLong()
    private val end get() = UnlockRules.trialEnd(start)

    @Test fun trialIsThirtyFullDays() = assertEquals(at(30.0), end)

    @Test fun boughtIsUnlockedWhateverTheTrial() {
        assertEquals(UnlockState.Unlocked, UnlockRules.evaluate(true, start, at(400.0)))
    }

    @Test fun countsDaysLeft() {
        assertEquals(UnlockState.Trial(30, end), UnlockRules.evaluate(false, start, start))
        assertEquals(UnlockState.Trial(30, end), UnlockRules.evaluate(false, start, at(0.5)))
        assertEquals(UnlockState.Trial(29, end), UnlockRules.evaluate(false, start, at(1.0)))
        assertEquals(UnlockState.Trial(1, end), UnlockRules.evaluate(false, start, at(29.99)))
    }

    @Test fun endsAtThirtyDays() {
        assertTrue(UnlockRules.evaluate(false, start, end - 1).isUnlocked)
        assertEquals(UnlockState.TrialEnded, UnlockRules.evaluate(false, start, end))
        assertFalse(UnlockRules.evaluate(false, start, at(45.0)).isUnlocked)
    }

    @Test fun clockSetBackGivesNoExtraDays() {
        assertEquals(UnlockState.Trial(30, end), UnlockRules.evaluate(false, start, at(-5.0)))
    }

    @Test fun trialStartsAtTheEarliestKnownTime() {
        assertEquals(start, UnlockRules.trialStart(listOf(at(3.0), start), at(10.0)))
        assertEquals(start, UnlockRules.trialStart(listOf(start, at(3.0), null), at(10.0)))
        assertEquals(start, UnlockRules.trialStart(listOf(null, start), at(10.0)))
        assertEquals(start, UnlockRules.trialStart(listOf(start, 0L, -5L), at(10.0)))
        assertEquals(at(10.0), UnlockRules.trialStart(listOf(null, null, null), at(10.0)))
    }

    // The three records: the app's saved first launch, Play's install time, the Block Store copy.

    @Test fun reinstallWithBackupKeepsTheTrialEnded() {
        // Reinstalled 40 days in: the install time is new, the backed-up first launch isn't.
        val trialStart = UnlockRules.trialStart(listOf(start, at(40.0), null), at(40.0))
        assertEquals(UnlockState.TrialEnded, UnlockRules.evaluate(false, trialStart, at(40.0)))
    }

    @Test fun reinstallWithoutRestoredAppDataIsCaughtByBlockStore() {
        // App data not restored (Auto Backup hadn't run) and a new install time; Block Store still has the start.
        val trialStart = UnlockRules.trialStart(listOf(null, at(40.0), start), at(40.0))
        assertEquals(UnlockState.TrialEnded, UnlockRules.evaluate(false, trialStart, at(40.0)))
    }

    @Test fun clearDataIsCaughtByTheInstallTime() {
        // Clear data wipes the saved first launch; Play's install time stays.
        val trialStart = UnlockRules.trialStart(listOf(null, start, null), at(40.0))
        assertEquals(UnlockState.TrialEnded, UnlockRules.evaluate(false, trialStart, at(40.0)))
    }

    @Test fun clockSetBackDoesNotDiscardTheRecords() {
        // With the clock 60 days behind, the real start looks like the future but is still the start.
        assertEquals(start, UnlockRules.trialStart(listOf(start, null, start), at(-60.0)))
    }

    @Test fun testersGetNoFreePass() {
        // There is no beta or tester switch any more: day 31 of anyone's trial is locked.
        assertFalse(UnlockRules.evaluate(false, start, at(31.0)).isUnlocked)
    }
}
