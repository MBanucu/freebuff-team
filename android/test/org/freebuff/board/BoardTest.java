package org.freebuff.board;

import java.util.ArrayList;
import java.util.HashMap;
import java.util.List;
import java.util.Map;

/**
 * The phone board's rules, without Android and without a network.
 *
 * Every check is a fact docs/protocol.md states about labels, markers and
 * leases; a change to what the screen shows should break one of them.
 */
public final class BoardTest {
    private static final long NOW = 1764800000L;

    private static int checks;
    private static int failed;

    /**
     * One page of {@code /issues?state=open}. #7 and #8 and #5 are pull
     * requests (they carry the {@code pull_request} key), the rest are issues;
     * #8 holds a claim whose marker is missing, #7 a live one, #5 is blocked.
     */
    private static final String ISSUES = "["
            + "{\"number\": 12, \"title\": \"Add the board\","
            + " \"labels\": [{\"name\": \"fb:ready\"}]},"
            + "{\"number\": 9, \"title\": \"Pick a license\","
            + " \"labels\": [{\"name\": \"fb:blocked\"}]},"
            + "{\"number\": 7, \"title\": \"Board renderer\","
            + " \"labels\": [{\"name\": \"fb:review\"}, {\"name\": \"fb:wip:reviewer\"}],"
            + " \"pull_request\": {\"url\": \"x\"}},"
            + "{\"number\": 8, \"title\": \"Stale claim\","
            + " \"labels\": [{\"name\": \"fb:changes\"}, {\"name\": \"fb:wip:builder\"}],"
            + " \"pull_request\": {\"url\": \"x\"}},"
            + "{\"number\": 6, \"title\": \"An issue labelled with a pull request queue\","
            + " \"labels\": [{\"name\": \"fb:changes\"}]},"
            + "{\"number\": 5, \"title\": \"Blocked pull request\","
            + " \"labels\": [{\"name\": \"fb:blocked\"}],"
            + " \"pull_request\": {\"url\": \"x\"}}"
            + "]";

    /** #7's comments, oldest first: the second marker is the live lease. */
    private static final String COMMENTS_7 = "["
            + "{\"body\": \"<!-- fb-team:v1 kind=claim role=reviewer object=pr/7"
            + " queue=fb:review agent=reviewer@host-old until=1764800360 -->\\nclaimed.\"},"
            + "{\"body\": \"<!-- fb-team:v1 kind=claim role=reviewer object=pr/7"
            + " queue=fb:review agent=reviewer@host-1 until=1764800240 -->\\nclaimed again.\"}"
            + "]";

    /** #9 was blocked by the tick, so its comment names the reason. */
    private static final String COMMENTS_9 = "["
            + "{\"body\": \"<!-- fb-team:v1 kind=event role=- object=issue/9"
            + " queue=- agent=builder@host-1 until=0 -->\\nBlocked: brief-refused - no retry"
            + " can fix this.\"}"
            + "]";

    private BoardTest() {
    }

    public static void main(String[] args) {
        List<Board.Item> items = Board.items(ISSUES);
        Map<Integer, String> comments = new HashMap<>();
        comments.put(7, COMMENTS_7);
        comments.put(9, COMMENTS_9);
        Board.Snapshot snapshot = Board.compute(items, comments, NOW);

        check("the screen has the five queues", snapshot.queues.size() == 5);
        Board.Queue ready = queue(snapshot, "fb:ready");
        check("fb:ready counts the builder queue", ready.count == 1 && ready.oldest == 12);
        Board.Queue changes = queue(snapshot, "fb:changes");
        check("fb:changes counts pull requests only", changes.count == 1 && changes.oldest == 8);
        check("fb:review holds pull requests", queue(snapshot, "fb:review").count == 1);
        check("fb:approved is empty", queue(snapshot, "fb:approved").count == 0);
        Board.Queue blocked = queue(snapshot, "fb:blocked");
        check("fb:blocked covers issues and pull requests", blocked.count == 2 && blocked.oldest == 5);

        check("a live lease is one row", snapshot.leases.size() == 2);
        Board.Lease live = lease(snapshot, "pr/7");
        check("remaining minutes come from until",
                live.remaining == 4 && live.agent.equals("reviewer@host-1"));
        Board.Lease stale = lease(snapshot, "pr/8");
        check("a claim without a marker is not live", stale.remaining == -1 && stale.agent.isEmpty());
        check("the unknown lease leads the list", snapshot.leases.get(0).object.equals("pr/8"));

        check("a blocked task is its own row", snapshot.blocked.size() == 2
                && snapshot.blocked.get(0).number == 5 && snapshot.blocked.get(1).number == 9);
        check("a blocked task carries its reason",
                snapshot.blocked.get(1).reason.equals("brief-refused")
                        && snapshot.blocked.get(0).reason.isEmpty());

        String text = Board.render("team/demo", "12:00:00", snapshot);
        contains("the screen names every queue", text, "fb:ready");
        contains("the screen names every queue", text, "fb:approved");
        contains("the screen shows minutes left", text, "4 min left");
        contains("the screen shows a missing marker", text, "no lease marker");
        contains("the screen shows a blocked reason", text, "brief-refused");
        contains("the screen says it is read-only", text, "read-only");

        // An expired lease renders as expired, not as zero minutes left.
        Board.Snapshot after = Board.compute(items, comments, NOW + 3600);
        Board.Lease expired = lease(after, "pr/7");
        check("an expired lease reads as expired",
                expired.remaining == 0 && Board.render("team/demo", "later", after)
                        .contains("lease expired"));

        // The reader is the only parsing the app does; these are the shapes the
        // GitHub payload actually uses.
        Object parsed = Json.parse("{\"a\": [1, {\"b\": \"x\\ny\"}], \"c\": true, \"d\": null}");
        Map<String, Object> object = Json.object(parsed);
        contains("json reads escapes", Json.string(Json.object(Json.array(object.get("a")).get(1)), "b"),
                "x\ny");
        check("json reads literals", Boolean.TRUE.equals(object.get("c")) && object.containsKey("d"));
        check("json reads numbers", Json.integer(object, "n", 0) == 0
                && Json.integer(Json.object(Json.parse("{\"n\": 12}")), "n", 0) == 12);

        System.out.println(failed == 0
                ? "ok " + checks + " checks"
                : "FAIL " + failed + " of " + checks + " checks");
        System.exit(failed == 0 ? 0 : 1);
    }

    private static Board.Queue queue(Board.Snapshot snapshot, String label) {
        for (Board.Queue queue : snapshot.queues) {
            if (queue.label.equals(label)) {
                return queue;
            }
        }
        throw new IllegalStateException("no queue " + label);
    }

    private static Board.Lease lease(Board.Snapshot snapshot, String object) {
        for (Board.Lease lease : snapshot.leases) {
            if (lease.object.equals(object)) {
                return lease;
            }
        }
        throw new IllegalStateException("no lease on " + object);
    }

    private static void check(String label, boolean ok) {
        checks++;
        if (ok) {
            return;
        }
        failed++;
        System.out.println("FAIL " + label);
    }

    private static void contains(String label, String text, String needle) {
        check(label + " (" + needle + ")", text != null && text.contains(needle));
    }
}
