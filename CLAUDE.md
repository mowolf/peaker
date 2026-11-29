# Notes for Claude

- **Always merge finished work into `master` right away** (the default branch; there is no `main`): commit on
  the session branch, push it, then merge it into `master` and push `master` — without waiting for CI. No pull
  request needed. Check CI on `master` afterwards and fix failures there with a follow-up commit (the user would
  rather not wait for CI before getting a build).
