# AGENTS.md

Operating rules for an agent driving this repo. A human reading it will find the same rules in
`README.md`, in prose.

## The one rule

**A running Pod costs money every second.** Before you do anything, know how you will stop it.

```bash
make status      # before: is something already running?
make up          # then: start
make down        # finally: terminate, even if the task failed
```

If you cannot guarantee you will run `make down`, do not run `make up`. Say so instead.

## Workflow

1. `make doctor`. If it fails, stop and report what is missing. It also prints which of the GPUs in
   `GPU_PREFERENCE` have stock, which is read-only and free. `docs/getting-started.md` covers the
   no-account case. Do not install `runpodctl` without asking, and never put an API key on a command
   line.
2. `make status`. If a Pod is already running, reuse it. Two Pods means two bills.
3. `make up`. It prints the GPU, the Pod id and the deadline. Record them in your working notes.
4. `make tunnel` in the background. Use `make tunnel`, not `make ui`: the latter opens a browser,
   which is not your job. The tunnel must stay open for the UI and the API to work.
5. Do the task.
6. `make down`. Always. Then `make status` to prove it is gone.

## Hard rules

- **No account, no key: stop.** Creating a Runpod account, accepting terms, or completing an email
  sign-in is the human's decision, not yours, because it creates a billing relationship. Point them
  at `docs/getting-started.md` and wait.
- **Never create a Pod without a human saying yes to the price.** `make up` prints every card in
  `GPU_PREFERENCE` with its price and stock, the highest price of the list, the storage and the
  deadline, and then asks. Read that list and that ceiling to the human and get an explicit answer
  before using `make up ARGS=--yes`, which approves the whole list. `make gpus` shows the same
  prices without creating anything. Changing `GPU_PREFERENCE`, `GPU_ID` or `CLOUD_TYPE` changes the
  bill, so it needs a new yes.
- **Waiting is not failing.** If no card has stock, `make up` polls for `GPU_WAIT_MINUTES` and says
  what it is waiting for. Let it wait. Do not loop on `pod create` yourself, and do not widen
  `GPU_PREFERENCE` to something dearer without asking.
- **Never expose port 8080.** No `--ports 8080/http`, no public proxy URL. Reach the server only
  through `make tunnel` on `127.0.0.1`. The proxy is unauthenticated and times out at 100 seconds.
- **Never print or log `API_KEY`.** It lives in `.env` and `state/`. Both are gitignored. Read it
  into a variable, do not echo it.
- **Never `runpodctl pod delete` by hand.** Use `make down`, which also clears local state.
- **Never leave a Pod running after a failed run.** `make down` is idempotent; run it in a `trap`
  if your host supports one.
- **Never edit `scripts/bootstrap.sh` and re-run against a live Pod** to "see if it works". Terminate,
  fix, start clean. Half-installed Pods are how you spend an hour debugging nothing.
- **Do not touch anything outside this directory.** This repo is self-contained on purpose.

## If you are an agent without a human

You need a Runpod API key in `RUNPOD_API_KEY` and an SSH key. If either is missing, stop and report;
do not create accounts, do not mail anyone for a code, do not guess.

Set the deadline when you rent, then enforce it:

```bash
MAX_HOURS=2 make up     # records a deadline in state/
make guard &            # terminates at that deadline, whatever happens next
```

`MAX_HOURS` is read at `make up` time and stored. Changing it later does not move the deadline; to
extend a session, stop the Pod and start it again with a new `MAX_HOURS`.

## Reporting

End with: model, GPU, Pod id, wall-clock time, tokens per second from `make bench`, and confirmation
that `make status` shows nothing running. An agent that leaves an unnamed Pod running has failed the
task even if every answer was good.
