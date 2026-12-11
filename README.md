# dc – docker cluster manager

`dc` is a collection of bash scripts to manage **docker compose apps** on a set of **docker hosts (nodes)** from one central **manager**.

It wraps `ssh`, `docker` and `docker compose`: every app has a directory on the manager. From inside that directory you run `dc ...`, and the command runs on whichever node the app is assigned to (via `DOCKER_HOST=ssh://<node>`).

```
dc ls nodes                 # all registered nodes and their state
dc ls apps                  # all registered apps and the nodes they run on
cdapp hello-world           # jump into the app directory
dc up                       # docker compose up -d on the app's node
dc logs -f                  # any other docker compose command
dc login                    # shell inside the app's main service
```

Current version: see [VERSION](./VERSION) or `dc versions`.

**Scheduled tasks:** `dc` has no daemon. Recurring work (health checks, image update checks, backups, reports) runs through **`dc batch`** jobs triggered by the system cron via `~/dc/config/crontab` (linked to `/etc/cron.d/dc-crontab`). See [Scheduled jobs (cron + dc batch)](#scheduled-jobs-cron--dc-batch).

**Technically:** plain bash, no daemon and no own runtime. External tools: `ssh`, `docker`/`docker compose`, `yq`, `jq`, `rsync`, `sshfs`. All state is kept in YAML files (definitions under `~/dc`, generated model in `~/.dc/var/dc.yml`). See [Repository layout](#repository-layout-code-map) for where each function is implemented.

---

## Concepts

| Term        | Meaning |
|-------------|---------|
| **manager** | The host where `dc` is installed. It holds all node and app definitions and the ssh key used to reach the nodes. |
| **node**    | A host that `dc` can reach over ssh. It is defined by `~/dc/nodes/<node>/node.yml`. A manager can also be a node of itself. |
| **app**     | A docker compose stack. It is defined by a directory under `~/dc/apps/` that contains `dc-app.yml`, `docker-compose.yml` and `.env`. **App names must be unique across the whole cluster.** |
| **group**   | A free-form label on nodes or apps (`groups:` in `node.yml`, `group:` in `dc-app.yml`, both lists; a plain string such as `group: infra` or `a,b` is read as a list, `dc app <app> check` gives a hint). Use it to filter (`dc ls --group=...`, `dc list apps -g ...`, `dc manage sync_group ...`). |
| **batch**   | A named list of jobs (`~/dc/batch/<name>.list`) run by `dc batch <name> run`, with a result report by mail. This is the scheduling mechanism of `dc`, triggered by cron via `~/dc/config/crontab`. |
| **vserver** | An optional virtual machine (local/remote KVM or Hetzner Cloud) that is assigned to a node definition and can be created, rebuilt and deleted through `dc`. |

### Node types and states

The `type` in `node.yml` says what `dc` may expect from a node:

| type   | meaning |
|--------|---------|
| `ping` | only pingable |
| `sshd` | reachable via ssh |
| `dock` | ssh + docker installed |
| `dc`   | ssh + docker, member of the dc cluster (can run apps) |
| `dcc`  | like `dc`, and the node has its own dc installation |

`dc node <node> state` returns the state that was actually detected: `ping`, `sshd`, `dock`, `dc`, `dcc`, or `off` (not reachable and `state: standby` in `node.yml`).

Nodes with `connection.type: intermittently` (workstations, backup servers, …) are expected to be offline sometimes.

---

## Requirements

* Ubuntu Server ≥ 22.04 on the manager and the nodes
* openssh-server with public-key login on the nodes (by default `dc` connects as `root`)
* `sudo` rights on the manager (for the installation)

`dc install` adds these on its own: `sshfs`, `jq`, `swaks`, `libnet-ssleay-perl`, plus `yq` and `hcloud` in `/opt/dc/external`.

---

## Installation

```
sudo git clone https://github.com/unimock/dc.git /opt/dc
/opt/dc/bin/dc-install          # 1st run: creates ~/.dc/etc/config from template and stops
vi ~/.dc/etc/config             # adjust if needed
/opt/dc/bin/dc-install          # 2nd run: the actual installation
```

Use `dc-install --force` to install non-interactively with the default config.

The installation does the following:

* creates `~/dc/{apps,nodes,batch,logs,config}` and `/Volumes/{Apps,Data,Cache,Logs,Backup}`
* links `~/dc/AGENTS.md` to `/opt/dc/AGENTS.md` (instructions for AI agents working in `~/dc`)
* generates the cluster ssh key `~/dc/nodes/id_ed25519`
* extends `PATH`, `~/.bashrc`, `~/.bash_aliases` (bash completion, `cdapp` alias) and `~/.ssh/config` (`Include ~/.dc/var/ssh/config/*`)
* links `~/dc/config/crontab` to `/etc/cron.d/dc-crontab` (see [Scheduled jobs](#scheduled-jobs-cron--dc-batch))
* runs pending migration scripts from `updates/` (each one only once, tracked in `~/.dc/etc/updates.done`)

**Update:** `cd /opt/dc && git pull && dc install`

### Use the manager as a node too

```
cat ~/dc/nodes/id_ed25519.pub >> ~/.ssh/authorized_keys
dc node . config create 127.0.0.1 dc      # "." = local hostname
dc ls nodes
```

---

## Quick start

### 1. Register a node

```
# on the node: allow the cluster key
ssh-copy-id -i ~/dc/nodes/id_ed25519.pub root@<hostname_or_ip>

dc node hugo config create <hostname_or_ip> dc    # type: ping|sshd|dock|dc|dcc
dc node hugo config edit                          # groups, desc, port, ssh_config, …
dc node hugo state                                # should print "dc"
```

### 2. Create an app

The short way (all files generated from options, see [New app, check, delete](#new-app-check-delete-dc-app-app-newcheckdelete)):

```
dc app web new --node=hugo --image=nginx:alpine --port=8080:80 --vol=cfg:/etc/nginx/conf.d --desc="Web server"
dc app web check --pre                    # definition, node, volumes, ports (before the first start)
dc app web up
dc app web check                          # same + runtime: containers running / healthy
```

The classic way with the hello-world template:

```
dc app hello-world config create hugo hello-world ~/dc/apps/hello-world
#                                 ^node ^main_service  ^app directory
cdapp hello-world
vi docker-compose.yml .env dc-app.yml     # adapt the stack (volumes: ${DC_VOL_cfg}, ${DC_VOL_var}, …)

dc data mount                             # creates missing cfg/var (+bind) dirs on hugo, mounts them to ./data
cp -a /path/to/initial/config/. ./data/cfg/
cp -a /path/to/initial/db/.     ./data/var/
dc data umount

dc up
dc ps
```

`config create` copies `templates/create/app/` (a hello-world compose stack) into the app directory. Then edit `docker-compose.yml`, `.env` and `dc-app.yml` to fit your app.

**Provide initial data:** most apps need initial data in `cfg` / `var` before the first start. `dc data mount` creates the missing directories on the node and mounts `/Volumes/Apps/<app>` to `./data` via sshfs. If `login_user` is a numeric `uid[:gid]`, the new directories are chowned to it. Copy your data to `./data/cfg` and `./data/var`, run `dc data umount`, and only then run `dc up`. Files copied through sshfs belong to the ssh user on the node (usually root). Rootless containers may therefore need a `chown`, e.g. `dc ssh chown -R 1000:1000 /Volumes/Apps/<app>/cfg`. Alternative: keep the data in `./cfg` / `./var` in the app directory and upload it with `dc data push cv real`. See [App volumes on the nodes](#app-volumes-on-the-nodes).

### 3. Remove it again

```
dc app hello-world rm
dc app hello-world config delete
dc node hugo config delete
```

or, with the data of the app on the node (dry run first):

```
dc app web delete --down --volumes        # shows what would be deleted
dc app web delete --down --volumes real
```

---

## Directory layout

```
/opt/dc/                     # the program (this repository)
~/.dc/etc/config             # main configuration (environment variables MDE_DC_*)
~/.dc/var/dc.yml             # generated cluster model (nodes + apps), see `dc config`
~/.dc/var/ssh/               # generated ssh configs and control sockets per node
~/dc/nodes/<node>/node.yml   # node definitions (+ optional vserver.yml)
~/dc/nodes/id_ed25519        # cluster ssh key
~/dc/apps/**/dc-app.yml      # app definitions (any depth; dot directories are ignored)
~/dc/config/                 # cluster.yml, mail.yml (batch report mail), backup.yml (dc backup), crontab
~/dc/config/crontab          # cluster cron jobs, symlinked as /etc/cron.d/dc-crontab
~/dc/batch/<name>.list       # batch job definitions (run by cron via dc batch)
~/.dc/logs/batch/<name>/     # per-batch job logs (<job>.log, <job>.err) + body + report of the last run
~/.dc/logs/batch/<name>-trace.jsonl  # trace of the last run (see Scheduled jobs, 4. Trace)
~/.dc/logs/dc-usage.log      # usage log (scripts + functions, TSV), see Development notes
```

Since 1.45.0 the logs are in `~/.dc/logs` (until 1.44: `~/dc/logs`, moved once by `dc install`, `updates/1.45.0.sh`), so `~/dc` holds configuration only and can be versioned, e.g. with git (see *Change hook*).

### Change hook

If `MDE_DC_CHANGE_HOOK` in `~/.dc/etc/config` names an executable, dc calls it after it has changed, created or deleted files below `~/dc`:

```
$MDE_DC_CHANGE_HOOK "<description>" <path>...
```

`<description>` is a short text such as `dc image update gitea gitea/gitea:28.5.0`, the paths are absolute (deleted paths too). The hook runs in `~/dc`; its output goes to stderr. If it fails, dc only prints a hint, the change itself stays done. Empty (default) = no hook.

Called by: `dc image update`, `dc app <app> new|delete|enable|disable`, `dc config app … create|delete`, `dc config node … create|delete` and `dc vserver` (fqdn / vserver name in `node.yml`). Hand edits are not covered.

Example (commit and push the change):

```bash
#!/bin/bash
msg="$1" ; shift
git -C ~ add -A -- "$@" && git -C ~ commit -q -m "$(hostname -s): $msg" -- "$@" && git -C ~ push -q
```

`~/.dc/var/dc.yml` is rebuilt automatically from `node.yml` and `dc-app.yml` files. To query it, use `dc-yq`:

```
dc-yq '.apps.hello-world.app_dir'
dc-yq '.nodes.hugo.fqdn'
```

### App volumes on the nodes

An app keeps its persistent data on the node below `/Volumes`, in a fixed layout per app name. Because of this layout, `dc` can check, create, sync and move app data without knowing anything about the app itself.

| volume  | `.env` variable | path on node              |              | purpose |
|---------|-----------------|---------------------------|--------------|---------|
| `cfg`   | `DC_VOL_cfg`    | `/Volumes/Apps/<app>/cfg` | **required** | app configuration |
| `var`   | `DC_VOL_var`    | `/Volumes/Apps/<app>/var` | **required** | runtime state (databases, …) |
| `data`  | `DC_VOL_data`   | `/Volumes/Data/<app>`     | optional     | bulk payload data (mail, files, …) |
| `cache` | `DC_VOL_cache`  | `/Volumes/Cache/<app>`    | optional     | reproducible data, not copied between nodes |
| `logs`  | `DC_VOL_logs`   | `/Volumes/Logs/<app>`     | optional     | log files, not copied between nodes |

Every app has `cfg` and `var`. `dc data`, `dc manage copy|sync` and `dc up` work on these two. An app uses `data`, `cache` and `logs` only if it needs them. `/Volumes/Backup` is not an app volume: it is the target for `dc manage backup`.

Set the root paths (`MDE_DC_VOL`, `MDE_DC_VOL_Apps|Data|Cache|Logs|Backup`) and the sub-directory names (`MDE_DC_VOL_N_CFG=cfg`, `MDE_DC_VOL_N_VAR=var`) in `~/.dc/etc/config`. `dc install` creates the root directories. The app's `.env` builds the `DC_VOL_*` variables from these values and `COMPOSE_PROJECT_NAME`, in the block between `#dc-start` and `#dc-end`. Use the variables in `docker-compose.yml`:

```yaml
    volumes:
      - ${DC_VOL_cfg}/config:/config
      - ${DC_VOL_var}/mysql:/var/lib/mysql
      - ${DC_VOL_data}/vmail:/home/vmail      # optional
      - ${DC_VOL_cache}/xyz:/var/xyz          # optional
      - ${DC_VOL_logs}/smtp:/var/log          # optional
```

How `dc` uses the volumes:

* **`dc data mount [subdir]`** (or `dc app <app> data mount`) sets up the app directories on the node. It creates the missing `/Volumes/Apps/<app>/cfg` and `/var`, plus every bind source below `/Volumes/{Apps,Data,Cache,Logs}/<app>` from `docker-compose.yml` (`<app>` or the original `COMPOSE_PROJECT_NAME`). Then it mounts `/Volumes/Apps/<app>` (or a sub-directory) to `./data` via sshfs; `dc data umount` removes the mount. If `login_user` is a numeric `uid[:gid]`, the new directories are chowned to it: the first missing directory below `/Volumes/<area>/<app>`, or `/Volumes/<area>/<app>` itself if it is the bind source (e.g. `${DC_VOL_data}`). Existing directories are never touched, bind sources outside this layout are not created (Docker creates them as root), and `ignore_volume_check: true` turns it off. Since 1.45.1; until 1.45.0 only below `/Volumes/Apps/<app>`, so Docker created missing `Data|Cache|Logs` sources as root.
* **`dc up` / `dc rmup`** and **`dc data push`** create missing directories in the same way as `dc data mount` (the same function), but do not mount anything.
* **`dc config check`** checks every active home node of each app. It reports ❌ if a bind source below `Apps|Data|Cache|Logs/<app>` is missing on the node. It reports 💡 for a bind source outside this layout; sources below `/etc`, `/var` and `/lib` are not reported.
* **`ignore_volume_check: true`** in `dc-app.yml` turns off both the check and the automatic directory creation (`dc data mount` then only mounts). Set it for apps that do not follow this layout.
* **`dc data pull|push cfg|var|cv [real]`** rsyncs `/Volumes/Apps/<app>/{cfg,var}` with `./cfg` / `./var` in the app directory. Without `real` it is a dry run.
* **`dc manage copy|sync`** copies `/Volumes/Apps/<app>` to the target node, plus `/Volumes/Data/<app>` if it exists. It does not copy `cache` or `logs`.

---

## dc-app.yml

```yaml
version: "1"
app:
  desc: description of the dc app
  overrule_compose_name:      # if COMPOSE_PROJECT_NAME in .env cannot be used
  ignore_volume_check: false
  main_service: <service>     # target of dc login / cmd / supervisor / ovw
  login_user:                 # optional user for dc login (rootless containers); numeric uid[:gid] = owner of new /Volumes/{Apps,Data,Cache,Logs}/<app> dirs (see App volumes)
  run_level: 5                # start order, lower = earlier (e.g. traefik: 4)
  backup: none                # none | pause: pause for a short final sync in dc backup (see Backups)
  group:
  control:
    type: compose
    file: docker-compose.yml
  image_list:
    disabled: false           # true = exclude from `dc ls images`
  home:
    - type: default
      state: active           # active | disabled | standby (switch with `dc app <app> disable|enable`)
      node: <node>            # or "." for the local hostname
```

An app can list several `home` entries (nodes). By default `dc` uses the first entry. To pick another one, use `-i <index>` or `-n <node>`; `-ia` runs the command on all of them.

---

## Command reference

`dc` without arguments prints the built-in help. Most sub-commands print their own usage when called without arguments. Bash completion is available (`source <(dc completion)`).

### Global options (app context)

```
-a <app>     work with this app (instead of the current directory)
-c <path>    work with the app in <path> (dc-app.yml or directory)
-n <node>    use this node instead of the one from dc-app.yml
-i <idx>|a   use home entry <idx> (0,1,…) or all (a)
-v           verbose
```

### Cluster overview

```
dc ls nodes  [--skip] [--short] [--group=<g>] [--node=<n>] [--json]
dc ls apps   [--skip] [--short] [--app=<a>] [--group=<g>] [--node=<n>] [--json]
dc ls images [--skip] [--json]      # used images and available updates
dc ls images --cmds                 # only the update commands, one per outdated image
dc list nodes all|dc|dcc|used
dc list apps [-n <node>] [-g <group>] [--sort run_level] [--state active|disabled]
dc inspect [-n <node>] runtime|config
dc versions
dc readme                           # print this README
```

By default `dc ls` inspects the nodes live. `--skip` shows only the cached state (also for a bare `dc ls`), and `--json` produces machine-readable output.

`dc ls nodes` and `dc ls apps` inspect up to `DC_LS_PARALLEL` nodes at the same time (default 16; a new node starts as soon as one is done) and give each node at most `DC_LS_TIMEOUT` seconds (default 20). A node that does not finish in time (hanging ssh, slow node) is shown as `unreachable` / `inspect_timeout` (`dc ls nodes`) or its apps as `unreachable` / `node_unreachable` (`dc ls apps`). Both can be set in the environment, e.g. `DC_LS_TIMEOUT=60 dc ls nodes`.

`dc ls apps --app=<a>` limits the list to one app; only the home nodes of that app are inspected. An unknown app is reported on stderr with exit code 2.

`--group=<g>` limits `dc ls nodes` to nodes with `<g>` in `groups:` (`node.yml`) and `dc ls apps` to apps with `<g>` in `group:` (`dc-app.yml`). It can be combined with `--app=` (both must match). An unknown group gives an empty list (exit code 0).

`dc ls apps --node=<n>` shows only the apps with a home entry on node `<n>`, and of those only that home entry (`home[]` contains just `<n>`, only `<n>` is inspected). It can be combined with `--app=` and `--group=`. A node that is neither defined nor used as a home node is reported on stderr with exit code 2.

Unknown options (for example `--app foo` without `=`) are rejected on stderr with exit code 1 (`dc ls images`: as well).

#### JSON output (`--json`)

Every `dc ls apps|nodes|images --json` prints one object with a common envelope; `items` holds one entry per app/node/image:

```json
{ "kind": "apps", "inspected": true, "generated_at": "2026-10-28T12:00:00+01:00", "count": 1,
  "items": [
    { "app": "myapp", "services": 2, "groups": ["web"], "run_level": "5", "desc": "…", "app_dir": "/…",
      "image": "nginx:1.27.3", "backup": "none",
      "images": [ { "service": "web", "image": "nginx:1.27.3", "tag": "1.27.3" }, { "service": "db", "image": "mariadb:11", "tag": "11" } ],
      "home": [ { "node": "n1", "state": "active", "status": "ok", "status_reason": "running", "running": 2 } ] }
  ] }
```

For one app use `dc ls apps --json --app=<a>` (same structure, `count` 1). In `apps` items, `status`, `status_reason` and `running` (number of running containers, `null` without inspection) are per home node, since an app can have several home nodes. The exit code follows the status table below.

`image` is the image of the `main_service` (`null` if it has none), `images` lists the image of every compose service (`image`/`tag` `null` for services without `image:`). The values come from the resolved compose file (`docker compose config`), so variables like `${DC_ENV_IMAGE_TAG}` from `.env` are already filled in. `tag` is the part after the last `:` (a registry port like `reg:5000/img` is not a tag; no tag = `latest`); for a digest reference (`img@sha256:…`) it is the digest.

`backup` is the `backup:` value from `dc-app.yml` (`none` or `pause`, `none` if not set). In the table it is the column `b` (`p` = pause).

`nodes` items contain, among others, `os_ver`, `arch`, `docker_ver` and `kernel_ver` (`uname -r`). These are read in the same single ssh call per node and cached, so `--skip` shows the last known values. `kernel_ver` stays empty until the node has been inspected once with dc ≥ 1.30.7.

Column `id` / field `machine_id` checks that the node is still the expected machine: the machine id read on the node is compared with `machine_id:` in its `node.yml`. Linux nodes are read from `/etc/machine-id`; nodes without it are read by OS (`uname -s`): FreeBSD (e.g. pfSense) from `kern.hostuuid` (`sysctl`), fallback `/etc/hostid` (since 1.45.3, before that FreeBSD always showed `!!`).

| `machine_id` | meaning |
|---|---|
| `OK` | read id = `machine_id:` in `node.yml` |
| `<id>` (the read id) | read id differs from `machine_id:`, **or** `machine_id:` is empty/not set: the node is not (known as) the expected machine |
| `!!` | no id could be read on the node (no `/etc/machine-id` and no FreeBSD id) |
| `""` | not inspected (type `ping`, `android`, not reached yet) |

To take over the id of a node (new node, reinstalled or replaced machine on purpose), copy the read id shown by `dc ls nodes --node=<node>` into `machine_id:` of `~/dc/nodes/<node>/node.yml`; the next `dc ls nodes` shows `OK`. `--skip` shows the value of the last inspection.

Column `A` shows the state of [addapps](https://mde.gate-7.de/addapps/addapps) on the node, taken from the exit code of `addapps ls --installed --latest` (same icons as `addapps ls`). Since 1.38.0 every inspection first runs `addapps refresh` on the node (timeout 10 s, before 1.40.0: 60 s), i.e. addapps itself is updated to the latest store version (no other application is installed or updated). If the refresh fails (store not reachable, `sudo` needs a password), `--latest` (addapps ≥ 0.17.0) still compares with the current addapp store; older addapps versions ignore the option and only know their own list. It is blank if addapps is not installed or the node was not inspected yet. Since 1.38.1 the status is live only: the cache (`--skip`, unreachable nodes) only keeps whether addapps is installed, so a node with addapps that was not reached in this run shows 🌙 (`intermittent`). With `--json` the addapps state is in `addapps`. The former column/field `mde_ver` (installed `mde-base` version) was removed in 1.35.0, the column `M` / field `mde_monitor` (`mde-monitor` running) in 1.36.0.

| A | `addapps` | meaning |
|---|---|---|
| ✅ | `ok` | all installed applications are up to date (exit 0) |
| ⏫ | `outdated` | updates available (exit 254, `addapps update` or `dc addapps update`) |
| 💡 | `unknown` | version of an application could not be detected (exit 255) or other error |
| 🌙 | `intermittent` | addapps installed (cached), but node not reached in this run or `--skip` |
| | `missing` | addapps not installed |
| | `""` | not inspected yet (or node without ssh inspection) |

"Up to date" refers to the current addapp store (see above); updates are installed with `addapps update` on the node.

#### Status column

`dc ls apps|nodes|images` show a status per row. With `--json` it is in `status` and `status_reason`. A non-zero exit code marks rows that need attention (useful for batch jobs and monitoring).

**`dc ls apps`** (per app and home node)

| | status | status_reason | meaning | exit |
|---|---|---|---|---|
| ✅ | `ok` | `running` | all containers of the app are running | 0 |
| ⏸️ | `paused` | `app_paused` | all containers are paused (`dc pause`) | 0 |
| ❌ | `error` | `container_count` | number of running containers does not match (also after `dc stop`, or partly paused) | 1 |
| ⏰ | `disabled` | `app_disabled` | app disabled in `dc-app.yml` (`home[].state`, see `dc app <app> disable`) | 0 |
| ⏰ | `disabled` | `node_down` | node is in standby (`state: standby` in `node.yml`) | 0 |
| 🌙 | `intermittent` | `intermittent_link` | node with `connection.type: intermittently` is offline | 0 |
| ❓ | `unreachable` | `node_unreachable` | node not reachable or without docker | 1 |
| ☐ | `unchecked` | `not_inspected` | not inspected (`--skip`) | 0 |

**`dc ls nodes`**

| | status | status_reason | meaning | exit |
|---|---|---|---|---|
| ✅ | `ok` | `healthy` | detected state matches `type` in `node.yml` | 0 |
| ⚠️ | `warning` | `disk_high` | disk usage ≥ 92 % | 255 |
| ❌ | `error` | `disk_critical` | disk usage ≥ 98 % | 1 |
| ❌ | `error` | `state_mismatch` | detected state differs from `type` (e.g. docker down) | 1 |
| ⏰ | `standby` | `node_standby` | node not reachable and `state: standby` in `node.yml` | 0 |
| 🌙 | `intermittent` | `intermittent_link` | node with `connection.type: intermittently` is offline | 0 |
| ❓ | `unreachable` | `no_ping` | node not pingable | 1 |
| ❓ | `unreachable` | `inspect_timeout` | inspection took longer than `DC_LS_TIMEOUT` (default 20 s) | 1 |
| ☐ | `unchecked` | `not_inspected` | not inspected (`--skip`) | 0 |

**`dc ls images`**

| | status | status_reason | meaning | exit |
|---|---|---|---|---|
| ✅ | `ok` | `current` | version matches the remote image list | 0 |
| ☑ | `outdated` | `newer_available` | remote image list has another version (column "new version") | 254 |
| ⬜ | `unmanaged` | `not_in_image_list` | image is not in the remote image list | 0 |
| ⬜ | `unmanaged` | `local_registry` | not in the list, but from a registry on the node itself (`127.0.0.1[:port]/…`, `localhost[:port]/…`), i.e. an own build | 0 |
| ☐ | `unchecked` | `not_inspected` | no remote update check (`--skip`) | 0 |

Image name and version are split by the docker rule: the version is the part after the last `:` unless it contains a `/` (then that `:` is a registry port, e.g. `127.0.0.1:5000/sites/x:1.0.7` -> `127.0.0.1:5000/sites/x` + `1.0.7`), without a tag it is `latest`, a digest (`@sha256:…`) becomes the version. `dc ls apps --json` (`tag`) uses the same rule.

`dc ls images --cmds` prints no table, only one line `dc image update <app> <image:version>` per outdated image (deduplicated per app), and nothing if all images are current. The exit code is 0, or 1 on errors (e.g. the image list cannot be fetched); `--cmds` cannot be combined with `--skip` or `--json`. Meant for scripts that collect the update commands of several nodes, e.g. `ssh <node> dc ls images --cmds`.

The remote image list is configured in `~/dc/config/cluster.yml` (`image_list.url`, `image_list.groups`). Apps with `image_list.disabled: true` in `dc-app.yml` are not listed at all.

### Configuration

```
dc config show|refresh|rebuild
dc config check                     # node states, unique app names, app volumes on nodes, backup.yml
dc node <node> config create <hostname_or_ip> [type]
dc node <node> config edit|delete
dc app  <app>  config create <node> <main_service> <app_dir>
dc app  <app>  config edit|delete|yq
```

`dc config rebuild` (also run by `dc install`) rebuilds the cache of all nodes and apps; `refresh` (run by every `dc` call) only the changed ones. Changed apps are rebuilt in parallel, at most `DC_CONFIG_PARALLEL` at a time (default 4), since `docker compose config` per app is the slow part.

### Nodes

```
dc node <node> state|ip|ports
dc node <node> cmd <command>        # run a command on the node
dc node <node> list|check [details] # apps on the node
dc node <node> up|rm|rmup|start|stop|pause|unpause|ps|pull    # all apps on the node
dc node <node> nrc [-a <app>]       # number of running containers
dc node <node> update               # apt upgrade of docker-ce
dc node <node> upgrade|upgrade-reboot|reboot  # reboot: systemctl reboot (fallback init 6)
dc node <node> prune
dc node <node> large_files <size> | dir_entries <count>
dc node <node> image [config] [-v]  # list/backup/restore node images
dc node -t <type> <command>         # run for all nodes with type >= <type>
dc -n <node> ssh [cmd]              # ssh into a node
dc ssh-control-reset [node ..]      # close stale ssh control masters
dc addapps update [-n] [--app=<app> ..] [node ..] # "addapps update" on all active nodes with addapps
dc addapps ls [--json] [node ..]    # installed applications per node (version, latest in store)
dc addapps outdated [--json] [node ..] # only the outdated applications per node
dc exec [options] <cmd> [args..]    # run a command on nodes (type >= sshd) in parallel, see below
dc get [options] <remote-path> [<dir>]     # fetch a file/dir from nodes to <dir>/<node>/, see below
dc put [options] <local-path> <remote-path> # copy a file/dir to nodes, see below
```

`dc addapps update` runs `addapps refresh` and `addapps update` via ssh on every active node that has addapps installed (or only on the given nodes), in parallel: at most `DC_LS_PARALLEL` nodes at a time (default 16), each limited to `DC_ADDAPPS_TIMEOUT` seconds (default 300). The output of each node is shown as one block (✅ updated / up to date, ❌ failed, ❓ not reached, 🌙 offline intermittent/standby node, ⏰ timeout, ➖ addapps not installed) as soon as the node is done, so outputs do not mix. Which nodes have addapps is taken from the cache of `dc ls nodes` (column `A`), so run `dc ls nodes` first for new nodes. `-n` only lists the nodes. At the end a summary lists the result per node; the exit code is 1 if a node failed, was not reached or timed out. `--app=<app>` (repeatable, since 1.42.1) updates only these applications: after `addapps refresh` it runs `addapps update <app>` for each of them instead of `addapps update` (e.g. `dc addapps update --app=dc-env wg-han-1`).

`dc addapps ls` and `dc addapps outdated` show the installed resp. only the outdated applications of the same nodes, read-only: they run `addapps ls --installed|--updatable --latest --json` on all nodes in parallel (`DC_LS_PARALLEL`, `DC_LS_TIMEOUT` default 30 s) and compare with the current addapp store, nothing is installed or refreshed (addapps ≥ 0.17.0). Nodes that were not reached or failed are shown with ❓; nodes with `connection.type: intermittently` or `state: standby` that are not reached are shown with 🌙 (`intermittent`) and are no error (also in `dc addapps update`). Nodes where addapps was removed since the last `dc ls nodes` are shown with ➖ (`missing`), are no error, and their cache entry is set to `missing`, so they are skipped from then on (also in `dc addapps update`; since 1.41.2, before that they were reported as error). `--json` prints the envelope of `dc ls --json` with `kind: "addapps"` and one item per node: `node`, `status` (`ok`, `outdated`, `unknown`, `intermittent`, `missing`, `unreachable`, `error`) and `apps[]` (the items of `addapps ls --json`). Exit code: 1 if a node was not reached or failed, otherwise 254 if updates are available, 255 if a version is unknown, 0 if all are up to date.

The former `dc ls addapps` (only ran `addapps ls` on the manager itself) was removed in 1.42.0; it now fails with a hint to `dc addapps ls`. On the manager itself, run `addapps ls` directly.

`-t <type>` selects all nodes whose `type` in `node.yml` is **at least** `<type>` in the order `ping < sshd < dock < dc < dcc` (`all` = every node). For example, `-t sshd` matches sshd, dock, dc and dcc nodes; `dc list nodes <type>` prints the same list.

* With `-t ping`, commands that need ssh do nothing (💡, exit code 0). Only `state` and `ip` work.
* `dc node -t <type> cmd <command>` (superseded by `dc exec`, kept for now) first checks the live state of each node. Nodes that cannot be reached via ssh are skipped with 💡. Each node's output starts with a `# <node>@<cluster>: <command>` header (cluster name from `config/cluster.yml`). The exit code is 1 if the command failed on at least one node.

```
dc node -t sshd cmd uptime
```

#### dc exec (since 1.42.0)

```
dc exec [options] <cmd> [args..]
dc exec [options] '<cmd with blanks>' [<node> ..]

  -t, --type=<type>        only nodes with type >= <type> (sshd < dock < dc < dcc)
  -T, --type-only=<type>   only nodes with exactly this type
  -g, --group=<group>      only nodes with <group> in groups: of node.yml
  -n, --node=<n>[,<n>..]   only these nodes (repeatable)
  -q, --quiet              no output of successful nodes, only the status line
  -qq                      no output at all, only the exit code
  --raw                    output for scripts (see below)
  --json                   json envelope, one item per node (see below)
  --dry-run                only list the nodes
```

`dc exec` runs a shell command via ssh on all nodes with `state` active or standby and a `type` of at least `sshd`, or only on the nodes selected with `-t`/`-T`/`-g`/`-n`. `dc exec` without arguments (or `--help`) prints the help. The nodes run in parallel (`DC_LS_PARALLEL`, default 16), each limited to `DC_EXEC_TIMEOUT` seconds (default 300). There is no live state check before (unlike `dc node -t … cmd`): ssh is called directly with `ConnectTimeout=5`.

The first word that does not start with `-` ends the options. If it contains a blank (quoted command) and more words follow, these words are nodes; otherwise all remaining words are the command. A quoted one-word command followed by nodes (`dc exec 'uptime' vw`) is therefore read as `uptime vw`; use `-n vw` instead. The command runs in the remote shell, so pipes and redirections must be quoted.

```
dc exec uptime
dc exec -q -t dock apt-get update        # dock, dc, dcc
dc exec -T dock uptime                   # only dock
dc exec -g home 'df -h /' vw arm5
dc exec -n vw,arm5 'docker ps | wc -l'
dc exec --dry-run -t dcc hostname
```

The output of each node (stdout and stderr) is shown as one block as soon as the node is done: ✅ ok, ❌ failed (rc), ❓ not reached, 🌙 offline (`connection.type: intermittently` or `state: standby`, not reached), ⏰ timeout. With `-q` only the status line is shown for successful nodes. At the end a summary lists the result per node. Exit code: 1 if a node failed, was not reached or timed out (🌙 is no error), otherwise 0.

`--raw` prints the same as `dc node -t <type> cmd`, for scripts and parsers: per node a header `# <node>@<cluster>: <cmd>` (without `@<cluster>` if no cluster name is set) followed by the unchanged output, sorted by node, no icons and no summary. Nodes that were not reached are printed as `💡 <node>: not reached, skipped`. Same exit code as without `--raw`.

`-qq` prints nothing at all (also not "no node matches"); only the exit code tells the result. Errors in the options are still printed.

`--json` prints the envelope of `dc ls --json` with `kind: "exec"` and one item per node (in node order): `node`, `type`, `status` (`ok`, `failed`, `timeout`, `unreachable`, `offline`), `rc` (exit code of ssh/the command, 124/137 = timeout, 255 = ssh failed or the command exited with 255: since 1.44.2 a second, empty ssh call tells them apart, a reachable node is `failed` with its output, e.g. `dc ls nodes` with a warning), `duration_s`, `cmd` and `output` (stdout and stderr as one string). Same exit code as without `--json`; if no node matches, `items` is empty. `-q`/`-qq`, `--raw` and `--json` exclude each other.

```json
{ "kind": "exec", "inspected": true, "generated_at": "2026-12-04T11:31:39+01:00", "count": 1,
  "items": [ { "node": "vw", "type": "dcc", "status": "ok", "rc": 0, "duration_s": 0, "cmd": "uptime", "output": " 11:31:39 up 3 days, …\n" } ] }
```

#### dc get / dc put (since 1.43.0)

```
dc get [options] <remote-path> [<local-dir>]      # fetch a file/dir from nodes to <local-dir>/<node>/
dc put [options] <local-path> <remote-path>       # copy a file/dir to nodes
```

Both select and run the nodes exactly like `dc exec` (same `-t`/`-T`/`-g`/`-n`, `-q`, `-qq`, `--json`, `--dry-run`, `DC_LS_PARALLEL`, `DC_EXEC_TIMEOUT`, blocks, summary and exit code; the code is shared in `funcs/node_select`). Paths on the node: `~` (quote it: `'~/…'`, else your local shell expands it) and relative paths are resolved in the home of the ssh user. The transfer is `tar` over ssh, so the node only needs `tar` (and `sha256sum` for `put`). Nothing runs with `sudo`: the rights of the ssh user apply.

**`dc get`** stores the path of each node as `<local-dir>/<node>/<name>` (default `<local-dir>`: `./dc-get`), with `--full-path` as `<local-dir>/<node>/<absolute path on the node>`. An older copy of the same path there is replaced. A node where the path does not exist fails with `not found` (rc 3), the others go on. `--stdout` (only for a file) stores nothing and shows the content in the block (with `--raw`: `# <node>@<cluster>: <path>` + content per node, as `dc exec --raw`). Fetched files can hold secrets (`.env`, keys).

```
dc get -t dcc '~/dc/config/cluster.yml'          # -> ./dc-get/<node>/cluster.yml
dc get -T dock /etc/docker/daemon.json /tmp/x    # -> /tmp/x/<node>/daemon.json
dc get --full-path -n vw,arm5 /etc/hosts         # -> ./dc-get/<node>/etc/hosts
dc get --stdout -n vw /etc/os-release
```

**`dc put`** uses the target rule of `cp`: if `<remote-path>` is an existing directory on the node or ends with `/`, the source goes inside under its name; otherwise `<remote-path>` is the new name. Each node is checked first (sha256 of the content, plus `--mode`/`--owner`): `new`, `changed` or `unchanged`. Unchanged targets are not written (`--force` writes them anyway). The source is unpacked into a temp directory next to the target and then moved in place, so a target **directory is replaced as a whole** (files that are not in the source are gone). Refused: a top-level directory as target (`/etc`), a symlink as target, a file onto a directory or the other way round, a missing parent directory without `-p`.

| option | |
|---|---|
| `--dry-run` | only the check, per node `new`/`changed`/`unchanged`, nothing is written |
| `--diff` | only for a file: `diff -u` node -> local in the block (with or without `--dry-run`) |
| `--backup` | copy an existing target to `<target>.dc-bak` first (replaces an older one) |
| `--mode=<mode>` | `chmod` of the target (only for a file) |
| `--owner=<user>[:<group>]` | `chown` of the target (recursive for a directory) |
| `-p`, `--mkdir` | create a missing parent directory |
| `--force` | also write unchanged targets |

```
dc put --dry-run --diff -T dock ./daemon.json /etc/docker/daemon.json
dc put -g home --backup ./motd /etc/motd
dc put -n vw,arm5 --mode=755 ./check.sh /usr/local/bin/
dc put -p -t dcc ./templates '~/dc/local/'       # -> ~/dc/local/templates
```

`--json` prints the envelope with `kind: "get"` resp. `kind: "put"` and per node the fields of `dc exec` (`node`, `type`, `status`, `rc`, `duration_s`) plus:

* `get`: `path` (as given), `target` (local, absolute; `null` with `--stdout` or on error), `bytes`, `output` (messages; with `--stdout` the content)
* `put`: `source` (local, absolute), `target` (on the node), `change` (`new`, `changed`, `unchanged`, `null` on error), `dry_run`, `forced`, `backup` (path or `null`), `output` (messages and `--diff`)

Tests without a cluster: `bash testing/dc-get-put.test.sh` (fake ssh, every node is a local directory).

### Apps (inside the app directory, or with `-a <app>`)

```
dc up|rm|rmup|down|ps|pull|start|stop|pause|unpause
dc disable|enable                   # dc down + state: disabled / state: active + dc up (see dc app <app> disable|enable)
dc logs [-f] [-n <lines>]           # all args after "logs" (not only the first) go unchanged to docker compose logs (-t, --since, <service>, …); --tail is deprecated (still works, prints ⚠️), use -n
dc <any docker compose command>
dc docker <docker command>          # docker against the app's node
dc login [--root] [command]         # shell / command in main_service
dc cmd <command>                    # without tty (cron)
dc supervisor | dc syslog
dc ovw push|fetch <path>|diff <file>  # overlay files under /service/ovw
dc data pull|push cfg|var|cv [real] # rsync volumes node <-> ./cfg ./var (dry run unless "real")
dc data mount|umount [subdir]       # create missing cfg/var dirs on node, sshfs mount of the app volume to ./data (idempotent)
dc mounts [umount]                  # list / unmount all sshfs mounts
dc build                            # build image from docker-compose.yml on the target node
dc docker login|push <image>        # push an image from the target node to dockerhub
```

App commands exit with a non-zero code on error (with `-ia`: the last error over all home nodes), so they can be used in scripts. `dc data mount` / `umount` are idempotent: an existing mount or a missing one is reported with 💡 and exit code 0. `mount` refuses to mount over a non-empty, unmounted `./data`.

From anywhere, `dc app <app> ...` addresses an app by name:

```
dc app <app> disable                # dc down, then set home[].state active -> disabled in dc-app.yml
dc app <app> enable                 # set home[].state disabled -> active in dc-app.yml, then dc up
dc app <app> state disabled|active  # long form of disable|enable
dc app <app> new --node=<n> --image=<i> ...  # create a new app (see below)
dc app <app> check [--pre] [--json] # check one app (see below)
dc app <app> delete [...] [real]    # delete an app, optionally with its volume data (see below)
dc app <app> config <cmd> ...       # app configuration (see Configuration)
dc app <app> dir                    # print the app directory (exit 1 if the app is unknown)
dc app <app> <any other command>    # same as: dc -a <app> <command>  (up, stop, logs, login, data, …)
```

#### New app, check, delete (`dc app <app> new|check|delete`)

```
dc app <app> new --node=<node> --image=<image[:tag]> [options]   # create the app definition (no start)
dc app <app> check [--pre] [--json]                              # check one app, exit 1 on errors (❌)
dc app <app> delete [--down] [--volumes] [--keep-config] [real]  # delete the app (dry run without real)
```

`check` and `delete` also work inside the app directory (`dc check`, `dc delete`). `dc config create|delete app` stay unchanged.

**`new`** writes `docker-compose.yml`, `.env` and `dc-app.yml` from the options and refreshes `dc.yml`. All options are checked before anything is written.

| option | default | effect |
|---|---|---|
| `--node=<node>` | required | `home[0].node` |
| `--image=<image[:tag]>` | required | `image:` of the main service |
| `--service=<svc>` | `<app>` | main service and `main_service` |
| `--dir=<path>` | `~/dc/apps/<app>` | app directory; a relative path is relative to `${MDE_DC_APP_DIR}`, the directory must be below it |
| `--desc=<text>` | `<app>` | `desc` |
| `--group=<group>[,<group>…]` | empty | `group` as a list (comma separated: `--group=a,b` -> `group: [a, b]`) |
| `--port=<[ip:]host:ctr[/udp]>` | no port | published port (repeatable) |
| `--traefik=<fqdn>[:<ctr-port>]` | – | traefik labels + network, `DC_ENV_TRAEFIK_*` in `.env` (ctr-port default 80); not together with `--port` |
| `--traefik-net=<net>` | `traefik.net` in `node.yml`, else `traefik_default` | external traefik network (`DC_ENV_TRAEFIK_NET`) |
| `--traefik-resolver=<name>` | `traefik.certresolver` in `node.yml`, else none | `tls.certresolver` label; empty = no label (resolver at the entrypoint, or no resolver) |
| `--vol=<cfg\|var\|data\|cache\|logs>[/<sub>]:<ctr-path>[:ro]` | – | volume `${DC_VOL_<kind>}[/<sub>]:<ctr-path>` (repeatable) |
| `--env=<KEY=VALUE>` | `TZ=Europe/Berlin` | environment variable in `docker-compose.yml` (repeatable); not for secrets |
| `--secret=<KEY>[=-]` | – | secret: `KEY='<value>'` in `.env` (chmod 600), `KEY=${KEY}` in `docker-compose.yml` (repeatable). `--secret=KEY` generates a random 32 character password, `--secret=KEY=-` reads the value as one line from stdin (one line per `=-`, in option order). Values on the command line (`KEY=VALUE`) are refused, so they never reach shell history, `ps` or `dc-usage.log`. `--dry-run` shows `***` |
| `--login-user=<uid[:gid]\|name>` | empty | `login_user` |
| `--backup=none\|pause` | `none` | `backup` |
| `--run-level=<0-9>` | `5` | `run_level` |
| `--dry-run` | | print the generated files, write nothing |

Example with a given password: `printf '%s\n' "$DB_PW" | dc app wiki new --node=n1 --image=… --secret=DB_PASSWORD=-`.

On a terminal (no pipe), `--secret=KEY=-` asks for the value without echoing it. `dc-usage.log` masks `--secret=KEY=<value>` as `--secret=KEY=***` (also for other commands).

`container_name` / `hostname` are `${DC_ENV_NAME}` = the app name (unique in the cluster). For stacks with more services (app + database), add them to `docker-compose.yml` afterwards; use the same `${KEY}` of a `--secret` there (e.g. `POSTGRES_PASSWORD=${DB_PASSWORD}`).

The traefik on a node is described in its `node.yml` (both optional):

```yaml
node:
  traefik:
    net: proxy            # external docker network of traefik (default traefik_default)
    certresolver: dns     # only if the routers need a certresolver label; empty/missing = no label
```

**`check`** prints one line per check (✅ ok, 💡 hint, ❌ error) and exits 1 if there is any ❌:

* definition: `docker compose config`, `main_service` is a service, no second app directory with the same `COMPOSE_PROJECT_NAME` (the refresh would keep only one), `backup`, numeric `login_user`, leftovers of the hello-world template (💡). An app whose compose file is broken drops out of `dc.yml`; `check` then finds its directory and shows the compose error.
* per home node: node known and reachable, external networks (e.g. traefik) exist, volumes below `${DC_VOL_*}` exist (with `--pre` a missing one is only 💡, `dc up` creates it), published ports not used by another app on the node
* `--pre` (before the first `dc up`): published ports free on the node (`ss`; skipped if the app already runs)
* without `--pre`: status like `dc ls apps`, and per container: running, health (`unhealthy` ❌, `starting` 💡), restart count (💡)

`--json` prints `{ "kind": "app_check", "inspected": true, "generated_at": …, "count": n, "items": [ {"status": "ok|hint|error", "node": "<node>|null", "check": "compose|main_service|name|node|networks|volumes|ports|runtime|container|…", "message": "…"} ], "app": "<app>", "pre": false, "result": "ok|error" }`.

**`delete`** is a dry run unless `real` is given; it lists the containers, the volume dirs with their size and the app directory. Nothing is deleted if one of the checks fails:

* all home nodes reachable, no containers of the app (also stopped ones) – `--down` runs `dc down` on these nodes first
* no sshfs mount below the app directory (`dc data umount`)
* `--volumes`: deletes `<root>/<app>` below `${MDE_DC_VOL_Apps}`, `…_Data`, `…_Cache` and `…_Logs` on all home nodes (also the original compose project name, if `overrule_compose_name` is used); refused if another app uses one of these paths. Bind mounts outside these roots, `${MDE_DC_VOL_Backup}`, `dc backup` snapshots and remote copies are never deleted.
* `--keep-config` (only with `--volumes`): delete only the volume data, keep the app directory (start again with empty data)

`disable` / `enable` (also `dc disable|enable` inside the app directory) only switch `home[]` entries between `active` and `disabled`; other states such as `standby` stay unchanged. `disable` changes `dc-app.yml` only if `dc down` succeeded, otherwise it exits with the error code of `dc down`. `enable` sets the state first and exits with the code of `dc up`. Calling it for an app that is already disabled/active prints 💡, still runs `down`/`up` and exits 0. Unknown apps or invalid arguments exit 1.

### Moving apps between nodes

```
# inside the app directory; <src> and <dst> must both be home nodes in dc-app.yml
dc manage -n <src>:<dst> sync [--images]   # copy cfg/var (+ images) and restart on target
dc manage -n <src>:<dst> copy              # copy data only
dc manage -n <src>:<dst> sync_group <group>
dc manage backup <src> <dst> <mask>        # rotating backups via rdc, e.g. 0,7,14
```

### Backups (dc backup)

`dc backup` pulls whole nodes via `rsync` over ssh to the host where it runs, and keeps rotating hard-link snapshots (unchanged files take no extra space). What is backed up is defined in `~/dc/config/backup.yml` (template: `templates/create/config/backup.yml`):

```yaml
backup:
  # defaults for all nodes; a key below nodes.<node> replaces the default
  target: /backup                                          # backup to <target>/<node>/<path>/{latest,YYYY-MM-DD}
  plan: 0,1,2,3,4,5,6,7,14,21,28,35                        # ages (days) of the backups to keep
  paths: [$MDE_DC_VOL_Apps, $MDE_DC_VOL_Data, /root, /etc]
  nodes:
    node1:
    node2:
    node3:
      paths: [/root, /etc]
    node4:
      plan: 0,1,2,3,7,14
```

```
dc backup [-n|--dry-run] [<node> ...]     # all nodes from backup.yml, or only these
```

* **Paths:** only `$MDE_DC_VOL*` variables are replaced, with the values of the local `~/.dc/etc/config` (dc uses the same `/Volumes` paths on all nodes). Write `${…}` only in quotes (`"${MDE_DC_VOL_Apps}"`), because `{` is special in a YAML flow list. `$MDE_DC_VOL_Apps` → `/backup/<node>/Volumes/Apps/{latest,2026-11-18,…}`, `/etc` → `/backup/<node>/etc/…`. A default path that does not exist on the node is skipped (💡), a path listed below `nodes.<node>` must exist (❌).
* **Run:** a node that is off (`dc node <node> state` = `off`) is skipped. All paths are synced to `latest/` while the apps keep running. Then each app with `backup: pause` in `dc-app.yml` that is active on the node is paused (`dc pause`), its `Apps/<app>` and `Data/<app>` are synced again (only the changes, usually a few seconds), and it is unpaused. One app is paused at a time; it is unpaused also after errors or Ctrl-C. Apps that do not run are synced without pause. Finally `latest/` is copied as hard links to `YYYY-MM-DD/` for every path that was synced without error.
* **Plan (rotation):** backups older than the highest age are removed. A backup whose age is not in the plan is removed when an older one exists before the next plan age, so one backup moves on into each plan slot. If the sync of a path fails, no snapshot is created and nothing is removed for that path.
* **Existing apps:** `dc install` adds `backup: none` once to every `dc-app.yml` that has no `backup:` key yet (`updates/1.31.0.sh`, below `run_level:`), so no app is paused until you set `backup: pause`.
* **Why pause:** a running database writes while rsync copies its files, so the copy can be inconsistent. A paused container is frozen, the copy is like after a power loss (crash-consistent), which databases recover from. `pause` is set per app, so it moves with the app to another node.
* **Output** (one block per node): the sync and pause lines with durations, a `rotate` line (snapshot + rotation, can take a while with many files), then a table with one row per age and one column per path (`created`, `kept`, `removed`, `failed`; `R` = older than the plan), disk usage before/after. A summary of all nodes follows at the end.
* **Exit code:** 0 if all nodes are ok (or off), 1 otherwise (sync, pause/unpause or snapshot failed, path missing, invalid config). rsync code 24 (files vanished during the sync) counts as ok. Two runs on the same node are prevented by `<target>/<node>/.dc-backup.lock`.
* **Environment:** `DC_BACKUP_PAUSE=0` skips all pauses, `DC_BACKUP_FAKE_DAYS=<n>` pretends that today is `<n>` days later (to test a plan).
* **Check:** `dc config check` reports invalid entries in `backup.yml` and `backup:` values (❌), nodes with active apps that are not backed up and `backup: pause` apps on such nodes (💡).

For a nightly run, add a batch job, e.g. `job: backup :6h : dc backup`.

#### Remote copy (`dc backup remote`)

`dc backup` keeps the snapshots on the backup host. `dc backup remote <name> run` additionally copies the snapshots of the last `dc backup` run to another node (for example an offsite box with an encrypted disk) and keeps its own snapshots there, usually with a longer plan:

```yaml
backup:
  ...
  remote:
    offsite:
      node: offsite1                       # dc node (node.yml), reached via ssh
      dir: /cust/backup                    # <dir>/latest/<node>/<path>, snapshots <dir>/YYYY-MM-DD
      plan: 0,1,2,3,4,5,6,7,14,21,28,35,42,50,100,200,400   # default: backup.plan
      nodes: [node1, node2]                # default: all backup.nodes
      crypt:                               # optional LUKS device
        device: /dev/vg0/offsite
        name: offsite
        keyfile: backup-remote-offsite.key   # default; relative = in ~/dc/config; passphrase, chmod 600
      extra:                               # additional local directories -> <dir>/latest/<name>
        - { src: /backup/rsnapshot/daily.0, name: rsnapshot }
```

```
dc backup remote                          # list the remote copies
dc backup remote <name> run [-n]          # copy + snapshot/rotate on the remote node (-n: only show the sources)
dc backup remote <name> mount|umount      # open+mount / umount+close the crypt device by hand
dc backup remote <name> ls                # ls -la <dir> on the remote node (crypt: opened for the listing if needed)
```

* **Sources:** for each node the snapshot of its last `dc backup` run (`<target>/<node>/<path>/YYYY-MM-DD`, never the half-synced `latest/`). `dc backup` writes `<target>/<node>/.dc-backup.status` (`date`, `end`, `result`) for this. A node whose last run is older than 24 h, or a path without that snapshot (its sync failed), is an error (❌); `latest/` on the remote node keeps its previous copy for it. A node that was off is skipped (💡).
* **Crypt device:** with `crypt:` the device is opened (`cryptsetup open`) and mounted on `<dir>` before the copy, and umounted and closed afterwards, also after errors, Ctrl-C or a `dc batch` timeout. The passphrase is read from the local keyfile (default `~/dc/config/backup-remote-<name>.key`, a relative `keyfile:` is taken from `~/dc/config`; only `*.yml` files there go into `dc.yml`) and passed via stdin, it never appears on a command line. If `~/dc` is kept in git, exclude `*.key` (`.gitignore`). If `<dir>` is not a mount point after opening, nothing is copied; before each rsync the mount is checked again, so nothing is ever written into the empty mount point. A device that was already mounted (`mount` by hand) stays mounted.
* **`ls` with a crypt device:** a closed device is opened and mounted for the listing and umounted and closed afterwards (also after errors and Ctrl-C), a mounted one is only listed and stays mounted. `ls` takes the lock of `run` meanwhile, so no `run` starts during it (and a `run` that tries is refused). If a `run` is active, `ls` only lists if the device is mounted, otherwise it prints 💡 and exits with 1. If opening fails (keyfile, node), `ls` prints ❌ and exits with 1, never an empty listing.
* **Snapshot/rotation on the remote node:** after the copy `<dir>/latest` is hard-linked to `<dir>/YYYY-MM-DD` and rotated with the same rules as the local backups (the code is sent via ssh, nothing has to be installed there). If a copy failed, no snapshot is made and nothing is removed.
* **Exit code:** 0 if everything was copied, 1 otherwise. `dc config check` checks the `remote:` entries (node, dir, plan, nodes, extra, keyfile and its permissions).

How to prepare an encrypted disk on the remote node (LVM, LUKS, header backup, keyfile): [examples/backup-remote-luks.md](./examples/backup-remote-luks.md).

A nightly run with remote copy: `job: backup :8h : dc backup` followed by `job: backup-offsite :8h : dc backup remote offsite run` (a separate job, so a failed node does not block the copy of the others).

### Batch jobs and reports

```
dc batch nightly create     # creates ~/dc/batch/nightly.list (format described inside)
dc batch nightly run|debug
dc batch nightly delete
```

Scheduling, list format and reports: see [Scheduled jobs (cron + dc batch)](#scheduled-jobs-cron--dc-batch).

### Virtual servers

Assign a VM to a node definition and manage its life cycle:

```
dc node <node> vserver assign <vserver>[@kvm-host] <template>
dc node <node> vserver create|install|rebuild|info|delete
dc vserver list
```

Templates live in `templates/create/vserver/` (`hcloud.yml`, `kvm-amd64.yml`, `kvm-arm64*.yml`). A template contains the VM settings and the packages that are installed after creation (`dc-install:` section).

* **Hetzner Cloud** – one-time setup:
  ```
  dc-hcloud context create dc
  dc-hcloud ssh-key create --name dc --public-key-from-file ~/dc/nodes/id_ed25519.pub
  ```
* **KVM** – needs the companion tool `kc` (`/opt/kc`) on the KVM host. `name@host` creates the VM on a remote KVM host.

---

## Scheduled jobs (cron + dc batch)

`dc` runs nothing in the background by itself. Everything that should happen regularly is set up in two layers:

```
/etc/cron.d/dc-crontab  ->  ~/dc/config/crontab        # WHEN   (system cron, symlink created by dc install)
                              └─ dc batch <name> run
                                   └─ ~/dc/batch/<name>.list   # WHAT  (jobs with timeout + result)
                                        └─ ~/.dc/logs/batch/<name>/   # logs + report, mailed via ~/dc/config/mail.yml
```

**1. Crontab** – `~/dc/config/crontab` is created from `templates/create/config/crontab` by `dc install`. It is a normal `/etc/cron.d` file (with user field) and already sets `PATH` to include `/opt/dc/bin`. The nightly batch is prepared but commented out:

```
#10 00 * * * root (cd /root && dc batch nightly run )
```

Add one line per batch and schedule (e.g. `hourly`, `nightly`, `weekly`). Plain commands are possible too, e.g. `dc -a <app> cmd <command>` (`dc cmd` runs inside the app's main service without a tty).

**2. Batch list** – `dc batch <name> create` writes `~/dc/batch/<name>.list` with the format documented in its header:

```
mail:admin@example.com:errors,warnings
cmd: dc ls nodes                                # output goes into the mail body
job:            :5m : dc manage backup hugo otto 0,7,14   # output only in the job log (attachment)
JOB: dc-images  :2m : dc ls images              # job log + output in the mail body
```

`mail:<to>[,<to2>][:<filter>]` sets the report recipients. The optional filter (`ok`, `errors`, `updates`, `warnings`, comma separated) sends the mail only for those results. Don't put comments on `mail:` lines.

`job`/`JOB` fields are `<type>:<job-name>:<timeout>:<command>`. Without a job name, the basename of the command is used. The return code of a job decides its result:

| rc    | result  |
|-------|---------|
| 0     | ✅ OK |
| 254   | ☑ updates available |
| 255   | ⚠️ warning |
| other | ❌ error (124 = timeout) |

So custom check scripts only need to `exit 254/255` to show up as updates or warnings in the report.

**3. Report** – after `run`, the result table and logs are in `~/.dc/logs/batch/<name>/` and are mailed to the `mail:` recipients via the SMTP settings in `~/dc/config/mail.yml`. Use `dc batch <name> debug` to run the list interactively with output on the terminal.

Each `job`/`JOB` writes `<job>.log` (stdout and stderr, followed by the `#result=` line) and, since 1.44.0, additionally `<job>.err` with stderr only. A `.err` file is kept only if the job wrote something to stderr. The result table (counts of errors, warnings and updates) is built from the steps of the run; until 1.43 it was built from all `*.log` files in the log directory, so `.log` files written by the jobs themselves were counted too.

Until 1.43 the logs were in `~/dc/logs/<name>/` (trace: `~/dc/logs/<name>/trace.jsonl`); `dc install` moves them once (`updates/1.44.0.sh`). Since 1.45.0 all logs are below `~/.dc/logs` (`updates/1.45.0.sh`).

**4. Trace** – every `run` and `debug` writes `~/.dc/logs/batch/<name>-trace.jsonl` (new on each start, like the job logs; next to the log directory, not attached to the mail). It has one `"type":"start"` line when the run starts (since 1.44.0, so a running batch is visible before its first step has finished), one JSON line per `cmd`/`job`/`JOB` step and one `"type":"batch"` line per run with the overall result. It holds only names, times, return codes and the number of stderr lines (`err_lines`, `null` for `cmd`), no commands and no output, so it can be handed to other tools (e.g. an AI reviewing the schedule) without exposing log contents:

```json
{"run":"nightly-20261126T020001-4711","batch":"nightly","mode":"run","host":"n1","cluster":"c1","type":"start","start":"2026-11-26T02:00:01+01:00"}
{"run":"nightly-20261126T020001-4711","batch":"nightly","mode":"run","host":"n1","cluster":"c1","step":2,"type":"job","name":"backup","timeout":"6h","start":"2026-11-26T02:00:01+01:00","end":"2026-11-26T02:04:12+01:00","duration_s":251,"rc":0,"result":"OK","err_lines":0}
{"run":"nightly-20261126T020001-4711","batch":"nightly","mode":"run","host":"n1","cluster":"c1","type":"batch","start":"2026-11-26T02:00:01+01:00","end":"2026-11-26T02:04:13+01:00","duration_s":252,"rc":0,"result":"OK","jobs":1,"errors":0,"warnings":0,"updates":0}
```

`run` groups the lines of one run, `step` is the position in the list (without empty and comment lines). `cmd` steps have `"name":null` (the command itself is not written) and, as in the report, don't count for the batch result. `result` follows the rc table above. Example: `jq -c 'select(.rc!=0)' ~/.dc/logs/batch/nightly-trace.jsonl`.

---

## Examples & tests

* [examples/dc-tests@kvm.md](./examples/dc-tests@kvm.md) – creates a VM, installs dc on it, deploys and tests an app, then deletes everything.
* [examples/backup-remote-luks.md](./examples/backup-remote-luks.md) – prepares a LUKS encrypted disk on a remote node for `dc backup remote`, or another volume for a further backup host on the same disk (step by step, copy and paste).
* `testing/` – the same as plain scripts for KVM and Hetzner Cloud.
* `testing/image_funcs.test.sh` – unit tests for the image name/tag split (`funcs/image_funcs`), run with `bash testing/image_funcs.test.sh` (no dc installation needed).
* `testing/app_ensure_dirs.test.sh` – tests for creating the volume dirs of an app (`dc up|rmup`, `dc data mount|push`; `_dc_app_ensure_dirs` in `funcs/app_funcs`), run with `bash testing/app_ensure_dirs.test.sh` (fake ssh and chown, no dc installation needed).
* `testing/backup_remote_ls.test.sh` – tests for `dc backup remote <name> ls` with and without a crypt device (open/close, lock of `run`, wrong keyfile, abort while opening), run with `bash testing/backup_remote_ls.test.sh` (fake ssh, cryptsetup and mount, no dc installation needed).

`dc-md-exec` runs the code blocks of such Markdown files section by section:

```
dc-md-exec examples/dc-tests@kvm.md list
dc-md-exec examples/dc-tests@kvm.md run
dc-md-exec examples/dc-tests@kvm.md run create -o VSERVER="test@kvm1"
```

---

## Repository layout (code map)

```
bin/dc                    # entry point: global options, app context (-a/-c/-n/-i), app and container
                          # commands; delegates cluster commands to bin/dc-<cmd>
bin/dc-app                # dc app <app> ...  (new, check, delete, state, config, else passed on to dc -a <app>)
bin/dc-node               # dc node <node> ...  (state, cmd, apps on node, upgrade, image backup/restore)
bin/dc-config             # dc config / node+app config create|edit|delete; builds ~/.dc/var/dc.yml
bin/dc-ls                 # dc ls nodes|apps  (live inspection, --skip, --json, --node=, --app=, --group=; all filter apps too)
bin/dc-image              # dc ls images, image update checks
bin/dc-addapps            # dc addapps update|ls|outdated (addapps on all nodes with addapps)
bin/dc-exec               # dc exec: run a command on nodes in parallel (type/group/node filter)
bin/dc-get, bin/dc-put    # dc get / dc put: fetch files from nodes / copy files to nodes (tar over ssh)
bin/dc-list               # dc list nodes|apps  (plain lists for scripting)
bin/dc-inspect            # dc inspect runtime|config
bin/dc-manage             # dc manage: sync/copy apps between nodes, backups
bin/dc-batch              # dc batch: batch jobs with mail reports (the target of cron, see templates/create/config/crontab)
bin/dc-vserver            # dc vserver / dc node <node> vserver: VM life cycle
bin/dc-hcloud, dc-kvm     # backends for Hetzner Cloud and KVM (kvm needs /opt/kc)
bin/dc-install            # installation, update, migrations from updates/
bin/dc-ssh-control-reset  # close stale ssh control masters
bin/dc-yq                 # yq wrapper (defaults to ~/.dc/var/dc.yml)
bin/dc-md-exec            # run code blocks of Markdown files section by section
bin/dc-rdc                # run commands in the rdc backup container on a node (used by dc-manage)
bin/dc-backup             # dc backup: rotating rsync/hardlink backups of nodes + remote copy (~/dc/config/backup.yml)
bin/dc-swarm              # experimental, not finished
bin/dcd                   # copy files listed in ./dcd.list from the app volume to ./dcd.<host>
bin/replace-helper        # dev tool: find/replace strings across a directory tree
funcs/global              # sourced by all scripts: loads ~/.dc/etc/config, refreshes dc.yml, usage log
funcs/change_hook         # dc_change: calls MDE_DC_CHANGE_HOOK after changes below ~/dc
funcs/usage_log           # dc-usage.log (dc_log_args, dc_usage_log, function trace)
funcs/status_funcs        # status column/emoji for dc ls and dc ls images
funcs/node_select         # node selection, parallel run, blocks/summary/json/raw for dc exec, get, put
funcs/image_funcs         # image name/tag split (docker rule, registry ports) and local registry check for dc-image
funcs/app_funcs           # dc app <app> new|check|delete
funcs/script_funcs        # helpers for timing/error handling in batch scripts
funcs/backup_funcs        # backup.yml access (paths, plan, pause apps) for dc-backup and config check
funcs/backup_rotate       # snapshot + rotation of one backup dir (local, and sent via ssh for the remote copy)
funcs/bash-completion     # bash completion (dc completion)
helper/install/           # scripts run on new nodes/vservers (docker, dist-upgrade, …)
templates/config          # template for ~/.dc/etc/config
templates/create/         # templates for app, node, vserver and cluster config files
updates/<version>.sh      # one-time migrations, run by dc install
examples/, testing/       # end-to-end test scenarios (KVM, Hetzner Cloud)
AGENTS.md                 # instructions for AI agents (non-interactive recipes, --json), linked to ~/dc/AGENTS.md
```

---

## Development notes

* Migrations for existing installations are kept in `updates/<version>.sh` (template: `updates/example.sh`). `dc install` runs each one once.
* Version numbering `x.y.z` is kept in `VERSION`.
* Since 1.42.0 `~/.dc/logs/dc-usage.log` records all `dc` / `dc-*` calls and which scripts and bash functions are really used, to find unused code (temporary, will be removed again after the cleanup). It is on by default; `DC_USAGE_LOG=0` in `~/.dc/etc/config` turns it off. It is only written if the log directory exists and is rotated to `dc-usage.log.1` above 20 MB. One tab-separated line per entry: `date host cluster pid type name args`:
  * `type` `script`: one line per process at its start, also for internal calls (`name` = script, `args` = arguments, secrets masked as `--secret=KEY=***`). Covers all scripts that source `funcs/global`, plus `dc-install`, `dc-rdc`, `dcd`, `replace-helper`, `dc-ssh-control-reset` and `dc store`. Not logged: `dc-yq` (called very often) and `dc-md-exec` (also shipped standalone).
  * `type` `func`: one line per function and process, when it returns for the first time (`name` = function, `args` = script). Done with a `RETURN` trap and `set -o functrace` in `funcs/global`; the return code of the function is not changed. Scripts must not set their own `RETURN` trap.
* `dc batch run|debug` writes one JSON line at the start, per step and per run to `~/.dc/logs/batch/<name>-trace.jsonl` (no commands, no output).
