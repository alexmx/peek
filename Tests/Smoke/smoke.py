#!/usr/bin/env python3
"""Smoke scenarios for `peek run`, the `peek_run` MCP tool and activation, against a real app.

Builds peek, SmokeApp (a small app whose buttons set up each scenario) and PanelApp (a
menu-bar app with a panel that takes the keyboard), then runs every scenario
through the CLI or the MCP server against a fresh copy of the app, and prints PASS or FAIL for each. Exits 1 if any fails.

Needs Accessibility and Screen Recording permission for the terminal, and a logged-in
screen. It takes over the mouse and keyboard for a minute or two: don't type
meanwhile. Keystrokes go only to those apps, which have no menus, and a run stops if it can't
bring SmokeApp to the front.

Usage: Tests/Smoke/smoke.py [--peek PATH] [scenario ...]
"""

import argparse
import json
import os
import shutil
import signal
import subprocess
import sys
import tempfile
import time
import traceback

ROOT = os.path.dirname(os.path.dirname(os.path.dirname(os.path.abspath(__file__))))
SCREENSHOTS = "/tmp/peek"


class Smoke:
    """Builds the app and peek, launches the app, and runs peek against it."""

    def __init__(self, peek):
        self.work = tempfile.mkdtemp(prefix="peek-smoke-")
        self.peek = peek
        self.pids = []
        self.bundle = os.path.join(self.work, "SmokeApp.app")
        self.panel_bundle = os.path.join(self.work, "PanelApp.app")

    def build(self):
        if self.peek is None:
            run_or_explain(["swift", "build"], cwd=ROOT)
            self.peek = os.path.join(ROOT, ".build", "debug", "peek")
        self.bundle_app("SmokeApp", self.bundle)
        self.bundle_app("PanelApp", self.panel_bundle)

    def bundle_app(self, name, bundle):
        binary = os.path.join(bundle, "Contents", "MacOS")
        os.makedirs(binary)
        run_or_explain(["swiftc", "-O", os.path.join(ROOT, "Tests", "Smoke", name + ".swift"), "-o",
                        os.path.join(binary, name)])
        with open(os.path.join(bundle, "Contents", "Info.plist"), "w") as plist:
            plist.write(
                '<?xml version="1.0" encoding="UTF-8"?><plist version="1.0"><dict>'
                "<key>CFBundleIdentifier</key><string>dev.peek.%s</string>"
                "<key>CFBundleExecutable</key><string>%s</string>"
                "<key>CFBundleName</key><string>%s</string>"
                "<key>CFBundlePackageType</key><string>APPL</string></dict></plist>"
                % ("smoke" if name == "SmokeApp" else "smoke-panel", name, name)
            )

    def launch_panel(self, items=0, closed_window=False):
        """Start a PanelApp with `items` status items, and a window it has closed but kept if
        `closed_window`; returns its pid and log path."""
        log = os.path.join(self.work, "log-%d" % len(self.pids))
        subprocess.run(["open", "-n", "-g", self.panel_bundle, "--args", log, str(items)]
                       + (["closed-window"] if closed_window else []), check=True)
        return self.wait_for_pid(log, "PanelApp"), log

    def wait_for_pid(self, log, name):
        for _ in range(100):
            lines = read_lines(log)
            if lines and lines[0].startswith("pid "):
                pid = int(lines[0].split()[1])
                self.pids.append(pid)
                return pid
            time.sleep(0.1)
        raise AssertionError(name + " didn't start")

    def launch(self, unbundled=False, floating=False):
        """Start a fresh SmokeApp and return its pid and log path. It comes to the front, unless
        `unbundled`: then it runs as a bare executable outside the app bundle, as a quick build
        does, and stays behind. Its window floats above normal ones if `floating`."""
        log = os.path.join(self.work, "log-%d" % len(self.pids))
        if unbundled:
            bare = os.path.join(self.work, "SmokeAppBare")
            if not os.path.exists(bare):
                shutil.copy(os.path.join(self.bundle, "Contents", "MacOS", "SmokeApp"), bare)
            subprocess.Popen([bare, log], stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL)
        else:
            subprocess.run(["open", "-n", self.bundle, "--args", log] + (["floating"] if floating else []), check=True)
        pid = self.wait_for_pid(log, "SmokeApp")
        for _ in range(50):
            found = subprocess.run(
                [self.peek, "find", "--pid", str(pid), "--title", "Count", "--limit", "1"], capture_output=True
            )
            if found.returncode == 0:
                return pid, log
            time.sleep(0.1)
        raise AssertionError("SmokeApp's window didn't appear")

    def run(self, plan):
        """`peek run` with `plan`: (exit code, parsed report or None, stderr)."""
        result = subprocess.run(
            [self.peek, "run", "--format", "json"], input=json.dumps(plan), capture_output=True, text=True,
            timeout=150,
        )
        report = json.loads(result.stdout) if result.stdout.strip() else None
        return result.returncode, report, result.stderr

    def clean_up(self):
        for pid in self.pids:
            try:
                os.kill(pid, 9)
            except ProcessLookupError:
                pass
            prefix = "run_%d_" % pid
            for name in os.listdir(SCREENSHOTS) if os.path.isdir(SCREENSHOTS) else []:
                if name.startswith(prefix):
                    os.remove(os.path.join(SCREENSHOTS, name))
        shutil.rmtree(self.work, ignore_errors=True)


class MCP:
    """A peek MCP server, spoken to over stdio."""

    def __init__(self, peek):
        self.server = subprocess.Popen(
            [peek, "mcp"], stdin=subprocess.PIPE, stdout=subprocess.PIPE, stderr=subprocess.DEVNULL, text=True
        )
        self.next_id = 0
        self.send("initialize", {
            "protocolVersion": "2024-11-05", "capabilities": {}, "clientInfo": {"name": "smoke", "version": "1"}
        })
        self.receive()
        self.server.stdin.write(json.dumps({"jsonrpc": "2.0", "method": "notifications/initialized"}) + "\n")
        self.server.stdin.flush()

    def send(self, method, params):
        self.next_id += 1
        message = {"jsonrpc": "2.0", "id": self.next_id, "method": method, "params": params}
        self.server.stdin.write(json.dumps(message) + "\n")
        self.server.stdin.flush()
        return self.next_id

    def receive(self):
        return json.loads(self.server.stdout.readline())

    def call(self, tool, arguments):
        self.send("tools/call", {"name": tool, "arguments": arguments})
        return self.receive()["result"]

    def run(self, plan):
        return self.call("peek_run", plan)

    def close(self):
        self.server.stdin.close()
        try:
            self.server.wait(timeout=10)
        except subprocess.TimeoutExpired:
            self.server.kill()
            self.server.wait()


