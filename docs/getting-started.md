# Getting started from zero

The rest of this repo assumes you have a Runpod account and an API key. This page is for the first
ten minutes, including the case where you have neither.

## 1. An account

Two routes. The browser is the normal one.

**In a browser:** sign up at <https://console.runpod.io>, then create an API key at
<https://console.runpod.io/user/settings>. Add a budget limit on the same page. Do that before the
first Pod, not after.

When creating the key you choose **All**, **Restricted** or **Read Only**. This repo needs to create,
stop and delete Pods, so **Read Only will not work**: `make up` fails at the first write.

Tick exactly two rows under **Developer API**:

| Row | Permission | Why |
|---|---|---|
| Pods | Read and Write | list, get, create, start, stop, delete |
| Authentication | Read and Write | `runpodctl doctor` registers your SSH key |

Everything else can stay off. Volumes is about network volumes, not the disk attached to a Pod. If
the Restricted grid is unavailable, use **All** and lean on the budget limit, a recognisable key
name, and revoking it when you are done. A key cannot spend past your account limit either way.

Note the expiry date you set on the key, and put a reminder on it. An expired key fails with an
authentication error that does not look like an expiry.

**From a terminal**, if you would rather not open the console:

```bash
pip install -U runpod          # or: pipx install runpod / uv tool install runpod
runpod login --agent --email you@example.com
```

That mails a six-digit code and exits without waiting. Then:

```bash
runpod login --agent --code 123456
```

The code lasts about ten minutes and five wrong attempts lock it. The key is saved to
`~/.runpod/config.toml` and named `runpod-cli-agent`, so you can find and revoke it later on the
Credentials page. If the command says email sign-in is not allowed for the account, the account uses
SSO, MFA or belongs to an organisation: create a key in the console instead.

## 2. The command line tool

`make doctor` will tell you if this is missing.

```bash
curl -fsSL https://cli.runpod.net | sudo bash
runpodctl doctor          # API key plus SSH key, in one step
```

### If `runpodctl doctor` says the API key was not accepted

Known failure, seen on runpodctl 3.2.0. `doctor` validates the key against Runpod's GraphQL
endpoint, which can answer `{"error":{}}` with no message. `doctor` reads that as a 401, gives up
after its first check, and leaves `~/.runpod/config.toml` containing `apikey = ''`. Every later
command then fails with `api key not found`, even though the key is fine.

Check the key yourself before believing the CLI:

```bash
curl -s -o /dev/null -w '%{http_code}\n' https://api.runpod.io/v2/pods \
  -H "Authorization: Bearer $RUNPOD_API_KEY"
```

`200` means the key works. Write it into the config by hand, using the field name `apikey`:

```bash
umask 077
printf "apikey = '%s'\napiurl = 'https://api.runpod.io/graphql'\n" "$RUNPOD_API_KEY" \
  > ~/.runpod/config.toml
```

Then register the SSH key separately, because `doctor` never got that far:

```bash
runpodctl ssh add-key --key-file ~/.ssh/id_ed25519.pub
runpodctl ssh list-keys
```

Do not run `runpodctl doctor` again until that bug is fixed upstream: it rewrites the config file and
can empty the key you just wrote.

### Rotating a key later

```bash
make key                          # type or paste at the prompt
make key FILE=/path/to/key.txt    # safer: paste into an editor, save, point at the file
```

Both forms are safe. The script strips bracketed-paste escapes and whitespace before anything else,
checks the key against the API **before writing**, and only then writes `~/.runpod/config.toml` and
`.env` (`0600`). A typo or a disabled key changes nothing.

If the prompt keeps failing, use the file form. Terminals wrap pasted text in `ESC[200~` and
`ESC[201~`; older versions of this script did not strip those, so the API saw a key with six extra
bytes and answered 401. The script now reports when it had to clean the input, so you can see that
it happened rather than guessing.

The check separates a key Runpod does not know (401) from a key that exists but lacks Pods Read
(403), because those need different fixes.

## 3. The model

Nothing to do. `make up` downloads it, checks it against the published SHA-256, and starts serving.

## 4. The first run, in order

```bash
cp .env.example .env     # RUNPOD_API_KEY is the only field you must fill in
make doctor              # tools, key, SSH key, and which of your GPUs have stock
make gpus                # prices and live stock, cheapest first
make up                  # shows every candidate and its price, then asks
make tunnel              # keep this open; it is the only way in
make status              # state, uptime, spend, time left
make down                # terminate, stop paying
```

## If the first `make up` fails

| Symptom | Cause | Do this |
|---|---|---|
| `nothing from your list came into stock` | every card in `GPU_PREFERENCE` is out of stock | `make gpus`, add a card that has stock, or raise `GPU_WAIT_MINUTES` |
| `no such card in the catalog` | the name is not a `gpuId` | copy the exact name from `make gpus` |
| `no SECURE price, that cloud does not offer it` | that card exists only on the other cloud | change the card or `CLOUD_TYPE` |
| `the key cannot list Pods` | Read Only key, or an expired one | new key with Pods Read+Write, then `make key` |
| `no SSH address for ... after 5 minutes` | the image never started sshd | keep the default `IMAGE`; see [runpod.md](runpod.md#image) |
| `glibc ... is too old` in `make logs` | an Ubuntu 22.04 image | keep the default `IMAGE` (24.04, glibc 2.39) |
| `pod list` says `initializing` forever | the API lags, the Pod is probably fine | `make status`, which uses `pod get` |

Nothing in that table costs money except a Pod that was actually created, and `make down` ends that.
`make up` creates nothing until you have answered its question.

## Optional: let an agent drive Runpod in general

Runpod publishes an official agent setup page at <https://agents.runpod.io/>, which installs their
skills and a hosted MCP server. It is useful if you want an agent to explore Runpod itself, not just
run this repo. Our scripts do not need it: they only use `runpodctl`.

For opencode, the two commands are:

```bash
npx @runpod/mcp-server@latest add --client opencode
opencode mcp auth runpod
```

The skills additionally need Node.js 22.20 or newer:

```bash
npx -y skills add runpod/runpod-plugins-official --skill '*' --agent opencode --yes --global
```

That page is Runpod's own and it changes. Read it before following it, and treat it as a description
of their tooling rather than as part of this repo. In particular it can instruct an agent to create
an account and complete a sign-in by email; our `AGENTS.md` still says an agent does not do that on
its own, because an account is a billing relationship and the human should own it.

## What costs money here

Only the GPU Pod. Creating an account, an API key and a budget limit are free. A Pod left running is
not; see the table in `README.md`.
