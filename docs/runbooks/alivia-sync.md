# Bringing commits back from alivia

`hengadev/alivia` (https://github.com/hengadev/alivia) is a copy of this repository made on 2026-12-04, starting at `c9da56a3`. It has the full leviosa history, but it is **not a GitHub fork**: GitHub does not allow forking a repository into the account that owns it. Pull requests from alivia to leviosa therefore can't be opened in the GitHub UI. Commits come back with git: fetch, then cherry-pick.

- GitHub Actions are **turned off** on alivia because its workflows are leviosa's, including the staging deploy. To turn them back on: `gh api -X PUT repos/hengadev/alivia/actions/permissions -F enabled=true`.
- The local clone is at `/home/henga/Documents/projects/livio/alivia`. In it, `origin` is alivia and `upstream` is leviosa.

## "Get the new commits from alivia"

Run everything from this repository (`leviosa`).

1. **Add the remote if it is missing, then fetch:**
   ```sh
   git remote get-url alivia 2>/dev/null || git remote add alivia git@github.com:hengadev/alivia.git
   git fetch alivia
   ```

2. **List the alivia commits leviosa doesn't have yet:**
   ```sh
   git log --reverse --oneline main..alivia/main
   ```
   Then remove the ones already brought back. Every commit brought back is cherry-picked with `-x`, so its message ends with `(cherry picked from commit <alivia sha>)`. List the ones that are already here with:
   ```sh
   git log --grep='cherry picked from commit' --format=%B main | grep -o 'cherry picked from commit [0-9a-f]*' | awk '{print $5}'
   ```
   `git cherry -v main alivia/main` gives the same answer from a different angle: a line starting with `-` means an equivalent patch is already in `main`. A pick whose conflicts were resolved won't match by patch, though, so the `-x` trailer is the reliable record.

3. **Sort each remaining commit into one of two groups, and show the user the list before picking anything:**
   - **Shared** (features, fixes, refactors, docs that hold for both projects): bring it back.
   - **alivia-only** (renaming leviosa to alivia: Go module path, image names `henga/leviosa-*`, domains, Infisical projects, branding, alivia's own infra or config): leave it out. Commits with the `alivia` scope, for example `chore(alivia): ...`, are alivia-only by convention.
   - **Mixed** (a shared change that also touches alivia names): bring back only the shared part and adapt the names to leviosa. Mention every such commit to the user.
   - **When unsure:** ask the user.

4. **Bring the commits back on a branch, never directly on `main`:**
   ```sh
   git switch -c sync/alivia-$(date +%Y-%m-%d) main
   git cherry-pick -x <sha> <sha> ...     # oldest first, as listed in step 2
   ```
   If a conflict involves alivia-specific names, resolve it in favour of leviosa's names, then `git cherry-pick --continue`.

5. **Check:** run the build and the tests for the parts that changed (`make test-unit` from `backend/`, `pnpm run check` from `frontend/`). Look for anything left with the alivia name: `git diff main --stat` and `git grep -in alivia -- ':!docs/runbooks/alivia-sync.md'`.

6. **Push and open a PR only after the user asks.** Merging uses rebase and merge, as for every PR here.

## Keeping alivia up to date with leviosa

From `/home/henga/Documents/projects/livio/alivia`:
```sh
git fetch upstream
git rebase upstream/main      # or merge, if alivia's main has already been pushed and shared
```
Keeping alivia close to leviosa keeps the cherry-picks in the other direction free of conflicts. Keeping the alivia-only changes in their own commits (`(alivia)` scope) keeps step 3 simple.
