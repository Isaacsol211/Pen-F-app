package com.apexcommerce.shutterlink.billing

/** Where someone stands with Shutterlink: unlocked for good, in the 30-day free trial, or past it. */
sealed interface UnlockState {
    val isUnlocked: Boolean

    data object Unlocked : UnlockState { override val isUnlocked = true }
    /** `daysLeft` counts today, so the last day is 1. */
    data class Trial(val daysLeft: Int, val endsAt: Long) : UnlockState { override val isUnlocked = true }
    data object TrialEnded : UnlockState { override val isUnlocked = false }
}

/**
 * The free trial and unlock rules, kept free of Play Billing so they can be tested on their own
 * (UnlockRulesTest). Google Play one-time products have no free trial, so the app keeps it: 30 × 24 h
 * from the earliest start it knows of.
 */
object UnlockRules {
    const val TRIAL_DAYS = 30
    private const val DAY_MS = 86_400_000L

    fun trialEnd(start: Long): Long = start + TRIAL_DAYS * DAY_MS

    /**
     * When the trial began: the earliest start the app knows of, ignoring unknown (null or ≤ 0) ones;
     * `now` when none is known. Starts that look like the future are kept, so setting the clock back
     * can't throw them away and restart the trial. The candidates are the first
     * launch saved in the app's data (kept by Android backup), Play's install time for this copy, and
     * the start kept in Google Play services' Block Store (kept across reinstalls and Clear data).
     */
    fun trialStart(candidates: List<Long?>, now: Long): Long =
        candidates.filterNotNull().filter { it > 0 }.minOrNull() ?: now

    fun evaluate(unlocked: Boolean, trialStart: Long, now: Long): UnlockState {
        if (unlocked) return UnlockState.Unlocked
        val end = trialEnd(trialStart)
        if (now >= end) return UnlockState.TrialEnded
        // A clock set back before the trial began doesn't add days: count from the start at most.
        val remaining = end - maxOf(now, trialStart)
        return UnlockState.Trial(maxOf(1, ((remaining + DAY_MS - 1) / DAY_MS).toInt()), end)
    }
}
