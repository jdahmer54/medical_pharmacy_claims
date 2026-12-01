#!/usr/bin/env python3
"""Load this bundle's metadata into Atlan: glossary + terms, then enrich crawled assets.

Copied into each bundle as metadata/atlan/load_atlan.py by scripts/emit_metadata.py; it
reads metadata/atlan/plan.json next to it.

Prerequisites
  1. The bundle is loaded into the warehouse AND Atlan has crawled that connection, so
     the Table/Column assets already exist. This script only enriches existing assets:
     it never creates tables or columns (a wrong qualifiedName would create a stray one,
     so every table is looked up first and skipped if not found).
  2. pip install pyatlan
  3. export ATLAN_BASE_URL=https://<tenant>.atlan.com ATLAN_API_KEY=<token>

Usage
  python load_atlan.py --connection-qn default/snowflake/1712345678 --dry-run
  python load_atlan.py --connection-qn default/snowflake/1712345678 \
      [--database DB] [--schema SCHEMA] [--case upper|lower|asis] \
      [--certificate DRAFT|VERIFIED|NONE] [--pii-tag direct=PII --pii-tag indirect=Quasi-PII]

  --connection-qn  Atlan connection qualifiedName (Atlan UI: the connection's profile, or
                   any crawled asset's qualifiedName up to the database part).
  --case           How the warehouse stores names. Default: upper for snowflake, lower
                   otherwise. Check one crawled table's qualifiedName if unsure.
  --pii-tag        Map a pii class to an EXISTING Atlan tag display name (repeatable).
                   Omit to skip tagging.

What it does
  - Creates (or reuses) a glossary and one term per catalog glossary entry.
  - Sets description + certificate on every table and column found.
  - Links glossary terms to columns (appended; existing links are kept).
  - Optionally adds Atlan tags by PII class.
It is idempotent: rerunning updates descriptions and skips existing terms.
"""
import argparse
import json
import os
import pathlib
import sys

PLAN = json.loads((pathlib.Path(__file__).parent / "plan.json").read_text())


def cased(name, case):
    return name.upper() if case == "upper" else name.lower() if case == "lower" else name