def run_or_explain(command, cwd=None):
    result = subprocess.run(command, cwd=cwd, capture_output=True, text=True)
    if result.returncode != 0:
        raise SystemExit("%s failed:\n%s%s" % (" ".join(command[:2]), result.stdout, result.stderr))


def read_lines(path):
    try:
        with open(path) as file:
            return file.read().split("\n")
    except FileNotFoundError:
        return []


def presses(log):
    return len([line for line in read_lines(log) if line.startswith("pressed")])


def keys(log):
    return [line[len("key "):] for line in read_lines(log) if line.startswith("key ")]


def check(condition, message, report=None):
    if not condition:
        detail = "\n" + json.dumps(report, indent=2) if report is not None else ""
        raise AssertionError(message + detail)


def press(title, **fields):
    return dict({"do": "press", "title": title}, **fields)


def expect(**fields):
    return dict({"do": "expect"}, **fields)


def windows(smoke, pid):
    """The app's windows as `peek apps` lists them."""
    listing = subprocess.run(
        [smoke.peek, "apps", "--app", "SmokeApp", "--format", "json"], capture_output=True, text=True, check=True
    )
    return [w for app in json.loads(listing.stdout) if app["pid"] == pid for w in app["windows"]]


def launch_behind_a_tab(smoke):
    """A fresh SmokeApp whose main window is a background tab; returns its pid, log and window ID."""
    pid, log = smoke.launch()
    window = windows(smoke, pid)[0]["windowID"]
    code, report, _ = smoke.run({"pid": pid, "steps": [press("Open Tab")]})
    check(code == 0, "couldn't open a tab", report)
    return pid, log, window


def on_screen(smoke, pid):
    return [w["windowID"] for w in windows(smoke, pid) if w["isOnScreen"]]


def activate(smoke, window):
    return subprocess.run([smoke.peek, "activate", str(window)], capture_output=True, text=True)


# MARK: - Scenarios


def every_step_passes(smoke):
    pid, log = smoke.launch()
    output = os.path.join(smoke.work, "full.png")
    code, report, _ = smoke.run({"pid": pid, "steps": [
        press("Count"),
        expect(value="Pressed 1"),
        {"do": "click", "role": "TextField"},
        {"do": "type", "text": "Hello"},
        expect(role="TextField", value="Hello"),
        {"do": "key", "key": "delete"},
        expect(role="TextField", value="Hello", absent=True),
        {"do": "scroll", "role": "ScrollArea", "delta_y": 600},
        expect(value="Scrolled"),
        {"do": "capture", "output": output},
    ]})
    check(code == 0 and report["ok"], "the run failed", report)
    check(presses(log) == 1, "Count was pressed %d times" % presses(log))
    check(os.path.getsize(output) > 0, "no capture")


def a_wrong_label_stops_the_run(smoke):
    pid, log = smoke.launch()
    code, report, _ = smoke.run({"pid": pid, "steps": [press("Cuont", timeout=0.3), press("Count")]})
    failure = report["failure"]
    check(code == 1 and failure["reason"] == "element not found", "wrong failure", report)
    check({"role": "Button", "title": "Count"} in failure.get("similar", []), "Count not suggested", report)
    check(os.path.isfile(failure["screenshot"]), "no screenshot", report)
    check([s["status"] for s in report["steps"]] == ["failed", "not run"], "wrong statuses", report)
    check(presses(log) == 0, "a step after the failure ran")


def a_label_in_another_field_is_named(smoke):
    pid, _ = smoke.launch()
    code, report, _ = smoke.run({"pid": pid, "steps": [expect(title="Idle", timeout=0.3)]})
    similar = report["failure"].get("similar", [])
    check(code == 1, "the run passed", report)
    check({"role": "StaticText", "value": "Idle"} in similar, "the value field isn't named", report)


def a_late_element_is_waited_for(smoke):
    pid, log = smoke.launch()
    code, report, _ = smoke.run({"pid": pid, "steps": [press("Show Later"), press("Late Button", timeout=4)]})
    check(code == 0, "the run failed", report)
    check(presses(log) == 1, "Late Button was pressed %d times" % presses(log))


def several_matches_are_named(smoke):
    pid, log = smoke.launch()
    code, report, _ = smoke.run({"pid": pid, "steps": [press("Round 2")]})
    check(code == 0 and 'others: "Round 20"' in report["steps"][0]["detail"], "no note", report)
    check(presses(log) == 1, "pressed %d times" % presses(log))


def absent_waits_until_gone(smoke):
    pid, _ = smoke.launch()
    code, report, _ = smoke.run({"pid": pid, "steps": [
        press("Remove Me"), expect(title="Remove Me", absent=True)
    ]})
    check(code == 0, "the run failed", report)
    check("never matched" not in report["steps"][1]["detail"], "spelling warning", report)


def absent_is_not_fooled_by_a_window_on_top(smoke):
    pid, _ = smoke.launch()
    code, report, _ = smoke.run({"pid": pid, "steps": [
        press("Open Window"), expect(title="Remove Me", absent=True, timeout=0.5)
    ]})
    check(code == 1 and report["failure"]["reason"] == "element still present", "passed", report)


def absent_passes_once_a_window_closes(smoke):
    pid, _ = smoke.launch()
    code, report, _ = smoke.run({"pid": pid, "steps": [
        press("Open Window"), press("Close Second"), expect(role="Window", title="Second", absent=True)
    ]})
    check(code == 0, "the run failed", report)


def absent_cannot_read_a_closed_but_kept_window(smoke):
    """macOS still lists the app's last window, closed but kept, and doesn't expose it: as with a
    window on another Space, the element may be in it, so the step must not pass."""
    pid, _ = smoke.launch()
    code, report, _ = smoke.run({"pid": pid, "steps": [
        press("Close Me"), expect(title="Count", absent=True, timeout=1)
    ]})
    check(code == 1 and report["failure"]["reason"] == "window not fully read", "passed", report)


def steps_follow_a_newly_opened_window(smoke):
    pid, _ = smoke.launch()
    code, report, _ = smoke.run({"pid": pid, "steps": [
        press("Open Window"), expect(value="In the second window")
    ]})
    check(code == 0, "the run failed", report)


def the_first_match_survives_a_slow_element(smoke):
    """Looking for other matches reaches a label that takes 2s to read; the one already found
    must not be lost to the time that takes."""
    pid, log = smoke.launch()
    code, report, _ = smoke.run({"pid": pid, "steps": [press("Add Slow"), press("Count", timeout=2)]})
    check(code == 0, "the run failed", report)
    check(presses(log) == 1, "Count was pressed %d times" % presses(log))


