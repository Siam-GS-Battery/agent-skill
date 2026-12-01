#!/usr/bin/env bash
# Local health check for an edge server shipping logs + GPU metrics to Grafana Cloud via Alloy.
# Needs no sudo. Exits non-zero if anything that the dashboards depend on is broken.
fail=0
say() { printf '%-34s %s\n' "$1" "$2"; }

dupes=$(grep -E '^(loki|prometheus)\.[a-z_.]+ "[^"]+"' /etc/alloy/config.alloy | sort | uniq -d)
if [ -n "$dupes" ]; then say "config duplicates" "FAIL: $dupes"; fail=1; else say "config duplicates" "ok"; fi

comps=$(curl -s -m 5 localhost:12345/api/v0/web/components | python3 -I -c "
import json,sys
for c in json.load(sys.stdin): print(c.get('localID'), c.get('health',{}).get('state'))")
for want in loki.source.journal.system prometheus.scrape.dcgm prometheus.scrape.mem; do
	state=$(printf '%s\n' "$comps" | awk -v w="$want" '$1==w{print $2}')
	[ "$state" = healthy ] || fail=1
	say "$want" "${state:-MISSING}"
done

m=$(curl -s -m 5 localhost:12345/metrics)
say "config last load ok" "$(printf '%s\n' "$m" | awk '/^alloy_config_last_load_successful/{print $2}')"
say "remote_write samples sent" "$(printf '%s\n' "$m" | awk '/^prometheus_remote_storage_samples_total/{print $2}')"
say "remote_write samples failed" "$(printf '%s\n' "$m" | awk '/^prometheus_remote_storage_samples_failed_total/{print $2}')"
say "loki entries sent" "$(printf '%s\n' "$m" | awk '/^loki_write_sent_entries_total/{s+=$2} END{print s+0}')"

n=$(curl -s -m 3 localhost:9400/metrics | grep -c '^DCGM')
[ "$n" -gt 0 ] || fail=1
say "dcgm-exporter metric lines" "$n"
say "dcgm-exporter container" "$(docker ps --format '{{.Status}}' -f name=dcgm-exporter 2>/dev/null || echo unknown)"
exit $fail
