# agent-pool

VMs where coding agents of any project work. The agent runs on claude.ai (or in any MCP client) and uses the VM through
[Switchboard](../switchboard/README.md): files, a shell and background jobs, in a checkout of the project's repo.
Projects are added in Switchboard's portal, so a new one needs no deploy and no new VM. All sessions share the VM's
memory and cores, by what they need at the time.

| Fact | Value |
| --- | --- |
| Kind | `code`, on the VM's own Switchboard gateway |
| Tools | `workbench-mcp` from [nix-packages](https://github.com/Altirix/nix-packages): `file_*`, `shell_run`, `job_*`, and Switchboard's `workspace_*` |
| Session | Its own checkout, home, sandbox and `agent/` branch. It sees no other session and no other project |
| Keys | None on the VM. The relay on another VM pushes the branch, with a deploy key per repo |
| Network | Package registries only (`internet.hosts`), through a proxy. Nothing private: not the lab, nor the VM's own services |
| End | After 24 hours without a call. Its work is saved first, its jobs end. An abandoned session keeps its place until then: end it in the portal |

The VM is `agent-1` (`10.100.1.15`, agents zone).

| Address | For |
| --- | --- |
| `https://agents.peacocks.me/sb/<project>/mcp` | The connector on claude.ai, one per project |
| `https://switchboard-agents.peacocks.me/agent-1/` | The portal: projects, sessions, scopes |

## Add a project

1. In the portal, add a project of the kind `code` with the repo, `git@github.com:<owner>/<repo>.git`.
2. Copy the deploy key from the project's page to the repo's deploy keys on GitHub, with write access.
3. On the Scopes page, add your Kanidm id to the project's scope.
4. On claude.ai, add a custom connector with the project's address and the OAuth client id `mcp-agents`, no secret.

## Work in a session

1. `workspace_checkout` first: a new or an existing `agent/` branch. Without it, the session gets a new branch.
2. Edit and test. A command over 3 minutes is a job: `job_start`, then `job_status`.
3. `workspace_save` commits, and the relay pushes the branch within seconds.
4. The pull request, its reviews and CI are for the agent's own GitHub access on claude.ai. The VM has none.

Limits of Switchboard's gate: no change under `.github/`, and no file over 1 MiB. Use a normal cloud session for those.
The checkout has no `.git`, so a repo's scripts that call `git` don't work here.

## Internet

A session holds a repo and can push to it. With the open internet too, a web page that the agent reads could steer it,
and anything it runs could send the repo away. So by default a session has no DNS, and reaches only the hosts in
`internet.hosts`, by https through a filtering proxy (`tinyproxy.service`). It checks names, not what is sent. The default
is PyPI and crates.io. A toolchain from elsewhere comes with the host's config (`packages`, `environment`) or from
[Shared files](#shared-files).

```nix
homelab.agentPool.internet.open = true;   # the whole internet, but still nothing private
```

What was refused: `journalctl -u tinyproxy`.

## Runs

Sessions start everything heavy with `agent-run`. Each one is told so when it starts
([config/instructions.md](config/instructions.md)).

```sh
agent-run --mem 4G -- make test
agent-run --long --mem 12G -- python3 soak.py
agent-run --long --cores 4 --mem 8G -- make -j4
agent-run --list
```

| Rule | Option |
| --- | --- |
| A session has little memory of its own, for all it does without `agent-run` | `sessions.memory`, 1 GiB |
| A run adds its `--mem` (4G if not given) to its session while it runs. Over that, the biggest command of the session is killed | |
| A short run goes before long ones, with 50 times the CPU share | |
| A short run that takes longer goes on with a long run's share | `runs.shortSeconds`, 10 minutes |
| Long runs never take the last part of the memory | `runs.shortReserve`, 4 GiB |
| Cores for all long runs together. A run counts as one, or as its `--cores` | `runs.longCores` |
| What does not fit waits. The project that holds the least memory goes first, then who came first | |
| A session sees the size of other projects' runs, not their commands | |

`agent-runs.service` decides. It runs as its own user, and polkit lets it change the limits of a session's unit and
nothing else. A run stays in its session's unit, because Switchboard freezes that unit when it reads the session's files.
A deploy leaves the service running. After a restart by hand, the memory that a session had then is free again when the
session ends.

## Shared files

Sessions of one project share big files that can be made again, such as toolchains, drive images and save points.

```sh
agent-share list
agent-share put .analysis/toolchains toolchains
agent-share get toolchains.tar .analysis/toolchains
```

| Rule | Option |
| --- | --- |
| A project sees only its own files. `agent-files.service` hands them out over a socket, no session reaches the folder | |
| A shared file never changes. A directory is one `.tar` | |
| A full project loses its least recently used files | `files.limit`, 50 GiB for each project |
| A file that nobody used goes when the project adds another | `files.idleDays`, 30 days |

They are in `/var/lib/agent-files` and not in a backup.

## Sizes

`sessions.total` × `sessions.memory` + `runs.memory` is what the sessions can use. Leave the VM about 2 GiB more. A
repo's cache and the open checkouts are on the root disk.

## Another VM

Copy the host, and give it an address and its secrets ([switchboard/README.md](../switchboard/README.md#secrets)). A repo
belongs to one VM, so that no file has to move between them.
