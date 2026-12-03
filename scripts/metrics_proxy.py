#!/usr/bin/env python3
"""metrics_proxy.py: Prometheus metrics endpoint for openset-llm.

Runs alongside llama-server, proxies HTTP requests to it, and exposes
/metrics in Prometheus text format on a separate port.

Usage:
    python3 scripts/metrics_proxy.py [--backend http://127.0.0.1:8080] [--listen 127.0.0.1:9090]

Exposed metrics:
    openset_llm_requests_total{counter, endpoint, method, status}
    openset_llm_request_duration_seconds{histogram, endpoint}
    openset_llm_tokens_generated_total{counter}
    openset_llm_tokens_prompt_total{counter}
    openset_llm_uptime_seconds{gauge}
    openset_llm_up{gauge}                          # 1 if backend is reachable

No external dependencies: pure Python standard library.
"""

import argparse
import http.server
import json
import re
import socketserver
import threading
import time
import urllib.error
import urllib.request
from collections import defaultdict
from urllib.parse import urlparse

# ---------------------------------------------------------------- metrics store

_METRICS_LOCK = threading.Lock()
_REQUESTS_TOTAL = defaultdict(int)      # (endpoint, method, status) -> count
_REQUEST_DURATIONS = defaultdict(list)  # endpoint -> list of seconds
_TOKENS_GENERATED = 0
_TOKENS_PROMPT = 0
_START_TIME = time.time()


def _observe_request(endpoint, method, status, duration):
    with _METRICS_LOCK:
        _REQUESTS_TOTAL[(endpoint, method, status)] += 1
        _REQUEST_DURATIONS[endpoint].append(duration)


def _add_tokens(generated, prompt):
    global _TOKENS_GENERATED, _TOKENS_PROMPT
    with _METRICS_LOCK:
        _TOKENS_GENERATED += generated
        _TOKENS_PROMPT += prompt


def _snapshot():
    with _METRICS_LOCK:
        requests_total = dict(_REQUESTS_TOTAL)
        durations = {k: list(v) for k, v in _REQUEST_DURATIONS.items()}
        tokens_generated = _TOKENS_GENERATED
        tokens_prompt = _TOKENS_PROMPT
    uptime = time.time() - _START_TIME
    return requests_total, durations, tokens_generated, tokens_prompt, uptime


# ---------------------------------------------------------------- helpers

_ENDPOINT_RE = re.compile(r"^/(?:v1/(models|chat/completions)|health|metrics)(?:/|$|$)")
_HEALTH = "health"
_MODELS = "models"
_CHAT = "chat/completions"
_OTHER = "other"


def _endpoint_of(path):
    m = _ENDPOINT_RE.match(path)
    if not m:
        return _OTHER
    first = m.group(1)
    if first == "health":
        return _HEALTH
    if first == "models":
        return _MODELS
    if first == "chat/completions":
        return _CHAT
    if first == "metrics":
        return "metrics"
    return _OTHER


def _status_bucket(status):
    s = str(status)
    if s.startswith("2"):
        return "2xx"
    if s.startswith("4"):
        return "4xx"
    if s.startswith("5"):
        return "5xx"
    return s


def _prom_histogram(name, durations, buckets=None):
    if buckets is None:
        buckets = [0.005, 0.01, 0.025, 0.05, 0.1, 0.25, 0.5, 1, 2.5, 5, 10]
    counts = [0] * len(buckets)
    total = 0
    sum_d = 0.0
    for d in durations:
        total += 1
        sum_d += d
        for i, b in enumerate(buckets):
            if d <= b:
                counts[i] += 1
    lines = []
    for i, b in enumerate(buckets):
        le = sum(counts[: i + 1])
        lines.append(f'{name}_bucket{{le="{b}"}} {le}')
    lines.append(f'{name}_bucket{{le="+Inf"}} {total}')
    lines.append(f'{name}_count {total}')
    lines.append(f'{name}_sum {sum_d}')
    return "\n".join(lines)


def _format_metrics(backend_up):
    requests_total, durations, tokens_generated, tokens_prompt, uptime = _snapshot()
    lines = []

    # requests total
    for (endpoint, method, status), count in sorted(requests_total.items()):
        lines.append(
            f'openset_llm_requests_total{{endpoint="{endpoint}",method="{method}",status="{_status_bucket(status)}"}} {count}'
        )

    # request duration histogram
    for endpoint in sorted(set(e for e, _, _ in requests_total.keys())):
        d = durations.get(endpoint, [])
        if d:
            lines.append(f'# HELP openset_llm_request_duration_seconds Request latency for {endpoint}')
            lines.append(f'# TYPE openset_llm_request_duration_seconds histogram')
            lines.append(_prom_histogram("openset_llm_request_duration_seconds", d))
            lines.append("")

    # tokens
    lines.append(f'# HELP openset_llm_tokens_generated_total Total generated (completion) tokens')
    lines.append(f'# TYPE openset_llm_tokens_generated_total counter')
    lines.append(f'openset_llm_tokens_generated_total {tokens_generated}')
    lines.append(f'# HELP openset_llm_tokens_prompt_total Total prompt tokens read')
    lines.append(f'# TYPE openset_llm_tokens_prompt_total counter')
    lines.append(f'openset_llm_tokens_prompt_total {tokens_prompt}')

    # uptime
    lines.append(f'# HELP openset_llm_uptime_seconds Seconds since the metrics proxy started')
    lines.append(f'# TYPE openset_llm_uptime_seconds gauge')
    lines.append(f'openset_llm_uptime_seconds {uptime:.3f}')

    # up
    lines.append(f'# HELP openset_llm_up Whether the backend llama-server is reachable')
    lines.append(f'# TYPE openset_llm_up gauge')
    lines.append(f'openset_llm_up {1 if backend_up else 0}')

    return "\n".join(lines) + "\n"


