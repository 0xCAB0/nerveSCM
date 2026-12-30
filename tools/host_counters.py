"""Restricted XP host metadata adapter. No serial handles, data bytes or CNC requests.

Qualification policy (S06 / review V6-V7, decision D33):

  * access success, expected-instance evidence and suitability for rate
    comparison are three separate results;
  * `Active` is validated (TRUE/FALSE); a missing value stays unknown
    (`None`), a malformed value rejects the reply;
  * the expected-instance policy is run-relative by default (the first
    successful sample defines the set); an approved plan may tighten it via
    `Counters(expected={"count": n})` or `expected={"names": [...]}`. No COM
    port is ever inferred from a P-label;
  * rates require `Active=TRUE` on both endpoint samples and are withheld
    across any TRUE/FALSE/unknown change (`rate_withheld`);
  * an error counter present in one sample and absent in the next breaks
    error comparability: the gap is marked (`error_gap`), never silently
    bridged, and no reset time or cause is inferred.
"""

import fcntl
import os
import re
import subprocess
import time
from contextlib import contextmanager


COMMAND = r"cmd.exe /d /c wmic /namespace:\\root\wmi path MSSerial_PerformanceInformation get /value"
ERRORS = {
    "BufferOverrunErrorCount": "buffer_overruns",
    "FrameErrorCount": "frame_errors",
    "ParityErrorCount": "parity_errors",
    "SerialOverrunErrorCount": "serial_overruns",
}
COUNTS = {"ReceivedCount": "rx", "TransmittedCount": "tx", **ERRORS}
COUNTER_KEYS = set(COUNTS.values())
INTERVAL = 5
LIMIT = 15 * 60
TIMEOUT = 10
MAX_REPLY = 64 * 1024
SOCKET = "session.sock"  # Relative to the new, mode-0700 session directory.


class Failure(Exception):
    """Only sanitized reasons from this module are included in the journal."""


def parse(reply, status):
    if len(reply) > MAX_REPLY:
        raise Failure("oversized_response")
    if reply.startswith((b"\xff\xfe", b"\xfe\xff")):
        encoding = "utf-16"
    else:
        encoding = "utf-16-le" if b"\x00" in reply else "utf-8-sig"
    text = reply.decode(encoding, errors="replace").replace("\r\r\n", "\n").replace("\r\n", "\n")
    # XP can report a Win32 failure on stderr and still return success.
    if re.search(r"denegado|denied|0x80070005", text, re.I):
        raise Failure("access_denied")
    if status != 0:
        raise Failure("ssh_or_command_failed")
    if not text.strip() or "\ufffd" in text:
        raise Failure("missing_or_invalid_response")

    ports = {}
    for block in re.split(r"\n[ \t]*\n+", text.strip()):
        fields = {}
        for line in block.splitlines():
            name, sep, value = line.strip().partition("=")
            if not sep or name in fields or (name not in COUNTS and name not in ("Active", "InstanceName")):
                raise Failure("unexpected_wmi_output")
            fields[name] = value.strip()
        instance = fields.get("InstanceName")
        if not instance or instance in ports or not instance.isprintable():
            raise Failure("missing_or_duplicate_instance")
        counters = {}
        for name, key in COUNTS.items():
            value = fields.get(name)
            if not value and name in ERRORS:
                continue
            if not value or not re.fullmatch(r"[0-9]{1,20}", value):
                raise Failure("invalid_counter")
            counters[key] = int(value)
        # Active is validated, never discarded: missing stays unknown, a
        # malformed value rejects the reply (S06 / V6).
        active = fields.get("Active")
        if active is None:
            counters["active"] = None
        elif active == "TRUE":
            counters["active"] = True
        elif active == "FALSE":
            counters["active"] = False
        else:
            raise Failure("invalid_active_value")
        ports[instance] = counters
    return ports


