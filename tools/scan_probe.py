#!/usr/bin/env python3
"""scan_probe.py: runs IdeaScout's quick scan outside the app, so a fault can be found in seconds, not phone builds.

It sends the app's own prompts (read from IdeaScout/AI/QuickIdeas.swift, so they can't drift) to Claude with the same
settings as the app, prints what came back and what the app's link check would keep, and saves the raw replies to a
folder you name (useful as test samples; they hold no key).

The API key is read from the Mac's Keychain, never from a file or the command line. Add it once with:
    security add-generic-password -a "$USER" -s ideascout-probe -w
(it asks for the key without showing it).

Usage: python3 tools/scan_probe.py "dog groomers who run a small salon" [--out DIR] [--ideas-only]
Cost: about 1 cent for the ideas, about 5–10 cents for the web look-up.
"""

import argparse
import json
import pathlib
import re
import subprocess
import sys
import time
from urllib.parse import parse_qsl, urlencode, urlsplit

import anthropic

REPO = pathlib.Path(__file__).resolve().parent.parent
SWIFT = (REPO / "IdeaScout/AI/QuickIdeas.swift").read_text()
WRITER = "claude-sonnet-5-5"   # ScanStep.writing.mixedModelID
SEARCHER = "claude-haiku-5-5"  # ScanStep.reading.mixedModelID (the web search client)
BLOCKED = ["apps.apple.com", "itunes.apple.com", "replit.com"]  # check against Undercut.blockedDomains below


def swift_text(name):
    """A Swift multi-line string constant from QuickIdeas.swift, with line continuations joined as Swift does."""
    match = re.search(rf'static let {name} = """\n(.*?)\n\s*"""', SWIFT, re.S)
    if not match:
        sys.exit(f"Couldn't find {name} in QuickIdeas.swift")
    lines = [line.strip() for line in match.group(1).split("\n")]
    return "".join(line[:-1] if line.endswith("\\") else line + "\n" for line in lines).strip()


def blocked_domains():
    text = (REPO / "IdeaScout/AI/Undercut.swift").read_text()
    match = re.search(r"static let blockedDomains[^=]*=\s*\[(.*?)\]", text, re.S)
    return re.findall(r'"([^"]+)"', match.group(1)) if match else BLOCKED


def key():
    try:
        return subprocess.run(["security", "find-generic-password", "-s", "ideascout-probe", "-w"],
                              check=True, capture_output=True, text=True).stdout.strip()
    except subprocess.CalledProcessError:
        sys.exit('No key in the Keychain. Add it with: security add-generic-password -a "$USER" -s ideascout-probe -w')


SIZES, TOOLS = ["Small", "Medium", "Large"], ["Claude Code", "Cursor", "Lovable", "Replit"]
IDEAS_SCHEMA = {"type": "object", "properties": {"ideas": {"type": "array", "items": {
    "type": "object",
    "properties": {"title": {"type": "string"}, "pitch": {"type": "string"}, "problem": {"type": "string"},
                   "who": {"type": "string"}, "features": {"type": "array", "items": {"type": "string"}},
                   "money": {"type": "string"}, "why": {"type": "string"},
                   "size": {"type": "string", "enum": SIZES}, "tool": {"type": "string", "enum": TOOLS}},
    "required": ["title", "pitch", "problem", "who", "features", "money", "why", "size", "tool"],
    "additionalProperties": False}}}, "required": ["ideas"], "additionalProperties": False}
LOOKUP_SCHEMA = {"type": "object", "properties": {"ideas": {"type": "array", "items": {
    "type": "object",
    "properties": {"number": {"type": "integer"}, "closest_app": {"type": "string"}, "closest_url": {"type": "string"},
                   "price": {"type": "string"},
                   "voices": {"type": "array", "items": {"type": "object",
                                                         "properties": {"text": {"type": "string"}, "url": {"type": "string"}},
                                                         "required": ["text", "url"], "additionalProperties": False}}},
    "required": ["number", "closest_app", "closest_url", "price", "voices"],
    "additionalProperties": False}}}, "required": ["ideas"], "additionalProperties": False}


def structured(client, model, system, prompt, schema):
    """One structured call, as ClaudeClient.requestBody sends it."""
    extra = {"output_config": {"effort": "low", "format": {"type": "json_schema", "schema": schema}}}
    headers = {}
    if not model.startswith("claude-haiku"):
        extra["fallbacks"] = "default"
        headers["anthropic-beta"] = "server-side-fallback-2026-07-01"  # as ClaudeClient sends it
    reply = client.messages.create(model=model, max_tokens=32000, system=system,
                                   messages=[{"role": "user", "content": prompt}], extra_body=extra,
                                   extra_headers=headers,
                                   timeout=300)  # the SDK requires a timeout for a non-streamed 32k reply
    return reply.model_dump()


def text_of(reply):
    return "".join(b.get("text", "") for b in reply["content"] if b["type"] == "text")