def main():
    ap = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    ap.add_argument("--connection-qn", required=True)
    ap.add_argument("--database", default=PLAN["database"])
    ap.add_argument("--schema", default=PLAN["schema"])
    ap.add_argument("--case", choices=["upper", "lower", "asis"],
                    default="upper" if PLAN["connector"] == "snowflake" else "lower")
    ap.add_argument("--certificate", default="DRAFT", choices=["DRAFT", "VERIFIED", "NONE"])
    ap.add_argument("--pii-tag", action="append", default=[], help="pii_class=Atlan tag name")
    ap.add_argument("--dry-run", action="store_true", help="print the plan; no Atlan calls, no pyatlan needed")
    a = ap.parse_args()

    if "${" in f"{a.database}{a.schema}":
        sys.exit("database/schema are placeholders (bundle target was generic): pass --database and --schema")
    tag_map = dict(x.split("=", 1) for x in a.pii_tag)
    base = f"{a.connection_qn.rstrip('/')}/{cased(a.database, a.case)}/{cased(a.schema, a.case)}"
    db_base = f"{a.connection_qn.rstrip('/')}/{cased(a.database, a.case)}"

    def table_base(t):  # a table may live in its own schema (multi-schema bundles)
        return f"{db_base}/{cased(t['schema'], a.case)}" if t.get("schema") else base
    n_cols = sum(len(t["columns"]) for t in PLAN["tables"])
    print(f"glossary '{PLAN['glossary']['name']}' with {len(PLAN['terms'])} terms; "
          f"{len(PLAN['tables'])} tables / {n_cols} columns under {base}")

    if a.dry_run:
        for t in PLAN["tables"]:
            tq = f"{table_base(t)}/{cased(t['name'], a.case)}"
            print(f"  Table  {tq}")
            for c in t["columns"][:3]:
                print(f"  Column {tq}/{cased(c['name'], a.case)}  terms={c['terms']}  pii={c['pii']}")
            if len(t["columns"]) > 3:
                print(f"         ... {len(t['columns']) - 3} more columns")
        return

    if not (os.environ.get("ATLAN_BASE_URL") and os.environ.get("ATLAN_API_KEY")):
        sys.exit("set ATLAN_BASE_URL and ATLAN_API_KEY")
    try:
        from pyatlan.client.atlan import AtlanClient
        from pyatlan.errors import NotFoundError
        from pyatlan.model.assets import AtlasGlossary, AtlasGlossaryTerm, Column, Table
        from pyatlan.model.enums import CertificateStatus
    except ImportError:
        sys.exit("pip install pyatlan")

    client = AtlanClient()

    # 1. glossary + terms
    gname = PLAN["glossary"]["name"]
    try:
        glossary = client.asset.find_glossary_by_name(gname)
        print(f"reusing glossary {gname}")
    except NotFoundError:
        g = AtlasGlossary.creator(name=gname)
        g.description = PLAN["glossary"]["description"]
        glossary = client.asset.save(g).assets_created(asset_type=AtlasGlossary)[0]
        print(f"created glossary {gname}")
    term_guid = {}
    for term in PLAN["terms"]:
        try:
            found = client.asset.find_term_fast_by_name(name=term["name"], glossary_qualified_name=glossary.qualified_name)
            term_guid[term["name"]] = found.guid
            continue
        except NotFoundError:
            pass
        t = AtlasGlossaryTerm.creator(name=term["name"], glossary_guid=glossary.guid)
        t.description = term["description"]
        if term["abbreviation"]:
            t.abbreviation = term["abbreviation"]
        term_guid[term["name"]] = client.asset.save(t).assets_created(asset_type=AtlasGlossaryTerm)[0].guid
    print(f"terms ready: {len(term_guid)}")

    # 2. descriptions + certificates on existing assets
    cert = None if a.certificate == "NONE" else getattr(CertificateStatus, a.certificate)
    batch, skipped, links = [], [], []
    for t in PLAN["tables"]:
        tname = cased(t["name"], a.case)
        tq = f"{table_base(t)}/{tname}"
        try:
            client.asset.get_by_qualified_name(qualified_name=tq, asset_type=Table, attributes=["name"])
        except NotFoundError:
            skipped.append(tq)
            continue
        tu = Table.updater(qualified_name=tq, name=tname)
        tu.description = t["description"]
        if cert:
            tu.certificate_status = cert
            tu.certificate_status_message = "Synthetic demo data"
        batch.append(tu)
        for c in t["columns"]:
            cname = cased(c["name"], a.case)
            cq = f"{tq}/{cname}"
            cu = Column.updater(qualified_name=cq, name=cname)
            cu.description = c["description"]
            if cert:
                cu.certificate_status = cert
                cu.certificate_status_message = "Synthetic demo data"
            batch.append(cu)
            if c["terms"]:
                links.append((cq, [term_guid[x] for x in c["terms"] if x in term_guid]))
            if c["pii"] in tag_map:
                links.append((cq, ("TAG", tag_map[c["pii"]])))
    for i in range(0, len(batch), 50):
        client.asset.save(batch[i:i + 50])
    print(f"updated {len(batch)} assets")

    # 3. term links (append) and optional tags
    n_terms = n_tags = 0
    for qn, what in links:
        if isinstance(what, tuple):
            client.asset.add_atlan_tags(asset_type=Column, qualified_name=qn, atlan_tag_names=[what[1]])
            n_tags += 1
        elif what:
            client.asset.append_terms(asset_type=Column, qualified_name=qn,
                                      terms=[AtlasGlossaryTerm.ref_by_guid(guid=g) for g in what])
            n_terms += 1
    print(f"linked terms on {n_terms} columns; tagged {n_tags} columns")
    if skipped:
        print("NOT FOUND (crawl the connection, or fix --database/--schema/--case):\n  " + "\n  ".join(skipped))
        sys.exit(1)


if __name__ == "__main__":
    main()
