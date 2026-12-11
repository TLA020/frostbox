# How the Pod is shaped, and why

## GPU

The model is a 35B mixture of experts that activates about 3B parameters per token. That makes it
cheap to run: the weights are what matter, not the FLOPs.

Prices are Secure cloud, read from the catalog on 11 December 2026. Bandwidth is the vendor figure
and is what decides token throughput here, because this model is memory-bound, not compute-bound.

| GPU | VRAM | Bandwidth | Secure price | Fit |
|---|---:|---:|---:|---|
| RTX A5000 | 24 GB | 768 GB/s | ~$0.27/h | Cheapest fit, 32K context. Often out of stock. |
| RTX 3090 | 24 GB | 936 GB/s | ~$0.50/h | Same fit, available more often. 32K context. |
| RTX PRO 4000 Blackwell | 24 GB | 672 GB/s | ~$0.57/h | 32K context. Usually in stock. |
| A40 | 48 GB | 696 GB/s | ~$0.59/h | Cheapest 48 GB. `DRAFT=1` and 256K fit. Measured 137 tok/s. |
| RTX A6000 | 48 GB | 768 GB/s | ~$0.69/h | Equivalent to the A40 for this model. |
| L40S | 48 GB | 864 GB/s | ~$1.09/h | Faster, for when the cheaper ones are out. |
| RTX 6000 Ada | 48 GB | 960 GB/s | ~$1.09/h | Fastest of the 48 GB cards listed here. |
| Any 4-8 GB card | 4-8 GB | varies | varies | `PROFILE=hybrid`, experts in system RAM. Slow, and the authors measured 3.37 GiB at 16K, not at 32K. |

A 24 GB card only fits the default `CTX=32768`; see the context ladder below. The RTX A5000 is the
cheapest fit when it exists, and it is the clearest example of why this repo polls: it was the
original default here, then vanished from `gpu list` for a whole session, which is why the default
moved to the A40. It is back in the catalog now, mostly without stock.

## Stock, and waiting for it

**Availability is the thing that will actually stop you.** `runpodctl gpu list` returns only the
stock available at that second, and it turns over fast: in one two-minute window A40, RTX 4090 and
RTX A4500 disappeared from the list while RTX 3090, L40S and RTX 2000 Ada appeared. On 11 December
an A6000 went from in stock to out of stock between two calls one minute apart. Creating a GPU with
no stock fails with:

```
{"error":"failed to create pod: There are no longer any instances available with the requested specifications. Please refresh and try again."}
```

Take that at face value. It is not about the image, the disk or the cloud type: a bad image gives
`Container image "..." was not found on the registry` with status 422 instead.

Two forms of the catalog matter, and the difference is not obvious:

```bash
runpodctl gpu list --output json                        # only what has stock right now
runpodctl gpu list --include-unavailable --output json  # the whole catalog, with prices
```

A card missing from the first looks "gone"; it is usually in the second with `"available": false`.
`available: true` there is exactly the set the first call returns. That second form is what
`scripts/gpu.sh` uses, because a price is needed for a card **before** deciding to wait for it.

`stockStatus` is `Low`, `Medium` or `High`, and it is `null` for anything out of stock. Do not read
it as a quality: almost everything cheap is permanently `Low`, and `Low` creates fine. There is also
a per-datacenter `dataCenterAvailability` array, which is sometimes present and sometimes absent for
the same card; `available` is the field worth trusting. A card can be `Low` in the catalog and gone
by the time the create lands, which is why `make up` retries that one error.

So `make up` never discovers availability by letting `pod create` fail:

1. It reads the catalog once and prices every card in `GPU_PREFERENCE` (a comma separated list,
   cheapest first; names must match `gpuId` exactly, which `make gpus` prints).
2. It shows all of them with price, VRAM and stock, plus the **highest** price in the list, and asks.
   Nothing is created above the price that was on screen; `--yes` approves the whole list.
3. It then polls the catalog every `GPU_POLL_SECONDS` (30) for up to `GPU_WAIT_MINUTES` (20),
   logging what it sees and what it is still waiting for, and takes the cheapest card with stock.
4. If the wait runs out it prints what is missing and exits non-zero, having created nothing.
5. If stock disappears in the second between the catalog and the create, it logs that, pauses one
   poll interval and tries again with the time left in the same budget.

```
== looking for stock
  wait 16:47:17  pass 1, 1 of 3 GPU types in stock; Testcard out, A40 out; 1m left
  wait 16:47:27  pass 2, 1 of 3 GPU types in stock; Testcard out, A40 out; 50s left
  none of your GPUs has stock after 1m: Testcard out, A40 out
error: nothing from your list came into stock within 1m. Nothing was created.
```

