#!/usr/bin/env python3
"""Show `nemoclaw onboard --events=jsonl` (on stdin) as onboarding steps.

  render-events.py RESULT_FILE [bold green red dim reset]

Writes "<completed|failed|unknown> <sandbox name>" to RESULT_FILE at the end.
Unknown event types and fields are ignored (the event schema is additive).
"""

import json
import os
import select
import sys
import time

TITLES = {
    "preflight": "[1/8] Preflight checks",
    "gateway": "[2/8] Starting the OpenShell gateway",
    "provider_selection": "[3/8] Configuring the inference provider",
    "inference": "[4/8] Setting up inference",
    "sandbox": "[6/8] Creating the sandbox (the first one downloads the agent image: several minutes)",
    "openclaw": "[7/8] Setting up the agent inside the sandbox",
    "policies": "[8/8] Network policy presets",
    "finalizing": "      Finishing",
    "post_verify": "      Checking the sandbox",
}


def main():
    result_file = sys.argv[1]
    bold, green, red, dim, off = (sys.argv[2:7] + [""] * 5)[:5]
    start = step_start = time.time()
    shown = set()
    result = "unknown"
    sandbox = ""
    fd = sys.stdin.fileno()
    pending = b""
    while True:
        ready, _, _ = select.select([fd], [], [], 60)
        if not ready:
            minutes = int(time.time() - step_start) // 60
            print(f"{dim}      still working ({minutes} min on this step){off}", flush=True)
            continue
        # Read the descriptor directly: a buffered readline() could hold
        # several events while select() reports nothing more to read.
        chunk = os.read(fd, 65536)
        if not chunk:
            break
        pending += chunk
        *lines, pending = pending.split(b"\n")
        for line in lines:
            try:
                event = json.loads(line)
            except ValueError:
                continue
            kind = event.get("type", "")
            payload = event.get("payload") or {}
            context = payload.get("context") or {}
            sandbox = context.get("sandboxName") or sandbox
            if kind == "state.entered":
                state = payload.get("state")
                if state in TITLES and state not in shown:
                    shown.add(state)
                    step_start = time.time()
                    print(f"{bold}{TITLES[state]}{off}", flush=True)
                    if state == "inference" and context.get("provider"):
                        model = context.get("model") or "default model"
                        print(f"{dim}      {context['provider']} / {model}{off}", flush=True)
            elif kind in ("state.failed", "onboard.failed"):
                error = payload.get("error")
                message = error.get("message") if isinstance(error, dict) else error
                if message:
                    print(f"{red}      {message}{off}", flush=True)
                result = "failed"
            elif kind == "onboard.completed":
                result = "completed"
    minutes = (time.time() - start) / 60
    colour = green if result == "completed" else dim
    print(f"{colour}      {result}, {minutes:.0f} min{off}", flush=True)
    with open(result_file, "w") as f:
        f.write(f"{result} {sandbox}\n")


if __name__ == "__main__":
    main()
