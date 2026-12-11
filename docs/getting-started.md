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

`runpodctl doctor` writes the key to `~/.runpod/config.toml` and registers your public SSH key with
Runpod. The scripts here read the key from `RUNPOD_API_KEY` if you set it in `.env`, and otherwise
fall back to what `doctor` saved.

## 3. The model

Nothing to do. `make up` downloads it, checks it against the published SHA-256, and starts serving.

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