`GPU_WAIT_MINUTES=0` means do not wait: look once, then fail. `GPU_ID` still overrides the list
with a single card, and that card is then the only one waited for.

Two ways this fails that are worth recognising: a name that is not in the catalog at all (a typo,
printed as `no such card in the catalog`) and a card with no price on your cloud (an A40 has no
Community price), both of which are reported and skipped before anything is created.

The model authors measured **20.86 GiB of VRAM** with 32K context and the vision projector loaded,
on the command line that does **not** use the standalone MTP head. The 1.86 GiB draft head is opt-in
(`DRAFT=1`) for exactly that reason: on a 24 GB card it does not fit. The MTP head built into shard 1
is used either way. It needs no extra weights on disk, but it does create a second llama.cpp
context, so it is not free; the VRAM figure below was measured without `--spec-type`.

That is why `CTX=32768` is the default for a 24 GB card.

## A bigger context costs VRAM and prefill time

The KV cache is smaller than a dense model's because only 10 of the 40 layers keep one, and those
have 2 KV heads of 256 dimensions. Three points are **measured** with `nvidia-smi` on an A40
(46,068 MiB usable) with `-ctk q8_0 -ctv q8_0`; the rest is extrapolation from them. Between 32K
and 256K the cost is **21 KiB per token**.

| Context | Total VRAM | Source | Prefill at ~2,000 tok/s |
|---:|---:|---|---:|
| 32,768 | 21,735 MiB (21.2 GiB) | measured | under a minute |
| 131,072 | 23,757 MiB (23.2 GiB) | measured | about a minute |
| 262,144 | 26,549 MiB (25.9 GiB) | measured | about two minutes |
| 524,288 | ~32,000 MiB (~31 GiB) | extrapolated | about four minutes |
| 1,048,576 | ~43,500 MiB (~42 GiB) | extrapolated | about nine minutes |

On a 48 GB card, 32K is wasted and 256K is comfortable. The 1M the model supports natively does not
fit: the extrapolation alone leaves under 3 GiB of the card for compute buffers, which grow with
context as well, and it failed to load in practice. A 24 GB card fits 32K and nothing beyond it.