def absent_warns_about_a_label_never_seen(smoke):
    pid, _ = smoke.launch()
    code, report, _ = smoke.run({"pid": pid, "steps": [expect(title="Nonsense", absent=True)]})
    check(code == 0 and "never matched" in report["steps"][0]["detail"], "no warning", report)


def absent_fails_when_the_app_quits(smoke):
    pid, _ = smoke.launch()
    code, report, _ = smoke.run({"pid": pid, "steps": [
        press("Quit Soon"), expect(title="Quit Soon", absent=True, timeout=3)
    ]})
    check(code == 1 and "has quit" in report["failure"]["message"], "passed", report)


def a_frozen_app_is_reported(smoke):
    """Reported once, after the ~4.6s an app may stay silent: choosing its window (`--pid`)
    mustn't wait for it as well."""
    pid, _ = smoke.launch()
    code, report, _ = smoke.run({"pid": pid, "steps": [press("Freeze"), expect(title="Count", timeout=1)]})
    check(code == 1 and report["failure"]["reason"] == "app not responding", "wrong failure", report)
    start = time.time()
    found = subprocess.run(
        [smoke.peek, "find", "--pid", str(pid), "--title", "Count"], capture_output=True, text=True
    )
    took = time.time() - start
    check(found.returncode != 0 and "isn't responding" in found.stderr, "find: " + found.stderr.strip())
    check(took < 7, "find took %.1fs to report the frozen app" % took)


def absent_fails_on_a_background_tab(smoke):
    _, _, window = launch_behind_a_tab(smoke)
    code, report, _ = smoke.run({"window_id": window, "steps": [expect(role="Window", absent=True, timeout=1)]})
    check(code == 1 and report["failure"]["reason"] == "window not fully read", "passed", report)


def activate_brings_a_background_tab_forward(smoke):
    """Also past a tab view inside the front tab, which has a tab with the same title."""
    pid, log, window = launch_behind_a_tab(smoke)
    check(on_screen(smoke, pid) != [window], "the window isn't a background tab")
    result = activate(smoke, window)
    check(result.returncode == 0, "activate: " + result.stderr)
    check(on_screen(smoke, pid) == [window], "on screen: %s, not %d" % (on_screen(smoke, pid), window))
    code, report, _ = smoke.run({"window_id": window, "steps": [press("Count")]})
    check(code == 0 and presses(log) == 1, "the tab can't be used", report)


def activate_wont_guess_between_tabs_with_one_title(smoke):
    pid, _, window = launch_behind_a_tab(smoke)
    code, report, _ = smoke.run({"pid": pid, "steps": [press("Open Twin Tab")]})
    check(code == 0 and len(windows(smoke, pid)) == 3, "couldn't open the twin tab", report)
    before = on_screen(smoke, pid)
    result = activate(smoke, window)
    check(result.returncode == 1 and "same title" in result.stderr, "activate: " + result.stdout + result.stderr)
    check("peek_activate" not in result.stderr, "it suggests itself: " + result.stderr)
    check(on_screen(smoke, pid) == before, "it switched tabs")


def activate_waits_for_an_app_busy_switching_tabs(smoke):
    pid, _, window = launch_behind_a_tab(smoke)
    code, report, _ = smoke.run({"pid": pid, "steps": [press("Slow Switch")]})
    check(code == 0, "couldn't set up the slow switch", report)
    result = activate(smoke, window)
    check(result.returncode == 0, "activate: " + result.stderr)
    check(on_screen(smoke, pid) == [window], "the window isn't in front")


def activate_finds_a_tab_that_shows_once_the_app_is_active(smoke):
    """As when the app's windows are on another Space, which activating it switches to."""
    pid, _, _ = launch_behind_a_tab(smoke)
    code, report, _ = smoke.run({"pid": pid, "steps": [press("Tab When Active")]})
    check(code == 0, "couldn't open the window", report)
    for _ in range(30):  # macOS lists a new window a moment later.
        later = [w["windowID"] for w in windows(smoke, pid) if w["title"] == "Later" and not w["isOnScreen"]]
        if later:
            break
        time.sleep(0.1)
    check(len(later) == 1, "no window Later: %s" % windows(smoke, pid))
    smoke.launch()
    result = activate(smoke, later[0])
    check(result.returncode == 0, "activate: " + result.stderr)
    check(on_screen(smoke, pid) == later, "the window isn't in front")


def a_bad_step_runs_nothing(smoke):
    pid, log = smoke.launch()
    code, report, error = smoke.run({"pid": pid, "steps": [press("Count"), {"do": "press", "titel": "Count"}]})
    check(code != 0 and report is None and "Nothing was run. Step 2" in error, "it ran: " + error, report)
    check(presses(log) == 0, "a step ran")


def two_targets_are_rejected(smoke):
    pid, log = smoke.launch()
    code, _, error = smoke.run({"app": "SmokeApp", "pid": pid, "steps": [press("Count")]})
    check(code != 0 and "exactly one" in error, "accepted: " + error)
    check(presses(log) == 0, "a step ran")


def the_front_sheet_wins_among_equal_labels(smoke):
    """The window, the sheet on it and the alert on that sheet each have a "Choose…" button.
    With the window's own ID as the target, `action` and a run must press the frontmost one."""
    pid, log = smoke.launch()
    listed = subprocess.run([smoke.peek, "apps", "--format", "json"], capture_output=True, text=True)
    window = [w["windowID"] for app in json.loads(listed.stdout) if app["pid"] == pid for w in app["windows"]]
    check(len(window) == 1, "expected one window: %s" % window)

    def action():
        result = subprocess.run(
            [smoke.peek, "action", str(window[0]), "--do", "Press", "--title", "Choose…"],
            capture_output=True, text=True,
        )
        check(result.returncode == 0, "action failed: " + result.stderr.strip())

    def check_chosen(*expected):
        chosen = []
        for _ in range(20):  # an alert's handler runs after the press returns
            chosen = [line for line in read_lines(log) if line.startswith("chose ")]
            if len(chosen) >= len(expected):
                break
            time.sleep(0.1)
        check(chosen == ["chose " + place for place in expected], "pressed: %s" % chosen)

    action()
    check_chosen("window")
    code, report, _ = smoke.run({"pid": pid, "steps": [
        press("Open Sheet"), expect(role="Button", title="Remove Item…")
    ]})
    check(code == 0, "the sheet didn't open", report)
    action()
    check_chosen("window", "sheet")
    code, report, _ = smoke.run({"window_id": window[0], "steps": [press("Choose…")]})
    check(code == 0, "the run failed", report)
    check_chosen("window", "sheet", "sheet")
    code, report, _ = smoke.run({"window_id": window[0], "steps": [
        press("Remove Item…"), expect(role="Button", title="Cancel")
    ]})
    check(code == 0, "the alert didn't open", report)
    action()
    check_chosen("window", "sheet", "sheet", "alert")