class Counters:
    """Interval estimates on the Linux receipt clock, in host characters/second.

    `expected` is the approved plan's instance expectation (optional):
    `{"count": n}` or `{"names": [...]}`. Without it the policy is
    run-relative: the first successful sample defines the expected set.
    """

    def __init__(self, expected=None):
        self.previous = {}
        self.last_ms = None
        self.epoch = 1
        self.expected = expected
        self._expected_checked = False

    def _check_expected(self, current):
        if self.expected is None or self._expected_checked:
            return
        names = set(current)
        if "count" in self.expected and len(names) != self.expected["count"]:
            raise Failure("expected_instance_count")
        if "names" in self.expected and names != set(self.expected["names"]):
            raise Failure("expected_instances_not_observed")
        self._expected_checked = True

    def add(self, current, now_ms):
        if self.previous and current.keys() != self.previous.keys():
            raise Failure("instance_set_changed")
        self._check_expected(current)
        if not self.previous:
            quality = "baseline"
        elif any(value < self.previous[port][key] for port, counts in current.items()
                 for key, value in counts.items()
                 if key in COUNTER_KEYS and key in self.previous[port]):
            self.epoch += 1
            quality = "counter_decrease"
        elif now_ms <= self.last_ms:
            quality = "clock_discontinuity"
        else:
            quality = "approximate_host_rate"

        rows = []
        for i, port in enumerate(sorted(current), 1):
            row = dict(current[port], instance=f"P{i}", quality=quality, epoch=self.epoch)
            if quality == "approximate_host_rate":
                # Rates require Active=TRUE on both endpoints; any other
                # state withholds the rate explicitly (S06 / V6).
                if current[port].get("active") is True and self.previous[port].get("active") is True:
                    for key in ("rx", "tx"):
                        delta = row[key] - self.previous[port][key]
                        row[key + "_per_s"] = round(delta * 1000 / (now_ms - self.last_ms), 3)
                else:
                    row["rate_withheld"] = "active_not_true"
            # An error counter that disappears breaks error comparability;
            # mark the gap, never date a reset or infer its cause (V7).
            missing = sorted(key for key in ERRORS.values()
                             if key in self.previous.get(port, {}) and key not in current[port])
            if missing:
                row["error_gap"] = missing
            rows.append(row)
        self.previous, self.last_ms = current, now_ms
        return rows


@contextmanager
def process(folder, *options, capture=False):
    # Passwords are handled only by OpenSSH on the controlling terminal.
    cmd = ["ssh", "-T", "-a", "-x", "-n", "-S", SOCKET,
           "-o", "ClearAllForwardings=yes", "-o", "StrictHostKeyChecking=yes",
           "-o", "UpdateHostKeys=no", "-o", "PermitLocalCommand=no",
           "-o", "ControlPersist=no", "-o", "NumberOfPasswordPrompts=1",
           "-o", "ConnectionAttempts=1", "-o", "ConnectTimeout=5", *options]
    child = subprocess.Popen(
        cmd, cwd=folder, stdin=subprocess.DEVNULL,
        stdout=subprocess.PIPE if capture else subprocess.DEVNULL,
        stderr=subprocess.STDOUT if capture else None,
        env=dict(os.environ, SSH_ASKPASS_REQUIRE="never"),
    )
    try:
        yield child
    finally:
        if child.poll() is None:
            child.terminate()
            try:
                child.wait(timeout=2)
            except subprocess.TimeoutExpired:
                child.kill()
                child.wait()
        if child.stdout is not None:
            child.stdout.close()


@contextmanager
def exclusive(folder):
    """Keep simultaneous recorder invocations from multiplying XP load."""
    fd = os.open(folder.parent, os.O_RDONLY | os.O_DIRECTORY | os.O_NOFOLLOW)
    try:
        try:
            fcntl.flock(fd, fcntl.LOCK_EX | fcntl.LOCK_NB)
        except BlockingIOError as exc:
            raise Failure("already_running") from exc
        yield
    finally:
        os.close(fd)


@contextmanager
def session(folder):
    """One foreground OpenSSH master with a local Unix control socket only."""
    with exclusive(folder), process(folder, "-M", "-N", "xp") as master:
        deadline = time.monotonic() + 45
        while not (folder / SOCKET).is_socket():
            if master.poll() is not None or time.monotonic() >= deadline:
                raise Failure("login_failed_or_timed_out")
            time.sleep(0.05)
        yield


def query(folder, read_keys, timeout):
    # If the master goes away, fail locally instead of opening a new connection.
    deadline = time.monotonic() + timeout
    with process(folder, "-o", "ControlMaster=no", "-o", "BatchMode=yes",
                 "-o", "ProxyCommand=false", "xp", COMMAND, capture=True) as child:
        while True:
            read_keys()
            left = deadline - time.monotonic()
            if left <= 0:
                raise Failure("query_timeout")
            try:
                reply, _ = child.communicate(timeout=min(left, 0.1))
                return reply, child.returncode
            except subprocess.TimeoutExpired as exc:
                if exc.output and len(exc.output) > MAX_REPLY:
                    raise Failure("oversized_response")
