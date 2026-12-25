# Stacked pull requests

A stack is a line of pull requests where each one is based on the one before it. It lets several changes
land on `main` together, each still reviewed and tested as a pull request of its own. This file covers how
a stack is built, reviewed, changed and merged. [AGENTS.md](../../AGENTS.md) applies to every pull request
in it.

Most changes don't need a stack: they branch from `main` and merge on their own. Use one when a change
needs code from another that isn't merged yet, or when the maintainer wants several changes to land
together. Every pull request in a stack adds work whenever one below it changes, so keep stacks short.

## The course of a stack

1. **Parallel work.** Every step is written in a child session of its own, on its own branch. The branches
   start from the same commit of `main` wherever that is practical.
2. **The maintainer's initial review** of each step, in the step's session.
3. **First round review.** Once every step is approved, the coordinator reviews each branch by itself.
4. **Stacking.** The branches are rebased into one line locally, and the full test suite runs once on the
   top tip. Only then are they pushed and opened as pull requests.
5. **Second round review.** The coordinator checks the whole stack against what was asked for, and reports
   to the maintainer.
6. **Merging**, when the maintainer asks for it.

A phase starts when the one before it is finished for every step. Stacking early costs the most: each
later fix in a lower step then makes every step above it rebase and push again.

## Terms

- **Step**: one chunk of the work, with one session, one branch and one pull request.
- **Branching point**: the commit of `main` that the steps start from.
- **Below / above**: the step that another one is based on is below it. The bottom one targets `main`.
- **Tip**: the last commit of a step's branch.
- **Old base**: the commit a branch was last rebased on, at first the branching point. Every rebase needs it.
- **Frozen**: green and finished, with another pull request already building on that exact tip.

## Roles

- **The coordinator** is one session. It picks the branching point and the order, hands out the emulators,
  does both review rounds, passes tips from one step to the next while stacking, and does the merge when
  the maintainer asks for it.
- **Each step has one owner**: a child session that the coordinator starts, with its own worktree and
  branch. Only the owner commits to that branch or pushes it. A subagent can't own a step, because the
  maintainer can't open it, talk to it or come back to it later. Inside a session, subagents can still help
  with searches and reviews.
- **The maintainer** talks to each session directly: to answer its questions, give feedback and approve its
  step. The results of the second round are reviewed with the coordinator. What the maintainer tells one
  session counts, and the owner passes on what affects the order or another step.

Messages between sessions name tips by their full SHA. A report says what was checked, with test counts,
and what was not checked.

## Parallel work

1. The coordinator splits the work into a few chunks and starts a child session for each. Small changes
   that belong together, such as several fixes to one screen, are one chunk. The coordinator writes down
   the steps, their owners and the branching point, and names the places that several steps will touch.
2. Each session opens one pull request, with everything that its step needs. Separate changes in it, and
   changes that the maintainer asks for along the way, are commits of that pull request rather than pull
   requests of their own. Only work that has nothing to do with the step goes elsewhere: the owner
   mentions it to the coordinator.
3. Each step branches from the branching point and stays on it. It doesn't follow `main` or the other
   steps, so nobody rebases, retests or waits because of someone else's change.
4. A step starts from another step's branch only when it needs that step's code, or when the two would
   conflict in more than a few places. Two steps that change the database schema are the usual case: the
   second one starts from the first, because each version's migration and generated files build on the
   version before.
5. Small conflicts are no reason to wait. New translation keys, changelog cards and new settings are
   resolved once, while stacking.
6. The owner runs the analyzer and the tests for the change (AGENTS.md §3), not the full suite, and checks
   the change in the app, as for any pull request. The branch stays local until the whole stack is ready.
7. The owner shows the step to the maintainer. When it is approved, the owner sends the coordinator the
   tip that the approval covers. A later change that the maintainer can see needs a new approval.

## First round review

The first round starts when the maintainer has approved every step, and it covers one branch at a time.
The coordinator reads each branch's whole diff from its base:

- Does the code do what the step says, also in the cases that the owner didn't mention?
- Does it work with the data, settings, backups and synced devices of the last release?
- Would the tests fail without the change? Does the step follow AGENTS.md?
- Where does it touch the same code as another step? This settles the order and prepares the rebases.

The findings go to the owners, who fix them on their branches. The coordinator reads each fix in the diff,
because a fix that is only reported is not checked. When a fix changes what the maintainer approved, the
owner shows them the step again.

The round is over when no finding is open on any branch. Stacking doesn't start before that, not even for
the steps that are ready.

## Stacking

1. **Fix the order.** A step that others need goes low. A step that changes the database schema goes as
   high as it can, so that few steps have to be rebased over it, and only one step adds a given schema
   version.
