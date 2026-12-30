#!/usr/bin/env python3
"""
hydrix-dash-graph-history: host-side 2-minute rolling multi-VM history collector
for the QuickShell dashboard (CPU, RAM, and Network Traffic).

Reads /proc/stat, /proc/meminfo, systemd cgroup v2 files (cpu.stat, memory.current)
directly with zero per-tick subprocess forks, and reuses the router stats cache
(/tmp/hydrix-router-all.json) with an AF_VSOCK NET fallback every 5th tick.
"""

from collections import deque
import json
import os
import socket
import subprocess
import sys
import time


def fmt_rate(bps: float) -> str:
    v = max(0.0, float(bps))
    if v >= 1048576:
        val = v / 1048576.0
        return f"{val:.1f}MB/s" if val < 10.0 else f"{int(val)}MB/s"
    if v >= 1024:
        return f"{int(v // 1024)}KB/s"
    return f"{int(v)}B/s"


def fmt_mem(byte_count: float) -> str:
    b = max(0.0, float(byte_count))
    mb = b / 1048576.0
    if mb >= 1024.0:
        return f"{mb / 1024.0:.1f}G"
    return f"{int(round(mb))}M"


def write_frame(path: str, payload: dict) -> None:
    """Atomically replaces path with the frame plus its wall-clock time."""
    tmp = f"{path}.{os.getpid()}.tmp"
    try:
        with open(tmp, "w", encoding="utf-8") as f:
            json.dump(dict(payload, ts=time.time()), f, separators=(",", ":"))
        os.replace(tmp, path)
    except OSError:
        try:
            os.unlink(tmp)
        except OSError:
            pass


def fmt_pct(pct: float) -> str:
    return f"{int(round(max(0.0, pct)))}%"


def read_proc_stat(path: str = "/proc/stat"):
    try:
        with open(path, "r", encoding="utf-8") as f:
            line = f.readline()
    except OSError:
        return None
    parts = line.split()
    if len(parts) < 9 or parts[0] != "cpu":
        return None
    nums = [int(x) for x in parts[1:9]]
    # user, nice, sys, idle, iowait, irq, softirq, steal
    total = sum(nums)
    idle_all = nums[3] + nums[4]
    return total, idle_all


def read_proc_meminfo(path: str = "/proc/meminfo"):
    mem_total = 0
    mem_avail = None
    mem_free = 0
    try:
        with open(path, "r", encoding="utf-8") as f:
            for line in f:
                if line.startswith("MemTotal:"):
                    mem_total = int(line.split()[1]) * 1024
                elif line.startswith("MemAvailable:"):
                    mem_avail = int(line.split()[1]) * 1024
                elif line.startswith("MemFree:"):
                    mem_free = int(line.split()[1]) * 1024
                if mem_total and mem_avail is not None:
                    break
    except (OSError, ValueError):
        return 0, 0
    avail = mem_avail if mem_avail is not None else mem_free
    used = max(0, mem_total - avail)
    return mem_total, used


def read_cgroup_cpu_usec(cg_dir: str):
    try:
        with open(os.path.join(cg_dir, "cpu.stat"), "r", encoding="utf-8") as f:
            for line in f:
                if line.startswith("usage_usec "):
                    return int(line.split()[1])
    except (OSError, ValueError):
        return None
    return None


def read_cgroup_mem_bytes(cg_dir: str):
    """
    Returns non-reclaimable resident bytes for a cgroup (matching host
    MemTotal - MemAvailable): memory.current minus reclaimable host page cache
    (file - shmem) and slab_reclaimable. Keeps QEMU anon + memfd shmem +
    unreclaimable kernel memory. Falls back to memory.current if memory.stat
    is unreadable.
    """
    try:
        with open(os.path.join(cg_dir, "memory.current"), "r", encoding="utf-8") as f:
            cur = int(f.read().strip())
    except (OSError, ValueError):
        return None

    file_b = 0
    shmem_b = 0
    slab_rec_b = 0
    try:
        with open(os.path.join(cg_dir, "memory.stat"), "r", encoding="utf-8") as f:
            for line in f:
                parts = line.split()
                if len(parts) != 2:
                    continue
                k, v = parts[0], parts[1]
                if k == "file":
                    file_b = int(v)
                elif k == "shmem":
                    shmem_b = int(v)
                elif k == "slab_reclaimable":
                    slab_rec_b = int(v)
    except (OSError, ValueError):
        return cur

    reclaimable = max(0, file_b - shmem_b) + slab_rec_b
    return max(0, cur - reclaimable)