def a_floating_window_is_found_by_pid(smoke):
    """An app whose only window floats has no normal window. By pid, its window must still be
    captured, and the sheet on it must win over the content under it."""
    pid, log = smoke.launch(floating=True)
    output = os.path.join(smoke.work, "floating.png")

    def check_captured(when):
        result = subprocess.run(
            [smoke.peek, "capture", "--pid", str(pid), "--output", output], capture_output=True, text=True
        )
        check(result.returncode == 0 and os.path.getsize(output) > 0, when + ": " + result.stderr.strip())
        os.remove(output)

    check_captured("without a sheet")
    code, report, _ = smoke.run({"pid": pid, "steps": [
        press("Open Sheet"), expect(role="Button", title="Remove Item…")
    ]})
    check(code == 0, "the sheet didn't open", report)
    check_captured("with a sheet")

    action = subprocess.run(
        [smoke.peek, "action", "--pid", str(pid), "--do", "Press", "--title", "Choose…"],
        capture_output=True, text=True,
    )
    check(action.returncode == 0, "action failed: " + action.stderr.strip())
    code, report, _ = smoke.run({"pid": pid, "steps": [
        press("Choose…"), {"do": "click", "role": "Button", "title": "Choose…"}
    ]})
    check(code == 0, "the run failed", report)
    time.sleep(0.3)
    chosen = [line for line in read_lines(log) if line.startswith("chose ")]
    check(chosen == ["chose sheet"] * 3, "pressed: %s" % chosen)


def still_in_front(smoke, pid):
    """Whether the app has the keyboard. Sends it a key if so."""
    return subprocess.run([smoke.peek, "key", "--key", "e", "--require-focus", "--pid", str(pid)],
                          capture_output=True).returncode == 0


def wait_follows_the_front_window(smoke):
    """peek_wait by pid starts with a sheet in front, which closes before the element appears in
    the window under it. It must find it there, and leave the app in front alone."""
    pid, _ = smoke.launch(floating=True)
    code, report, _ = smoke.run({"pid": pid, "steps": [
        press("Open Sheet"), expect(role="Button", title="Finish Soon")
    ]})
    check(code == 0, "the sheet didn't open", report)
    front, _ = smoke.launch()
    code, report, _ = smoke.run({"pid": pid, "steps": [press("Finish Soon")]})
    check(code == 0, "the press failed", report)
    mcp = MCP(smoke.peek)
    try:
        waited = mcp.call("peek_wait", {"pid": pid, "title": "Late Button", "timeout": 8})
    finally:
        mcp.close()
    check(not waited.get("isError"), "peek_wait failed", waited)
    check(still_in_front(smoke, front), "peek_wait brought the app forward")


def verify_survives_its_panel_closing(smoke):
    """Choosing an item in a menu-bar app's panel closes it. --verify must still say what
    changed, and leave the app in front alone, also when the app keeps a closed window."""
    for closed_window in (False, True):
        panel, log = smoke.launch_panel(closed_window=closed_window)
        time.sleep(1)  # for the window to open and close
        front, _ = smoke.launch()
        for mode in ("diff", "tree"):
            place = "%s, closed window %s: " % (mode, closed_window)
            open_panel(panel, log)
            acted = subprocess.run(
                [smoke.peek, "action", "--pid", str(panel), "--do", "Press", "--title", "Done", "--verify", mode,
                 "--format", "json"], capture_output=True, text=True)
            check(acted.returncode == 0, place + acted.stderr.strip())
            result = json.loads(acted.stdout)
            check('"Done"' in json.dumps(result["diff"]["removed"]) if mode == "diff"
                  else '"Done"' not in json.dumps(result["resultTree"]), place + "wrong snapshot", result)
            check(still_in_front(smoke, front), place + "the app came forward")

    # Last: with a window ID, looking for the closed panel activates its app.
    opened = open_panel(panel, log)
    by_id = subprocess.run([smoke.peek, "action", opened, "--do", "Press", "--title", "Done", "--verify", "diff"],
                           capture_output=True, text=True)
    check(by_id.returncode == 1 and "was performed" in by_id.stderr, "by window ID: " + by_id.stdout + by_id.stderr)


def activate_brings_floating_windows_forward(smoke):
    """An app with only a floating window or a panel comes forward by pid, also from behind
    another app's floating window."""
    panel, log = smoke.launch_panel()
    behind, _ = smoke.launch(floating=True)
    smoke.launch(floating=True)
    open_panel(panel, log)
    for name, pid in (("floating window", behind), ("panel", panel)):
        result = subprocess.run([smoke.peek, "activate", "--pid", str(pid)], capture_output=True, text=True)
        check(result.returncode == 0, name + ": " + result.stderr.strip())
        check(still_in_front(smoke, pid), name + " didn't come forward")


def clicks_by_window_id_reach_its_sheets(smoke):
    """A sheet, and an alert on it, are part of their window: a click given the window's ID must
    reach them. A click given another window's ID must be refused there, naming both windows."""
    pid, log = smoke.launch()
    peek = lambda *command: subprocess.run([smoke.peek, *command], capture_output=True, text=True)

    def window_ids():
        return {w["title"]: str(w["windowID"]) for w in windows(smoke, pid)}

    def frames(*search):
        found = peek("find", main, *search, "--format", "json")
        check(found.returncode == 0, "find failed: " + found.stderr)
        return [node["frame"] for node in json.loads(found.stdout)]

    def click_choose(place):
        """Click the "Choose…" button in the front sheet."""
        sheet = frames("--role", "Sheet")[-1]
        button = [f for f in frames("--role", "Button", "--title", "Choose…")
                  if sheet["x"] <= f["x"] and f["x"] + f["width"] <= sheet["x"] + sheet["width"]
                  and sheet["y"] <= f["y"] and f["y"] + f["height"] <= sheet["y"] + sheet["height"]]
        check(len(button) == 1, "%s: buttons in the front sheet: %s" % (place, button))
        x, y = button[0]["x"] + button[0]["width"] // 2, button[0]["y"] + button[0]["height"] // 2
        clicked = peek("click", main, "--x", str(x), "--y", str(y))
        check(clicked.returncode == 0, "refused on the %s: %s" % (place, clicked.stderr.strip()))
        for _ in range(20):  # the app handles the click after peek returns
            if "chose " + place in read_lines(log):
                return
            time.sleep(0.1)
        check(False, "the %s didn't get the click: %s" % (place, read_lines(log)))

    main = window_ids()["SmokeApp"]
    code, report, _ = smoke.run({"window_id": int(main), "steps": [press("Open Window")]})
    check(code == 0, "no second window", report)
    code, report, _ = smoke.run({"window_id": int(main), "steps": [
        press("Open Sheet"), expect(role="Button", title="Remove Item…")
    ]})
    check(code == 0, "the sheet didn't open", report)
    time.sleep(0.5)  # it slides in
    second = window_ids()["Second"]
    click_choose("sheet")

    # The sheet's left edge sticks out from under the second window.
    sheet = frames("--role", "Sheet")[0]
    refused = peek("click", second, "--x", str(sheet["x"] + 5), "--y", str(sheet["y"] + 100))
    check(refused.returncode == 1 and "not the target 'SmokeApp' (window %s)" % second in refused.stderr
          and refused.stderr.count("(window ") == 2,
          "the other window's sheet: " + refused.stdout + refused.stderr)

    code, report, _ = smoke.run({"window_id": int(main), "steps": [
        press("Remove Item…"), expect(role="Button", title="Cancel")
    ]})
    check(code == 0, "the alert didn't open", report)
    time.sleep(0.5)
    click_choose("alert")


