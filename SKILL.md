---
name: lpp-rebase-conflict
description: Rebase a series of git format-patch files (NNNN-*.patch, usually a fix backported from master or a newer release) onto an older Liferay DXP release branch such as LPE-12345-7.4.13-u92, resolving every conflict so the patches apply cleanly with plain `git am`, matching the code a later release tag already ships for the same ticket, never deleting public API, never touching packageinfo or bnd.bnd versions, regenerating Service Builder output on the target branch, compiling every touched module with `blade gw :apps:<module>:deploy`, and rewriting the .patch files in place. Use when the user asks to fix the conflicts in .patch files, backport or port patches to an older update (u92, u102, ...), make a patch series apply to a hotfix branch, or compare such a backport with what a later update (for example 7.4.13-u125) did, or names a `fix-pack-fix-<id>` whose patches should be applied to the branch (that name is a tag on the `upstream` remote, not a local file), or reports a Rebase Conflict, a failed Auto Fix or another failed fix (built from someone's branch, which is then the series) on patcher.liferay.com for a ticket and version (an Auto Fix brings the ticket's commits back from master, or from the quarterly release-YYYY.qN branch when that branch already has a backport; the fix to rebase is then looked up on patcher.liferay.com, which needs the user to be signed in there in Firefox, as Jira on liferay.atlassian.net does when the Auto Fix ticket's code is under a linked engineering ticket; the resolved commits are left on a new <TICKET>-<version> branch, and after asking, it pushes that branch to the user's liferay-portal-ee fork, updates the conflict fix on patcher.liferay.com to build from it, and watches the fix until patcher finishes).
---

# Rebase a Patch Series Onto an Older Release Branch

The worktree is checked out on a target branch (for example `LPE-17943-7.4.13-u92`) whose base is a release commit. Its root holds a numbered `git format-patch` series (`0001-TICKET-....patch` …), ignored by `.gitignore` (`/*.patch`). When the user names the series as `fix-pack-fix-<id>` instead, the series is not on disk yet: it comes from that tag on the `upstream` remote (step 1). When neither is given, the series is the fix that patcher.liferay.com tried to rebase onto the target version and failed with a Rebase Conflict, or the ticket's commits that a failed Auto Fix tried to bring back from master; step 1 looks it up (see "Failed Auto Fix" below). The patches were made against another code line and conflict with this one. The job: resolve the conflicts on a throwaway branch, line the result up with what Liferay shipped later for the same ticket, compile it, and rewrite the `.patch` files so they apply cleanly to the target branch with plain `git am`.

`SKILL_DIR` below is the folder that holds this file (`~/.claude/skills/lpp-rebase-conflict`).

## Hard Rules (the user's decisions)

1. **Never delete public API in an older version.** When a patch removes a public method (from an interface, a `*Util` class, a service), keep the method and add the new one beside it. Removing API is acceptable in master; it is not in a backport.
2. **Never update `packageinfo` or `bnd.bnd` versions**, even when new methods are added, and even when the later release tag bumped them. If a build step rewrites them (Service Builder, baseline), revert those files. This includes a new `bnd.bnd` under `modules/third-party/` (a patched third-party bundle such as `org-apache-tika-core`, `Bundle-Version: 1.28.5.LIFERAY-PATCHED-1`): `modules/third-party/` is built on master only (`.lfrbuild-master-only`), and the patched jar it would build is published to Nexus and picked up through `modules/.releng/third-party/<name>/artifact.properties` and the consumer's `build.gradle`, which stay. A hotfix cannot build that bundle, so the `bnd.bnd` makes the fix fail: drop it.

   The same goes for every other master-only module (a folder with `.lfrbuild-master-only`, such as the Service Builder templates in `modules/util/portal-tools-service-builder` and the Gradle plugins under `modules/sdk`) and for release bookkeeping (`modules/.releng/**`, `artifact.properties`, "prep next" and "republished" commits): none of it ships in a patch, so leave it out. When a fix changes a code generator, what ships is the generated output (an "Auto generated" or "buildService" commit with the regenerated `*PersistenceImpl` and so on): keep that, as the quarterly backports do (LPS-195925 reached 2023.q3.5 as its eight template commits plus one generated commit, and only the generated one applies to a 7.4.13 update). `ticket_commits.sh` drops such commits and prints `EXCLUDE <dir>/*` for master-only modules that kept commits still touch; add those to the `git am` excludes.
3. **Backports touch no test files at all.** Drop every change under `src/test/` and `src/testIntegration/` (and under `portal-*/test/` in the core, in test modules such as `captcha-test` or `*-test-util`, and under `modules/test/`), including changes the original series already makes, and port no tests from the later release tag or anywhere else. The simplest way is to apply the series with `git am -3 --exclude='*/src/test/*' --exclude='*/src/testIntegration/*' --exclude='portal-*/test/*' --exclude='*-test/*' --exclude='*-test-util/*' --exclude='modules/test/*'`; check afterwards with `git diff --name-only <base> HEAD | grep -E 'src/test|^portal-[^/]+/test/|-test(-util)?/|^modules/test/'`. The core's tests live outside `src/`, under `portal-kernel/test/unit/`, `portal-impl/test/integration/` and so on, which the last `--exclude` covers. If dropping a test change leaves an existing test out of step with the code (for example a unit test that still mocks the method the code no longer calls), say so in the report; do not fix the test.
4. **Match the later release tag** (step 3) where the series and the tag differ in behaviour: the tag is what Liferay shipped and reviewed. Do not keep a behaviour the tag does not have just because an old patch carried it.
5. **Never run `git am`, `cherry-pick` or `reset` on the user's branch.** Work on a temporary branch made from the base commit; delete every temporary branch at the end and leave the user's branch exactly where it was. Check `git log -1` and `git status` at the end. The one exception: when `start_branch.sh` put the worktree on `<TICKET>-<version>` for this request (a patcher rebase conflict), step 7 fast-forwards that branch to the verified result, so the resolved commits stay on it.
6. **Never push or change anything on patcher.liferay.com without asking.** Step 9 asks the user first, every time, even after an earlier approval in the same conversation.
7. **Keep the file names of the series** unless a patch becomes empty, in which case drop it and renumber the rest (`git format-patch` does this; remove the old files first).
8. **Never fix a series that contains an upgrade process.** Before applying anything, run `"$SKILL_DIR/scripts/upgrade_check.sh" 00*.patch` (step 1). When it prints any `UPGRADE` line (an upgrade step or registrator, an `UpgradeProcess`, a `verify` class, a `service.xml`, SQL or schema-version change), do not rebase, resolve, compile, push or update patcher for that ticket: stop, warn the user with the `UPGRADE` lines, naming each patch and the full hash of the commit it comes from (both are on the line), and leave the ticket's branch with no commits. An upgrade's schema version must fit the target code line's upgrade path, which a backport cannot decide on its own. Go on with that ticket only if the user then says how to handle the upgrade. When several tickets are being fixed, run the check on every series first and carry on with the others.