def systemd_escape_unit(name: str) -> str:
    # Systemd escapes '-' as '\x2d' in cgroup unit directories when needed.
    return name.replace("-", "\\x2d")


class CgroupResolver:
    """Resolves and caches cgroup v2 directories for running microvm@<vm>.service units."""

    def __init__(
        self,
        registry_path: str = "/etc/hydrix/vm-registry.json",
        vms_dir: str = "/var/lib/microvms",
        cgroup_root: str = "/sys/fs/cgroup",
    ):
        self.registry_path = registry_path
        self.vms_dir = vms_dir
        self.cgroup_root = cgroup_root
        self._reg_mtime = -1.0
        self._vm_map = {}  # vmName -> key
        self._cg_cache = {}  # vmName -> cgroup abs path
        self.known_vms = set()  # all registry VM keys
        self.booted_vms = set()  # registry VM keys with /var/lib/microvms/<vm>/booted

    def _reload_registry(self):
        try:
            st = os.stat(self.registry_path)
        except OSError:
            self._vm_map = {}
            self.known_vms = set()
            self._reg_mtime = -1.0
            return
        if st.st_mtime == self._reg_mtime:
            return
        try:
            with open(self.registry_path, "r", encoding="utf-8") as f:
                reg = json.load(f)
            mapping = {}
            for key, entry in reg.items():
                if isinstance(entry, dict) and entry.get("vmName"):
                    mapping[entry["vmName"]] = key
            self._vm_map = mapping
            self.known_vms = set(mapping.values())
            self._reg_mtime = st.st_mtime
        except (OSError, ValueError, TypeError):
            pass

    def _find_cgroup(self, vm_name: str):
        cached = self._cg_cache.get(vm_name)
        if cached and os.path.isfile(os.path.join(cached, "cpu.stat")):
            return cached

        slice_dir = os.path.join(
            self.cgroup_root, "system.slice", "system-microvm.slice"
        )
        candidates = [
            os.path.join(slice_dir, f"microvm@{vm_name}.service"),
            os.path.join(slice_dir, f"microvm@{systemd_escape_unit(vm_name)}.service"),
        ]
        for cand in candidates:
            if os.path.isfile(os.path.join(cand, "cpu.stat")):
                self._cg_cache[vm_name] = cand
                return cand

        # One-time fallback via systemctl show for non-standard slice layouts.
        try:
            out = subprocess.check_output(
                [
                    "systemctl",
                    "show",
                    f"microvm@{vm_name}.service",
                    "-p",
                    "ControlGroup",
                    "--value",
                ],
                stderr=subprocess.DEVNULL,
                text=True,
                timeout=1.5,
            ).strip()
            if out:
                cand = os.path.join(self.cgroup_root, out.lstrip("/"))
                if os.path.isfile(os.path.join(cand, "cpu.stat")):
                    self._cg_cache[vm_name] = cand
                    return cand
        except (OSError, subprocess.SubprocessError):
            pass

        self._cg_cache.pop(vm_name, None)
        return None

    def sample_running_vms(self):
        """Returns {vm_key: (cpu_usec_or_None, mem_bytes_or_None)} for booted VMs."""
        self._reload_registry()
        out = {}
        active_vm_names = set()
        booted_keys = set()
        for vm_name, key in self._vm_map.items():
            booted = os.path.join(self.vms_dir, vm_name, "booted")
            if not os.path.islink(booted):
                self._cg_cache.pop(vm_name, None)
                continue
            active_vm_names.add(vm_name)
            booted_keys.add(key)
            cg = self._find_cgroup(vm_name)
            if not cg:
                continue
            cpu_us = read_cgroup_cpu_usec(cg)
            mem_b = read_cgroup_mem_bytes(cg)
            if cpu_us is not None or mem_b is not None:
                out[key] = (cpu_us, mem_b)
        self.booted_vms = booted_keys
        for dead in list(self._cg_cache.keys()):
            if dead not in active_vm_names:
                self._cg_cache.pop(dead, None)
        return out


