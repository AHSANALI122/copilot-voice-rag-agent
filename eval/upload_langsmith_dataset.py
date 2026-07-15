#!/usr/bin/env python3
"""F13: uploads eval/golden_dataset.json to LangSmith as a Dataset, so the F11 golden dataset
can be browsed and compared against in the LangSmith UI (spec F13 AC: "golden dataset is in
LangSmith and an eval run is complete").

This is the one deliberate exception to this project's "eval/ stays stdlib-only" rule (see
generate_sample_pdf.py, run_eval.py) -- there is no stdlib way to talk to LangSmith's API, and
this is a one-time/occasional admin script, not part of the live n8n request path, so pulling in
the `langsmith` package here doesn't touch production.

Install (once): pip install langsmith

Usage:
  LANGCHAIN_API_KEY=<your key> python eval/upload_langsmith_dataset.py
  (LANGCHAIN_ENDPOINT / LANGCHAIN_PROJECT are read the same as n8n's env vars if set; the
  client defaults both sensibly otherwise)

After this script finishes, run the eval itself with LangSmith tracing on (JUDGE_MODE aside --
tracing just needs LANGCHAIN_TRACING_V2=true in the n8n container's .env, see SETUP.md F13):
  python eval/run_eval.py
Then open the LangSmith UI -> Datasets -> the project name printed below -> "New Experiment" /
run an evaluate() comparison against this dataset. (A scripted evaluate() run is deliberately
not wired up here -- it requires choosing an evaluator function, which is a judgment call best
made interactively in the UI the first time; automate it later once that shape is settled.)
"""
import json
import os
import sys

try:
    from langsmith import Client
except ImportError:
    print("Missing dependency. Install it with: pip install langsmith")
    sys.exit(1)

HERE = os.path.dirname(os.path.abspath(__file__))
DATASET_PATH = os.path.join(HERE, "golden_dataset.json")
DATASET_NAME = os.environ.get("LANGSMITH_DATASET_NAME", "voicerag-golden-dataset")


def main():
    api_key = os.environ.get("LANGCHAIN_API_KEY", "")
    if not api_key:
        print("LANGCHAIN_API_KEY must be set (same key used by n8n's LangSmith tracing).")
        sys.exit(1)

    client = Client(api_key=api_key, api_url=os.environ.get("LANGCHAIN_ENDPOINT") or None)

    with open(DATASET_PATH, encoding="utf-8") as f:
        items = json.load(f)

    existing = list(client.list_datasets(dataset_name=DATASET_NAME))
    if existing:
        dataset = existing[0]
        print("Reusing existing dataset '{}' ({})".format(DATASET_NAME, dataset.id))
    else:
        dataset = client.create_dataset(
            DATASET_NAME,
            description="F11 golden dataset (8 in-scope + 2 out-of-scope) for the MA "
                         "Enterprises handbook fixture -- see eval/golden_dataset.json.",
        )
        print("Created dataset '{}' ({})".format(DATASET_NAME, dataset.id))

    for item in items:
        client.create_example(
            inputs={"question": item["question"]},
            outputs={
                "type": item["type"],
                "expected_source": item.get("expected_source"),
                "expected_keywords": item.get("expected_keywords", []),
            },
            dataset_id=dataset.id,
            metadata={"id": item["id"]},
        )

    print("Uploaded {} examples to '{}'.".format(len(items), DATASET_NAME))
    print("Next: run eval/run_eval.py with LangSmith tracing on, then open the LangSmith UI "
          "and start a comparison run ('New Experiment') against this dataset.")


if __name__ == "__main__":
    main()