## Steps

### 1. Take stock

- `git status`, current branch, `git log -1` (the base commit: the release commit under the branch tip; usually the tip itself).
- If there are no `.patch` files in the root and the user named no `fix-pack-fix-<id>`, or the user mentions a patcher Rebase Conflict or Auto Fix, find the fix to rebase on patcher.liferay.com (see "Finding the Fix on Patcher" below). It gives a `fix-pack-fix-<id>` and the release tag that fix was made on, or `AUTO_FIX` for a failed Auto Fix, whose series comes from master or the release branch instead (see "Failed Auto Fix"). Tell the user straight away which fix was rebased and where to check it by hand: the `SOURCE_URL` (the original fix on patcher.liferay.com), the `SOURCE_COMPARE` link (its commits on GitHub) and the `CONFLICT_URL` (the Rebase Conflict fix), as clickable links, before starting the rebase. If it reports `NO_CONFLICT`, stop there (see that section).
- When the user names a ticket and a target version (for example "the LPE-18145 rebase conflict on 7.4.13-u92") and the lookup did not stop (always the ticket the patcher fix is for, such as `LPE-18953`, even when its code comes from another ticket such as `LPD-107169`), put the worktree on the branch `<TICKET>-<version>` starting at the release tag `<version>`, without asking:

  ```bash
  "$SKILL_DIR/scripts/start_branch.sh" <TICKET> <version>
  ```

  It fetches the tag from `upstream` if it is not local, creates the branch at the tag and switches to it, or switches to the branch if it already exists and contains the tag; it never moves an existing branch. Untracked and ignored files, such as the `.patch` series, stay in the worktree. It ends with `BRANCH <branch> <tag> <tag commit>`; that tag commit is the base commit for every later step, and this branch is the user's branch for Hard Rule 5. If it exits with 2 (tracked changes on the current branch) or 3 (the branch exists without the tag, or is checked out in another worktree), show the user its message and ask how to go on; do not stash, reset or delete anything. Then carry on with the next bullet.
- If the user named a `fix-pack-fix-<id>` (for example `fix-pack-fix-295968803`), that is the name of a tag on the `upstream` remote. Do not search the disk for it. Fetch only that tag:

  ```bash
  git fetch --no-tags upstream "refs/tags/fix-pack-fix-<id>:refs/tags/fix-pack-fix-<id>"
  git log --oneline -n 30 fix-pack-fix-<id>
  ```

  The tag points at the fix commits stacked on top of the release commit of the code line they were made for. When the fix came from `patcher_fix.py`, that release commit is the base tag on its `SOURCE` line (the fix's project version, such as `7.4.13-u41` or `2026.q1.12`); fetch the tag from `upstream` the same way if `git tag -l <base tag>` does not list it, and check that `git merge-base --is-ancestor <base tag> fix-pack-fix-<id>`. Otherwise find that release commit (the first commit down the log whose subject is a release commit, such as `7.4.13 Update NN Release Apps: ...` or `7.4.3.NN GANN Release ...`, or is reachable from a release tag: `git describe --tags --abbrev=0 --match '7.4.*' fix-pack-fix-<id>^`), and check with the user if it is not clear. Then write the series into the worktree root, where `/*.patch` is ignored, and carry on as if it had been there:

  ```bash
  git format-patch -q -o . <fix-pack-release-commit>..fix-pack-fix-<id>
  ```

  If `.patch` files are already in the root, compare them with the tag's commits before overwriting anything. Note the fix pack's release commit in the report.
- When the root holds `.patch` files that are not this ticket's series (another ticket's work in progress, often the series of the branch the user was on), move them to `<scratchpad>/<their ticket>-root-patches/` before writing this ticket's series, check with `cmp` that the copies are identical first, and put them back, along with the user's original branch, at the end of the run (step 8). Never overwrite or delete them.
- `ls *.patch`; for each, its `Subject` and `diff --git` lines.
- Back up the originals: `cp 00*.patch <scratchpad>/orig/`.
- Note the ticket key from the subjects (`LPD-16334`).
- Check for upgrade processes before step 2 (Hard Rule 8): `"$SKILL_DIR/scripts/upgrade_check.sh" 00*.patch`. It exits with 1 and prints `UPGRADE <patch> <commit> <reason>` lines (the commit's full hash, from the patch's `From` line) when the series has any; then stop for this ticket and warn the user. Run it again on the final series in step 7, in case a commit folded in from the later tag or a prerequisite ticket brought an upgrade in.

#### Failed Auto Fix

An Auto Fix (type Auto Fix on patcher.liferay.com) has no source fix, no Committish and no Git Remote URL: patcher cherry-picks the commits that name the ticket from master onto the release tag, and the fix ends in Failed (or Conflict) when they do not apply. So there is no `fix-pack-fix-<id>` tag. Build the series from the ticket's commits instead:

1. Work out which ticket the commits carry. A customer ticket (`LPE-18953`) is usually fixed under an engineering ticket (`LPD-107169`), and its key appears in no commit. Unless the user already said which ticket it corresponds to, look up the patcher ticket's links in Jira, without asking:

   ```bash
   python3 -I "$SKILL_DIR/scripts/jira_links.py" <TICKET>
   ```

   It reads liferay.atlassian.net with the Jira session from Firefox and prints each linked issue (`LINK <key> [<link type>] <status>: <summary>`), then `CODE_TICKETS <key>,...` for the linked engineering tickets (any project but LPE, LPP and LRP, and not the LSV security reports or BPR backport requests, which hold no code). For each code ticket whose linked BPR tickets name other tickets in their summaries (`2023.q3 LPS-205549 | ...`), it also prints `BPR_TICKETS <code ticket> <key>,...`: the ticket whose commits those backports carried, which is sometimes not the code ticket itself. Check each of them with `ticket_commits.sh` (point 2, without an output dir first) and keep those that have commits. When a code ticket has none (`NO_COMMITS`, for example LPD-2071, whose code went in under LPS-205549), check the keys on its `BPR_TICKETS` line the same way, in order, and use those that have commits in its place; say in the report which BPR ticket named it; when several do and their summaries do not make it plain that all belong to the fix, show the user the `LINK` lines and ask which to use. When it exits with 2, the Firefox session is missing or expired: open `https://liferay.atlassian.net` in Firefox (`wslbrowser` under WSL, `xdg-open` elsewhere, in the background), ask the user (AskUserQuestion) to sign in and wait about 15 seconds, then run it again once; do not loop. Only when it prints `NO_CODE_TICKETS`, none of the linked tickets has commits and neither does any ticket their BPR tickets name, or the user cannot sign in, ask the user (AskUserQuestion) which ticket or tickets hold the code; do not guess from similar commit subjects. Jira is read only: never comment on, link or change a ticket. Customer tickets are often security reports: keep their summaries in the conversation and out of commit messages, patches and anything posted.