def the_focused_element_is_reported(smoke):
    pid, _ = smoke.launch()

    def peek(*arguments):
        result = subprocess.run(
            [smoke.peek, *arguments, "--pid", str(pid), "--format", "json"], capture_output=True, text=True
        )
        check(result.returncode == 0, "peek %s failed: %s" % (arguments[0], result.stderr))
        return json.loads(result.stdout)

    def marked(node):
        own = [{k: v for k, v in node.items() if k != "children"}] if node.get("focused") else []
        return own + [found for child in node.get("children", []) for found in marked(child)]

    code, report, _ = smoke.run({"pid": pid, "steps": [
        {"do": "click", "role": "TextField"},
        {"do": "type", "text": "Hello"},
        expect(role="TextField", value="Hello", focused=True),
        expect(role="Button", focused=True, absent=True),
    ]})
    check(code == 0, "the clicked field isn't focused", report)
    found = peek("find", "--focused")
    check([n["role"] for n in found] == ["TextField"] and found[0]["focused"], "wrong focused element", found)
    check(marked(peek("tree")) == found, "tree marks something else", found)

    mcp = MCP(smoke.peek)
    try:
        waited = mcp.call("peek_wait", {"pid": pid, "focused": True, "timeout": 0.5})
        check(json.loads(waited["content"][0]["text"])["role"] == "TextField", "peek_wait took another element", waited)
        waited = mcp.call("peek_wait", {"pid": pid, "role": "Button", "focused": True, "timeout": 0.5})
        check(waited["isError"], "peek_wait passed for an element without the focus", waited)
    finally:
        mcp.close()

    code, report, _ = smoke.run({"pid": pid, "steps": [
        {"do": "key", "key": "tab"}, expect(role="TextField", focused=True, timeout=0.3),
    ]})
    moved = peek("find", "--focused")
    check(len(moved) == 1 and moved != found, "the focus didn't follow Tab", moved)
    check(code == 1 and report["failure"]["reason"] == "element not found", "expect passed without the focus", report)
    check("The focus is on " + moved[0]["role"] in report["failure"]["message"], "the focus isn't named", report)
    check(marked(peek("tree")) == moved, "tree marks something else after Tab", moved)


def tree_says_when_text_is_cut(smoke):
    pid, _ = smoke.launch()

    def peek(*arguments):
        return json.loads(subprocess.run(
            [smoke.peek, *arguments, "--pid", str(pid), "--format", "json"], capture_output=True, text=True, check=True
        ).stdout)

    def ranged(node):
        own = [node] if node.get("value", "").startswith("ranged") else []
        return own + [found for child in node.get("children", []) for found in ranged(child)]

    found = [n for n in peek("find", "--role", "StaticText") if ranged(n)]
    check(len(found) == 1 and found[0].get("valueLength") == 3000, "find doesn't say the text is cut", found)
    check(ranged(peek("tree")) == found, "tree doesn't say the text is cut", ranged(peek("tree")))


def mcp_returns_captures_and_failures_inline(smoke):
    pid, log = smoke.launch()
    mcp = MCP(smoke.peek)
    try:
        passed = mcp.run({"pid": pid, "steps": [press("Count"), {"do": "capture"}]})
        failed = mcp.run({"pid": pid, "steps": [press("Cuont", timeout=0.3)]})
    finally:
        mcp.close()
    report = json.loads(passed["content"][1]["text"])
    check(passed["content"][0]["text"] == "OK, 2 step(s)", "no summary first", passed)
    check(report["ok"] and [c["type"] for c in passed["content"]] == ["text", "text", "text", "image"], "no image", passed)
    report = json.loads(failed["content"][1]["text"])
    check(failed["content"][0]["text"].startswith("FAILED at step 1: element not found."), "no summary first", failed)
    check(not failed.get("isError") and not report["ok"], "wrong failure", failed)
    check(failed["content"][-1]["type"] == "image", "no screenshot", failed)
    check(presses(log) == 1, "pressed %d times" % presses(log))


def mcp_runs_take_turns(smoke):
    pid, _ = smoke.launch()
    mcp = MCP(smoke.peek)
    steps = [expect(title="Count", absent=True, timeout=1)]
    try:
        start = time.time()
        for _ in range(2):
            mcp.send("tools/call", {"name": "peek_run", "arguments": {"pid": pid, "steps": steps}})
        finished = []
        for _ in range(2):
            mcp.receive()
            finished.append(time.time() - start)
    finally:
        mcp.close()
    check(finished[1] - finished[0] >= 0.8, "they overlapped: %.1fs and %.1fs" % tuple(finished))


def an_unbundled_app_is_brought_forward(smoke):
    """macOS refuses an ordinary request to bring forward an app that isn't in a bundle;
    activate and a click with a target must still reach it."""
    smoke.launch()
    behind, log = smoke.launch(unbundled=True)
    activated = subprocess.run([smoke.peek, "activate", "--pid", str(behind)], capture_output=True, text=True)
    check(activated.returncode == 0, "activate failed: " + activated.stderr.strip())
    found = subprocess.run(
        [smoke.peek, "find", "--pid", str(behind), "--title", "Count", "--limit", "1", "--format", "json"],
        capture_output=True, text=True, check=True,
    )
    frame = json.loads(found.stdout)[0]["frame"]
    x, y = frame["x"] + frame["width"] // 2, frame["y"] + frame["height"] // 2
    clicked = subprocess.run(
        [smoke.peek, "click", "--pid", str(behind), "--x", str(x), "--y", str(y)], capture_output=True, text=True
    )
    check(clicked.returncode == 0, "click failed: " + clicked.stderr.strip())
    for _ in range(10):  # the app handles the click after peek returns
        if presses(log):
            break
        time.sleep(0.1)
    check(presses(log) == 1, "Count was pressed %d times" % presses(log))


