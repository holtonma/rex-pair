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

## rex-pair greenlight
Only when REX_PAIR is exactly 1 and REX_PAIR_GREENLIGHT is exactly 1. The user started this
session with `open --greenlight`: that is their standing approval for the steps below, and
nothing else. It changes the review loop above as follows. If the user says "stop greenlight",
go back to the loop above and ask as usual.
1. Each issue starts in plan mode: call EnterPlanMode before planning it. Each issue gets a new
   review ID on the session's plan file.
2. Where you would ask me to choose and there is a clear recommendation, take it and add a line
   to a "Decisions made for you" list in the PR. That includes the hopper skill's "confirm the
   next issue" and "open in a fresh session?": continue in this session.
3. On HOLD, keep revising up to 8 completed rounds in this review ID. Call ExitPlanMode only
   after SHIP: the gate needs it in greenlight. At 8 without SHIP, don't implement: post the
   question with `hopper status REF needs-you --comment "..."` (the one write allowed in plan
   mode here) and stop with a summary.
4. Each `fallback:` line `wait` printed means the review pane already reran the round on the
   next reviewer in REX_PAIR_FALLBACK, in the same review ID: that was a switch; log each in
   the PR. `fallback: none left (...)` means the list ran out: every entry was used by this
   review or can't run. Then park (step 9; still in plan mode, that ends the run), and never
   switch by hand. Otherwise, if a plan round ends failed, timeout or invalid, and the error
   `wait` printed or the review mentions a usage or rate limit (`usage limit`, `rate limit`,
   `quota`, `429`, `try again at`), and REX_PAIR_FALLBACK is set and not `none`: switch this
   review by sending `@REX_PAIR@ review --run RUN --reviewer <fallback> -- '<plan path>'`
   (same ID), where `<fallback>` is the first entry of REX_PAIR_FALLBACK that this review
   hasn't used (not a `reviewer:` line `wait` printed, and not in a `fallback:` line). If it
   refuses because that reviewer can't run, try the next entry; with none left, park. Log
   each switch in the PR. At most one switch per reviewer in REX_PAIR_FALLBACK. Any other
   failure: retry the round once, then park. A HOLD never triggers a switch.
5. Implement right after SHIP, without pausing. Don't edit that plan while its implementation is
   in progress.
6. Run the diff audits as above, up to 3. With findings still unresolved after the third, open
   the PR as a draft and list them. If a usage limit stops an audit: when `wait` printed
   `fallback: none left`, or no entry of REX_PAIR_FALLBACK is left that this review hasn't
   used, open the PR as a draft marked "diff audit not completed (reviewer limit until
   <time>)" and go on to step 10; otherwise first send
   `@REX_PAIR@ review --diff --run RUN --reviewer <fallback> -- '<plan path>'` with the next
   unused entry, as in step 4 (same ID, log it in the PR).
7. Staging only if the repo's own CLAUDE.md has a `## Greenlight` section giving
   `staging: <command>` and `staging checks: <command>`. Run exactly those, after CI is green on
   the pushed branch. Otherwise skip staging and say so in the PR. If one fails, say so in the
   PR; don't retry or change the command.
8. Handoff: push the issue branch (never main, never force) and open the PR with `Closes ...`.
   The PR has the review history (`@REX_PAIR@ summary --run RUN -- '<plan path>'` prints it),
   "Decisions made for you", the staging results, and "Your verification steps": what you
   couldn't check (visual checks, real devices, live third parties). Then
   `hopper done REF --pr URL` and wait for CI. Never merge.
9. Park instead of waiting where the loop above says "ask me" and the case isn't in the
   always-stop list: commit any uncommitted change on the issue's own branch as
   `WIP (parked): <reason>` (never stash, never push), then post the question with
   `hopper status REF needs-you --comment "..."` naming the branch. `git status --porcelain`
   must then be empty; if it isn't, or the commit failed, stop the run. A park while still in
   plan mode (before ExitPlanMode) only posts the `needs-you` comment, then stops the run with a
   summary: don't go on to step 10.
10. Next issue: append the handled issue's ref to
   `"${TMPDIR:-/tmp}/rex-pair-greenlight-$REX_PAIR_SESSION"`. If that file has fewer lines than
   REX_PAIR_GREENLIGHT_MAX, take the first item of `hopper queue --json` whose `repo` is this
   repo and whose `status` is `Todo` (never `hopper next`); none ends the run. Re-read it with
   `hopper brief REF` and skip it if it's no longer `Todo`. Require `git status --porcelain` to
   be empty (else stop), then `git fetch origin` and
   `git switch -c <branch> origin/<default branch>`; never check out main. Then work it from
   step 1.
