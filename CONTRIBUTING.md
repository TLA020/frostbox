# Contributing

There is no branch protection on `master` and this repo is on a free plan, so nothing here is
enforced by GitHub. Treat it as an agreement.

## The one rule

**Work on a branch and open a pull request. Do not push to `master`.**

```bash
git switch -c your-name/short-description
# ... work ...
git push -u origin your-name/short-description
gh pr create --fill
```

`master` should stay in a state where `git clone` followed by `make doctor` works.

## Before you push

- `bash -n scripts/*.sh` on every script you touched. `make fmt` only works if `shellcheck` is
  installed; it is not a dependency.
- `make doctor` and `make status` are read-only and safe to run. They do not create anything.
- If you changed a documented command, run it. The README is a promise, not a sketch.

## Never commit

- `.env`, `state/`, `*.log`, anything with a key in it. `.gitignore` covers them; do not add an
  exception.
- A real Runpod key or `llama-server` key in a doc, an example, or a test.

If a key does land in a commit, rotate it first and worry about history second.

## Money rules

Any change that touches `scripts/up.sh`, `scripts/gpu.sh`, `scripts/down.sh` or `scripts/guard.sh`
is a change to how someone else spends money. In particular:

- Nothing may create a Pod without printing the GPU, the rate and the ceiling, and getting a yes.
- A new default must not cost more than the old one without saying so in the PR.
- `make down` must always be able to stop all billing.

Test those paths with a GPU name that will never exist and a short wait, so the test creates
nothing.

## Known traps

`docs/getting-started.md` and `docs/runpod.md` collect the failures that cost hours: an image whose
`Cmd` is empty and never starts sshd, glibc versions, `pod list` lagging behind `pod get`, the
standalone MTP head not fitting on 24 GB. Read them before debugging something that looks new.