def fetch_router_net(cache_path: str, router_cid: int = 200, router_port: int = 14506):
    """Returns raw router net object {"wan": ..., "vms": [{"vm","rx","tx"}]} or None."""
    now = time.time()
    try:
        st = os.stat(cache_path)
        if now - st.st_mtime < 15.0:
            with open(cache_path, "r", encoding="utf-8") as f:
                data = json.load(f)
            if isinstance(data, dict) and isinstance(data.get("net"), dict):
                return data["net"]
    except (OSError, ValueError, TypeError):
        pass

    # Fallback: query NET directly over AF_VSOCK (zero subprocess forks).
    if hasattr(socket, "AF_VSOCK"):
        s = None
        try:
            s = socket.socket(socket.AF_VSOCK, socket.SOCK_STREAM)
            s.settimeout(3.0)
            s.connect((router_cid, router_port))
            s.sendall(b"NET\n")
            chunks = []
            while True:
                buf = s.recv(8192)
                if not buf:
                    break
                chunks.append(buf)
            raw = b"".join(chunks).decode("utf-8", errors="ignore").strip()
            if raw:
                data = json.loads(raw)
                if isinstance(data, dict):
                    return data
        except (OSError, ValueError, TypeError):
            pass
        finally:
            if s is not None:
                try:
                    s.close()
                except OSError:
                    pass
    return None