def keys_never_reach_another_app(smoke):
    """An app that can't come forward (unbundled, so macOS refuses the request, and stopped, so
    it can't bring itself forward): keys meant for it must not go to the app in front."""
    behind, _ = smoke.launch(unbundled=True)
    front, log = smoke.launch()
    os.kill(behind, signal.SIGSTOP)
    for command in (["key", "--key", "k"], ["type", "--text", "k"]):
        sent = subprocess.run([smoke.peek, *command, "--pid", str(behind)], capture_output=True, text=True)
        time.sleep(0.3)  # the app in front would handle a stray key after peek returns
        check(keys(log) == [], "%s reached the app in front: %s" % (command[0], keys(log)))
        check(sent.returncode == 1 and "'SmokeApp' (pid %d) has the keyboard" % front in sent.stderr,
              "%s: exit %d, %s" % (command[0], sent.returncode, sent.stderr.strip()))


def typing_stops_when_another_app_comes_forward(smoke):
    """The rest of a long text must not go to an app that comes forward meanwhile, bar the one
    key that may be on its way as it does. The error says how much was typed."""
    front, front_log = smoke.launch()
    pid, log = smoke.launch()
    typing = subprocess.Popen(
        [smoke.peek, "type", "--text", "a" * 60, "--delay-ms", "50", "--pid", str(pid)],
        stdout=subprocess.PIPE, stderr=subprocess.PIPE, text=True,
    )
    for _ in range(50):
        if len(keys(log)) >= 5:
            break
        time.sleep(0.05)
    subprocess.run([smoke.peek, "activate", "--pid", str(front)], capture_output=True, check=True)
    _, error = typing.communicate(timeout=20)
    time.sleep(0.3)  # the app in front would handle a stray key after peek returns
    stray, typed = len(keys(front_log)), len(keys(log))
    check(stray <= 1, "%d keys reached the other app" % stray)
    check(5 <= typed < 60 and typing.returncode == 1, "typed %d, exit %s" % (typed, typing.returncode))
    check("Stopped after %d of 60 characters" % (typed + stray) in error,
          "%d + %d arrived, but: %s" % (typed, stray, error.strip()))


def an_mcp_server_notices_another_app_in_front(smoke):
    """A server that sent keys to an app must bring it forward again once another app is in
    front, not go by which one was in front before."""
    other, other_log = smoke.launch()
    pid, log = smoke.launch()
    results = []
    mcp = MCP(smoke.peek)
    try:
        for text in "abcdef":
            mcp.send("tools/call", {"name": "peek_type", "arguments": {"pid": pid, "text": text}})
            results.append(mcp.receive()["result"])
            subprocess.run([smoke.peek, "activate", "--pid", str(other)], capture_output=True, check=True)
    finally:
        mcp.close()
    time.sleep(0.3)  # the app in front would handle a stray key after peek returns
    check(keys(other_log) == [], "keys reached the other app: %s" % keys(other_log), results)
    check(keys(log) == list("abcdef"), "the app got %s" % keys(log), results)


def open_panel(pid, log):
    """Open PanelApp's panel and return its window ID."""
    os.kill(pid, signal.SIGUSR1)
    for _ in range(30):
        windows = [line.split()[1] for line in read_lines(log) if line.startswith("window ")]
        if windows:
            time.sleep(0.3)  # for the panel to take the keyboard
            return windows[-1]
        time.sleep(0.1)
    raise AssertionError("the panel didn't open")


def require_focus_sends_only_to_the_keyboards_owner(smoke):
    """A panel can hold the keyboard while another app stays in front. --require-focus reaches
    it without disturbing that, and sends nothing to an app that doesn't have the keyboard."""
    def peek(*command, plan=None):
        return subprocess.run([smoke.peek, *command], capture_output=True, text=True,
                              input=json.dumps(plan) if plan else None)

    panel, panel_log = smoke.launch_panel()
    front, front_log = smoke.launch()
    for target in (["--pid", str(panel)], []):
        refused = peek("key", "--key", "x", "--require-focus", *target)
        check(refused.returncode != 0, "sent with the panel closed", refused.stdout)
        check("SmokeApp" in refused.stderr if target else "needs" in refused.stderr, refused.stderr.strip())

    window = open_panel(panel, panel_log)
    sent = [
        peek("key", "--key", "a", "--require-focus", "--pid", str(panel), "--format", "json"),
        peek("type", "--text", "b", "--require-focus", window),
        peek("run", plan={"pid": panel, "steps": [{"do": "key", "key": "c", "require_focus": True},
                                                  {"do": "type", "text": "d", "require_focus": True}]}),
    ]
    check(all(s.returncode == 0 for s in sent), "refused", [s.stderr + s.stdout for s in sent])
    check(json.loads(sent[0].stdout)["sentTo"]["pid"] == panel, "wrong receiver: " + sent[0].stdout)
    refused = [peek("key", "--key", "x", "--require-focus", "--pid", str(front)),
               peek("key", "--key", "x", "--pid", str(front)),
               peek("run", plan={"pid": front, "steps": [{"do": "key", "key": "x"}]})]
    time.sleep(0.3)  # the apps handle the keys after peek returns
    check(keys(panel_log) == list("abcd"), "the panel got %s" % keys(panel_log))
    check(keys(front_log) == [], "SmokeApp got %s" % keys(front_log))
    check(all(r.returncode == 1 and "PanelApp" in r.stderr + r.stdout for r in refused), "not refused",
          [r.stderr + r.stdout for r in refused])

    # It never activated anything: SmokeApp is still in front, so it gets the keyboard back.
    os.kill(panel, signal.SIGUSR2)
    time.sleep(0.3)
    check(peek("key", "--key", "e", "--require-focus", "--pid", str(front)).returncode == 0, "SmokeApp lost its place")