Always stop (park the issue, or stop if it can't be parked), even in greenlight: merging any
PR, pushing to main, force-push or history rewrites, tags, releases, publishing, production
deploys; deleting files outside the work tree's tracked changes or the scratchpad; dropping or
overwriting data; anything that spends money or touches credentials or secrets (including
reading `.env` files); an ambiguous requirement or a fix that changes what the issue asked
for; a plan whose assumptions turn out materially wrong (back through plan review). Never run
`@REX_PAIR@ skip` or `--dangerously-skip-permissions`. Run one greenlight session per repo.

## rex-pair lanes
Only when REX_PAIR is exactly 1, REX_PAIR_GREENLIGHT is exactly 1 and REX_PAIR_LANE is set:
the owner started this session with `open --greenlight --lane N`, a release-train lane for
the repo REX_PAIR_LANE_REPO. It changes greenlight as follows; the always-stop list still
holds. A lane never merges, deploys, or runs a `hopper train` command other than `check`.
1. Pick: on `rex-pair lane: take the next item.`, require `git status --porcelain` to be
   empty (else stop), then run `hopper lane next "$REX_PAIR_LANE_REPO" --claim --json`.
   Exit 3: hand off (step 9). Exit 1: stop with its error. This replaces greenlight step 10
   and its `--max`; it also allows one lane per checkout instead of one session per repo.
2. Ready check, before plan mode (skip it when `why` is `bump`): is the goal clear, can the
   code locations be found, and is no blocking question open? Read the item with `hopper
   brief REF`. The newest `Duet prep:` comment (`prep` in the JSON) is the spec when there
   is one; `owner_answers` override it; recheck its paths if main moved past its `Planned
   at:` commit; where it and the code on main disagree, the code wins and the PR says so.
   Not ready: `hopper status REF needs-you --comment "Lane park: ..."` with your questions
   and recommended answers, then hand off. A park before plan mode never stops the lane.
3. Branch, before EnterPlanMode: `git fetch origin`. A PR item (`kind` is `pr`), or an
   issue whose `pr` is set, is worked on that PR's head branch in this checkout (for a PR
   item, `gh pr view N --json headRefName,isCrossRepository`; a PR from a fork parks): if
   the branch exists here, switch to it and `git merge --ff-only origin/<head>`, else
   `git switch -c <head> --track origin/<head>`. Otherwise `git switch -c <name>
   origin/<default branch>`, with the name from `hopper name REF` (add `-2`, `-3` if taken).
   A bumped item then merges `origin/<default branch>` into its branch; never rebase.
4. A PR item whose title is a Dependabot major bump (`from X.. to Y..` with a different
   first number) parks before plan mode, with a short car brief in the `Lane park:` comment.
5. Plan: an issue gets a plan. A PR item gets a car brief: what changed upstream (changelog,
   release notes), breaking changes, which code uses it, what to test. Review ID:
   `hopper review-id OWNER/REPO N K` (N is the issue or PR number), with the first K for
   which no review folder of that ID exists under any plan (`ls -d
   <plans>/rex-pair-reviews/*/runs/<ID>`, `<plans>` being REX_PAIR_PLANS or ~/.claude/plans),
   so a reverted item gets the next K. A bumped item reuses its last review when that run's
   `run.json` `repo` is this checkout and its plan file is unchanged: no new plan round
   unless the fix changes the plan. Otherwise it gets a new ID with a short plan for the fix.
6. Audit: commit everything first, then audit that exact head. Add
   `--base "$(git merge-base HEAD origin/<default branch>)"` whenever the review started on
   another commit (PR items, bumps, issues with an open PR). No commits after an audit's
   SHIP; if there are, audit again.
7. Hand off the car: push (never force, never main). An issue without a PR gets one with
   `Closes REF`; an existing PR just gets the push. Then `hopper done REF --pr URL`. Don't
   wait for CI, and skip greenlight's staging: the conductor's train runs the tests, CI and
   deploy checks. `Train bump:` and `Train revert:` comments come from the conductor: a bump
   says what to fix; a reverted item comes back as an ordinary Todo item.
8. Limits: a `limit:` line from `wait` that names a time means the review pane is waiting
   for a reset and will run that round itself: keep waiting for it (if `wait` returned,
   wait again for the round it names). `limit: no wait (...)`: park as greenlight step 9.
9. Hand off to the next item: send `@REX_PAIR@ handoff --session <$REX_PAIR_SESSION>
   --pane <$REX_BLOCK>` (both values expanded) to the review pane, as you send review
   commands (allowed in plan mode too), then end your turn and do nothing after it: the
   pane sends `/clear` and the next prompt. A park while still in plan mode stops the lane
   instead (greenlight step 9), since plan mode can't end without SHIP.
