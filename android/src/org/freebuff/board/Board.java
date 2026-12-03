package org.freebuff.board;

import java.util.ArrayList;
import java.util.Arrays;
import java.util.Collections;
import java.util.Comparator;
import java.util.HashMap;
import java.util.List;
import java.util.Map;
import java.util.regex.Matcher;
import java.util.regex.Pattern;

/**
 * The board the phone shows, computed from GitHub's REST payloads.
 *
 * Nothing here imports Android on purpose: the five queues and the lease
 * arithmetic are the part worth testing, and {@code android/test.sh} compiles
 * this file on any machine with a JDK. The labels, the claim marker and the
 * remaining-minutes arithmetic are the same ones {@code tools/board.py} reads,
 * so the phone and {@code fb-team board} cannot drift apart on their own.
 */
public final class Board {
    public static final String WIP_PREFIX = "fb:wip:";
    public static final String[] ROLES = {"planner", "builder", "reviewer", "integrator"};

    /**
     * label, the role that serves it, the kind of object it holds and one line
     * of meaning — the five queues of docs/protocol.md, in reading order.
     */
    private static final String[][] QUEUES = {
        {"fb:ready", "builder", "issue", "ready for a builder"},
        {"fb:changes", "builder", "pr", "review changed"},
        {"fb:review", "reviewer", "pr", "waiting for a reviewer"},
        {"fb:approved", "integrator", "pr", "approved, waiting to merge"},
        {"fb:blocked", "person", "any", "waiting on a person"},
    };

    /** The one marker the tool writes; an agent's prose without it is not a lease. */
    private static final Pattern MARKER =
            Pattern.compile("<!--\\s*fb-team:v1\\s+([^>]*?)\\s*-->");
    /**
     * The reason line the tick writes under a blocked task's marker:
     * {@code Blocked: brief-refused}. It is the same line tools/board.py reads,
     * so a task's reason reaches the phone without a second field on GitHub.
     */
    private static final Pattern BLOCKED =
            Pattern.compile("^Blocked:\\s+(\\S+)", Pattern.MULTILINE);

    private Board() {
    }

    /** One open issue or pull request, as far as the board cares. */
    public static final class Item {
        public final int number;
        public final boolean pull;
        public final List<String> labels = new ArrayList<>();
        public String title = "";

        Item(int number, boolean pull) {
            this.number = number;
            this.pull = pull;
        }

        /** The role holding this task, or null when it is only queued. */
        public String role() {
            for (String role : ROLES) {
                if (labels.contains(WIP_PREFIX + role)) {
                    return role;
                }
            }
            return null;
        }
    }

    public static final class Queue {
        public final String label;
        public final String role;
        public final String kind;
        public final String meaning;
        public int count;
        public Integer oldest;
        public String oldestTitle = "";

        Queue(String label, String role, String kind, String meaning) {
            this.label = label;
            this.role = role;
            this.kind = kind;
            this.meaning = meaning;
        }
    }

    public static final class Lease {
        public final String role;
        public final String object;
        public final String title;
        public final String agent;
        public final String queue;
        /** Epoch seconds the claim is valid until; 0 when no marker named one. */
        public final long until;
        /** Minutes left, 0 when expired, -1 when there is no marker to read. */
        public final int remaining;

        Lease(Item item, String role, Map<String, String> fields, long now) {
            this.role = role;
            this.object = (item.pull ? "pr/" : "issue/") + item.number;
            this.title = item.title;
            this.agent = fields.containsKey("agent") ? fields.get("agent") : "";
            this.queue = fields.containsKey("queue") ? fields.get("queue") : "";
            long expiry = 0;
            try {
                expiry = Long.parseLong(fields.containsKey("until") ? fields.get("until") : "");
            } catch (NumberFormatException noLease) {
                expiry = 0;
            }
            this.until = expiry;
            this.remaining = expiry > 0 ? (int) Math.max(0, (expiry - now) / 60) : -1;
        }
    }

    /** A task waiting on a person, with the reason the tick wrote on it. */
    public static final class Blocked {
        public final int number;
        public final String title;
        public final String reason;

        Blocked(Item item, String reason) {
            this.number = item.number;
            this.title = item.title;
            this.reason = reason;
        }
    }

    public static final class Snapshot {
        public final List<Queue> queues = new ArrayList<>();
        public final List<Lease> leases = new ArrayList<>();
        public final List<Blocked> blocked = new ArrayList<>();
    }

    /** Now, in epoch seconds, the unit the markers count in. */
    public static long nowSeconds() {
        return System.currentTimeMillis() / 1000L;
    }

    /** The open issues and pull requests of one {@code /issues?state=open} page. */
    public static List<Item> items(String issuesJson) {
        List<Item> out = new ArrayList<>();
        for (Object raw : Json.array(Json.parse(issuesJson))) {
            Map<String, Object> object = Json.object(raw);
            Item item = new Item(Json.integer(object, "number", 0), object.containsKey("pull_request"));
            item.title = Json.string(object, "title");
            for (Object label : Json.arrayOrEmpty(object.get("labels"))) {
                String name = Json.string(Json.object(label), "name");
                if (!name.isEmpty()) {
                    item.labels.add(name);
                }
            }
            out.add(item);
        }
        return out;
    }

