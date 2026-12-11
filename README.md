# frostbox

Run [Dark-Frost-35B](https://huggingface.co/Blackfrost-AI/Dark-Frost-35B-GGUF) on a rented GPU in
about five minutes, talk to it in a browser, and throw the whole thing away again.

One command brings up a Pod with a llama.cpp server, a private tunnel and a chat UI. One command
tears it down. Written so a person and an agent can both drive it.

```
make up      # rent a GPU, install, download the model, start serving
make ui      # open http://127.0.0.1:18081 in a browser
make down    # stop the Pod and stop the meter
```

## What this is

Dark-Frost-35B is a 35B-parameter mixture-of-experts model (about 3B active per token), built for
authorized security and investigative work, with a low refusal rate. It is a modified
`Qwen/Qwen4-35B-A3B` under Apache-2.0. This repo is the boring part around it: the Pod shape, the
build, the model, the flags, the guard rails.

It is deliberately **standalone**. It knows nothing about any other project. If you have a harness
that wants an OpenAI-compatible endpoint, read [`docs/harness.md`](docs/harness.md); it describes the
contract and nothing else.

## Costs, read before you start

| Setup | Per hour | Notes |
|---|---:|---|
| RTX A5000 24 GB, Secure | ~$0.27 | Cheapest fit, when it has stock. 32K context only. |
| RTX 3090 24 GB, Secure | ~$0.50 | Same fit, more often available. 32K context only. |
| A40 48 GB, Secure | ~$0.59 | Cheapest 48 GB. Everything fits, `DRAFT=1` and 256K context included. |
| RTX A6000 48 GB, Secure | ~$0.69 | Equivalent to the A40 here. |
| L40S 48 GB, Secure | ~$1.09 | Faster, for when the cheaper ones are out. |

Pods bill **per second**. A two-hour session on an A40 is about $1.20. A Pod you forget to stop is
about $430 a month.

You do not have to pick one. `GPU_PREFERENCE` in `.env` is a list, cheapest first, and `make up`
takes the cheapest entry that has stock. `make gpus` prints that list with live prices and stock,
and every other card over 24 GB, without creating anything.

Stock is the thing that will actually stop you: `runpodctl gpu list` is a snapshot of what is
available that second, and it turns over within minutes. Creating a card that has no stock fails
with *"There are no longer any instances available with the requested specifications"*, which is
literal: it is about stock, not about your request or your image. So `make up` reads the catalog,
shows you every candidate with its price and the highest price in the list, and then **waits** for
one of them (`GPU_WAIT_MINUTES`, 20 by default) instead of giving up.

Two habits that matter more than anything in this repo:

1. **`make down`** stops the Pod and stops the meter. `make stop` keeps the disk for next time.
2. **Set a budget limit** on your Runpod account. That is the only guard rail that survives a
   sleeping laptop.

## Requirements

- A Runpod account with a budget limit, and `runpodctl` ([install](https://docs.runpod.io/runpodctl/overview)).
  No account yet? See [`docs/getting-started.md`](docs/getting-started.md).
- `ssh`, `scp`, `curl`, `jq`, `make`
- An SSH key registered with Runpod: `runpodctl ssh add-key --key-file ~/.ssh/id_ed25519.pub`.
  `runpodctl doctor` also does it, but it can blank your API key first; see
  [`docs/getting-started.md`](docs/getting-started.md).

`make doctor` checks all of it, tells you what is missing, and shows which GPUs have stock. It is
read-only and free.

## Quickstart

From a fresh clone, in this order:

```bash
git clone <this repo> && cd frostbox
cp .env.example .env               # then put your API key in RUNPOD_API_KEY
$EDITOR .env

curl -fsSL https://cli.runpod.net | sudo bash   # if you have no runpodctl yet
ssh-keygen -t ed25519                           # if you have no SSH key yet
runpodctl ssh add-key --key-file ~/.ssh/id_ed25519.pub

make doctor                        # tools, key, SSH key, and live GPU stock
make gpus                          # what your list costs and what has stock
make up                            # asks before it spends anything
make tunnel                        # in a second terminal, or: make ui
make status                        # what is running, what it has cost
make down                          # terminate, stop paying
```

`make up` prints every GPU in your list with its price, the highest price of the lot, the deadline
and the storage, and then asks. Answer `y` and it takes the cheapest one that has stock, waiting up
to 20 minutes if none of them has any. Nothing is created above the price you saw. `make up
ARGS=--yes` skips the question and covers the whole list.

The API key needs **Pods: Read and Write** and **Authentication: Read and Write**. Read Only cannot
create a Pod. See [`docs/getting-started.md`](docs/getting-started.md), which also covers the
`runpodctl doctor` bug that can blank your key.

The first `make up` downloads llama.cpp and a 30 GB model. That takes about four minutes. With the
default settings nothing is kept afterwards: `make down` deletes everything and the next session
downloads again. That is deliberately cheaper than paying for idle storage.

If you are testing several times in a week and would rather not wait, set `VOLUME_GB=60` in `.env`.
Then `make stop` keeps the model and `make up` resumes in under a minute, for about $12 a month.

## First-time traps

All of these cost someone an afternoon. The scripts handle them; the reasons are written down.

| Trap | What happens | Where |
|---|---|---|
| Stock churns by the minute | create fails with "no longer any instances available" | [runpod.md](docs/runpod.md#stock-and-waiting-for-it) |
| An image with `Cmd: null` | the container exits, sshd never starts, `make up` waits forever | [runpod.md](docs/runpod.md#image) |
| glibc older than 2.38 | the prebuilt llama.cpp binaries will not start | [runpod.md](docs/runpod.md#image) |
| `pod list` lags minutes behind | `initializing` and a `null` uptime while the server already answers | [runpod.md](docs/runpod.md#the-api-lags-pod-get-is-the-truth) |
| A 24 GB card with a big `CTX` | the server dies on load after you are already paying | [runpod.md](docs/runpod.md#a-bigger-context-costs-vram-and-prefill-time) |
| A client with its own small context | it compacts long before the server needs to | [harness.md](docs/harness.md#context) |
| `Read Only` API key, or `runpodctl doctor` | cannot create a Pod; `doctor` can blank the key | [getting-started.md](docs/getting-started.md) |

## The UI and the API

Both are reachable **only through an SSH tunnel** on `127.0.0.1:18081`. Nothing listens on a public
address. That is deliberate: the Pod's public HTTP proxy is unauthenticated and cuts requests off
after 100 seconds, which silently truncates long answers.

```
Chat UI      http://127.0.0.1:18081
OpenAI API   http://127.0.0.1:18081/v1
Model id     Dark-Frost-35B
Auth         Authorization: Bearer <the key in state/api_key>
```

`state/api_key` is generated by `make up` for `llama-server`; it is not your Runpod key. Set your
client's own context limit to the same number as `CTX` or it will compact early;
[`docs/harness.md`](docs/harness.md) has a working opencode provider block.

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
| `make gpus` | Prices and live stock, for your list and for the whole catalog |
| `make up` | Create or resume the Pod, install, serve |
| `make ui` | SSH tunnel and open the chat UI |
| `make ssh` | Shell on the Pod |
| `make status` | Pod state, uptime, estimated spend, time left |
| `make logs` | Tail the server log |
| `make bench` | Throughput test, measured on the Pod itself |
| `make stop` | Stop the Pod, keep the disk |
| `make down` | **Terminate** the Pod and delete the disk |
| `make guard` | Terminate when the deadline set by `make up` passes |

## Contributing

No branch protection here, so it is an agreement rather than a rule: branch, pull request, no
pushes to `master`. [`CONTRIBUTING.md`](CONTRIBUTING.md) has the details, including the money rules.

## Layout

```
scripts/     up, down, status, gpu (catalog and stock), tunnel,
             bootstrap (on the Pod), serve, bench, guard
docs/        getting-started.md (no account yet), runpod.md (Pod shape, stock, costs),
             models.md (quant choices), harness.md (API contract, opencode provider),
             roadmap.md (warm start, baked image, later work)
AGENTS.md    operating rules for agents
```

## License

Apache-2.0. The model itself is Apache-2.0 from the Qwen team, modified by Blackfrost AI. This repo
contains no model weights and no training material.

Dark-Frost is **experimental**, self-described as such by its authors, and its evaluation was
published by them rather than by a third party. Treat the numbers as claims, not as measurements.
