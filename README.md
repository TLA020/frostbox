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
| A40 48 GB, Secure | ~$0.59 | Default. Everything fits, including `DRAFT=1`. |
| RTX 3090 24 GB, Secure | ~$0.50 | Cheapest fit. About 21 GB of VRAM; 10.7 GB stays on disk. |
| L40S 48 GB, Secure | ~$1.09 | Faster, when the cheaper two are out of stock. |

Pods bill **per second**. A two-hour session on the default GPU is about $1.20. A Pod you forget to
stop is about $430 a month.

Check availability before you pick, because `runpodctl gpu list` only shows what is in stock **at
that moment** and the list changes by the minute:

```bash
runpodctl gpu list --output json | jq -r '.[] | select(.memoryInGb >= 24)
  | "\(.gpuId)\t\(.memoryInGb)GB\t$\(.securePricePerHr)/h\t\(.stockStatus)"'
```

A GPU that is not in that list fails to create with *"There are no longer any instances available
with the requested specifications"*. That message is literal: it is about stock, not about your
request or your image. A bad image name gives a different, explicit error instead
(*"Container image ... was not found on the registry"*).

Two habits that matter more than anything in this repo:

1. **`make down`** stops the Pod and stops the meter. `make stop` keeps the disk for next time.
2. **Set a budget limit** on your Runpod account. That is the only guard rail that survives a
   sleeping laptop.

## Requirements

- A Runpod account with a budget limit, and `runpodctl` ([install](https://docs.runpod.io/runpodctl/overview)).
  No account yet? See [`docs/getting-started.md`](docs/getting-started.md).
- `ssh`, `scp`, `curl`, `jq`, `make`
- An SSH key registered with Runpod (`runpodctl doctor` does both)

`make doctor` checks all of it and tells you what is missing.

## Quickstart

```bash
git clone <this repo> && cd frostbox
cp .env.example .env        # put your API key in RUNPOD_API_KEY
make doctor
make up                     # 5-10 min the first time, mostly the 30 GB download
make ui                     # opens the chat UI through an SSH tunnel
```

The first `make up` downloads llama.cpp and a 30 GB model. That takes about four minutes. With the
default settings nothing is kept afterwards: `make down` deletes everything and the next session
downloads again. That is deliberately cheaper than paying for idle storage.

If you are testing several times in a week and would rather not wait, set `VOLUME_GB=60` in `.env`.
Then `make stop` keeps the model and `make up` resumes in under a minute, for about $12 a month.

## The UI and the API

Both are reachable **only through an SSH tunnel** on `127.0.0.1:18081`. Nothing listens on a public
address. That is deliberate: the Pod's public HTTP proxy is unauthenticated and cuts requests off
after 100 seconds, which silently truncates long answers.

```
Chat UI      http://127.0.0.1:18081
OpenAI API   http://127.0.0.1:18081/v1
Model id     Dark-Frost-35B
Auth         Authorization: Bearer <API_KEY from .env>
```

```bash
curl -s http://127.0.0.1:18081/v1/chat/completions \
  -H "Authorization: Bearer $API_KEY" -H 'Content-Type: application/json' \
  -d '{"model":"Dark-Frost-35B","messages":[{"role":"user","content":"Zeg hallo in een zin."}]}'
```

## Commands

| Command | What it does |
|---|---|
| `make doctor` | Check tooling, key, SSH |
| `make up` | Create or resume the Pod, install, serve |
| `make ui` | SSH tunnel and open the chat UI |
| `make ssh` | Shell on the Pod |
| `make status` | Pod state, uptime, estimated spend, time left |
| `make logs` | Tail the server log |
| `make bench` | Throughput test, measured on the Pod itself |
| `make stop` | Stop the Pod, keep the disk |
| `make down` | **Terminate** the Pod and delete the disk |
| `make guard` | Terminate when the deadline set by `make up` passes |

## Layout

```
scripts/     up, down, status, tunnel, bootstrap (on the Pod), serve, bench
docs/        getting-started.md (no account yet), runpod.md (Pod shape and costs),
             models.md (quant choices), harness.md (API contract),
             roadmap.md (warm start, baked image, later work)
AGENTS.md    operating rules for agents
```

## License

Apache-2.0. The model itself is Apache-2.0 from the Qwen team, modified by Blackfrost AI. This repo
contains no model weights and no training material.

Dark-Frost is **experimental**, self-described as such by its authors, and its evaluation was
published by them rather than by a third party. Treat the numbers as claims, not as measurements.
