---
name: grafana-edge-server
description: Onboard and monitor GS Battery edge/GPU servers (NVIDIA GB10 / DGX Spark and other NVIDIA hosts) in Grafana Cloud with Grafana Alloy - systemd journal logs to Loki, GPU metrics from dcgm-exporter and RAM to Prometheus, and the shared fleet dashboards. Use when the user asks to add a new edge server to Grafana, monitor a GPU server, set up Alloy or dcgm-exporter, check whether data reaches the dashboard, or create/extend a Grafana dashboard for edge servers ("เพิ่มเครื่องเข้า Grafana", "monitor edge server", "ทำ dashboard GPU", "เช็กข้อมูลขึ้น dashboard").
---

# Grafana for edge servers

One Grafana Cloud stack, many edge servers. Every host runs Alloy and sends the same
labels, so the two fleet dashboards pick up a new host automatically. Onboarding a host
means making it send data; it does not mean building a new dashboard.

## What exists

| Thing | Value |
|---|---|
| Grafana stack | the stack the Grafana Cloud connector is logged in to |
| Loki datasource uid | `grafanacloud-logs` |
| Prometheus datasource uid | `grafanacloud-prom` |
| Logs dashboard | uid `server-logs-journal` - variables Host, Unit, Search |
| GPU dashboard | uid `gpu-dcgm` - variable Host; overview table plus one series per host and GPU |

## Target servers

Add a row when a host is onboarded. `Host` is the value of the `host` / `instance` labels.

| Host | Hardware | Arch | OS | NVIDIA driver | Onboarded |
|---|---|---|---|---|---|
| `gx10-883a` | NVIDIA GB10 (DGX Spark class, unified memory) | aarch64 | Ubuntu 24.04 | 580.173.02 | 2026-12-01 |

Label contract the dashboards rely on:

- Logs: `job="systemd-journal"`, `host=<hostname>`, `unit`, `level`, `transport`
- Metrics: `instance=<hostname>` on both `DCGM_*` and `node_memory_*`

`host` and `instance` both come from Alloy's `constants.hostname`. The GPU dashboard's log
panel joins on that, so never set them by hand to different values.

## Onboard a new host

1. **Alloy installed and connected.** `/etc/alloy/config.alloy` must already hold the
   `prometheus.remote_write "metrics_service"` and `loki.write "grafana_cloud_loki"` blocks
   from the Grafana Cloud installer. If not, the user installs Alloy from the Grafana Cloud
   "Add new connection" page first; credentials stay in `GCLOUD_RW_API_KEY`, never in a file
   you write.

2. **Start dcgm-exporter** (needs the `docker` group, no sudo):

   ```bash
   docker run -d --name dcgm-exporter --restart unless-stopped --gpus all --cap-add SYS_ADMIN \
     -p 127.0.0.1:9400:9400 nvcr.io/nvidia/k8s/dcgm-exporter:4.2.3-4.1.3-ubuntu22.04
   ```

   Keep the port bound to `127.0.0.1`. Confirm with `curl -s localhost:9400/metrics | grep -c '^DCGM'`.

3. **Append the Alloy snippet** `assets/edge.alloy` (journal logs, DCGM scrape, meminfo).
   Editing the config needs sudo, which Claude usually does not have - hand the user the
   command. Guard it so it cannot be appended twice:

   ```bash
   grep -q 'prometheus.scrape "dcgm"' /etc/alloy/config.alloy || \
     sudo tee -a /etc/alloy/config.alloy < ~/.claude/skills/grafana-edge-server/assets/edge.alloy >/dev/null
   sudo systemctl reload alloy
   ```

   If the host already has the journal blocks, append only the part of the snippet from the
   `GPU metrics` comment down. Before handing over any config, validate the combined file:
   `cat /etc/alloy/config.alloy <snippet> > /tmp/x.alloy && alloy fmt /tmp/x.alloy`.

4. **Verify locally:** `bash ~/.claude/skills/grafana-edge-server/scripts/verify.sh`

