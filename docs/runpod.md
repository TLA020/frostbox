# How the Pod is shaped, and why

## GPU

The model is a 35B mixture of experts that activates about 3B parameters per token. That makes it
cheap to run: the weights are what matter, not the FLOPs.

| GPU | VRAM | Secure price | Fit |
|---|---:|---:|---|
| A40 | 48 GB | ~$0.59/h | Default. Everything fits, `DRAFT=1` included. Measured 137 tok/s. |
| RTX 3090 | 24 GB | ~$0.50/h | Cheapest fit. About 21 GB used, of which 10.7 GB of shard 2 stays on disk. |
| L40S | 48 GB | ~$1.09/h | Faster, for when the cheaper two are out of stock. |
| Any 8-16 GB card | 8-16 GB | varies | `PROFILE=hybrid`, experts in system RAM. |

**Availability is the thing that will actually stop you.** `runpodctl gpu list` returns only the
stock available at that second, and it turns over fast: in one two-minute window A40, RTX 4090 and
RTX A4500 disappeared from the list while RTX 3090, L40S and RTX 2000 Ada appeared. Creating a GPU
that is not currently listed fails with:

```
{"error":"failed to create pod: There are no longer any instances available with the requested specifications. Please refresh and try again."}
```

Take that at face value. It is not about the image, the disk or the cloud type: a bad image gives
`Container image "..." was not found on the registry` with status 422 instead. If the GPU you want
is missing, poll `gpu list` and create as soon as it reappears; it usually comes back in minutes.

The model authors measured **20.86 GiB of VRAM** with 32K context and the vision projector loaded,
on the command line that does **not** use the standalone MTP head. The 1.86 GiB draft head is opt-in
(`DRAFT=1`) for exactly that reason: on a 24 GB card it does not fit. The MTP head built into shard 1
is used either way and costs nothing extra.

That is why `CTX=32768` is the default for a 24 GB card.

## A bigger context costs VRAM and prefill time

The KV cache is smaller than a dense model's because only 10 of the 40 layers keep one, and those
have 2 KV heads of 256 dimensions. **Measured** on an A40 with `-ctk q8_0 -ctv q8_0`: going from
32K to 128K raised VRAM use from 21,735 to 23,757 MiB, so about **21 KiB per token**.

| Context | KV cache | Total VRAM | Prefill at ~2,000 tok/s |
|---:|---:|---:|---:|
| 32,768 | 0.7 GiB | ~21.2 GiB | under a minute |
| 131,072 | 2.7 GiB | ~23.2 GiB | about a minute |
| 262,144 | 5.3 GiB | 26.4 GiB (measured) | about two minutes |
| 524,288 | 10.5 GiB | ~31 GiB | about four minutes |
| 1,048,576 | 21 GiB | ~42 GiB | about nine minutes |

On a 48 GB card, 32K is wasted. 256K is comfortable. Around 512K you have to watch the compute
buffers as well, and a full 1M will not fit next to the weights on 46 GB of usable VRAM. The model
supports 1M natively; this card does not.

To raise it, change `CTX` in the Pod's `/workspace/frostbox/env` and restart `llama-server`, or set
it before `make up`. Raise the client's own context limit to match, or the client will compact long
before the server needs to.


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

- `make stop` keeps a volume of 60 GB at about $0.20/GB/month, so roughly $12/month.
- `make up` then resumes in about a minute.
- `make down` still deletes it, so the volume is never a surprise on the bill.

The model is two GGUF shards plus an MTP head and a vision projector, about 32 GiB in total. The PLE
shard (10.7 GiB) is **read from disk while generating**, not held in memory, which is why the storage
should be fast local disk and not a network volume.

## What costs what

| Item | Rate | When |
|---|---:|---|
| GPU (A40, Secure) | ~$0.59/h | while running |
| Container disk, 60 GB | ~$0.10/GB/month | while the Pod exists |
| Volume, if you set one | ~$0.20/GB/month | while it exists, running or not |

Billing is per second. A four-hour session with no volume is about one euro, and `make down` takes it
to zero.
