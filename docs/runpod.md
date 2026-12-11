# How the Pod is shaped, and why

## GPU

The model is a 35B mixture of experts that activates about 3B parameters per token. That makes it
cheap to run: the weights are what matter, not the FLOPs.

| GPU | VRAM | Secure price | Fit |
|---|---:|---:|---|
| RTX A5000 | 24 GB | ~$0.27/h | Default. About 21 GB used, of which 10.7 GB of shard 2 stays on disk. |
| RTX 3090 | 24 GB | ~$0.50/h | Same fit, roughly 20% more memory bandwidth. |
| L40S | 48 GB | ~$1.09/h | Only worth it for contexts above 64K, or with `DRAFT=1`. |
| Any 8-16 GB card | 8-16 GB | varies | `PROFILE=hybrid`, experts in system RAM. |

The model authors measured **20.86 GiB of VRAM** with 32K context and the vision projector loaded,
on the command line that does **not** use the standalone MTP head. The 1.86 GiB draft head is opt-in
(`DRAFT=1`) for exactly that reason: on a 24 GB card it does not fit. The MTP head built into shard 1
is used either way and costs nothing extra.

That is why `CTX=32768` is the default and not 131072.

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
| GPU (A5000, Secure) | ~$0.27/h | while running |
| Container disk, 50 GB | ~$0.10/GB/month | while the Pod exists |
| Volume, if you set one | ~$0.20/GB/month | while it exists, running or not |

Billing is per second. A four-hour session with no volume is about one euro, and `make down` takes it
to zero.