2. **Rebase each step once, from the bottom up.** The bottom step goes onto the current `main`, and every
   other one onto the tip of the step below. Follow the steps under
   [Changing a pull request that has others above it](#changing-a-pull-request-that-has-others-above-it),
   with the branching point as the old base, or the other step's old tip for a step that started from one.
   Nothing is pushed yet: worktrees share one repository, so each step can rebase on the local branch of
   the step below.
3. **Run the full test suite once, on the top tip.** The coordinator runs it with the analyzer when every
   step is in the line, and compiles the Android build when Android files changed. A failure goes to the
   owner of the code. After its fix, only the tests that failed and those of the fix run again.
4. **Open the pull requests**, from the bottom up, when that run is clean. Each step has one, against the
   branch of the step below:

   ```
   gh pr create --base <branch below> --head <this branch>
   gh pr checks <number> --watch
   ```

   GitHub then shows only this step's changes, and links the pull requests into a stack. CI runs the full
   suite on each of them, whatever its base is, so the next one doesn't wait for it. A red one gets its fix
   as described below.

## Changing a pull request that has others above it

A fix goes on the pull request that owns the code, not on the top one. Everything above it then has to be
rebased, from the bottom up. Collect all known fixes for the stack before starting, so that each branch
is rebased and pushed once.

For each pull request, starting with the one directly above the change:

1. **Rebase** the step's own commits onto the new tip below it:

   ```
   git rebase --onto <new tip below> <old base>
   ```

   A plain `git rebase` can replay commits that belong to the steps below.
2. **Resolve the usual conflicts.** Two steps often touch the same places:
   - `translations.csv`: keep each step's keys as one block at the end, then run
     `generate-translations.py`. Never merge the generated JSON by hand.
   - `cashcavalChangelog.dart`, the settings defaults and key lists, `geminiPrompts.dart` and the plans in
     `docs/`.
   - The drift files: regenerate them (AGENTS.md §4). The schema dump holds a timestamp that differs on
     every run. When only that differs, keep the committed files.
3. **Check that nothing was lost.** Each of the step's commits should be unchanged, apart from the
   conflicts that were resolved:

   ```
   git range-diff <old base>..<old tip> <new tip below>..<new tip>
   ```

4. **Run** the analyzer, and the tests for the fix and for the conflicts that were resolved. Compile the
   Android build when Android files changed. The full suite is left to CI.
5. **Push once**, from the bottom up, when every branch above the change is rebased:

   ```
   git push --force-with-lease
   gh pr checks <number> --watch
   ```

   Force-pushing a branch in the middle of a stack is fine. The pull requests above it show conflicts or
   extra commits until they are rebased too.

6. **Update the description**: the new tests, what the fixes changed, and what is still unchecked.
7. **Report the green tip.** The branch is then frozen. An owner who finds a problem later tells the
   coordinator before pushing.

Steps 1 to 4 need no push, because a step can rebase on the local branch of the step below. When the tip
below changes after all, repeat from step 1.

## Second round review

The second round starts when every pull request of the stack is green. It covers the stack as one change,
from `main` to the top tip, and answers two questions.

**Is everything that was asked for there?** The coordinator goes through the maintainer's request and the
later feedback, point by point, and finds each one in the code and in the running app.

**Did the integration cause a problem?** The first round can't show how the steps work together. Look in
particular at:

- **The conflicts that were resolved** while stacking, and code that two steps changed.
- **A list or default that a later step extends.** Code in a lower step that compares against "the
  defaults" can stop matching.
- **Data written by the last release**: stored settings, backups, and a shared sync file from a device that
  isn't upgraded yet.
- **A fixture built from current code.** It changes along with the code it should check. Write out what the
  old version stored.
- **A second place that needs the same change**, such as copying tags in one place and people in another.

The coordinator runs the app from the top tip itself (AGENTS.md §5), and takes screenshots where they show
a result better than words (AGENTS.md §6).

**The results go to the maintainer, in the coordinator's own conversation.** The report lists each point of
the request with its state, each finding with what it does to a user and a proposed fix, and what wasn't
checked. The coordinator doesn't send findings to the owners, and doesn't fix them, until the maintainer
has reviewed the report. After that, the findings that the maintainer wants fixed go to the owners of the
code, as described above for a stack that is already up. The coordinator reads each of those fixes in the
diff before it is pushed.

## Merging

The coordinator merges only when the maintainer asks for it, after the second round. A request to merge
doesn't cover a version bump, a tag or a release (AGENTS.md §8).

1. **Check every pull request**: open, not a draft, green, and at the tip that was last reported.
2. **Check the line**: `main` hasn't moved, and each tip contains the one below it.

   ```
   git fetch origin
   git merge-base --is-ancestor <tip below> <tip>
   ```

   When `main` has moved, rebase the stack from the bottom, as for a fix.
3. **Scan the whole diff and the commit messages** for what never goes in the repository (AGENTS.md §9).
4. **Move `main` forward** to the top tip:

   ```
   git push origin <top tip SHA>:refs/heads/main
   ```

   This is a fast-forward, so every commit keeps its SHA and its CI result. Never force it. Don't use the
   merge buttons with squash or rebase: they write new commits, and the pull requests above then no longer
   match.
5. **Leave the pull requests as they are.** They don't have to target `main` first, and GitHub refuses to
   change the branch that a pull request in a stack targets (`gh pr edit --base`). Once `main` contains
   their commits, it marks all of them as merged by itself within about a minute, and deletes their
   branches.
6. **Verify `main`**: it is at the top tip, every pull request shows as merged, and the workflows that the
   push started are green: CI, the server checks when `server/` changed, and the Gradle cache when the
   Android build files changed. Deploy site runs only for a tag or a manual run, so nothing is released.

Report what is merged, what was only covered by automated tests, and which known problems remain.