# ---------------------------------------------------------------- HTTP proxy

class _Handler(http.server.BaseHTTPRequestHandler):
    server_version = "openset-llm-metrics/0.1"

    def log_message(self, format, *args):
        return  # silence default stderr logging

    def _proxy(self, method, path):
        backend = self.server.backend_url
        url = backend + path
        body = None
        content_length = self.headers.get("Content-Length")
        if content_length:
            body = self.rfile.read(int(content_length))

        start = time.time()
        resp = None
        status = 502
        try:
            req = urllib.request.Request(url, data=body, method=method)
            for k, v in self.headers.items():
                if k.lower() not in ("host", "connection", "transfer-encoding"):
                    req.add_header(k, v)
            with urllib.request.urlopen(req, timeout=30) as r:
                resp_body = r.read()
                status = r.status
                resp_headers = r.headers
                self.server.backend_up = True
        except (urllib.error.HTTPError, urllib.error.URLError, OSError) as exc:
            resp_body = b""
            status = getattr(exc, "code", 502)
            resp_headers = {}
            self.server.backend_up = False
        duration = time.time() - start

        endpoint = _endpoint_of(path)
        _observe_request(endpoint, method, status, duration)

        # Count tokens from chat/completions responses
        if endpoint == _CHAT and method == "POST" and status == 200:
            try:
                data = json.loads(resp_body)
                usage = data.get("usage", {})
                _add_tokens(int(usage.get("completion_tokens", 0)), int(usage.get("prompt_tokens", 0)))
            except (json.JSONDecodeError, ValueError, TypeError, AttributeError):
                pass

        self.send_response(status)
        self.send_header("Content-Type", "application/json")
        self.send_header("Content-Length", str(len(resp_body)))
        self.end_headers()
        self.wfile.write(resp_body)

    def do_GET(self):
        parsed = urlparse(self.path)
        if parsed.path == "/metrics":
            body = _format_metrics(self.server.backend_up).encode()
            self.send_response(200)
            self.send_header("Content-Type", "text/plain; version=0.0.4; charset=utf-8")
            self.send_header("Content-Length", str(len(body)))
            self.end_headers()
            self.wfile.write(body)
            return
        self._proxy("GET", parsed.path)

    def do_POST(self):
        parsed = urlparse(self.path)
        self._proxy("POST", parsed.path)

    def do_PUT(self):
        parsed = urlparse(self.path)
        self._proxy("PUT", parsed.path)

    def do_DELETE(self):
        parsed = urlparse(self.path)
        self._proxy("DELETE", parsed.path)


class _MetricsServer(socketserver.ThreadingMixIn, http.server.HTTPServer):
    daemon_threads = True
    allow_reuse_address = True

    def __init__(self, listen_addr, backend_url):
        self.backend_url = backend_url
        self.backend_up = False
        self._shutdown = False
        super().__init__(listen_addr, _Handler)


def _check_backend(backend_url):
    try:
        req = urllib.request.Request(backend_url + "/health", method="GET")
        with urllib.request.urlopen(req, timeout=3) as resp:
            return resp.status == 200
    except Exception:
        return False


def _backend_monitor(server, backend_url, interval=5):
    while not server._shutdown:
        server.backend_up = _check_backend(backend_url)
        time.sleep(interval)


def main():
    parser = argparse.ArgumentParser(description="Prometheus metrics proxy for openset-llm llama-server")
    parser.add_argument("--backend", default="http://127.0.0.1:8080", help="llama-server base URL")
    parser.add_argument("--listen", default="127.0.0.1:9090", help="listen address:port for /metrics")
    args = parser.parse_args()

    host, port_str = args.listen.rsplit(":", 1)
    port = int(port_str)

    httpd = _MetricsServer((host, port), args.backend)

    # start backend reachability monitor
    monitor = threading.Thread(target=_backend_monitor, args=(httpd, args.backend), daemon=True)
    monitor.start()

    print(f"metrics proxy listening on http://{args.listen} -> backend {args.backend}", flush=True)
    try:
        httpd.serve_forever()
    except KeyboardInterrupt:
        pass
    finally:
        httpd._shutdown = True
        httpd.server_close()


if __name__ == "__main__":
    main()
