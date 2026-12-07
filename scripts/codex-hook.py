#!/usr/bin/env python3
"""compute-node: add or remove the Codex SessionStart hook that prints the agent rules.

    codex-hook.py on  CODEX_DIR COMMAND
    codex-hook.py off CODEX_DIR COMMAND

`on` puts one group {matcher, [command handler]} into CODEX_DIR/hooks.json (other hooks are
kept) and trusts it in CODEX_DIR/config.toml: Codex only runs a user hook whose
[hooks.state."<hooks.json>:session_start:<group>:<handler>"] trusted_hash matches the hook
(codex-rs hooks/src/engine/discovery.rs hook_hash, Codex 0.167). The trust table sits between
"# BEGIN compute-node" / "# END compute-node" comments at the end of config.toml.
`off` removes both. Files are only rewritten when their content changes.
"""
import hashlib
import json
import os
import re
import sys

EVENT = "SessionStart"
EVENT_KEY = "session_start"
# not "resume"/"fork": the history already holds the rules, and Codex would add them again
MATCHER = "startup|clear|compact"
BEGIN, END = "# BEGIN compute-node", "# END compute-node"


def trust_hash(command):
    ident = {"event_name": EVENT_KEY, "matcher": MATCHER,
             "hooks": [{"type": "command", "command": command, "timeout": 600, "async": False}]}
    s = json.dumps(ident, sort_keys=True, separators=(",", ":"), ensure_ascii=False)
    return "sha256:" + hashlib.sha256(s.encode()).hexdigest()


def ours(group, command):
    return any(h.get("command") == command for h in group.get("hooks", []))


def write_if_changed(path, text):
    old = open(path).read() if os.path.exists(path) else None
    if old == text:
        print(f"    unchanged: {path}")
        return
    tmp = path + ".cn-new"
    with open(tmp, "w") as f:
        f.write(text)
    os.replace(tmp, path)
    print(f"    updated: {path}")


def strip_block(text):
    return re.sub(r"\n*^" + re.escape(BEGIN) + r"$.*?^" + re.escape(END) + r"$\n?", "\n", text,
                  flags=re.M | re.S).rstrip("\n")


def check_toml(text, path):
    try:
        import tomllib
    except ImportError:  # Python < 3.11: no parser to check with
        return
    try:
        tomllib.loads(text)
    except tomllib.TOMLDecodeError as e:
        sys.exit(f"codex-hook: {path} would not be valid TOML ({e}); left unchanged")


def main():
    if len(sys.argv) != 4 or sys.argv[1] not in ("on", "off"):
        sys.exit(__doc__)
    mode, codex_dir, command = sys.argv[1:]
    hooks_path = os.path.join(codex_dir, "hooks.json")
    conf_path = os.path.join(codex_dir, "config.toml")

    data = {}
    if os.path.exists(hooks_path):
        with open(hooks_path) as f:
            data = json.load(f)
    events = data.setdefault("hooks", {})
    groups = [g for g in events.get(EVENT, []) if not ours(g, command)]
    index = None
    if mode == "on":
        mine = {"matcher": MATCHER, "hooks": [{"type": "command", "command": command}]}
        old = events.get(EVENT, [])
        # keep the group where it is when it is already there, so its trust key stays valid
        at = next((i for i, g in enumerate(old) if ours(g, command)), len(groups))
        groups.insert(min(at, len(groups)), mine)
        index = groups.index(mine)
    if groups:
        events[EVENT] = groups
    else:
        events.pop(EVENT, None)

    conf = open(conf_path).read() if os.path.exists(conf_path) else ""
    rest = strip_block(conf)
    new_conf = rest + "\n" if rest else ""
    if mode == "on":
        key = f"{hooks_path}:{EVENT_KEY}:{index}:0"
        header = '[hooks.state."' + key.replace("\\", "\\\\").replace('"', '\\"') + '"]'
        if header in rest:  # trusted (or disabled) in Codex itself: leave that alone
            print(f"    {conf_path} already has {header}: left as is")
            new_conf = conf
        else:
            new_conf = (rest + "\n\n" if rest else "") + \
                f'{BEGIN}\n{header}\ntrusted_hash = "{trust_hash(command)}"\n{END}\n'
    if new_conf != conf:
        check_toml(new_conf, conf_path)

    if mode == "off" and not events and set(data) == {"hooks"}:
        if os.path.exists(hooks_path):
            os.remove(hooks_path)
            print(f"    removed: {hooks_path}")
    elif events or os.path.exists(hooks_path):
        write_if_changed(hooks_path, json.dumps(data, indent=2) + "\n")
    if new_conf != conf:
        write_if_changed(conf_path, new_conf)
    elif os.path.exists(conf_path):
        print(f"    unchanged: {conf_path}")


if __name__ == "__main__":
    main()
