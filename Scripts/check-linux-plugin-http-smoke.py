#!/usr/bin/env python3
"""Exercise optimized plugin HTTP setup without credentials or external requests."""

import http.client
import json
import os
from pathlib import Path
import socket
import subprocess
import sys
import tempfile
import time


def provider_error(raw, provider):
    rows = json.loads(raw)
    assert len(rows) == 1 and rows[0]["provider"] == provider, rows
    assert rows[0].get("error"), rows
    message = rows[0]["error"]["message"].lower()
    assert any(value in message for value in ("http", "connect", "request failed", "nsurlerrordomain error -1004")), message


def main():
    binary = str(Path(sys.argv[1]).resolve())
    providers = ("huggingface", "openrouter", "zai")
    with tempfile.TemporaryDirectory(prefix="codexbar-plugin-http-") as work:
        config = Path(work) / "config.json"
        config.write_text(json.dumps({"version": 1, "providers": [
            {"id": provider, "enabled": True} for provider in providers
        ]}))
        environment = {
            "PATH": os.defpath, "HOME": work, "CODEXBAR_CONFIG": str(config),
            "HF_TOKEN": "hf_fake_for_reproduction", "OPENROUTER_API_KEY": "sk-or-bogus",
            "Z_AI_API_KEY": "synthetic-zai-token",
            "HTTPS_PROXY": "http://127.0.0.1:1", "https_proxy": "http://127.0.0.1:1",
        }
        for provider in providers:
            result = subprocess.run(
                [binary, "usage", "--provider", provider, "--source", "api", "--json"],
                env=environment, capture_output=True, timeout=90, check=False)
            assert result.returncode == 1, (provider, result.returncode, result.stderr.decode())
            provider_error(result.stdout, provider)
            print(f"{provider}: structured HTTP error, exit 1", flush=True)

        with socket.socket() as reserved:
            reserved.bind(("127.0.0.1", 0))
            port = reserved.getsockname()[1]
        process = subprocess.Popen(
            [binary, "serve", "--port", str(port)], env=environment,
            stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL)
        try:
            for _ in range(300):
                assert process.poll() is None, f"serve exited {process.returncode}"
                connection = http.client.HTTPConnection("127.0.0.1", port, timeout=90)
                try:
                    connection.request("GET", "/health")
                    response = connection.getresponse()
                    response.read()
                    assert response.status == 200, response.status
                    break
                except ConnectionRefusedError:
                    time.sleep(0.1)
                finally:
                    connection.close()
            else:
                raise AssertionError("serve did not start")
            for provider in providers:
                connection = http.client.HTTPConnection("127.0.0.1", port, timeout=90)
                try:
                    connection.request("GET", f"/usage?provider={provider}")
                    response = connection.getresponse()
                    provider_error(response.read(), provider)
                    assert process.poll() is None, f"serve exited {process.returncode}"
                    print(f"serve {provider}: structured HTTP error, process alive", flush=True)
                finally:
                    connection.close()
        finally:
            process.terminate()
            try:
                process.wait(timeout=10)
            except subprocess.TimeoutExpired:
                process.kill()
                process.wait()


if __name__ == "__main__":
    main()