def search(client, system, prompt, max_uses):
    """The web search, as ClaudeClient.searchWeb sends it: cited links appended after each text block."""
    messages, text, sources, replies = [{"role": "user", "content": prompt}], "", set(), []
    for _ in range(4):
        reply = client.messages.create(
            model=SEARCHER, max_tokens=16000, system=system, messages=messages,
            tools=[{"type": "web_search_20250305", "name": "web_search", "max_uses": max_uses,
                    "blocked_domains": blocked_domains()}],
            extra_body={"output_config": {"effort": "low"}}).model_dump()
        replies.append(reply)
        for block in reply["content"]:
            if block["type"] == "text":
                text += block.get("text", "")
                cited = []
                for c in block.get("citations") or []:
                    if c.get("url"):
                        sources.add(c["url"])
                        if c["url"] not in cited:
                            cited.append(c["url"])
                if cited:
                    text += " [" + "] [".join(cited) + "]"
            elif block["type"] == "web_search_tool_result" and isinstance(block.get("content"), list):
                sources.update(r["url"] for r in block["content"] if r.get("url"))
        if reply["stop_reason"] != "pause_turn":
            break
        messages.append({"role": "assistant", "content": reply["content"]})
    return text, sources, replies


def link_key(link):
    """QuickIdeas.linkKey: site and path, no scheme, www, trailing slash, fragment or tracking tags."""
    parts = urlsplit(link.strip())
    host = (parts.hostname or "").lower()
    if not host:
        return None
    host = host[4:] if host.startswith("www.") else host
    query = [(k, v) for k, v in parse_qsl(parts.query, keep_blank_values=True)
             if not k.lower().startswith("utm_") and k.lower() not in ("fbclid", "gclid", "ref")]
    return host + parts.path.rstrip("/") + ("?" + urlencode(query) if query else "")


def site(link):
    host = (urlsplit(link).hostname or "").lower()
    return host[4:] if host.startswith("www.") else host


def main():
    parser = argparse.ArgumentParser()
    parser.add_argument("area")
    parser.add_argument("--out", default=None, help="folder for the raw replies")
    parser.add_argument("--ideas-only", action="store_true")
    args = parser.parse_args()
    client = anthropic.Anthropic(api_key=key())
    out = pathlib.Path(args.out) if args.out else None
    if out:
        out.mkdir(parents=True, exist_ok=True)

    start = time.time()
    reply = structured(client, WRITER, swift_text("instructions"), "Area: " + args.area, IDEAS_SCHEMA)
    ideas = json.loads(text_of(reply))["ideas"][:5]
    print(f"\n== Step 1: {len(ideas)} ideas in {time.time() - start:.1f}s, usage {reply['usage']['input_tokens']} in / "
          f"{reply['usage']['output_tokens']} out")
    for n, idea in enumerate(ideas, 1):
        print(f"{n}. {idea['title']} ({idea['size']}, {idea['tool']}): {idea['pitch']}")
    if out:
        (out / "ideas.json").write_text(json.dumps(reply, indent=1))
    if args.ideas_only:
        return

    start = time.time()
    prompt = "Area: " + args.area + "\n" + "\n".join(f"{n}. {i['title']}: {i['pitch']}" for n, i in enumerate(ideas, 1))
    searches_allowed = int(re.search(r"static let lookUpSearches = (\d+)", SWIFT).group(1))
    text, sources, replies = search(client, swift_text("lookUpInstructions"), prompt, searches_allowed)
    searches = sum((r["usage"].get("server_tool_use") or {}).get("web_search_requests", 0) for r in replies)
    sites = sorted({site(s) for s in sources})
    print(f"\n== Step 2a: web search in {time.time() - start:.1f}s: {searches} searches, {len(sources)} pages from "
          f"{len(sites)} sites, {len(text)} characters of research")
    print("Sites: " + ", ".join(sites))
    if out:
        (out / "search.json").write_text(json.dumps(replies, indent=1))

    start = time.time()
    reply = structured(client, SEARCHER, swift_text("lookUpFormatInstructions"), "Research:\n" + text[:12000], LOOKUP_SCHEMA)
    found = json.loads(text_of(reply))["ideas"]
    print(f"\n== Step 2b: format in {time.time() - start:.1f}s")
    known = {link_key(s) for s in sources}
    for entry in found:
        n = entry["number"]
        title = ideas[n - 1]["title"] if 0 < n <= len(ideas) else "?"
        ok = link_key(entry["closest_url"] or "") in known
        print(f"{n}. {title}\n   closest: {entry['closest_app'] or '-'} {entry['closest_url'] or ''} "
              f"{'KEPT' if entry['closest_app'] and ok else 'dropped (link not among pages)' if entry['closest_app'] else ''}"
              f" {entry['price']}")
        for v in entry["voices"]:
            print(f"   says: {v['text'][:90]} [{site(v['url'])}] {'KEPT' if link_key(v['url']) in known else 'dropped'}")
    if out:
        (out / "format.json").write_text(json.dumps(reply, indent=1))


if __name__ == "__main__":
    main()