2. Write the series into the worktree root:

   ```bash
   "$SKILL_DIR/scripts/ticket_commits.sh" <code ticket>[,<code ticket>...] <version> .
   ```

   For a quarterly version (`2025.q1.17`) it first checks whether `upstream` has the release branch `release-<YYYY.qN>` (`release-2025.q1`). When that branch has commits for the ticket that the tag lacks, they are the series: they are the backport someone already made for that code line, often with "For backports only" commits that keep public API that master removed (Hard Rule 1), and the later tags of the same quarter ship them. Only when the branch does not exist or has no such commits does it take the commits from `master`. 7.4.13 updates have no release branch of their own, but each quarterly line of 2023 branched from one update (2023.q3.0 is 7.4.13-u92 plus 12 commits), so for a 7.4.13 version it first looks in the quarterly line that branched from that very update (its release branch, else its latest tag): that backport was made for the same code. It then cleans the series up: it drops each commit together with its revert (master often reverts a ticket and applies it again; only the second application stays), skips commits whose subject the tag already has, release-bookkeeping commits, and commits that only touch master-only modules or tests (Hard Rules 2 and 3), listing each skipped commit with the reason on stderr. It prints `EXCLUDE <dir>/*` for master-only modules that a kept commit still touches (add each as `--exclude` in step 2), then `SERIES <ref> <count>`, and exits with 1 (`NO_COMMITS`) when neither place has a commit; then ask the user, as in point 1.
3. Tell the user which ref the series came from, with the `AUTO_FIX_URL` link, then go on with step 2. The `<base>` is the release tag `<version>`. In the report, list the commits on the other ref that the series left out (for example master commits the release branch did not take); do not add them.

#### Failed Fix

A fix of type Patch (someone's own branch: Committish on a Git Remote URL, often a colleague's fork) can end in Failed or Conflict too: patcher fetched the branch but could not build the hotfix from it. `patcher_fix.py` then prints `FAILED_FIX <tickets> <version> <fix id>`, after `FAILED_FIX_URL` and `FAILED_FIX_SOURCE <git remote url> <committish>`. The fix is its own source: start from that branch, not from master. Do not read the Jenkins log; the branch says enough.

1. Write the branch's commits over the release tag into the worktree root:

   ```bash
   "$SKILL_DIR/scripts/fix_branch_series.sh" <fix id> <git remote url> <committish> <version> .
   ```

   It fetches only that branch, read-only, into `refs/lpp-failed/<fix id>` (no remote added, no branch touched), and prints its commits and `SERIES refs/lpp-failed/<fix id> <count>`. Exit 3 (`BASE_MISMATCH`) means the branch was made on another code line: tell the user its merge base and ask how to go on. `FAILED_FIX_SOURCE - -` means the fix names no branch: ask the user where its commits are.
2. Check the series against the Hard Rules before anything else; a failed fix usually breaks one of them, and fixing that is the resolution. Look for a `bnd.bnd` or `packageinfo` change (Hard Rule 2; most often a new `modules/third-party/<name>/bnd.bnd` for a patched third-party bundle, which a hotfix cannot build), test files (Hard Rule 3), an upgrade process (Hard Rule 8: stop and warn), removed public API (Hard Rule 1), and generated code from another code line (step 4). Say in the report which one made the fix fail, as far as the branch shows it.
3. Tell the user the source, with the `FAILED_FIX_URL` link and the branch, then go on with step 2. The `<base>` is the release tag `<version>`, and the series' commits keep their authors. Compare with the later release tag as usual (step 3). In step 9, the fix to update is the failed fix itself: its Committish and Git Remote URL move from the colleague's branch to the user's fork.

#### No Fix

When `patcher_fix.py` prints `NO_FIX <tickets> <version>`, patcher has no fix of those tickets on that version at all: nothing failed, there is simply nothing to update. Offer the user to build one: find the code tickets with `jira_links.py` and the series with `ticket_commits.sh`, exactly as for a failed Auto Fix (points 1 and 2 there; check the quarterly release branches too, see step 3), resolve it like any series, and in step 9 add a new fix instead of updating one. Ask before starting (AskUserQuestion), naming the tickets and version; go on without asking when the user already asked for the fix to be added.

### 2. Apply on a temporary branch with 3-way merges

```bash
git switch -c tmp-<ticket>-rebase <base>
git am -3 --exclude='*/src/test/*' --exclude='*/src/testIntegration/*' --exclude='portal-*/test/*' --exclude='*-test/*' --exclude='*-test-util/*' --exclude='modules/test/*' 00*.patch
```

`-3` matters: it uses the blob ids in the patches to rebuild the base and detects renames, so a patch against `portal-kernel/.../WorkflowDefinitionManager.java` lands on the class's new home (`modules/apps/portal-workflow/portal-workflow-api/.../manager/WorkflowDefinitionManager.java`). When rename detection fails for a file that moved (modify/delete conflict on the old path), `git rm` the resurrected old file and apply that hunk by hand to the new location.

Resolve each stop, then `git add` and `GIT_EDITOR=true git am --continue`. Resolution patterns are in "Resolving Conflicts" below.

### 3. Find what the later release shipped

Find the release tags and branches that already carry the ticket:

```bash
git tag -l '7.4.13-u*' | sort -V | tail          # 7.4.13 updates
git tag -l '<YYYY.qN>.*' | sort -V | tail        # quarterly releases, for example 2025.q1.*
git log --oneline --grep=<TICKET> <later-tag> --not <base>
```

Pick the oldest later tag that has the whole ticket (for example `7.4.13-u125` for a `u92` backport, or `2025.q1.30` for a `2025.q1.17` one). For a quarterly version, also check whether the release branch `release-<YYYY.qN>` exists on `upstream` (`git ls-remote --heads upstream release-<YYYY.qN>`); if it does, fetch it (`git fetch --no-tags upstream +refs/heads/release-<YYYY.qN>:refs/remotes/upstream/release-<YYYY.qN>`) and look for the ticket there too. It may carry the backport before any tag ships it, and it is the closest reviewed code for that line: when no later tag has the ticket yet, line the series up with the release branch instead. Then:

