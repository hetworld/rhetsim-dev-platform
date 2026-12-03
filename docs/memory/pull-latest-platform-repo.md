---
name: pull-latest-platform-repo
description: "拉取最新" must first fetch/pull the dev-platform repo itself, not only ./run.sh fetch
metadata:
  type: feedback
---

When Leo says "拉取最新" (pull latest), update the **dev-platform repo itself**
first, then the component sources:

```bash
git fetch origin
git log --oneline HEAD..origin/main   # inspect divergence
git pull --ff-only                    # or rebase
./run.sh fetch                        # component sources into repos/
./run.sh verify-lock
```

**Why:** On 2026-12-03 I interpreted "拉取最新" as "pull the latest simulator
component" and only ran `./run.sh fetch` + `./run.sh pin`. `fetch-sources.sh`
updates `repos/` and checks out the lock; it does **not** pull the
rhetsim-dev-platform repository. Remote `main` had already advanced 18 commits,
including the same pin (`6cfeb90`) and the same instance renames, so my local
pin/rename work duplicated remote commits and the push was rejected.

**How to apply:** Before any pin, rename, build or commit after "拉取最新",
fetch and fast-forward the platform repo and inspect `HEAD..origin/main`. If the
remote already contains the pin/rename work, do not redo it locally; only add
the genuinely new changes on top.
