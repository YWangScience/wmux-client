package io.github.wmuxandroid.notify

import io.github.wmuxandroid.net.Approval
import io.github.wmuxandroid.net.ApprovalChoice
import io.github.wmuxandroid.net.ApprovalEvent
import io.github.wmuxandroid.net.ServerConfig
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertTrue
import org.junit.Test

class ApprovalPlanTest {
    private fun perm(id: String, state: String = "pending") =
        Approval(id = id, sessionId = "s1", kind = Approval.KIND_AWAITING_PERMISSION, state = state, toolName = "Bash", toolInputSummary = "ls")

    @Test fun postsNewAndCancelsGone() {
        val d = ApprovalPlan.diff(listOf(perm("a"), perm("b")), shown = setOf("b", "old"))
        assertEquals(listOf("a"), d.post.map { it.id })
        assertEquals(setOf("old"), d.cancel)
    }

    @Test fun nonPendingRecordsAreNotPosted() {
        val d = ApprovalPlan.diff(listOf(perm("a", state = "resolved")), shown = setOf("a"))
        assertTrue(d.post.isEmpty())
        assertEquals(setOf("a"), d.cancel)
    }

    @Test fun endingPhasesRetract() {
        assertTrue(ApprovalPlan.retracts(ApprovalEvent(approvalId = "a", phase = "resolve")))
        assertTrue(ApprovalPlan.retracts(ApprovalEvent(approvalId = "a", phase = "expire")))
        assertTrue(ApprovalPlan.retracts(ApprovalEvent(approvalId = "a", phase = "supersede")))
        assertTrue(ApprovalPlan.retracts(ApprovalEvent(approvalId = "a", phase = "", state = "resolved")))
        assertFalse(ApprovalPlan.retracts(ApprovalEvent(approvalId = "a", phase = "create", state = "pending")))
        assertFalse(ApprovalPlan.retracts(ApprovalEvent(approvalId = "a", phase = "press", state = "pending")))
    }

    @Test fun quickActionsOnlyForPlainYesNo() {
        val cfg = ServerConfig()
        assertTrue(ApprovalPlan.hasQuickActions(perm("a"), cfg))
        val question = Approval(id = "q", kind = Approval.KIND_AWAITING_INPUT, state = "pending", question = "Which?",
            choices = listOf(ApprovalChoice("1", "A"), ApprovalChoice("2", "B")))
        assertFalse(ApprovalPlan.hasQuickActions(question, cfg))
        val prompt = Approval(id = "t", kind = Approval.KIND_TERMINAL_PROMPT, state = "pending", promptFingerprint = "f".repeat(32),
            choices = listOf(ApprovalChoice("1", "Yes"), ApprovalChoice("2", "No")))
        assertFalse(ApprovalPlan.hasQuickActions(prompt, cfg))
        assertFalse(ApprovalPlan.hasQuickActions(perm("p").copy(pressedAt = 1L), cfg))
    }
}
