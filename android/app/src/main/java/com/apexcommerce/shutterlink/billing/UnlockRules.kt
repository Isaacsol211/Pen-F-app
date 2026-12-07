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
     * When the trial began: the earliest of the first launch the app saved (kept by Android backup
     * across reinstalls) and Play's install time for this copy, ignoring unknown (null or ≤ 0) ones;
     * `now` when neither is known.
     */
    fun trialStart(savedFirstLaunch: Long?, installTime: Long?, now: Long): Long =
        listOfNotNull(savedFirstLaunch, installTime).filter { it > 0 }.minOrNull() ?: now

    fun evaluate(unlocked: Boolean, trialStart: Long, now: Long): UnlockState {
        if (unlocked) return UnlockState.Unlocked
        val end = trialEnd(trialStart)
        if (now >= end) return UnlockState.TrialEnded
        // A clock set back before the trial began doesn't add days: count from the start at most.
        val remaining = end - maxOf(now, trialStart)
        return UnlockState.Trial(maxOf(1, ((remaining + DAY_MS - 1) / DAY_MS).toInt()), end)
    }
}