- List its commits for the ticket and the files each touches (`git show --stat`).
- Find prerequisite tickets on the same files that the target branch lacks: `git log --oneline <base>..<later-tag> -- <file>` for each key file. These explain renames and moved code (for example `LPS-197317` renamed `WorkflowDefinitionModelResourcePermission` to `KaleoDefinitionModelResourcePermission` and retargeted its headless consumer; `LPD-15433` created the remote `KaleoDefinitionService`).
- Build the tree of the series without checking anything out, and compare per file:

```bash
GIT_INDEX_FILE=<scratchpad>/idx git read-tree <base>
for p in 00*.patch; do GIT_INDEX_FILE=<scratchpad>/idx git apply --cached "$p"; done
OURS=$(GIT_INDEX_FILE=<scratchpad>/idx git write-tree)
git diff $OURS <later-tag> -- <file>
```

  Most differences are unrelated drift between the two updates; look for the ones in the lines the ticket changes.
- Compare call sites of every new method per file (a patch only changes the calls its own base had; the target branch may have more, for example a second call inside a `CTCollectionThreadLocal.setProductionModeWithSafeCloseable()` block):

```bash
for f in <files touched by either>; do
  diff <(git show HEAD:$f | grep -o 'newMethod\w*' | sort | uniq -c) \
       <(git show <later-tag>:$f | grep -o 'newMethod\w*' | sort | uniq -c)
done
```

Then line the series up with the tag (Hard Rule 4), within Hard Rules 1–3:

- Take the tag's version of a file outright when it differs from the series only in style (header, field injection, ordering) and compiles on the target branch.
- Cherry-pick tag commits of the same ticket that the series lacks when they are refactors of code the series adds (for example `LPD-16334 Better order`, which reorders private helper parameters). Keep their authorship.
- Port the parts of prerequisite tickets that the series needs to be consistent (a rename plus every OSGi consumer that targets the old name), and nothing else; tell the user which prerequisite changes were folded in and which were left out.

### 4. Regenerate Service Builder output

First pick the JDK (see "Picking the JDK" below); every `gradlew`, `ant` and `blade gw` command in this step and the next runs with it. Then run `"$SKILL_DIR/scripts/setup_build.sh"` (see step 6) so that `build.${USER}.properties` sets `baseline.jar.report.level=off` before any `ant` or Gradle command. Then make sure the portal tools and core snapshots match the branch (see "Portal snapshots" in step 6) before running `buildService`.

Never carry generated code from the series into the target branch: the Service Builder templates differ between code lines (old license headers, reflection-based `_setServiceUtilService` versus `setService`). In the series, after the commits that change `service.xml` and the `*ServiceImpl` classes, replace the "Build Service" patch with a fresh run:

```bash
cd modules/apps/<app>/<app>-service
JAVA_HOME=<jdk> PATH=<jdk>/bin:$PATH ../../../../gradlew buildService --offline -q -x :apps:<app>:<app>-api:baseline
```

(Adjust the `../` count to reach the root `gradlew`. The `baseline` task needs the network; skip it.) Then:

- `git status --untracked-files=all`: commit the new and changed generated files as the "Build Service" commit (keep the original message and author: `git am` the old patch, then replace its files, then `git commit --amend --no-edit`).
- New files get the current year in their SPDX header; set it to the year the later tag's copy of the same file has (`git show <later-tag>:<file> | sed -n 2p`).
- Revert any `packageinfo` or `bnd.bnd` change (Hard Rule 2).
- If you then change a `*ServiceImpl`, run `buildService` again and confirm nothing changes.

### 5. Check every commit, not just the tip

Each patch must stand on its own. For each commit of the series check the files it touches for:

