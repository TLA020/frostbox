# How the Pod is shaped, and why

## GPU

The model is a 35B mixture of experts that activates about 3B parameters per token. That makes it
cheap to run: the weights are what matter, not the FLOPs.

| GPU | VRAM | Secure price | Fit |
|---|---:|---:|---|
| RTX A5000 | 24 GB | ~$0.27/h | Default. Whole model in VRAM. |
| RTX 3090 | 24 GB | ~$0.50/h | Same fit, roughly 20% more memory bandwidth. |
| L40S | 48 GB | ~$1.09/h | Only worth it for contexts above 64K. |
| Any 8-16 GB card | 8-16 GB | varies | `PROFILE=hybrid`, experts in system RAM. |

The model authors measured the full-offload profile at **20.86 GiB of VRAM** with 32K context and
the vision projector loaded. A 24 GB card therefore has roughly 3 GB of headroom, which is why
`CTX=32768` is the default and not 131072.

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

`VOLUME_GB=60` creates a persistent volume at `/workspace`. It holds:

- `llama.cpp/` - prebuilt CUDA binaries, about 40 MB
- `models/` - 19.1 GiB core shard, 10.7 GiB PLE shard, 1.9 GiB MTP head, 0.8 GiB vision projector

A stopped Pod keeps that volume and bills roughly $0.20/GB/month, so about $12/month for 60 GB. That
is the price of not re-downloading 30 GB every session. `make down` deletes it.

The PLE shard is **read from disk while generating**, not held in memory. That is a deliberate
feature of this model, and it means the volume must be fast local storage, not a network volume.

## Billing

Pods bill per second. Container disk is billed while the Pod exists. The volume is billed whether
the Pod runs or not.

A four-hour session on the A5000 is about one euro. A forgotten Pod is about $200 a month. Set a
budget limit in the Runpod console; it is the only limit that keeps working when your laptop is
asleep.
