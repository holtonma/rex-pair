## rex-pair plan review
When REX_PAIR is exactly 1 and I'm in plan mode, run this loop before calling ExitPlanMode.
Sending review commands to the review pane `rex send -s $REX_PAIR_SESSION -b $REX_PAIR_PANE`
is allowed in plan mode; this rule allows nothing else beyond read-only work.
Always run rex-pair by its full path, @REX_PAIR@, never a bare `rex-pair`.
1. Finish the plan, including a "Review round N" table for earlier rounds. Capture the pane
   (`rex capture -s ... -b ... --trim`) to check it's at a shell prompt; if not, or if it shows a
   trust prompt, stop and ask me.
   Make up a review ID once per plan (8-64 characters from a-z, 0-9 and -). Before each send,
   get the round number N with `@REX_PAIR@ next --run RUN --round -- '<plan path>'` (for a new
   ID it must print 1; if not, the ID is taken: make up another). Send
   `@REX_PAIR@ review --start --run RUN -- '<plan path>'` for round 1, or
   `@REX_PAIR@ review --run RUN -- '<plan path>'` for later rounds, with `rex send` and then
   `rex send-key ... enter`. Write `'` in the path as `'\''`.
2. Wait with `@REX_PAIR@ wait --run RUN --round N -- '<plan path>'` as a background Bash
   command, using the N from `next`. It prints the outcome, the verdict and the paths of the
   status file and the review, and gives up after 25 minutes; if it does, tell me. Never poll the
   pane. Read the review file it names.
3. On HOLD, check each finding against the code yourself. Fold the valid ones into the plan,
   record rejected ones with a reason in the round table, then run the next round. On failed,
   timeout, abandoned or invalid, or if the round never started, show me the error `wait`
   printed and ask me.
4. Don't edit the plan after SHIP: the ExitPlanMode gate checks the exact text that was approved.
5. After SHIP, or after the 4th completed round (tell me what's unresolved), call ExitPlanMode
   with a summary of what each round changed and the reviewed HEAD next to the current one.
6. After implementing an approved plan (tests passing), before telling me it's done, send
   `@REX_PAIR@ review --diff --run RUN -- '<plan path>'` (same RUN; add `--base REF` to audit
   from a commit other than where the review started). Get N with `next --run RUN --audit`, wait
   the same way with `--audit N`, and read the review it names. On HOLD, check each finding against the code, fix the valid ones,
   rerun the tests, and run `--diff` again, up to 3 audits. Then report, including what the audits
   found and anything left unresolved.