def clicks_see_a_floating_panel(smoke):
    """A panel floats above the normal windows. A click meant for it must reach it, and one
    meant for the app behind it must be refused rather than land in the panel."""
    panel, panel_log = smoke.launch_panel()
    behind, _ = smoke.launch()
    window = open_panel(panel, panel_log)
    listing = subprocess.run([smoke.peek, "apps", "--app", "PanelApp", "--include-panels", "--format", "json"],
                             capture_output=True, text=True, check=True)
    frame = [w["frame"] for app in json.loads(listing.stdout) if app["pid"] == panel
             for w in app["windows"] if str(w["windowID"]) == window][0]
    # A part of the panel with SmokeApp's window behind it.
    point = ["--x", str(frame["x"] + 60), "--y", str(frame["y"] + frame["height"] - 15)]
    clicks = lambda: read_lines(panel_log).count("click")

    refused = subprocess.run([smoke.peek, "click", "--pid", str(behind), *point], capture_output=True, text=True)
    time.sleep(0.3)  # the panel would handle a stray click after peek returns
    check(clicks() == 0, "a click meant for SmokeApp landed in the panel")
    check(refused.returncode == 1 and "is over 'PanelApp'" in refused.stderr, "not refused: " + refused.stderr.strip())

    clicked = subprocess.run([smoke.peek, "click", window, *point], capture_output=True, text=True)
    check(clicked.returncode == 0, "refused on the panel: " + clicked.stderr.strip())
    for _ in range(10):  # the app handles the click after peek returns
        if clicks():
            break
        time.sleep(0.1)
    check(clicks() == 1, "the panel got %d clicks" % clicks())


def an_open_panel_wins_over_a_closed_window(smoke):
    """macOS still lists a window the app closed but kept. --pid and --app must read the panel
    that's open, not that window; with the panel closed too, they say it can't be read."""
    pid, log = smoke.launch_panel(items=1, closed_window=True)
    time.sleep(1)  # for the window to open and close
    targets = (["--pid", str(pid)], ["--app", "PanelApp"])
    peek = lambda *command: subprocess.run([smoke.peek, *command], capture_output=True, text=True)

    for target in targets:
        closed = peek("find", *target, "--role", "TextField")
        check(closed.returncode == 1 and "isn't reachable" in closed.stderr,
              "panel closed, %s: %s" % (target[0], closed.stdout + closed.stderr))
    open_panel(pid, log)
    for target in targets:
        found = peek("find", *target, "--role", "TextField")
        check(found.returncode == 0, "find %s: %s" % (target[0], found.stdout + found.stderr))
        tree = peek("tree", *target)
        check(tree.returncode == 0 and '"Panel"' in tree.stdout,
              "tree %s: %s" % (target[0], tree.stdout + tree.stderr))


def hidden_status_items_say_so(smoke):
    """More icons than fit: macOS gives the hidden ones a position that isn't theirs, and once
    one is showing, only MenuBarAgent has the hidden ones. Clicking a hidden one works."""
    pid, log = smoke.launch_panel(items=40)
    time.sleep(1.5)  # for the menu bar to lay them out
    listing = subprocess.run([smoke.peek, "menu", "--pid", str(pid), "--extras", "--format", "json"],
                             capture_output=True, text=True)
    check(listing.returncode == 0, "menu failed: " + listing.stderr.strip())
    items = json.loads(listing.stdout)["children"]
    hidden = [i for i in items if i.get("visible") is False]
    check(hidden and all("frame" not in i for i in hidden), "no hidden item, or one with a frame", items[:3])
    shown = [i for i in items if i.get("visible") is True]
    check(len(hidden) + len(shown) == len(items), "an item without visible", items[:3])
    places = [(i["frame"]["x"], i["frame"]["y"]) for i in shown]
    check(len(places) == len(set(places)), "visible items share a position", shown)
    titles = [i["title"] for i in items]
    check(len(titles) == len(set(titles)), "an item is listed twice: %s" % titles)
    clicked = subprocess.run([smoke.peek, "menu", "--pid", str(pid), "--extras", "--click", hidden[0]["title"]],
                             capture_output=True, text=True)
    check(clicked.returncode == 0, "click failed: " + clicked.stderr.strip())
    for _ in range(20):  # the app opens its panel after the press returns
        if any(line.startswith("window ") for line in read_lines(log)):
            break
        time.sleep(0.1)
    check(any(line.startswith("window ") for line in read_lines(log)), "the hidden item wasn't clicked")


def key_and_type_name_the_receiver(smoke):
    """With a target the keys reach it, and the CLI and MCP results say who received them."""
    pid, log = smoke.launch()
    sent = subprocess.run(
        [smoke.peek, "key", "--key", "k", "--pid", str(pid), "--format", "json"], capture_output=True, text=True
    )
    check(sent.returncode == 0, "key failed: " + sent.stderr.strip())
    results = [json.loads(sent.stdout)]
    mcp = MCP(smoke.peek)
    try:
        mcp.send("tools/call", {"name": "peek_type", "arguments": {"pid": pid, "text": "t"}})
        results.append(json.loads(mcp.receive()["result"]["content"][0]["text"]))
    finally:
        mcp.close()
    check([r.get("sentTo", {}).get("pid") for r in results] == [pid, pid], "wrong receiver", results)
    for _ in range(10):  # the app handles the keys after peek returns
        if len(keys(log)) == 2:
            break
        time.sleep(0.1)
    check(keys(log) == ["k", "t"], "the app got %s" % keys(log))


def an_alert_on_a_sheet_is_reached(smoke):
    """An alert on a sheet, as an edit sheet confirms a removal. macOS 27 draws it in an
    on-screen window accessibility can't reach, in front of the app's other windows: `--pid`
    must pass over that window, a hit-test must find the alert's button rather than the
    content under the sheets, and "Remove" must press the alert's button, not "Remove Item…"
    or "Remove Me"."""
    pid, log = smoke.launch()
    code, report, _ = smoke.run({"pid": pid, "steps": [
        press("Open Sheet"), press("Remove Item…"), expect(role="Button", title="Cancel")
    ]})
    check(code == 0, "the alert didn't open", report)
    found = subprocess.run(
        [smoke.peek, "find", "--pid", str(pid), "--role", "Button", "--title", "Remove", "--format", "json"],
        capture_output=True, text=True,
    )
    check(found.returncode == 0, "find --pid failed: " + found.stderr.strip())
    button = [node for node in json.loads(found.stdout) if node["title"] == "Remove"]
    check(len(button) == 1, "the alert's button wasn't found: " + found.stdout)
    frame = button[0]["frame"]
    x, y = frame["x"] + frame["width"] // 2, frame["y"] + frame["height"] // 2
    hit = subprocess.run(
        [smoke.peek, "find", "--pid", str(pid), "--x", str(x), "--y", str(y), "--format", "json"],
        capture_output=True, text=True,
    )
    check(hit.returncode == 0 and json.loads(hit.stdout).get("title") == "Remove",
          "hit-test found: " + hit.stdout + hit.stderr)
    code, report, _ = smoke.run({"pid": pid, "steps": [press("Remove")]})
    check(code == 0, "the press failed", report)
    for _ in range(10):  # the alert's handler runs after the press returns
        if "removed" in read_lines(log):
            break
        time.sleep(0.1)
    check("removed" in read_lines(log), "the alert's Remove wasn't pressed")


