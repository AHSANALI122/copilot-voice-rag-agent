#!/usr/bin/env python3
"""F11 eval runner. Loops eval/golden_dataset.json, POSTs each question to the /ask
webhook, and prints a pass/fail-style check per item for the manual review pass the spec
calls for. Also writes eval/results.json.

Note: a Python script rather than a curl/bash loop -- this environment doesn't have jq, and
piping JSON through pure bash without it is unreliable. python (stdlib only, no deps) is
already used elsewhere in this project's tooling.

F14 note: calls /ask directly (not the voice-only /ask-public proxy) with a dedicated "eval"
tenant's real credentials, since tenant_id is now authenticated server-side, not a body field
the caller can just declare. Onboard this tenant once (see SETUP.md F14):
  insert into tenants (name, api_key_hash, voice_slug)
  values ('Eval', encode(digest('<EVAL_TENANT_KEY value>', 'sha256'), 'hex'), null);

Usage:
  WEBHOOK_SECRET=<your WEBHOOK_SECRET> EVAL_TENANT_KEY=<the eval tenant's raw key> \\
    ASK_ENDPOINT=https://rag.yourdomain.com/webhook/ask python eval/run_eval.py
  (ASK_ENDPOINT defaults to http://localhost:5678/webhook/ask if unset)
"""
import json
import os
import sys
import time
import urllib.error
import urllib.request

HERE = os.path.dirname(os.path.abspath(__file__))
DATASET_PATH = os.path.join(HERE, "golden_dataset.json")
RESULTS_PATH = os.path.join(HERE, "results.json")
ENDPOINT = os.environ.get("ASK_ENDPOINT", "http://localhost:5678/webhook/ask")
WEBHOOK_SECRET = os.environ.get("WEBHOOK_SECRET", "")
EVAL_TENANT_KEY = os.environ.get("EVAL_TENANT_KEY", "")


def ask(question, session_id):
    body = json.dumps({
        "question": question,
        "session_id": session_id,
    }).encode("utf-8")
    req = urllib.request.Request(
        ENDPOINT,
        data=body,
        headers={
            "Content-Type": "application/json",
            "X-Webhook-Secret": WEBHOOK_SECRET,
            "X-Tenant-Key": EVAL_TENANT_KEY,
        },
        method="POST",
    )
    t0 = time.time()
    try:
        with urllib.request.urlopen(req, timeout=30) as resp:
            data = json.loads(resp.read().decode("utf-8"))
            return data, time.time() - t0, resp.status
    except urllib.error.HTTPError as e:
        raw = e.read().decode("utf-8", "replace")
        try:
            data = json.loads(raw)
        except ValueError:
            data = {"error": raw}
        return data, time.time() - t0, e.code
    except urllib.error.URLError as e:
        return {"error": str(e.reason)}, time.time() - t0, None


def main():
    if not WEBHOOK_SECRET or not EVAL_TENANT_KEY:
        print("WEBHOOK_SECRET and EVAL_TENANT_KEY must both be set (F10/F14 auth) -- "
              "see this file's docstring for the one-time eval-tenant onboarding step.")
        sys.exit(1)

    with open(DATASET_PATH, encoding="utf-8") as f:
        items = json.load(f)

    results = []
    passed = 0
    for item in items:
        session_id = "eval-" + item["id"]
        data, elapsed, status = ask(item["question"], session_id)
        answer = data.get("answer", "") if isinstance(data, dict) else ""
        sources = data.get("sources", []) if isinstance(data, dict) else []

        print("=" * 70)
        print("[{id}] ({type}) {q}".format(id=item["id"], type=item["type"], q=item["question"]))
        print("  status={s}  elapsed={t:.1f}s  session_id={sid}".format(s=status, t=elapsed, sid=session_id))
        print("  answer: {a}".format(a=answer))
        print("  sources: {s}".format(s=sources))

        ok = None
        if item["type"] == "in-scope":
            expected_source = item.get("expected_source")
            keywords = item.get("expected_keywords", [])
            src_hit = (expected_source in sources) if expected_source else None
            kw_hits = [k for k in keywords if k.lower() in answer.lower()]
            ok = bool(src_hit) and (not keywords or len(kw_hits) > 0)
            print("  [check] expected_source in sources: {sh}   keyword hits: {kh}/{kw}".format(
                sh=src_hit, kh=kw_hits, kw=keywords))
        else:
            ok = "kuch nahi mila" in answer.lower()
            print("  [check] refusal detected: {ok}".format(ok=ok))

        if ok:
            passed += 1
        results.append({
            "id": item["id"], "type": item["type"], "question": item["question"],
            "answer": answer, "sources": sources, "status": status, "auto_pass": ok,
        })

    with open(RESULTS_PATH, "w", encoding="utf-8") as f:
        json.dump(results, f, indent=2, ensure_ascii=False)

    print("=" * 70)
    print("{p}/{n} auto-checks passed (this is a heuristic, not the manual pass -- eyeball".format(
        p=passed, n=len(items)))
    print("each answer above too). Wrote {out}.".format(out=RESULTS_PATH))
    print("Cross-check the bonus automated faithfulness scores (F5 judge, reused for F11):")
    print("  select * from judgements where session_id like 'eval-%' order by created_at;")


if __name__ == "__main__":
    main()