    /**
     * The five queue counts and the live leases.
     *
     * {@code comments} holds each claimed or blocked task's comment bodies, the
     * same read a person makes on the website: the newest marker for the holding
     * role is the lease, a claim label without one is not live, and a blocked
     * task's reason is the {@code Blocked: code} line the tick wrote.
     */
    public static Snapshot compute(List<Item> items, Map<Integer, String> comments, long now) {
        Snapshot snapshot = new Snapshot();

        for (String[] spec : QUEUES) {
            Queue queue = new Queue(spec[0], spec[1], spec[2], spec[3]);
            for (Item item : items) {
                if (!item.labels.contains(queue.label)) {
                    continue;
                }
                String kind = item.pull ? "pr" : "issue";
                if (!"any".equals(queue.kind) && !queue.kind.equals(kind)) {
                    continue;
                }
                queue.count++;
                if (queue.oldest == null || item.number < queue.oldest) {
                    queue.oldest = item.number;
                    queue.oldestTitle = item.title;
                }
            }
            snapshot.queues.add(queue);
        }

        for (Item item : items) {
            String role = item.role();
            if (role == null) {
                continue;
            }
            Map<String, String> fields = markers(comments.get(item.number)).get(role);
            if (fields == null) {
                fields = Collections.emptyMap();
            }
            snapshot.leases.add(new Lease(item, role, fields, now));
        }

        // An expired or unreadable lease is the row most worth looking at, so it
        // leads — the same order tools/board.py renders.
        Collections.sort(snapshot.leases, new Comparator<Lease>() {
            @Override
            public int compare(Lease left, Lease right) {
                boolean unknownLeft = left.remaining < 0;
                boolean unknownRight = right.remaining < 0;
                if (unknownLeft != unknownRight) {
                    return unknownLeft ? -1 : 1;
                }
                return Integer.valueOf(left.remaining).compareTo(right.remaining);
            }
        });

        for (Item item : items) {
            if (item.labels.contains("fb:blocked")) {
                snapshot.blocked.add(new Blocked(
                        item, blockedReason(comments.get(item.number))));
            }
        }
        // Lowest number first, the order the queues and tools/board.py use.
        Collections.sort(snapshot.blocked, new Comparator<Blocked>() {
            @Override
            public int compare(Blocked left, Blocked right) {
                return Integer.valueOf(left.number).compareTo(right.number);
            }
        });
        return snapshot;
    }

    /** The reason code from the newest {@code Blocked: code} line, or "". */
    static String blockedReason(String commentsJson) {
        String reason = "";
        if (commentsJson == null) {
            return reason;
        }
        for (Object raw : Json.array(Json.parse(commentsJson))) {
            Matcher match = BLOCKED.matcher(Json.string(Json.object(raw), "body"));
            while (match.find()) {
                reason = match.group(1);
            }
        }
        return reason;
    }

    /** The newest marker per role in one task's comments. */
    static Map<String, Map<String, String>> markers(String commentsJson) {
        Map<String, Map<String, String>> found = new HashMap<>();
        if (commentsJson == null) {
            return found;
        }
        for (Object raw : Json.array(Json.parse(commentsJson))) {
            Matcher match = MARKER.matcher(Json.string(Json.object(raw), "body"));
            while (match.find()) {
                Map<String, String> fields = fields(match.group(1));
                String role = fields.get("role");
                if (role != null && Arrays.asList(ROLES).contains(role)) {
                    // GitHub lists a task's comments oldest first, so the last
                    // marker wins: at most one claim per role, newest is live.
                    found.put(role, fields);
                }
            }
        }
        return found;
    }

    private static Map<String, String> fields(String line) {
        Map<String, String> out = new HashMap<>();
        for (String token : line.split("\\s+")) {
            int equals = token.indexOf('=');
            if (equals > 0) {
                out.put(token.substring(0, equals), token.substring(equals + 1));
            }
        }
        return out;
    }

    /** The whole screen, as text: which is all this first slice draws. */
    public static String render(String repo, String updated, Snapshot snapshot) {
        StringBuilder out = new StringBuilder();
        out.append(repo).append("  ·  updated ").append(updated).append('\n');
        out.append('\n').append("QUEUES").append('\n');
        for (Queue queue : snapshot.queues) {
            String oldest = queue.oldest == null
                    ? "-"
                    : "#" + queue.oldest + " " + cut(queue.oldestTitle, 17);
            out.append(String.format("  %-11s %-10s %2d  %s", queue.label, queue.role, queue.count, oldest));
            out.append('\n');
        }
        out.append('\n').append("LEASES").append('\n');
        if (snapshot.leases.isEmpty()) {
            out.append("  no agent holds a task").append('\n');
        }
        for (Lease lease : snapshot.leases) {
            out.append("  ").append(lease.role).append("  ").append(lease.object)
                    .append("  ·  ").append(leaseText(lease)).append('\n');
            out.append("      ").append(lease.agent.isEmpty() ? "-" : cut(lease.agent, 20))
                    .append("  ").append(cut(lease.title, 20)).append('\n');
        }
        out.append('\n').append("BLOCKED").append('\n');
        if (snapshot.blocked.isEmpty()) {
            out.append("  nothing waits on a person").append('\n');
        }
        for (Blocked row : snapshot.blocked) {
            out.append("  #").append(row.number).append("  ")
                    .append(row.reason.isEmpty() ? "blocked" : row.reason).append('\n');
            out.append("      ").append(cut(row.title, 20)).append('\n');
        }
        out.append('\n').append("read-only · no token · github.com is the truth").append('\n');
        return out.toString();
    }

    private static String leaseText(Lease lease) {
        if (lease.remaining < 0) {
            return "no lease marker";
        }
        if (lease.remaining == 0) {
            return "lease expired";
        }
        return lease.remaining + " min left";
    }

    private static String cut(String text, int width) {
        String flat = text == null ? "" : text.replace('\n', ' ').trim();
        return flat.length() > width ? flat.substring(0, width - 1) + "…" : flat;
    }
}
