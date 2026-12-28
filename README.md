# frostbox

Rent a GPU, serve [Dark-Frost-35B](https://huggingface.co/Blackfrost-AI/Dark-Frost-35B-GGUF) on it,
chat with it in a browser, and delete the whole thing again. One command each way.

## Let an agent do it

Paste this into Claude Code, OpenCode, Codex, Cursor or another coding agent with shell access.
[`llms.txt`](llms.txt) gives the agent the step order, checks, and endpoint contract.

> Clone https://github.com/TLA020/frostbox and read `llms.txt`. Get Dark-Frost-35B running and give me
> a local endpoint I can chat with. Ask before you create anything that costs money, and stop
> everything when I say so.

What it is allowed to do without asking: read the catalog, run `make doctor`, `make gpus`, `make
status`, `make bench`, `make logs`. What it must ask about: creating a Pod, which means a GPU and a
price. What it must always do: `make down` at the end, including after a failure.

[`AGENTS.md`](AGENTS.md) has the same rules written for an agent editing this repo rather than using
it.

The model is reachable **only** through an SSH tunnel on your own machine: port 8080 is never
published. SSH itself is open on the Pod, because that is how the install and the tunnel work. A
guard on your laptop terminates the Pod at the deadline, so also set a budget limit on Runpod in case
that laptop goes away.

## At a glance

| | |
|---|---|
| Model | Dark-Frost-35B, 35B parameters with about 3B active per token (MoE) |
| Speed | **~137 tok/s** on an A40 at 32K context, from one `make bench` run with ~70% MTP drafts accepted. Your number will differ; `make bench` prints it. |
| Memory | 21.7 GiB of VRAM at 32K, 25.9 GiB at 256K, as reported by `nvidia-smi` |
| Cost | from **$0.27/hour** for a 24 GB card; a two-hour A40 session is about $1.20 |
| Context | 32K by default, 256K verified on 48 GB, 1M is what the model supports |
| License | Apache-2.0; no weights in this repo |

Dark-Frost is a modified `Qwen/Qwen4-35B-A3B`, tuned for authorized security and investigative work
with a low refusal rate. Its authors label it experimental and published its evaluation themselves.
Treat the numbers as claims, not as measurements.

This repo is deliberately standalone: one model, one endpoint, one tunnel. If you have a harness that
wants an OpenAI-compatible endpoint, [`docs/harness.md`](docs/harness.md) is the whole contract.

## Manual setup

If you prefer to run Frostbox yourself, these are the commands you’ll use once set up.

```bash
make up      # pick a GPU with stock, install, download the model, serve
make ui      # chat at http://127.0.0.1:18081
make down    # terminate, stop paying
```

For a fresh clone, follow the steps below in order. Skip any you have already done.

```bash
git clone <this repo> && cd frostbox

# 1. Tooling.
curl -fsSL https://cli.runpod.net | sudo bash     # if runpodctl is missing

# 2. Your Runpod key, with Pods Read+Write and Authentication Read+Write.
#    Writes .env and ~/.runpod/config.toml, and checks it against the API.
make key

# 3. An SSH key Runpod knows about. Needs step 2 first: runpodctl reads the key
#    from the config file, or from RUNPOD_API_KEY.
ssh-keygen -t ed25519                             # if you have no key
runpodctl ssh add-key --key-file ~/.ssh/id_ed25519.pub

# 4. Check everything. Read-only and free.
make doctor
make gpus

# 5. Go. It prints the GPU, the price and the deadline, then asks.
make up

# 6. Talk to it, in a second terminal.
make tunnel        # or: make ui to open a browser

# 7. When you are done.
make status
make down
```

A `Read Only` key cannot create a Pod. No account yet, or `make up` fails on something unexpected?
[`docs/getting-started.md`](docs/getting-started.md) covers the first ten minutes and the errors we
have actually hit.

## What it costs

Pods bill per second. A two-hour session on an A40 is about $1.20, and `make down` takes it to zero.

| GPU | VRAM | Secure | Notes |
|---|---:|---:|---|
| RTX A5000 | 24 GB | $0.27 | Cheapest fit. Often out of stock. 32K context only. |
| RTX 3090 | 24 GB | $0.50 | Fast memory. 32K context only. |
| A40 | 48 GB | $0.59 | The usual choice. Room for 256K context and `DRAFT=1`. |
| RTX A6000 | 48 GB | $0.69 | Equivalent to the A40 here. |
| L40S | 48 GB | $1.09 | When the cheaper ones are unavailable. |

Runpod is the cheapest option in this class: it sells 24 GB cards from $0.16, and the next
cheapest provider we checked does not. Where it stops being cheapest, and why, is a short
section at the end of [`docs/runpod.md`](docs/runpod.md#a-side-note-when-runpod-stops-being-the-cheapest).

**You do not have to pick one.** `GPU_PREFERENCE` in `.env` is a list, cheapest first, and `make up`
takes the cheapest entry that has stock. `make gpus` shows that list with live prices, plus the rest
of the catalog, without creating anything.

Stock is the thing that will actually stop you. `runpodctl gpu list` is a snapshot of one second, and
it turns over within minutes: a card listed now can be gone in two, and one missing now often comes
back. Creating a card without stock fails with *"There are no longer any instances available with the
requested specifications"*, which is literal and has nothing to do with your request or your image.
So `make up` shows you every candidate with its price and the highest price in the list, then
**waits** for one of them (`GPU_WAIT_MINUTES`, 20 by default) instead of giving up.

Two habits that matter more than anything here:

1. **`make down`** stops the meter. `make stop` keeps the disk for next time, and keeps billing for it.
2. **Set a budget limit** on your Runpod account. It is the only guard rail that survives a sleeping
   laptop.

## Requirements

- A Runpod account with a budget limit, and [`runpodctl`](https://docs.runpod.io/runpodctl/overview)
- `ssh`, `scp`, `curl`, `jq`, `python3`, `make`
- An SSH key registered with Runpod: `runpodctl ssh add-key --key-file ~/.ssh/id_ed25519.pub`

`make doctor` checks all of that, including whether Runpod actually knows your key, and shows which of
your GPUs have stock. `make key` writes the API key without repeating the `runpodctl doctor` bug that
can blank it.

## The endpoint

Both the chat UI and the API exist **only** behind the SSH tunnel on `127.0.0.1:18081`. The Pod's
public HTTP proxy is unauthenticated and cuts requests at 100 seconds, which silently truncates long
answers, so this repo never uses it.

```
Chat UI      http://127.0.0.1:18081
OpenAI API   http://127.0.0.1:18081/v1
Model id     Dark-Frost-35B
Auth         Authorization: Bearer <the key in state/api_key>
```

`state/api_key` is generated by `make up` for `llama-server`; it is **not** your Runpod key. Set your
client's own context limit to the same value as `CTX` or it will compact long before the server
needs to.

```bash
API_KEY=$(cat state/api_key)
curl -s http://127.0.0.1:18081/v1/chat/completions \
  -H "Authorization: Bearer $API_KEY" -H 'Content-Type: application/json' \
  -d '{"model":"Dark-Frost-35B","messages":[{"role":"user","content":"Zeg hallo in een zin."}]}'
```

## Commands

| Command | What it does |
|---|---|
| `make doctor` | Check tooling, key, SSH, and which of your GPUs have stock |
| `make gpus` | Prices and live stock, your list and the whole catalog |
| `make up` | Create or resume the Pod, install, serve. Asks before spending. |
| `make ui` | SSH tunnel and open the chat UI |
| `make tunnel` | SSH tunnel only, for agents and second terminals |
| `make ssh` | Shell on the Pod |
| `make status` | Pod state, uptime, real rate, spend so far, time left |
| `make logs` | Tail the server log |
| `make bench` | Tokens per second, measured on the Pod |
| `make key` | Replace the Runpod API key without echoing it |
| `make stop` | Stop the Pod, keep the disk |
| `make down` | **Terminate** the Pod and delete the disk |
| `make guard` | Terminate when the deadline set by `make up` passes |

The first `make up` downloads llama.cpp and a 30.7 GiB model, about four minutes. By default nothing is
kept afterwards, so the next session downloads again. If you test several times a week, set
`VOLUME_GB=60` and `make stop` keeps the model for about $18 a month: $12 for the volume plus about
$6 for the container disk, which is still billed while the Pod exists.

## Changing the context

`CTX=32768` by default. On a 48 GB card it is worth raising: the KV cache is about 21 KiB per token,
so 256K is 5.3 GiB of cache, 4.6 GiB more than 32K, and was measured at 26,549 MiB of 46,068 MiB
(nvidia-smi units) in total.

Change `CTX` in the Pod's `/workspace/frostbox/env` and restart `llama-server`, or set it before
`make up`. Raise your client's limit to match. [`docs/runpod.md`](docs/runpod.md) has the full table.

## First-time traps

Every one of these cost someone an afternoon. The scripts handle them; the reasons are written down
so you do not debug a solved problem.

| Trap | What you would see | Where |
|---|---|---|
| Stock churns by the minute | create fails with "no longer any instances available" | [runpod.md](docs/runpod.md#stock-and-waiting-for-it) |
| An image whose `Cmd` is null | the container exits, sshd never starts, `make up` waits forever | [runpod.md](docs/runpod.md#image) |
| glibc older than 2.38 | the prebuilt llama.cpp binaries refuse to start | [runpod.md](docs/runpod.md#image) |
| `pod list` lags minutes behind | `initializing` and a null uptime while the server already answers | [runpod.md](docs/runpod.md#the-api-lags-pod-get-is-the-truth) |
| A 24 GB card with a big `CTX` | the server dies on load, after you are already paying | [runpod.md](docs/runpod.md#a-bigger-context-costs-vram-and-prefill-time) |
| A client with its own small context | it compacts long before the server needs to | [harness.md](docs/harness.md#context) |
| `Read Only` key, or `runpodctl doctor` | cannot create a Pod; `doctor` can blank your key | [getting-started.md](docs/getting-started.md) |

## How it works

`make up` reads the GPU catalog, waits for stock in your preference list, creates a Pod from
`runpod/base` on Ubuntu 24.04, copies `scripts/bootstrap.sh` over SSH, and lets it install the
prebuilt CUDA llama.cpp and download the two GGUF shards in parallel, verifying each against its
SHA-256. Then it starts `llama-server` on the Pod's loopback only, arms a guard that terminates the
Pod at the deadline, and prints how to reach it.

The model's second shard is a 10.7 GiB n-gram table that is memory-mapped from disk and read per
token rather than held in memory. That is why less VRAM is needed than the file sizes suggest, and
why the storage should be local disk.

## Layout

```
scripts/     up, down, status, gpu (catalog and stock), ssh (tunnel, shell, run),
             bootstrap (on the Pod), serve, bench, guard, key, doctor, lib
docs/        getting-started.md  no account yet, first ten minutes
             runpod.md           Pod shape, stock, costs, context
             models.md           quant choices and the alternatives
             harness.md          API contract and an opencode provider block
             roadmap.md          warm start, baked image, later work
AGENTS.md    operating rules for agents driving this repo
```

## Contributing

No branch protection here, so it is an agreement rather than a rule: branch, pull request, no pushes
to `master`. [`CONTRIBUTING.md`](CONTRIBUTING.md) has the details, including the money rules for
anything that creates a Pod.

## License

Apache-2.0. The model is Apache-2.0 from the Qwen team, modified by Blackfrost AI. This repo contains
no model weights and no training material.