class GraphHistoryTracker:
    """Maintains rolling 2-minute multi-VM histories for CPU, RAM, and Traffic."""

    def __init__(
        self,
        samples: int = 60,
        graph_height: int = 72,
        nproc: int = 1,
        cpu_thresh_pct: float = 2.0,
        ram_thresh_mb: int = 256,
        net_thresh_bytes: int = 1024,
        tap_map: dict = None,
    ):
        self.samples = max(2, int(samples))
        self.graph_height = max(10, int(graph_height))
        self.nproc = max(1, int(nproc))
        self.cpu_thresh_pct = max(0.0, float(cpu_thresh_pct))
        self.ram_thresh_bytes = max(0, int(ram_thresh_mb)) * 1048576
        self.net_thresh_bytes = max(0, int(net_thresh_bytes))
        self.tap_map = dict(tap_map or {})

        self._prev_stat = None
        self._prev_ts = None
        self._prev_vm_cpu = {}  # key -> cpu_usec

        # Rolling deques of raw values (padded on left with 0 when emitted)
        self.cpu_hist = {}  # key -> deque[float] (% of total host CPU)
        self.ram_hist = {}  # key -> deque[int]   (bytes)
        self.net_hist = {}  # key -> deque[int]   (bytes/s)
        self.cpu_total_hist = deque(maxlen=self.samples)
        self.ram_total_hist = deque(maxlen=self.samples)

        self._last_net_rates = {}  # key -> bytes/s

    def _push_map(self, store: dict, current_values: dict):
        keys = set(store.keys()) | set(current_values.keys())
        for k in keys:
            dq = store.get(k)
            if dq is None:
                dq = deque(maxlen=self.samples)
                store[k] = dq
            dq.append(current_values.get(k, 0))
            if k not in current_values and max(dq) <= 0:
                del store[k]

    def _pad(self, dq: deque):
        vals = list(dq)
        if len(vals) < self.samples:
            return [0] * (self.samples - len(vals)) + vals
        return vals[-self.samples :]

    def _normalize(self, dq: deque, scale: float):
        padded = self._pad(dq)
        h = self.graph_height
        if scale <= 0:
            return [0] * self.samples
        return [max(0, min(h, int(round(v * h / scale)))) for v in padded]

    def _build_series(
        self,
        store: dict,
        threshold: float,
        scale_floor: float,
        scale_cap: float,
        fmt_fn,
        always_include=("host",),
    ):
        selected = []
        max_peak = 0.0
        for key, dq in store.items():
            if not dq:
                continue
            peak = max(dq)
            if key not in always_include and peak < threshold:
                continue
            if peak > max_peak:
                max_peak = peak
            selected.append((key, peak, dq))

        scale = max(scale_floor, max_peak)
        if scale_cap is not None and scale_cap > 0:
            scale = min(scale, scale_cap)

        # Draw larger-peak series first (underneath) so smaller lines sit visibly on top.
        selected.sort(key=lambda item: (-item[1], item[0] != "host", item[0]))

        h = self.graph_height
        out = []
        for key, _peak, dq in selected:
            padded = self._pad(dq)
            if scale > 0:
                pts = [
                    max(0, min(h, int(round(v * h / scale))))
                    for v in padded
                ]
            else:
                pts = [0] * self.samples
            out.append(
                {
                    "id": key,
                    "cur_fmt": fmt_fn(padded[-1]),
                    "values": pts,
                }
            )
        return out, scale

    def update_net(self, router_net):
        """Updates cached per-VM network rates from router NET JSON."""
        rates = {}
        if isinstance(router_net, dict):
            for entry in router_net.get("vms") or []:
                if not isinstance(entry, dict):
                    continue
                raw_name = str(entry.get("vm") or "")
                if not raw_name:
                    continue
                key = self.tap_map.get(raw_name, raw_name)
                rx = max(0, int(entry.get("rx") or 0))
                tx = max(0, int(entry.get("tx") or 0))
                rates[key] = rates.get(key, 0) + rx + tx
        self._last_net_rates = rates

    def step(
        self,
        now_ts: float,
        proc_stat,
        meminfo,
        vm_samples: dict,
        router_net=None,
        has_net_update: bool = False,
        known_vms=None,
        booted_vms=None,
    ):
        """
        Records one sample tick. Returns JSON-serializable dict, or None on the
        very first priming sample before CPU deltas exist.
        """
        if has_net_update:
            self.update_net(router_net)

        if proc_stat is None:
            return None

        total, idle_all = proc_stat
        if self._prev_stat is None or self._prev_ts is None:
            self._prev_stat = (total, idle_all)
            self._prev_ts = now_ts
            self._prev_vm_cpu = {
                k: v[0] for k, v in vm_samples.items() if v[0] is not None
            }
            return None

        prev_total, prev_idle = self._prev_stat
        dt_ticks = total - prev_total
        dt_sec = now_ts - self._prev_ts

        if dt_ticks > 0:
            busy_ticks = max(0, dt_ticks - (idle_all - prev_idle))
            total_cpu_pct = max(0.0, min(100.0, 100.0 * busy_ticks / dt_ticks))
        else:
            total_cpu_pct = 0.0

        vm_cpu_cur = {}
        vm_ram_cur = {}
        next_prev_vm_cpu = {}

        for key, (cpu_us, mem_b) in vm_samples.items():
            if cpu_us is not None:
                next_prev_vm_cpu[key] = cpu_us
                prev_us = self._prev_vm_cpu.get(key)
                if prev_us is not None and dt_sec > 0 and cpu_us >= prev_us:
                    pct = (cpu_us - prev_us) / (dt_sec * 1e6 * self.nproc) * 100.0
                    vm_cpu_cur[key] = max(0.0, min(100.0, pct))
                else:
                    vm_cpu_cur[key] = 0.0
            if mem_b is not None:
                vm_ram_cur[key] = max(0, int(mem_b))

        self._prev_stat = (total, idle_all)
        self._prev_ts = now_ts
        self._prev_vm_cpu = next_prev_vm_cpu

        # Non-VM host CPU & RAM
        sum_vm_cpu = sum(vm_cpu_cur.values())
        host_cpu_pct = max(0.0, total_cpu_pct - sum_vm_cpu)
        cpu_cur = dict(vm_cpu_cur)
        cpu_cur["host"] = host_cpu_pct

        ram_total_b, ram_used_b = meminfo
        sum_vm_ram = sum(vm_ram_cur.values())
        host_ram_b = max(0, ram_used_b - sum_vm_ram)
        ram_cur = dict(vm_ram_cur)
        ram_cur["host"] = host_ram_b

        self._push_map(self.cpu_hist, cpu_cur)
        self._push_map(self.ram_hist, ram_cur)
        self._push_map(self.net_hist, self._last_net_rates)

        # Drop stopped microVMs immediately so shut-down VMs disappear from all graphs
        # rather than lingering with trailing zeros for the 2-minute window.
        active_vms = set(booted_vms) if booted_vms is not None else set(vm_samples.keys())
        stopped_vms = set()
        for k in list(self.cpu_hist.keys()):
            if k != "host" and k not in active_vms:
                del self.cpu_hist[k]
                stopped_vms.add(k)
        for k in list(self.ram_hist.keys()):
            if k != "host" and k not in active_vms:
                del self.ram_hist[k]
                stopped_vms.add(k)
        if known_vms is not None:
            stopped_vms |= set(known_vms) - active_vms
        for k in stopped_vms:
            self.net_hist.pop(k, None)
            self._last_net_rates.pop(k, None)

        self.cpu_total_hist.append(total_cpu_pct)
        self.ram_total_hist.append(ram_used_b)

        cpu_total_peak = max(self.cpu_total_hist) if self.cpu_total_hist else 0.0
        cpu_series, cpu_scale = self._build_series(
            self.cpu_hist,
            threshold=self.cpu_thresh_pct,
            scale_floor=max(20.0, cpu_total_peak),
            scale_cap=100.0,
            fmt_fn=fmt_pct,
            always_include=("host",),
        )
        # Scale RAM to total host memory so each series shows its true % of total RAM
        # instead of pinning the largest steady VM across the top of the graph.
        ram_scale_fixed = ram_total_b if ram_total_b > 0 else 2 * 1073741824
        ram_series, ram_scale = self._build_series(
            self.ram_hist,
            threshold=self.ram_thresh_bytes,
            scale_floor=ram_scale_fixed,
            scale_cap=ram_scale_fixed,
            fmt_fn=fmt_mem,
            always_include=("host",),
        )
        net_series, net_scale = self._build_series(
            self.net_hist,
            threshold=self.net_thresh_bytes,
            scale_floor=max(1024.0, float(self.net_thresh_bytes)),
            scale_cap=None,
            fmt_fn=fmt_rate,
            always_include=(),
        )

        # Peak display for net: 0B/s when no series exceeds threshold.
        net_peak_raw = max((max(dq) for dq in self.net_hist.values() if dq), default=0)
        net_peak_str = fmt_rate(net_scale if net_series else net_peak_raw)

        ram_pct = int(round(100.0 * ram_used_b / ram_total_b)) if ram_total_b > 0 else 0

        return {
            "cpu_avg": int(round(total_cpu_pct)),
            "host_cpu_fmt": fmt_pct(host_cpu_pct),
            "cpu_peak_fmt": fmt_pct(cpu_scale),
            "cpu_total": self._normalize(self.cpu_total_hist, cpu_scale),
            "cpu_series": cpu_series,
            "ram_used_fmt": fmt_mem(ram_used_b),
            "ram_total_fmt": fmt_mem(ram_total_b),
            "ram_pct": ram_pct,
            "ram_host_fmt": fmt_mem(host_ram_b),
            "ram_peak_fmt": fmt_mem(ram_scale),
            "ram_total": self._normalize(self.ram_total_hist, ram_scale),
            "ram_series": ram_series,
            "net_peak": net_peak_str,
            "net_series": net_series,
        }


