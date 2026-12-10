---
name: test-core
description: Run the ZirbamCore unit tests (storage, search, prompts, quote checking) and interpret failures. Use after changing anything in Packages/ZirbamCore, when the user asks to "run tests", or when the test-core CI job fails.
---

# Run ZirbamCore tests

ZirbamCore is pure Foundation, so its tests run on Linux. The iOS app can only be compiled in CI (see `ship-build`).

## Option A: Docker (preferred; Swift isn't installed on this machine)

From Git Bash:

```
MSYS_NO_PATHCONV=1 docker run --rm -v "E:/personal/Zirbam/Packages/ZirbamCore:/pkg" -w /pkg swift:5.10 bash -c "apt-get update -qq >/dev/null && apt-get install -y -qq libsqlite3-dev >/dev/null 2>&1; swift test --scratch-path /tmp/build"
```

- `MSYS_NO_PATHCONV=1` stops Git Bash from rewriting `/pkg` into a Windows path.
- `--scratch-path /tmp/build` keeps Linux build output out of the Windows folder.
- The `swift:5.10` image has the SQLite library but not its headers, so the command installs `libsqlite3-dev` first. The CI `test-core` job does the same.

## Option B: CI

The `test-core` job (ubuntu-latest) runs the same `swift test` on every push to `main`, on PRs, and on `workflow_dispatch`.

1. Get the user's OK, then push. Or run `gh workflow run build.yml --ref <branch>` for the current pushed branch.
2. Run `gh run watch <id> --exit-status`, then `gh run view <id> --log-failed` if it fails.

## Reading failures

- Each `XCTAssertEqual` failure shows expected and actual values.
- Never put copyrighted book text in fixtures (the repo is public). Use public-domain text or made-up text.
