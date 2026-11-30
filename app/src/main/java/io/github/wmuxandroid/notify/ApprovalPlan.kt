package io.github.wmuxandroid.notify

import io.github.wmuxandroid.net.AnswerMode
import io.github.wmuxandroid.net.Approval
import io.github.wmuxandroid.net.ApprovalEvent
import io.github.wmuxandroid.net.ServerConfig

/** Pure decisions behind the background approval notifications (unit-tested). */
object ApprovalPlan {
    /** What to change so the posted notifications match [pending] for one computer. */
    data class Diff(val post: List<Approval>, val cancel: Set<String>)

    fun diff(pending: List<Approval>, shown: Set<String>): Diff {
        val live = pending.filter { it.isPending }
        val ids = live.mapTo(HashSet()) { it.id }
        return Diff(post = live.filter { it.id !in shown }, cancel = shown - ids)
    }

    /** An `approval` event that ends the record: retract its notification at once. */
    fun retracts(ev: ApprovalEvent): Boolean =
        ev.phase in ENDING_PHASES || (ev.state.isNotEmpty() && ev.state != "pending")

    /** Approve / Deny buttons only for a plain yes/no record; everything else opens the app. */
    fun hasQuickActions(a: Approval, config: ServerConfig?): Boolean = a.answerMode(config) == AnswerMode.APPROVE_DENY

    /** Notification text: the agent's question, else the tool and what it will do. */
    fun text(a: Approval): String = a.title

    private val ENDING_PHASES = setOf("resolve", "expire", "supersede")
}