def a_press_that_removes_its_button_may_have_worked(smoke):
    """SwiftUI often, not always, answers such a press with a general failure though it ran. Then
    `action` must say so rather than advise another action; otherwise it must succeed. Either
    way `--verify` must show what changed, `--all` must press the rest, and a run must go on to
    the step that checks. The unit tests cover each answer on its own."""
    warnings = []

    def warned(text):
        """Whether peek passed on a general failure."""
        warnings.append("may have worked" in text)
        return warnings[-1]

    def act(pid, *arguments):
        return subprocess.run(
            [smoke.peek, "action", "--pid", str(pid), "--do", "Press", "--role", "Button", *arguments],
            capture_output=True, text=True,
        )

    def vanished(log):
        return [line for line in read_lines(log) if line.startswith("vanished")]

    def launch():
        """SwiftUI builds its accessibility tree only once something reads it."""
        pid, log = smoke.launch()
        code, report, _ = smoke.run({"pid": pid, "steps": [expect(role="Button", title="Vanish 1")]})
        check(code == 0, "no Vanish button", report)
        return pid, log

    pid, log = launch()
    plain = act(pid, "--title", "Vanish 1")
    check(vanished(log) == ["vanished 1"], "the press didn't run: " + plain.stderr)
    check(plain.returncode == (1 if warned(plain.stderr) else 0), "action: " + plain.stdout + plain.stderr)

    pid, _ = launch()
    diff = act(pid, "--title", "Vanish 1", "--verify", "diff", "--format", "json")
    check(diff.returncode == 0, "--verify diff failed: " + diff.stderr)
    result = json.loads(diff.stdout)
    check(warned(result.get("warning", "")) == ("warning" in result), "another warning", result)
    check(any(node.get("value") == "Gone 1" for node in result["diff"]["added"]), "not in the diff", result)

    for mode, line in (("diff", "+ StaticText  value=\"Gone 1\""), ("tree", "── StaticText  value=\"Gone 1\"")):
        pid, _ = launch()
        shown = act(pid, "--title", "Vanish 1", "--verify", mode)
        verb = "Sent" if warned(shown.stdout) else "Performed"
        check(shown.returncode == 0 and verb + " 'Press'" in shown.stdout and line in shown.stdout,
              "--verify %s as text: %s" % (mode, shown.stdout + shown.stderr))

    pid, log = launch()
    every = act(pid, "--title", "Vanish", "--all")
    check(vanished(log) == ["vanished 1", "vanished 2"], "--all pressed %s: %s" % (vanished(log), every.stderr))
    check(every.returncode == (1 if warned(every.stderr) else 0), "--all: " + every.stdout + every.stderr)

    pid, _ = launch()
    code, report, _ = smoke.run({"pid": pid, "steps": [press("Vanish 1"), expect(value="Gone 1")]})
    check(code == 0, "the run failed", report)
    warned(report["steps"][0]["detail"])
    print("      %d of %d presses answered with a general failure" % (sum(warnings), len(warnings)))


SCENARIOS = [
    every_step_passes,
    a_wrong_label_stops_the_run,
    a_label_in_another_field_is_named,
    a_late_element_is_waited_for,
    several_matches_are_named,
    absent_waits_until_gone,
    absent_is_not_fooled_by_a_window_on_top,
    absent_passes_once_a_window_closes,
    absent_cannot_read_a_closed_but_kept_window,
    steps_follow_a_newly_opened_window,
    the_first_match_survives_a_slow_element,
    absent_warns_about_a_label_never_seen,
    absent_fails_when_the_app_quits,
    a_frozen_app_is_reported,
    absent_fails_on_a_background_tab,
    activate_brings_a_background_tab_forward,
    activate_wont_guess_between_tabs_with_one_title,
    activate_waits_for_an_app_busy_switching_tabs,
    activate_finds_a_tab_that_shows_once_the_app_is_active,
    a_bad_step_runs_nothing,
    two_targets_are_rejected,
    an_unbundled_app_is_brought_forward,
    keys_never_reach_another_app,
    typing_stops_when_another_app_comes_forward,
    an_mcp_server_notices_another_app_in_front,
    require_focus_sends_only_to_the_keyboards_owner,
    clicks_see_a_floating_panel,
    an_open_panel_wins_over_a_closed_window,
    hidden_status_items_say_so,
    key_and_type_name_the_receiver,
    an_alert_on_a_sheet_is_reached,
    the_front_sheet_wins_among_equal_labels,
    a_floating_window_is_found_by_pid,
    wait_follows_the_front_window,
    verify_survives_its_panel_closing,
    activate_brings_floating_windows_forward,
    clicks_by_window_id_reach_its_sheets,
    a_press_that_removes_its_button_may_have_worked,
    the_focused_element_is_reported,
    tree_says_when_text_is_cut,
    mcp_returns_captures_and_failures_inline,
    mcp_runs_take_turns,
]


def main():
    parser = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    parser.add_argument("--peek", help="peek binary to test (default: build and use .build/debug/peek)")
    parser.add_argument("scenarios", nargs="*", help="scenario names (default: all)")
    args = parser.parse_args()
    chosen = [s for s in SCENARIOS if not args.scenarios or s.__name__ in args.scenarios]
    unknown = set(args.scenarios) - {s.__name__ for s in SCENARIOS}
    if unknown:
        parser.error("unknown scenario(s): " + ", ".join(sorted(unknown)))

    smoke = Smoke(args.peek)
    failures = 0
    try:
        smoke.build()
        for scenario in chosen:
            start = time.time()
            try:
                scenario(smoke)
                print("PASS  %-48s %5.1fs" % (scenario.__name__, time.time() - start))
            except Exception as error:
                failures += 1
                print("FAIL  %-48s %5.1fs\n      %s" % (scenario.__name__, time.time() - start,
                                                       str(error).replace("\n", "\n      ")))
                if not isinstance(error, AssertionError):
                    traceback.print_exc()
            finally:
                for pid in smoke.pids:
                    try:
                        os.kill(pid, 9)
                    except ProcessLookupError:
                        pass
    finally:
        smoke.clean_up()
    print("%d of %d scenarios passed" % (len(chosen) - failures, len(chosen)))
    sys.exit(1 if failures else 0)


if __name__ == "__main__":
    main()
