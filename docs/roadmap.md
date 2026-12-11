# Later, and why

Things deliberately not built yet, with the reason, so the next person does not have to rediscover
them.

## Warm start: populate before creating the Pod

Right now every cold start downloads ~32 GiB. There are three ways to avoid that, and they are not
equivalent for this model.

### 1. Network volume, filled first

Runpod network volumes exist independently of Pods. You can create one, fill it once (S3 API, or a
throwaway Pod), and then attach it to every Pod you create.

**Against it here:** the PLE n-gram shard (10.7 GiB of the model) is memory-mapped and **read from
disk on every token**, not held in RAM. Putting that on network storage is the one place where this
model is latency-sensitive. It would work, and it would be slower than the local disk we use now.

### 2. Image with the model baked in

Build a Docker image containing `llama.cpp` and `models/`, push it once, and create Pods from it with
`IMAGE=...`.

**For it:** an image lands on the host's **local** disk and is cached there, so the second and later
Pods on the same machine start in about a minute, with fast disk under the model. This is the
technically right answer for this model.

**Against it:** a ~30 GB image, a registry to push to, and a rebuild whenever the model or llama.cpp
changes. Worth it only if the Pod is created often.

### 3. Runpod template

A template is just a saved image plus ports, disk and env. It makes the create call shorter and
nothing more; it does not solve the download on its own. Do this after (2), not instead of it.

**Suggested order:** stay as we are while testing is occasional. When the same image is needed more
than a few times a week, do (2), optionally wrapped as (3).

## Cost model to revisit

Defaults are chosen to make a forgotten Pod cost nothing: no volume, a two-hour deadline, the guard
armed. If the project ever grows a long-running deployment, that default is exactly backwards and
should be revisited, together with a prepopulated image.

## Harness on top

If a private harness is ever added, it should go in its own image layered on this one, and stay in
its own repository. This repo stays a clean, public, single-purpose box: one model, one endpoint,
one tunnel. Mixing the two would mean publishing something that cannot be published.
