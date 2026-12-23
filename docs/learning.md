<!--
SPDX-FileCopyrightText: 2026 Luke Galea
SPDX-License-Identifier: MIT
-->

# Rules that learn from people

```text
pair scored ──▶ a person decides ──▶ AshMdm.Learning ──▶ proposal ──▶ a person activates
     ▲            (verdicts)         (nightly, say)     (in English)          │
     └───────────────── new pairs, and waiting ones re-scored ◀───────────────┘
```

The learner re-weighs rules, drops ones whose agreement means nothing, and
searches for evidence, conflicts and guards nobody wrote. It files a proposal
only when the change does better on pairs it did not learn from by moving the
*right* pairs, then measures it once on pairs set aside from the start. A
proposal reads like this:

```text
New: A different region cuts the score to 40% of what it was.
New: The same region is 97.9% evidence on its own.
New: A different name cuts the score to 60% of what it was. Only when there is also the same email.
```

**No learned rule activates itself.** The sentences are computed from the rules
(`AshMdm.Match.Describe`), so what a person approves is what runs.

Two limits. People only judge pairs that were shown to them, so a proposal
knows nothing about pairs the rules already merge or leave out: audit a random
sample of those. And inventing rules needs the optional `ash_induction`
dependency, **which has its own licence and is not MIT**; without it the
learner re-weighs and drops.
