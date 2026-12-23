<!--
SPDX-FileCopyrightText: 2026 Luke Galea
SPDX-License-Identifier: MIT
-->

# The steward screens in ash_enterprise

The package ships no screens. ash_enterprise has an import, resolve and review flow at `/app/mdm/*`, built on it.

![The import wizard's mapping step: two CSV columns matched to fields of the person
record and one left unmapped, an AI proposal button, and the active mapping listed as data.](screenshots/mdm-import-mapping.png)

Mapping a new customer schema is a draft the machine proposes and a person
activates — never a release. Total accounting is the activation gate: every
golden attribute is mapped, or explicitly unmapped with a because. A golden
resource that exports `mdm_mapped_attributes/0` narrows that to the
attributes its mappings govern.

![The steward queue's side-by-side diff: the staged record's values against
the golden's, with the survivorship winner highlighted — the golden's own
values beat a fold.](screenshots/mdm-steward-queue.png)

Low-confidence matches wait here as person-gated decisions: **confirm**
merges the staged record into the golden, **reject** keeps it a record of
its own, and **unsure** records the verdict and leaves the candidate open
for a senior steward.

![The golden records table after an import.](screenshots/mdm-golden-lineage.png)

Merge lineage is data (`merged`/`master_id` plus the `SourceIdentity`
XREF), so "where did this golden come from" is one query. Review-banded
matches run the ash_enterprise `mdm.steward_review` BPMN process, and banding itself is a DMN decision table; the
import's land/stage/match stages are host code today. These are ash_enterprise's screens.
