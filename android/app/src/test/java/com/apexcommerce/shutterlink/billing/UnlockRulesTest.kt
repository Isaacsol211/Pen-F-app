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
        assertEquals(start, UnlockRules.trialStart(at(3.0), start, at(10.0)))
        assertEquals(start, UnlockRules.trialStart(start, at(3.0), at(10.0)))
        assertEquals(start, UnlockRules.trialStart(null, start, at(10.0)))
        assertEquals(start, UnlockRules.trialStart(start, 0, at(10.0)))
        assertEquals(at(10.0), UnlockRules.trialStart(null, null, at(10.0)))
    }

    @Test fun reinstallingDoesNotRestartATrialKeptByBackup() {
        // Reinstalled 40 days in: Play's install time is new, the backed-up first launch isn't.
        val trialStart = UnlockRules.trialStart(start, at(40.0), at(40.0))
        assertEquals(UnlockState.TrialEnded, UnlockRules.evaluate(false, trialStart, at(40.0)))
    }
}