5. **Verify in Grafana Cloud** - query the datasources, do not trust the local counters alone:
   - Prometheus: `max by (instance, __name__) ({__name__=~"DCGM_FI_DEV_(GPU_UTIL|GPU_TEMP|POWER_USAGE|SM_CLOCK|XID_ERRORS)|node_memory_Mem(Total|Available)_bytes", instance="<host>"})`
   - Loki: `sum(count_over_time({job="systemd-journal", host="<host>"}[15m]))`

   Report what the queries returned. A saved dashboard is not proof that panels render;
   say so unless someone looked at the page.

## Known traps

- **Duplicate blocks.** Running the append twice leaves two `prometheus.scrape "dcgm"` blocks.
  Alloy keeps running on the old config, so everything looks healthy until the next reload
  or reboot, when it refuses to load. `verify.sh` checks for this.
- **Journal only for system logs.** On Ubuntu `/var/log/syslog`, `auth.log` and `kern.log` are
  rsyslog copies of the journal; tailing them too ingests every line twice. Add
  `loki.source.file` only for apps that write their own log files.
- **`alloy fmt` checks syntax only.** It passes a file with duplicate component names.
- **GB10 / DGX Spark has unified memory.** `nvidia-smi` and DCGM return N/A for VRAM
  (`DCGM_FI_DEV_FB_*`), fan speed, memory clock and ECC. Use system RAM for memory, and tell
  the user which requested fields the hardware does not report rather than leaving a blank panel
  unexplained. Check any new model with:
  `nvidia-smi --query-gpu=utilization.gpu,memory.used,temperature.gpu,fan.speed,clocks.sm,clocks.mem,power.draw,ecc.errors.uncorrected.volatile.total --format=csv`
- **Profiling metrics (`DCGM_FI_PROF_*`)** are skipped on GB10; do not build panels on them.
- **XID value** is the last XID code, 0 meaning none - it is not a count.

## Dashboard conventions

The user set these; follow them for any new or changed panel.

- **Fleet first.** Every query filters `instance=~"${instance:regex}"` (or `host=~"${host:regex}"`
  for Loki) and groups `by (instance, gpu)`. Never build a panel that shows one hard-coded host.
- **No single-value gauges or stats for per-host metrics.** Use a table with one row per
  host/GPU for current values, and time series with one line per host/GPU for history.
- **Colours: green gradient, yellow, red.** Thresholds in use:

  | Metric | Yellow | Red |
  |---|---|---|
  | GPU util, RAM, VRAM (%) | 75 | 90 |
  | GPU temperature (C) | 70 | 85 |
  | XID | - | 1 |
  | Log errors (count in range) | 1 | 10 |
  | Log warnings (count in range) | 1 | 100 |

  Time series use `color.mode: thresholds` with `custom.gradientMode: scheme`; metrics with no
  good/bad level (power, clock) use `continuous-greens`. Log levels: debug/info/notice in
  shades of green, warning yellow, error red, crit/alert/emerg dark red.
- These thresholds are defaults, not vendor limits. Say so when reporting them.

## Editing the dashboards

- Read the current dashboard by uid before changing it; patch operations for small edits,
  full JSON only for a redesign.
- Both dashboards are stored in the v2 schema (`elements` + `layout`). A new v2 dashboard
  needs a top-level `uid`, or the save fails with `metadata.name: Required value`.
  Replacing an existing one needs `overwrite: true`.
- Multi-value variables go into queries as `${var:regex}` with `allValue: ".*"`.
- Stat/table values over the dashboard range use instant queries with `[$__range]`;
  append `or vector(0)` to counts so an empty result shows 0 and not "No data".
- For a table built from several instant queries, give every query the same `by (...)`
  labels, then `merge` and `organize`. To attach a per-host metric to per-GPU rows:
  `max by (instance, gpu, modelName) (DCGM_FI_DEV_GPU_TEMP * 0) + on (instance) group_left () (<per-host expr>)`.

## Not covered yet

Alert rules, and CPU/disk/network panels. The meminfo exporter in `assets/edge.alloy`
keeps four memory series only; remove `set_collectors` and the `keep` rule to get the full
node_exporter set when those panels are wanted.
