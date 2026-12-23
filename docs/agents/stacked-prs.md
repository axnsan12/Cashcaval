# Stacked pull requests

A stack is a line of pull requests where each one is based on the one before it. It lets changes that
build on each other be written, reviewed and tested on top of each other, and land on `main` together.
This file covers how a stack is built, changed and merged. [AGENTS.md](../../AGENTS.md) applies to every
pull request in it.

Most changes don't need a stack: they branch from `main` and merge on their own. Use one when a change
needs code from another that isn't merged yet, or when the maintainer wants several changes to land
together. Every pull request in a stack adds work whenever one below it changes, so keep stacks short.

## Terms

- **Step**: one pull request of the stack.
- **Below / above**: the pull request that another one is based on is below it. The bottom one targets
  `main`.
- **Tip**: the last commit of a pull request's branch.
- **Old base**: the commit a branch was last rebased on. Every rebase needs it.
- **Frozen**: green and finished, with another pull request already building on that exact tip.

## Roles

- **The coordinator** is one session. It decides the order, passes tips from one step to the next, hands
  out the emulators, checks the fixes in the code and does the merge when the maintainer asks for it.
- **Each step has one owner**, a session with its own worktree and branch. Only the owner commits to that
  branch or pushes it.
- The maintainer reviews each step with its owner. The owner tells the coordinator when it is approved.
- One session can own every step of a short stack. It is then the coordinator too.

Messages between sessions name tips by their full SHA. A report says what was checked, with test counts,
and what was not checked.

## Building the stack

1. Fix the order first. A step that others need goes low. A step that changes the database schema goes as
   high as it can, so that few steps have to be rebased over it, and only one step adds a given schema
   version.
2. Branch from the tip of the step below, and open the pull request against that step's branch:

   ```
   gh pr create --base <branch below> --head <this branch>
   ```

   GitHub then shows only this step's changes, and links the pull requests into a stack. CI runs on each
   of them, whatever its base is.
3. A step moves on only when its own pull request is green. A red one blocks everything above it.
4. A step can be written before its turn. It stays a local branch until the one below it is approved.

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

4. **Run** the analyzer and the full test suite. Compile the Android build when Android files changed.
5. **Push once**, when the pull request below is green at the tip that this one was rebased on:

   ```
   git push --force-with-lease
   gh pr checks <number> --watch
   ```

   Force-pushing a branch in the middle of a stack is fine. The pull requests above it show conflicts or
   extra commits until they are rebased too.

6. **Update the description**: the test counts, what the fixes changed, and what is still unchecked.
7. **Report the green tip.** The branch is then frozen. An owner who finds a problem later tells the
   coordinator before pushing.

Steps 1 to 4 don't need to wait. Worktrees share one repository, so a step can rebase on the local branch
of the step below before it is pushed, and be ready when its turn comes. Only the push waits. When the
tip below changes after all, repeat from step 1.

## Reviewing the whole stack

Review the stack as one change before it is merged, from `main` to the top tip. The review of each step
can't show how the steps work together. Look in particular at:

- **A list or default that a later step extends.** Code in a lower step that compares against "the
  defaults" can stop matching.
- **Data written by the last release**: stored settings, backups, and a shared sync file from a device that
  isn't upgraded yet.
- **A fixture built from current code.** It changes along with the code it should check. Write out what the
  old version stored.
- **A second place that needs the same change**, such as copying tags in one place and people in another.

Send each finding to the owner of the code, and read the fix in the diff before it is pushed. A fix that
is only reported is not checked.

## Merging

The coordinator merges only when the maintainer asks for it. A request to merge doesn't cover a version
bump, a tag or a release (AGENTS.md §8).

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
