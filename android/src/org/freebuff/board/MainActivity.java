package org.freebuff.board;

import android.app.Activity;
import android.graphics.Insets;
import android.graphics.Typeface;
import android.os.Build;
import android.os.Bundle;
import android.os.Handler;
import android.os.Looper;
import android.text.InputType;
import android.util.TypedValue;
import android.view.View;
import android.view.ViewGroup;
import android.view.Window;
import android.view.WindowInsets;
import android.widget.EditText;
import android.widget.LinearLayout;
import android.widget.ScrollView;
import android.widget.TextView;

import java.io.IOException;
import java.text.SimpleDateFormat;
import java.util.Date;
import java.util.HashMap;
import java.util.List;
import java.util.Locale;
import java.util.Map;

/**
 * The whole phone board: one screen, the five queues, the live leases, a timer.
 *
 * It reads only. Nothing here can label, comment, approve, merge or dispatch, so
 * the GitHub state it shows stays the only truth (VISION.md, point 7).
 */
public final class MainActivity extends Activity {
    /** The repository the board opens on; the field above the board changes it. */
    private static final String DEFAULT_REPO = "MBanucu/freebuff-team";
    /** Three minutes, because an unauthenticated client gets 60 reads an hour. */
    private static final long REFRESH_MS = 180000L;

    private final Handler handler = new Handler(Looper.getMainLooper());
    private final GitHub github = new GitHub();
    private EditText repoField;
    private TextView board;
    private volatile boolean fetching;

    private final Runnable refresh = new Runnable() {
        @Override
        public void run() {
            fetch();
            handler.postDelayed(this, REFRESH_MS);
        }
    };

    @Override
    protected void onCreate(Bundle savedInstanceState) {
        super.onCreate(savedInstanceState);

        final LinearLayout root = new LinearLayout(this);
        root.setOrientation(LinearLayout.VERTICAL);
        // The theme has no action bar, and a target of 35 gives the window the
        // whole screen on Android 15. Both are deliberate: the board is one
        // scroll of text, and the field must not hide behind a title bar. So
        // the app owns its edges and pads itself out of the system bars.
        padForSystemBars(root);

        repoField = new EditText(this);
        repoField.setSingleLine(true);
        repoField.setInputType(InputType.TYPE_CLASS_TEXT | InputType.TYPE_TEXT_VARIATION_URI);
        repoField.setText(DEFAULT_REPO);
        root.addView(repoField, new LinearLayout.LayoutParams(
                ViewGroup.LayoutParams.MATCH_PARENT, ViewGroup.LayoutParams.WRAP_CONTENT));

        board = new TextView(this);
        board.setTypeface(Typeface.MONOSPACE);
        // 11sp is what fits a queue row, a count and a task title in one line
        // on a 1080-wide phone; a line that wraps is a row that reads wrong.
        board.setTextSize(TypedValue.COMPLEX_UNIT_SP, 11);
        board.setText("reading " + DEFAULT_REPO + " …");
        ScrollView scroll = new ScrollView(this);
        scroll.addView(board);
        root.addView(scroll, new LinearLayout.LayoutParams(
                ViewGroup.LayoutParams.MATCH_PARENT, 0, 1f));

        setContentView(root);
    }

    private void padForSystemBars(View root) {
        if (Build.VERSION.SDK_INT < 30) {
            // Before 30 the window already fits the system bars around us.
            return;
        }
        Window window = getWindow();
        window.setDecorFitsSystemWindows(false);
        root.setOnApplyWindowInsetsListener(new View.OnApplyWindowInsetsListener() {
            @Override
            public WindowInsets onApplyWindowInsets(View view, WindowInsets insets) {
                Insets bars = insets.getInsets(
                        WindowInsets.Type.systemBars() | WindowInsets.Type.ime());
                view.setPadding(bars.left, bars.top, bars.right, bars.bottom);
                return insets;
            }
        });
        root.requestApplyInsets();
    }

    @Override
    protected void onResume() {
        super.onResume();
        handler.removeCallbacks(refresh);
        handler.post(refresh);
    }

    @Override
    protected void onPause() {
        super.onPause();
        handler.removeCallbacks(refresh);
    }

    private void fetch() {
        final String repo = repoField.getText().toString().trim();
        if (repo.isEmpty() || fetching) {
            return;
        }
        fetching = true;
        new Thread(new Runnable() {
            @Override
            public void run() {
                String text = "";
                try {
                    text = load(repo);
                } catch (IOException | RuntimeException error) {
                    text = failure(repo, error);
                } finally {
                    fetching = false;
                }
                final String shown = text;
                runOnUiThread(new Runnable() {
                    @Override
                    public void run() {
                        board.setText(shown);
                    }
                });
            }
        }, "board-refresh").start();
    }

    private String load(String repo) throws IOException {
        String issues = github.get("/repos/" + repo + "/issues?state=open&per_page=100");
        List<Board.Item> items = Board.items(issues);
        Map<Integer, String> comments = new HashMap<>();
        for (Board.Item item : items) {
            // A blocked task's comment is where its reason lives, so it is read
            // even though no agent holds it.
            if (item.role() == null && !item.labels.contains("fb:blocked")) {
                continue;
            }
            comments.put(item.number, github.get(
                    "/repos/" + repo + "/issues/" + item.number + "/comments?per_page=100"));
        }
        Board.Snapshot snapshot =
                Board.compute(items, comments, Board.nowSeconds());
        return Board.render(repo, stamp(), snapshot);
    }

    private static String failure(String repo, Exception error) {
        return repo + "  ·  updated " + stamp() + "\n\n"
                + "could not read GitHub: " + error.getMessage() + "\n\n"
                + "the board never writes; if this and github.com disagree, "
                + "github.com is right.\n";
    }

    private static String stamp() {
        return new SimpleDateFormat("HH:mm:ss", Locale.US).format(new Date());
    }
}