def main():
    samples = int(os.environ.get("HYDRIX_GRAPH_SAMPLES", "60"))
    graph_height = int(os.environ.get("HYDRIX_GRAPH_HEIGHT", "72"))
    step_sec = float(os.environ.get("HYDRIX_GRAPH_STEP", "2"))
    cpu_thresh = float(os.environ.get("HYDRIX_CPU_THRESH", "2.0"))
    ram_thresh_mb = int(os.environ.get("HYDRIX_RAM_THRESH_MB", "256"))
    net_thresh_b = int(os.environ.get("HYDRIX_NET_THRESH_B", "1024"))
    router_cache = os.environ.get("HYDRIX_ROUTER_CACHE", "/tmp/hydrix-router-all.json")
    registry_path = os.environ.get("HYDRIX_VM_REGISTRY", "/etc/hydrix/vm-registry.json")
    out_path = os.environ.get("HYDRIX_GRAPH_OUT", "")

    tap_map = {}
    raw_tap = os.environ.get("HYDRIX_TAP_MAP", "")
    if raw_tap:
        try:
            tap_map = json.loads(raw_tap)
        except ValueError:
            tap_map = {}

    resolver = CgroupResolver(registry_path=registry_path)
    tracker = GraphHistoryTracker(
        samples=samples,
        graph_height=graph_height,
        nproc=os.cpu_count() or 1,
        cpu_thresh_pct=cpu_thresh,
        ram_thresh_mb=ram_thresh_mb,
        net_thresh_bytes=net_thresh_b,
        tap_map=tap_map,
    )

    # Prime baseline counters immediately, then emit the first live frame after 0.5s.
    tracker.step(
        time.monotonic(),
        read_proc_stat(),
        read_proc_meminfo(),
        resolver.sample_running_vms(),
        router_net=fetch_router_net(router_cache),
        has_net_update=True,
        known_vms=resolver.known_vms,
        booted_vms=resolver.booted_vms,
    )
    time.sleep(min(0.5, step_sec))

    tick = 0
    while True:
        has_net = (tick % 5) == 0
        rnet = fetch_router_net(router_cache) if has_net else None
        vm_samples = resolver.sample_running_vms()
        payload = tracker.step(
            time.monotonic(),
            read_proc_stat(),
            read_proc_meminfo(),
            vm_samples,
            router_net=rnet,
            has_net_update=has_net,
            known_vms=resolver.known_vms,
            booted_vms=resolver.booted_vms,
        )
        tick += 1
        if payload is not None:
            if out_path:
                write_frame(out_path, payload)
            try:
                sys.stdout.write(json.dumps(payload, separators=(",", ":")) + "\n")
                sys.stdout.flush()
            except BrokenPipeError:
                return
        time.sleep(step_sec)


if __name__ == "__main__":
    main()
