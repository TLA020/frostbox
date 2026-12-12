# Which model, and what the files are

## Default: Dark-Frost-35B, UD-IQ4_XS

`Blackfrost-AI/Dark-Frost-35B-GGUF`, Apache-2.0, a modified `Qwen/Qwen4-35B-A3B`.

It changes only the Layer-1 PLE gating bridge (21.03M parameters). All 10,240 routed experts, the
MTP head and the vision encoder are byte-identical to upstream Qwen4. Its authors report a 5.19%
refusal rate against 79.46% for stock, and slightly better STEM scores.

**It is labelled experimental by its own authors**, and every number about it comes from them. There
is no independent evaluation.

### Files

| File | Size | Role |
|---|---:|---|
| `UD-IQ4_XS/...-00001-of-00002.gguf` | 19.11 GiB | Weights, MTP head, PLE bridge |
| `UD-IQ4_XS/...-00002-of-00002.gguf` | 10.73 GiB | PLE n-gram table, read from disk |
| `MTP/mtp-Dark-Frost-35B-Q8_0.gguf` | 1.86 GiB | Optional standalone draft head |
| `mmproj-BF16.gguf` | 0.84 GiB | Vision projector |

`bootstrap.sh` checks each file against the SHA-256 from the release's `SHA256SUMS`, pinned in the
script. If upstream reuploads, the install fails loudly instead of serving something unexpected.

## Alternative: OrcaRouter's abliteration

`orcarouter/Qwen4-35B-A3B-abliterated-GGUF`, also Apache-2.0, also Qwen4-35B-A3B.

A different method: one rank-3 projection applied to every tensor that writes to the residual
stream, in all 40 layers. It reports 7.2% refusals averaged over seven benchmarks, with MMLU and
GSM8K inside noise.

Two practical differences:

- The weights are **gated**: you need a Hugging Face account and to accept the terms. `HF_TOKEN` in
  `.env` handles the download.
- It ships as one file per build (`Mix-33G` 33.10 GB, `Mix-31G` 30.88 GB) with the chat template and
  MTP head embedded. No separate shard, so `--lazy-mode` and the PLE trick do not apply.

**It is not wired up.** `scripts/bootstrap.sh` pins the Dark-Frost files and their checksums, and
there is no `MODEL` switch. Using this one means editing that list and the `-m` flag in
`scripts/serve.sh`, and setting `HF_TOKEN` in `.env` for the gated download. The two builds fit a
24 GB card at 22.5 GB and 20.4 GB respectively at 32K context.

## A note on refusal numbers

The two models report 5.19% and 7.2%. Those are not comparable:

- different prompt sets (443 items versus seven benchmarks totalling 800);
- different judges (a model versus a rule-based classifier);
- Dark-Frost counts a compliant answer with a safety preamble as compliant; a strict judge counts
  that preamble as a refusal.

An independent evaluation of the OrcaRouter edit by a third party found 35% refusals on 48 harmful
prompts using a strict judge, precisely because the model often opens with a warning. For an agent
that matters less than it looks: a preamble does not break a tool call.

Treat both numbers as "much lower than stock", not as a ranking.