To raise it, set `CTX` before `make up`, or change it in the Pod's `/workspace/frostbox/env` and
restart `llama-server`. Raise the client's own context limit to match, or the client will compact
long before the server needs to: in opencode that is `limit.context` on the model, see
[`harness.md`](harness.md#opencode).

## The API lags; `pod get` is the truth

`runpodctl pod list --all` keeps reporting `runtimeStatus: "initializing"` and
`uptimeSeconds: null` for minutes after the container is up and `llama-server` is answering, and
`runpodctl ssh info` lags further still: it will say no container has reported yet while the Pod is
reachable over SSH. Do not treat either as a signal that something is wrong.

`runpodctl pod get <id> --output json` reflects reality, and it carries `.ssh.ip` and `.ssh.port`
as soon as the container reports, which is how `make up` finds its way in. The GPU is in `.gpuId`;
`.gpuTypeId` exists in the schema and is always `null`, so reading it first prints the image name
under a "gpu" label instead. `make status` uses `pod get` for exactly this reason.


## Image

The image has to clear two bars, and only the first one is obvious.

1. **glibc 2.38 or newer.** The prebuilt `llama-*-bin-ubuntu-cuda-12.8-x64.tar.gz` binaries are
   built on Ubuntu 24.04 (glibc 2.39). Ubuntu 22.04 ships 2.35, so they will not even start.
   `bootstrap.sh` checks this and fails fast rather than producing a confusing link error.
2. **A `CMD` that keeps running and starts sshd.** This is the one that cost an afternoon.
   `nvidia/cuda:12.8.1-runtime-ubuntu24.04` clears the glibc bar, and Runpod will happily create a
   Pod from it, but its config is:

   ```
   Entrypoint: ["/opt/nvidia/nvidia_entrypoint.sh"]
   Cmd:        null
   ```

   With no command to run, the entrypoint prints its banner and exits. The container dies, no sshd
   ever starts, and `make up` waits for an SSH address that will never answer. Nothing in the
   Runpod error output points at this.

`runpod/base:3.1.0-cuda1281-ubuntu2404` is the default because it clears both: Ubuntu 24.04 with
CUDA 12.8.1, and `Cmd: ["/start.sh"]`, which is Runpod's own script that installs `PUBLIC_KEY` into
`authorized_keys` and starts sshd. It costs 6.6 GB of container disk against nvidia/cuda's 2.1 GB,
which is why `CONTAINER_DISK_GB` is 60 and not 40.

To check an image before renting anything, read its config off the registry rather than guessing:

```bash
docker manifest inspect runpod/base:3.1.0-cuda1281-ubuntu2404   # or the registry API
```

## Why SECURE and not COMMUNITY

This repo drives everything over SSH: it copies the installer, reads the server log, and opens the
tunnel. Runpod's own documentation says Community Cloud Pods are not guaranteed a public IP, so
their SSH port may be unreachable. Secure costs about $0.11/h more and removes that failure mode.

If you switch to Community anyway, `make up` will fail at the address step with a clear message
instead of hanging.

## Why a tunnel and not the public proxy

Every Pod gets `https://POD_ID-8080.proxy.runpod.net`. It is convenient and it is wrong for this:

- it is **unauthenticated** if you do not pass an API key;
- it **cuts requests at 100 seconds**, which silently truncates a long generation.

The tunnel gives you `127.0.0.1:18081` with nothing exposed, and no timeout. The server also runs
with `--api-key` so that even a misconfigured port cannot be used by someone else.

## Storage

The default is **no volume**. The model lives on the container disk, `make down` deletes it, and
nothing is billed between sessions. A cold start costs about four minutes of download instead of
money. That is the right trade for occasional testing.

Want a warm start instead? See [`roadmap.md`](roadmap.md). For this model an image with the weights
baked in beats a network volume, because the PLE shard is read from disk on every token.

`VOLUME_GB=0` (default) means:

- `make down` deletes the Pod and everything on it, and billing stops completely.
- `make stop` is a bad idea: it keeps the container disk at about $0.10/GB/month and gains you
  nothing, because the next start still has to reinstall. `make stop` warns about this.

Set `VOLUME_GB=60` if you test several times in a week:

- `make stop` keeps a volume of 60 GB at about $0.20/GB/month, roughly $12/month, and the 60 GB
  container disk keeps billing at about $0.10/GB/month, roughly $6. Together about $18/month.
- `make up` then resumes in about a minute.
- `make down` still deletes it, so the volume is never a surprise on the bill.

The model is two GGUF shards plus a vision projector, 30.7 GiB in total. The optional standalone
MTP head adds 1.86 GiB. The PLE
shard (10.7 GiB) is **read from disk while generating**, not held in memory, which is why the storage
should be fast local disk and not a network volume.

## What costs what

| Item | Rate | When |
|---|---:|---|
| GPU (A40, Secure) | ~$0.59/h | while running |
| Container disk, 60 GB | ~$0.10/GB/month | while the Pod exists |
| Volume, if you set one | ~$0.20/GB/month | while it exists, running or not |

Billing is per second. A four-hour session on an A40 with no volume is about $2.36, and `make down` takes it
to zero.

## A side note: when Runpod stops being the cheapest

Prices below are per GPU-hour, checked 2026-12-11. They move, so check before you plan around them.

| Card | Runpod Secure | Runpod Community | Nebius preemptible | Nebius on-demand |
|---|---:|---:|---:|---:|
| 24 GB (A5000, 3090) | $0.27 - $0.50 | $0.16 - $0.22 | not offered | not offered |
| 48 GB (A40, A6000, L40S) | $0.59 - $0.69 | $0.33 - $0.79 | L40S $0.74 | L40S $1.55 |
| 96 GB (RTX PRO 6000) | $2.69 | $1.69 | **$0.79** | $1.80 |

**For one small GPU, Runpod wins, and that is the whole reason this repo targets it.** Nebius does not
sell a 24 GB card at all, and its cheapest 48 GB option is above Runpod's A40. Dark-Frost needs 24 GB
at 32K context, so the bottom of the market is exactly where Runpod is.

**The crossover is multi-GPU.** A 500 GB model needs four to eight datacenter cards, and there Nebius
charges from $0.79 per H200-hour against Runpod's $5.29. That is a different market, not a small
margin.

**One exception worth knowing.** If you want Dark-Frost at very long context, Nebius's 96 GB RTX PRO
6000 at $0.79 preemptible beats Runpod's $1.09 - $2.69 for the same job: 21 GB of weights plus 1M
tokens of KV fits comfortably in 96 GB.

Two caveats before you switch. Preemptible means the machine can be taken back, and their prices are
dynamic. And a 500 GB cold start takes about ninety minutes, so with a model that size you want warm
storage, which costs more per month than a few hours of compute.

This repo speaks the Runpod API only. Nebius would be a second provider integration, not a setting.