- imports a 3-way merge removed while the code still uses them (the patch's base did not use them; for example `NoSuchModelException` still caught on the target branch);
- imports left unused because a later hunk removed their last use (for example `PortalUUID` once the `portalUUID` field goes);
- leftover conflict markers: `git grep -nE '^(<<<<<<<|=======|>>>>>>>)' HEAD -- <files>`;
- references to classes at their old location (`com.liferay.portal.kernel.workflow.WorkflowDefinitionManager`) when the target branch moved them;
- OSGi `@Reference(target = "(model.class.name=...)")` filters, `property = "model.class.name=..."` and `resource.name` values that no longer match any component after a rename: `git grep -n 'model.class.name=<old>'`. A mandatory reference with no match keeps its whole component from starting.

Fix a problem in the commit that introduced it: `git reset --hard <that commit>`, edit, `git commit -a --amend --no-edit`, then `git cherry-pick` the later commits back (save the old tip's sha first).

### 6. Compile

First, always run `"$SKILL_DIR/scripts/setup_build.sh"` from the repository root, without asking, before the first `ant` or Gradle command of the run (in step 4 if the series needs Service Builder, otherwise here); never run `ant` in a worktree before it. It creates `build.${USER}.properties` when the file does not exist. It makes sure `build.${USER}.properties` at the root sets `baseline.jar.report.level=off` and `jsp.precompile=off`; it adds only those keys and keeps the file's other lines. It also sets their values (`baseline.jar.report.level=off`, `compile.jsp.include=false`) in `.gradle/gradle.properties`, which only the next `ant` run regenerates from the build properties. The backport adds API to old packages without version bumps (Hard Rule 2), and the baseline report would flag that; JSP precompilation needs a bundle with the portal deployed (see Deploy).

#### Portal snapshots

Modules compile against the portal core jars (`portal-kernel`, `portal-impl`, `util-*`, …) that `ant install-portal-snapshots` puts in the worktree's local Maven repository (`.m2` at the root), and against the portal tools that `ant setup-sdk` builds into `tools/sdk`. Before the first Gradle command of the run, with the series applied (on `tmp-<ticket>-rebase`), run from the repository root:

```bash
"$SKILL_DIR/scripts/portal_snapshots.sh"
```

It prints `OK`, or `NEEDED` with the reasons: `tools/sdk` was never set up, there is no `portal-kernel` snapshot for this portal version, or the installed snapshots were built (the `Git-SHA` in their manifest) from a commit whose portal core differs from `HEAD`'s, because the series changes the core or they were built on another branch. When it says `NEEDED`, run, without asking, in the background (it takes many minutes):

```bash
"$SKILL_DIR/scripts/setup_build.sh"     # before ant: build.${USER}.properties with baseline.jar.report.level=off
JAVA_HOME=<jdk> PATH=<jdk>/bin:$PATH ant clean setup-sdk compile install-portal-snapshots
"$SKILL_DIR/scripts/setup_build.sh"     # after ant: it regenerated .gradle/gradle.properties
```

Always start with `ant clean`: the worktree's `classes` folders keep what an earlier build compiled, often for another branch and another Java version, and javac then stops on them (`class file has wrong version 61.0, should be 52.0` after a 2025 quarterly build, when the target is a 7.4.13 update). Then run `portal_snapshots.sh` again; it should say `OK`. If the series later changes the core again (a fix in step 5), repeat. When `ant setup-profile-dxp` is needed too, run it before these targets.

#### Deploy

Compile every module the series touches by deploying it. Construct one Gradle task per module, `:apps:<module_path>:deploy`, where `<module_path>` is the module's path under `modules/apps/` with `/` replaced by `:`, and run them from the `modules/` folder with `blade gw`:

```bash
cd modules
JAVA_HOME=<jdk> PATH=<jdk>/bin:$PATH blade gw $("$SKILL_DIR/scripts/deploy_tasks.sh" <base> HEAD)
```

`<jdk>` is the `JAVA_HOME` that `java_home.sh` printed (see "Picking the JDK"); prefix `ant setup-profile-dxp` with it too.

Many modules depend on taglib modules (`frontend-taglib-react`, `frontend-taglib-clay`, …) whose `generateJSPJava` task compiles JSPs against the bundle's portal jars, and fails with `Unable to find <bundle>/tomcat-<version>/webapps/ROOT/WEB-INF/lib/util-taglib.jar` when the portal was never deployed to the bundle. `setup_build.sh` prevents this by setting `jsp.precompile=off` in `build.${USER}.properties` (and `compile.jsp.include=false` in `.gradle/gradle.properties`, which ant writes from it). If a deploy still fails that way, run `setup_build.sh` again (an `ant` run since may have rewritten `.gradle/gradle.properties`) and retry; do not deploy the util jars or build the bundle (`ant all`, `ant deploy` at the root) for it, since other worktrees may share the bundle.

Modules under `modules/dxp/apps/` (for example `portal-workflow-kaleo-forms-web`, `portal-workflow-kaleo-designer-web`) are `:dxp:apps:<module_path>:deploy`, and they exist in Gradle only under the DXP profile. When the series touches one, run `ant setup-profile-dxp` from the repository root once first, after `setup_build.sh` (it writes `build.profile-dxp.properties`); without it Gradle says `Project 'dxp' not found`. `deploy_tasks.sh` already emits the `:dxp:apps:` form.

Every `ant` run regenerates `.gradle/gradle.properties`. The `update-gradle-properties` macro in `build-common.xml` writes `systemProp.repository.private.{password,url,username}` into it. After `ant setup-profile-dxp`, whose fetched `working.dir.properties` has no private repository, those values are unresolved `${working.dir...}` placeholders, and every build fails with `Authentication scheme 'basic'(BasicAuthentication) is not supported by protocol 'file'`.

The lines are removed because of LPD-2443. When the branch's history (`HEAD`) already has a commit for LPD-2443, which fixes this upstream, `setup_build.sh` leaves `build-common.xml` and the `.gradle/gradle.properties` lines alone. It still sets `baseline.jar.report.level=off`.

`setup_build.sh` handles this automatically:
- It deletes those three `<entry>` lines from `build-common.xml`, so no `ant` run writes them again.
- It marks `build-common.xml` `skip-worktree`, so the local edit never appears in `git status`, `git diff` or `git commit -a`, and so never in a patch.
- It deletes the lines already in `.gradle/gradle.properties`, keeping a copy at `.gradle/gradle.properties.bak`.

Run it again after any `ant` target, in particular after `ant setup-profile-dxp`. The workflow's branches all come from the same base, so they share `build-common.xml`, and switching between them is safe. Before switching to an unrelated branch, or to undo the edit, run `git update-index --no-skip-worktree build-common.xml && git checkout build-common.xml`.

Run the build in the background, since it takes minutes. Never run two Gradle builds at once in the same repository: stop the one you started before starting another. JSP changes are not compiled by `deploy`; read them over by hand.

`BUILD SUCCESSFUL` does not prove the jar has the series in it. After the deploy, check the jars in the bundle:

```bash
"$SKILL_DIR/scripts/check_deployed.sh" <base> HEAD
```

It finds each touched module's jar under `<liferay.home>/osgi` and prints `STALE` when the jar is older than the module's last commit, `MISSING` when there is none, `DIFFERS` or `ABSENT` when a changed resource that the jar carries as is (a JSP, a properties file, a template) is not the branch's, and `NODE_DEP NOT_FOUND` when a version that a changed `package.json` sets (its x.y.z) appears nowhere in the jar's text. It exits with 1 on any of those; find out why and deploy again before going on. `NODE_DEP found` is only a hint: the jar may hold the old version too (the CKEditor web jar mentions 4.18.0 after the 4.21 upgrade), so when a series upgrades a node package, also look at the file that carries its version (for CKEditor, `ckeditor.js`'s `version:`) with `unzip -p`.

A node package upgrade can leave the jar on the old package even though the build succeeds. When the deploy log shows `Integrity check failed` for a package, or the jar still has the old version, yarn's cache holds a broken entry for the new one (a half-written folder under `~/.cache/yarn/v*/npm-<package>-<version>-*`, often from an earlier interrupted build). Check that the `yarn.lock` entry's `integrity` matches the registry's (`npm view <package>@<version> dist.integrity`); if it does, delete that cache folder and run the module's own install task, `blade gw :apps:<module_path>:yarnInstall --rerun-tasks` (never the unqualified `yarnInstall`, which configures every project in the repository and fails), then `clean` and `deploy` the module again and rerun `check_deployed.sh`.

### 7. Rewrite the patch files and verify

```bash
git format-patch -q -o <scratchpad>/new <base>..HEAD
diff <(ls <scratchpad>/new) <(ls <scratchpad>/orig)   # same names, unless one was dropped
cp <scratchpad>/new/*.patch .                         # remove the old files first if the numbering changed
git switch <user's branch>
"$SKILL_DIR/scripts/verify_patches.sh" <base> tmp-<ticket>-rebase^{tree} 00*.patch
git merge --ff-only tmp-<ticket>-rebase                 # only on a branch start_branch.sh set up (Hard Rule 5)
git branch -D tmp-<ticket>-rebase
git status; git log -1
```

When the user's branch is the `<TICKET>-<version>` branch that `start_branch.sh` set up in step 1, run the `git merge --ff-only` line once `verify_patches.sh` passes: the branch then holds the resolved commits on top of the release tag. If the fast-forward is refused (the branch already had commits of its own), leave the branch alone and ask the user. On any other branch, skip that line: the branch stays where it was and only the `.patch` files change.

`verify_patches.sh` applies the series with plain `git am` on a throwaway branch, compares the resulting tree with the one you built, and puts everything back. `git apply --check` on each patch alone against the base is not a valid test: later patches depend on earlier ones.

### 8. Report

Tell the user, per patch, what conflicted and how it was resolved. Then list separately:

- every choice where the series and the later tag differed, and which one was kept;
- every Hard Rule that overrode the series or the tag (API kept, version bumps skipped, test changes dropped and not ported), and which existing tests may now be out of step with the code;
- prerequisite-ticket changes folded in and those left out;
- for a patcher rebase conflict, the original rebased fix and the conflict fix as links (`SOURCE_URL`, `SOURCE_COMPARE`, `CONFLICT_URL` from `patcher_fix.py`), so the user can check them by hand;
- what was compiled (and what was not: JSPs, DXP modules if the profile could not be set up), and that no tests were run unless they were;
- confirmation that the user's branch and working tree are unchanged, or, for a `start_branch.sh` branch, that it now ends at the resolved commits (`git log --oneline <base>..HEAD`).

When a ticket ends with nothing to commit (Hard Rule 8, `NO_CONFLICT`, a ticket that does not affect the version, or one the user takes elsewhere), the `<TICKET>-<version>` branch that `start_branch.sh` made still sits at the release tag. Delete it, without asking, when it is exactly at the tag (`[ "$(git rev-parse <branch>)" = "$(git rev-parse <version>^{commit})" ]`), is not checked out, and the fork has no branch of that name (`git ls-remote <remote> refs/heads/<branch>` prints nothing): `git branch -D <branch>` (`-d` refuses when the current branch does not contain the tag). Leave every other branch alone, and say which branches were deleted. Delete any `refs/lpp-failed/<fix id>` ref `fix_branch_series.sh` made once its ticket is done.

At the end of the run, put the worktree back as the user had it: switch back to the branch they were on (first `git update-index --no-skip-worktree build-common.xml && git checkout build-common.xml` when that branch is not one of this run's branches), and put back any `.patch` files set aside in step 1.

### 9. Push to the fork and update patcher (ask first)

Only for a patcher rebase conflict, failed Auto Fix or failed fix, after the report, and only once the commits are on the `<TICKET>-<version>` branch. Find the user's fork of liferay-portal-ee (never `liferay/liferay-portal-ee`):

```bash
"$SKILL_DIR/scripts/fork_remote.sh"     # prints: <remote> <push url>
```

If it finds none or several, show its message and ask which remote to use. Then show the user what the update would post, without posting it:

```bash
python3 -I "$SKILL_DIR/scripts/patcher_fix.py" --submit --dry-run <conflict fix id> <TICKET>-<version> <push url>
```

When there is no fix to update (`NO_FIX`), or as the alternative to updating one, show what adding a fix would post instead:

```bash
python3 -I "$SKILL_DIR/scripts/patcher_fix.py" --add --dry-run <TICKET>[,<TICKET>...] <version> <TICKET>-<version> <push url>
```

Ask the user with AskUserQuestion, naming the branch, the remote and its URL, and the conflict fix id (if any), with these options:

- **Push and update patcher** (only when there is a failed or conflict fix): push the branch to the fork, then update that fix on patcher.liferay.com with the branch and watch until patcher finishes;
- **Push and add a fix**: push the branch, then add a new fix of the tickets on that version, built from the branch, and watch it. Offer it always: it is the only patcher option for `NO_FIX`, and beside a failed fix it leaves that fix (and its history) as it is. List it first when there is no fix to update;
- **Push only**;
- **Neither**: stop; tell the user the commands below so they can run them later.

To push, `git push <remote> <TICKET>-<version>`. If the fork already has that branch and the push is refused, show the user `git log --oneline <remote>/<branch>...HEAD` and ask before `git push --force-with-lease`; never force otherwise. Update patcher only after the push succeeds, since patcher fetches the branch from the fork.

To update patcher, submit the edit form, then watch the fix:

```bash
python3 -I "$SKILL_DIR/scripts/patcher_fix.py" --submit <conflict fix id> <TICKET>-<version> <push url>
python3 -I "$SKILL_DIR/scripts/patcher_fix.py" --wait <conflict fix id>        # run in the background
```

To add a fix instead, post the "Add Fix" form (`fixes/create`), then watch the new fix by the id it prints:

```bash
python3 -I "$SKILL_DIR/scripts/patcher_fix.py" --add <TICKET>[,<TICKET>...] <version> <TICKET>-<version> <push url>     # prints ADDED fix <id> ...
python3 -I "$SKILL_DIR/scripts/patcher_fix.py" --wait <new fix id>        # run in the background
```

`--add` looks the product and project version up by the version's name, sets the fix name to the tickets, Committish to the branch and Git Remote URL to the fork, and turns Auto Fix off. It refuses when a fix of those tickets on that version is Complete or still in progress. Add once: if it fails, show the error and ask; never add again on your own, since every post makes a new fix.

For a failed Auto Fix, the conflict fix id is the Auto Fix's id (from `AUTO_FIX`); for a failed fix, the failed fix's id (from `FAILED_FIX`). `--submit` posts what the form's Update button posts: it keeps the form's own values, sets Committish to the branch and Git Remote URL to the fork, and turns Auto Fix off. It refuses a fix that is neither in Rebase Conflict nor a Failed or Conflict Auto Fix or Patch, and a form that lacks the fields it expects; then tell the user to update the fix in the browser instead. Submit once: if it fails, show the error and ask; never resubmit on your own.

The fix keeps its fix id (its type becomes Patch). Run `--wait` with the Bash tool's `run_in_background`, so you are notified when it exits; do not poll it yourself. It checks the fix every 60 seconds for up to 2 hours and prints `STATUS <fix id> <status> <type> <jenkins url>` on each change; it waits for the fix to leave the state it started in (a failed Auto Fix starts out Failed). When it exits, report the result: 0 means Complete; 1 means Conflict, Failed, Rebase Conflict again, or a timeout, so give the user the Jenkins link it printed; 2 means the Firefox session expired, so ask the user to sign in again (as in "Finding the Fix on Patcher") and rerun `--wait`.

## Finding the Fix on Patcher

When patcher.liferay.com rebases an existing fix onto another project version, it creates a fix of type Rebase; if the rebase fails, that fix has status Rebase Conflict and no git hash. The fix it was rebased from is the only entry on the Rebase fix's "View Fixes" page (`osb_patcher/fixes/<id>/fixes`), and its commits are the `fix-pack-fix-<source id>` tag on `upstream`, on top of the release tag named after its project version.

Take the ticket and the project version from the user's request, or else from the branch name (`LPE-17988-7.4.13-u92` is `LPE-17988` on `7.4.13-u92`; quarterly names such as `2026.q1.15` work the same way), and run:

```bash
python3 -I "$SKILL_DIR/scripts/patcher_fix.py" <TICKET>[,<TICKET>...] <project version>
```

It lists every fix whose content is exactly those tickets, with each Rebase fix's source, and ends with `SOURCE fix-pack-fix-<id> <base tag> <conflict fix id>` when exactly one Rebase Conflict fix on that version matches.

- `NO_FIX <tickets> <version>`: patcher has no fix of those tickets on that version. Follow "No Fix" in step 1: offer to build the fix and add it in step 9.
- `NO_CONFLICT ...`: no fix for those tickets on that version has status Rebase Conflict. Tell the user there is no rebase conflict for the ticket on that version, quoting the line (it names the fix already Complete there, if any, and its git hash), and stop: do not pick another fix to rebase, fetch tags, or create branches. Go on only if the user then asks for something else, such as redoing the fix from a `fix-pack-fix-<id>` they name.
- `AUTO_FIX <tickets> <version> <auto fix id>`: there is no Rebase Conflict, but an Auto Fix on that version failed. Follow "Failed Auto Fix" in step 1, and name the Auto Fix with its `AUTO_FIX_URL` link.
- `FAILED_FIX <tickets> <version> <fix id>`: there is no Rebase Conflict and no failed Auto Fix, but a fix of another type (usually Patch, built from someone's branch) on that version failed. Follow "Failed Fix" in step 1, and name the fix with its `FAILED_FIX_URL` link.
- More than one Rebase Conflict fix, more than one failed Auto Fix, or more than one failed fix: show the user the list and ask which one to resolve; do not guess.

The script reads patcher.liferay.com's session cookies from Firefox (Windows Firefox through WSL, then Linux Firefox; `FIREFOX_PROFILE` picks one profile) and scrapes the `p_auth` token from the patching page. It exits with status 2 when Firefox has no valid session. Then:

1. Open the login page in Firefox: `wslbrowser https://patcher.liferay.com/c/portal/login` under WSL (`xdg-open` elsewhere), in the background.
2. Ask the user (AskUserQuestion) to sign in to patcher.liferay.com in Firefox and to wait about 15 seconds after signing in, so Firefox writes its session to disk, then to confirm. Do not ask for their password or cookies.
3. Run the script again. If it still exits with 2, say so and ask again; do not loop on your own.

Only read from patcher.liferay.com, except for step 9, which submits the conflict fix's edit form, or adds one new fix through the "Add Fix" form (`--add`), once the user agrees to it. Never rebase or comment on a fix or build there, and never add a fix the user did not agree to. Name the conflict fix id (or the added fix id) and the source fix (id, project version, type) in the report, with the `SOURCE_URL`, `SOURCE_COMPARE` and `CONFLICT_URL` links.

## Picking the JDK

The branch compiles for the Java version in `ant.build.javac.source` (`build.${USER}.properties` overrides `build.properties`): `1.8` up to the 2024 quarterly releases and every 7.4.13 update, so JDK 8, and `17` from 2025.q1 on, so JDK 17. With any other JDK, `ant` stops at once on a 1.8 branch ("Please use Java 1.8."), and Gradle compiles anyway, against the wrong JDK's class library. Before the first build of a run (step 4 or 6), and again after switching branches, run from the repository root:

```bash
"$SKILL_DIR/scripts/java_home.sh"
```

It prints `REQUIRED <major> <file>` and, when it finds a matching JDK (the current `JAVA_HOME`, `javac` on the `PATH`, then `/opt/java`, `/usr/lib/jvm`, `/usr/java`, `~/dev/applications`, `~/.sdkman/candidates/java`, `~/.jdks`, `~/.gradle/jdks` and macOS's `JavaVirtualMachines`), `JAVA_HOME <path>`. Shell state does not carry between Bash tool calls, so put `JAVA_HOME=<path> PATH=<path>/bin:$PATH` in front of every `ant`, `gradlew` and `blade gw` command.

When it exits with 1, there is no JDK of that version on the machine. Never build with another version. Ask the user (AskUserQuestion), naming the version and the JDKs it did find:

- **Download Zulu <major>**: `"$SKILL_DIR/scripts/java_home.sh" --install <major> [<folder>]` downloads the latest Zulu JDK of that version (Azul's free OpenJDK build, the same family as the Zulu JDKs often kept in `/opt/java`) from cdn.azul.com, as listed by api.azul.com, checks its SHA-256, unpacks it into the folder (default `~/.jdks`, which needs no root; pass `/opt/java` when the user keeps their JDKs there and can write to it), and prints its `JAVA_HOME`. It skips the download when that Zulu build is already in the folder. About 100 MB; ask every time, naming the folder.
- **Install it themselves**: for example `! sudo apt install openjdk-8-jdk` (Debian or Ubuntu; `openjdk-17-jdk` for 17), `! sdk install java 8.0.<update>-tem` with SDKMAN!, or any vendor's tarball under `/opt/java` or `~/.jdks`; then run `java_home.sh` again.
- **Skip compiling**: go on without step 6 (and without regenerating Service Builder output in step 4, if the series needs it, so stop there instead), and say in the report that nothing was compiled and why.

## Resolving Conflicts

- **A patch adds a file the target branch already has (add/add).** The patch was made where the file did not exist yet. Keep the target branch's file (its header, its annotations) and carry over only the semantic differences that the later tag also has. Drop differences the tag does not have.
- **Style versus substance.** Take the target branch's style: SPDX headers instead of the long LGPL header, no `immediate = true` in `@Component` (it was removed codebase-wide), its import order, its `Snapshot` pattern in `*Util` classes (`_workflowDefinitionManagerSnapshot.get()` instead of a static field), its exception handling (for example catching `NoSuchModelException` and rethrowing `NoSuchWorkflowDefinitionException`, including in new shared helpers the series introduces).
- **A patch removes a method.** Keep it (Hard Rule 1); keep only the patch's additions. Switch the callers the patch switches.
- **A patch renames a component.** Do the rename as the later tag does, and update every consumer that targets the old name (Step 5). If the later tag did the rename under another ticket, fold that consumer change into this patch and say so.
- **A file moved between code lines.** Apply the hunk at the new path in the target branch's form; delete any copy `git am` resurrected at the old path.
- **Patch side and target side changed the same lines differently.** Take the target side's structure and apply the patch's intent to it (for example the JSP whose layout changed: keep the target layout, change only the method call).
- **A patch becomes empty** after resolution (everything it did was already there, or a change in it was undone to match the later tag): drop it and renumber.

## Scripts

- `scripts/deploy_tasks.sh <base> [<head>]`: prints the `:apps:<module_path>:deploy` tasks (`:dxp:apps:` under `modules/dxp/apps/`), for `blade gw`, for every module the range changes anything in under `src/` (Java, resources, JSPs, `src/js`, `src/css`, ...; `src/test` and `src/testIntegration` excepted), or in its `service.xml`, `bnd.bnd`, `build.gradle` or `package.json`.
- `scripts/setup_build.sh [<repo root>]`: sets `baseline.jar.report.level=off` and `jsp.precompile=off` in `build.${USER}.properties`, and `baseline.jar.report.level=off` and `compile.jsp.include=false` in the current `.gradle/gradle.properties`. It also removes the `systemProp.repository.private.*` entries from `build-common.xml` (marked `skip-worktree`) and from `.gradle/gradle.properties`, and restores `portal-kernel`'s `ReleaseInfo.java` when an unfinished `ant` compile left its release info tokens replaced (only when that substitution is its whole diff).
- `scripts/java_home.sh [<repo root>]`: prints `REQUIRED <major> <file>` from `ant.build.javac.source` and `JAVA_HOME <path>` for a matching JDK on the machine; exits with 1 when there is none. With `--install <major> [<folder>]`, downloads the latest Zulu JDK of that version from Azul into the folder (default `~/.jdks`; SHA-256 checked) and prints its `JAVA_HOME`.
- `scripts/portal_snapshots.sh [<head>]`: prints `OK`, or `NEEDED` with reasons, for whether `ant clean setup-sdk compile install-portal-snapshots` must run before Gradle builds: no `tools/sdk` jars, no `portal-kernel` snapshot for this version, or snapshots built from a commit whose portal core differs from `<head>`.
- `scripts/patcher_fix.py <TICKET>[,<TICKET>...] [<project version>]`: lists a ticket's fixes on patcher.liferay.com with each Rebase fix's source, and prints `SOURCE fix-pack-fix-<id> <base tag> <conflict fix id>` for the Rebase Conflict fix on that version (after `SOURCE_URL`, `SOURCE_COMPARE` and `CONFLICT_URL` links to check by hand), `AUTO_FIX <tickets> <version> <auto fix id>` (after `AUTO_FIX_URL`) for a Failed or Conflict Auto Fix when there is no Rebase Conflict, `FAILED_FIX <tickets> <version> <fix id>` (after `FAILED_FIX_URL` and `FAILED_FIX_SOURCE <git remote url> <committish>`) for a Failed or Conflict fix of another type when there is neither, or `NO_CONFLICT ...` when there is none of these. With `--submit [--dry-run] <conflict fix id> <branch> <git remote url>`, updates the conflict fix's Committish and Git Remote URL as its edit form does (`--dry-run` only prints the form). With `--add [--dry-run] <TICKET>[,...] <version> <branch> <git remote url>`, adds a new fix as the "Add Fix" form does and prints `ADDED fix <id>`; `NO_FIX <tickets> <version>` is printed when the version has no fix of those tickets. With `--wait <conflict fix id> [<interval> [<timeout>]]`, polls that fix until it is Complete (exit 0) or ends in Conflict, Failed or Rebase Conflict, or times out (exit 1). Exits with 2 when the user must sign in to patcher.liferay.com in Firefox.
- `scripts/jira_links.py <TICKET>`: prints the Jira issues linked to a ticket (`LINK ...`), `CODE_TICKETS <key>,...` for the linked engineering tickets, and `BPR_TICKETS <code ticket> <key>,...` for the tickets named by the code ticket's BPR backport requests (the fallback when the code ticket has no commits), reading liferay.atlassian.net with the Firefox session; `NO_CODE_TICKETS` (exit 1) when there are none, exit 2 when the user must sign in to Jira in Firefox.
- `scripts/firefox_cookies.py`: reads a site's cookies from Firefox's `cookies.sqlite` and session store without writing to the profile (copied from `okr-cloud-health-index`); used by `patcher_fix.py` and `jira_links.py`.
- `scripts/start_branch.sh <TICKET> <release tag>`: creates (or switches to) the branch `<TICKET>-<release tag>` at that tag, fetching the tag from `upstream` if needed, and prints `BRANCH <branch> <tag> <tag commit>`. Never moves an existing branch. Exits with 2 on tracked changes and 3 when the existing branch does not contain the tag.
- `scripts/fork_remote.sh`: prints `<remote> <push url>` for the remote that is the user's fork of liferay-portal-ee (not `liferay/`); exits with 1 when there is none or more than one.
- `scripts/fix_branch_series.sh <fix id> <git remote url> <committish> <base tag> [<output dir>]`: for a failed fix, fetches the branch it names into `refs/lpp-failed/<fix id>` (read-only), lists its commits over the tag and with an output dir writes them as a numbered series. Prints `SERIES <ref> <count>`; exit 3 (`BASE_MISMATCH`) when the branch does not contain the tag, 1 when it cannot be fetched or has no commits.
- `scripts/ticket_commits.sh <TICKET>[,<TICKET>...] <base tag> [<output dir>]`: for a failed Auto Fix, lists the ticket's commits that the base tag lacks on `upstream/release-<YYYY.qN>` (when that branch exists; for a 7.4.13 update, the quarterly line that branched from it) and otherwise on `upstream/master`, fetching both, drops revert pairs, already-shipped commits, release bookkeeping and commits that touch only master-only modules or tests, and with an output dir writes the rest as a numbered series. Prints `EXCLUDE <dir>/*` for master-only modules still touched, then `SERIES <ref> <count>`, or `NO_COMMITS` (exit 1).
- `scripts/check_deployed.sh <base> [<head>]`: after a deploy, checks each touched module's jar in the bundle (`STALE`, `MISSING`, `DIFFERS`/`ABSENT` for resources carried as is, `NODE_DEP NOT_FOUND` for `package.json` versions); exits with 1 when any check fails.
- `scripts/upgrade_check.sh <patch>...`: prints `UPGRADE <patch> <commit> <reason>` for every upgrade step, registrator, `UpgradeProcess`, `verify` class, `service.xml`, SQL or schema-version change in the series (test files ignored) and exits with 1; `NO_UPGRADES` (exit 0) when there is none (Hard Rule 8).
- `scripts/verify_patches.sh <base> <expected-tree|-> <patch>...`: applies the series with plain `git am` on a throwaway branch, optionally compares the tree, and restores the current branch.
