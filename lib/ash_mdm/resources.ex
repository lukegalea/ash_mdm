# SPDX-FileCopyrightText: 2026 Luke Galea
#
# SPDX-License-Identifier: MIT

defmodule AshMdm.Resources do
  # credo:disable-for-this-file Credo.Check.Refactor.LongQuoteBlocks
  # The macros' quotes ARE the deliverable: whole resources, macro-generated
  # on the host's base so the host's policies govern their actions natively
  # — the same posture as ash_discrete_business_events (ADR 0009 family).
  @moduledoc """
  The resource-macro entry points hosts use to instantiate ash_mdm's
  resources *on their own base*.

      defmodule MyApp.Mdm.Mapping do
        use Ash.Resource,
          domain: MyApp.Mdm,
          data_layer: AshPostgres.DataLayer

        use AshMdm.Resources, {:mapping, repo: MyApp.Repo, table: "mdm_mappings"}
      end

  Each macro defines `__ash_mdm_kind__/0` on the resource, returning its kind
  atom; read it with `AshMdm.Info.kind/1`.

  **Resource macros, not concrete modules** — a host's grants, tenancy and
  audit govern the macro-generated actions natively, because the host module
  is the resource and the package only contributes the shape.

  ## `:mapping`

  One row per (tenant, direction, source, stream, target resource) **version**.
  See `AshMdm.Mapping`. Options:

    * `:repo`, `:table` — required; the macro owns the `postgres` block
      because it also owns the **one-active** partial unique index
      (`WHERE status = 'active'` on the identity tuple) — a database-level
      guarantee that only one version of a mapping can be live at a time.
    * `:tenant?` — pass `true` when the host's base supplies
      `organization_id` (a platform base with `tenant?: true`). Adds the
      column to the one-active index and scopes activation-supersedence to
      the tenant.

  ## `:attribute_assertion`

  One append-only row per statement that an attribute of a golden record has
  a value, with its origin. See `AshMdm.Assertions`. Options:

    * `:repo`, `:table` — required; the macro owns the `postgres` block.
    * `:tenant?` — pass `true` when the host's base supplies
      `organization_id`; it joins the lookup index.
    * `:sensitive_value?` — pass `true` when the golden's attributes are
      sensitive, such as a person's name and email. Requires `:digest_secret`.
    * `:digest_secret` — `{Module, :function, args}` returning a binary, the
      key `content_digest` is an HMAC-SHA256 under. An unsalted hash of a
      low-entropy value such as a government identifier can be brute-forced,
      so it is required when `:sensitive_value?` is `true` (absent, the macro
      raises `ArgumentError` at compile time) and ignored otherwise.

  `:tenant?` needs real Ash multitenancy behind it, not only the column,
  because the digest identity is otherwise global: two tenants' identical
  statements would be one row.

  `:erase` must be a real delete. On a base with AshArchival it becomes a soft
  delete and the plaintext stays, so such a resource must opt out of
  archival. A retraction must be written on the same golden as its target,
  or an unmerge will undo it.

  The macro ships no read policy. A host whose goldens are not visible to
  everyone must gate reads on the golden itself, or this table discloses
  what the golden's own policies hide.

  ## `:completeness_profile`

  One row per (golden resource, purpose) **version**: which attributes a
  golden needs for that purpose and why. See `AshMdm.Completeness`. Takes
  `:repo`, `:table` and `:tenant?` as `:mapping` does, for the same
  **one-active** index.

  ## `:resolver`

  One row per (golden resource, name) **version**: a declared way to produce
  attributes of a golden. `kind` is one of `AshMdm.Resolution.kinds/0`;
  `produces` and `requires` name attributes of the golden; `cost_rank` orders
  resolvers (lower first); `reference` is a non-empty map saying what actually
  runs it, which the host interprets. See `AshMdm.Resolution`. Takes `:repo`,
  `:table` and `:tenant?` as `:mapping` does, for the same **one-active**
  index. The package never runs a resolver.

  ## `:attribute_gap`

  One rebuildable row per (golden, profile, attribute) holding the inputs of
  a completeness assessment: never a value. Its `gap_kind` calculation says,
  at read time, whether the requirement is met. Takes `:repo`, `:table` and
  `:tenant?`. Like assertions, it ships no read policy.

  ## `:match_rule_set`

  One row per version of the match rules for a golden resource: `rules`
  (scored by `AshMdm.Match`) and a `survivorship` policy (folded by
  `AshMdm.Survivorship`). `:draft` -> `:activate` -> `:retire`; activation
  retires the previously active set for the same `golden_resource` (within
  `organization_id` when the host's base supplies it) and refuses unknown
  survivorship strategies (`AshMdm.Validations.ValidSurvivorship`). `:draft`
  stamps `content_hash` over `rules`, `survivorship` and, when it is not the
  default, `combine`, which says how the rules' evidence combines
  (`AshMdm.Match.score/4`). Options:

    * `:repo`, `:table` — required; the macro owns the `postgres` block,
      including the **one-active** partial unique index on `golden_resource`.
    * `:tenant?` — pass `true` when the host's base supplies
      `organization_id`. It joins the one-active index.

  ## `:match_candidate`

  One row per (staged record, golden record) pair — identity `:one_pair` —
  or per pair of golden records (`:create_golden_pair`, identity
  `:one_golden_pair`, canonical order `golden_id < other_golden_id`, both in
  `golden_resource`). Exactly one of `staged_record_id` and `other_golden_id`
  is set. With `score`, `explanation`, a host-resolved `band` and a `status`.
  `comparisons` and `rule_set_hash` are what `AshMdm.Match.judge/4` returns
  beside them: store them when the pair is scored, because a rule learned
  later can only be tried on pairs that kept them. `:rescore` is how a waiting
  pair takes the score of a newly active rule set, from what was recorded
  (`AshMdm.Match.rescore/3`) or judged again on its records, whose
  `comparisons` then go with it; it refuses a pair that has been decided.
  The machine `:update` may set `:band` and the machine statuses but refuses
  `:confirmed`/`:rejected`, which are a person's acts on host-defined gated
  actions; `:record_verdict_ref` stamps `human_verdict_ref` afterwards.
  Takes no options and emits no `postgres` block: the host supplies the
  data layer config.

  ## `:match_rule_proposal`

  One row per proposed successor of an active rule set, learned from the pairs
  people judged (`AshMdm.Learning`). `:propose` learns, writes the rules as a
  draft `:match_rule_set` version and stores what the replay found. Nothing
  changes until a person runs `:activate`, which activates that draft as the
  same actor; `:reject` declines it, and what was declined is not proposed
  again. Options:

    * `:repo`, `:table` — required; the macro owns the `postgres` block.
    * `:tenant?` — as `:match_rule_set` takes it.
    * `:rule_set` — required: the host's `:match_rule_set` resource.
    * `:source` — required: the host's `AshMdm.Learning.Source`, which reads
      its verdicts and its band table.

  The macro ships no policies. **The host must gate `:activate` and `:reject`
  to a person**, as it gates `:activate` on its rule sets: that gate is the
  only thing between a learned rule and a live one.
  """

  defmacro __using__(which)

  defmacro __using__({:mapping, opts}) do
    opts = Keyword.validate!(opts, [:repo, :table, tenant?: false])
    repo = Keyword.fetch!(opts, :repo)
    table = Keyword.fetch!(opts, :table)
    tenant? = Keyword.fetch!(opts, :tenant?)

    index_cols =
      if tenant?,
        do: [:organization_id, :direction, :source, :stream, :target_resource],
        else: [:direction, :source, :stream, :target_resource]

    # law-10: compile-time — one index name per table given to the macro
    index_name = :"#{table}_one_active"

    quote location: :keep do
      @doc false
      def __ash_mdm_kind__, do: :mapping

      attributes do
        uuid_primary_key :id

        attribute :direction, :atom do
          allow_nil? false
          public? true
          constraints one_of: [:ingress, :egress]
        end

        attribute :source, :string do
          allow_nil? false
          public? true
          constraints max_length: 64
        end

        attribute :stream, :string do
          allow_nil? false
          public? true
          constraints max_length: 64
        end

        attribute :target_resource, :string do
          allow_nil? false
          public? true

          description "Module name of the golden entity, resolved against the host's `config :ash_mdm, :allowed_targets` allowlist; a name outside it fails validation."
        end

        attribute :field_rules, {:array, :map} do
          allow_nil? false
          public? true

          description "Ordered list of field rules; string-keyed JSON in the closed operator vocabulary of AshMdm.Mapping.Evaluator."
        end

        attribute :observed_schema, :map do
          public? true

          description "Field -> type/observed values, captured at proposal time; the basis for decode totality and required-path checks."
        end

        attribute :status, :atom do
          allow_nil? false
          public? true
          default :draft
          constraints one_of: [:draft, :validated, :active, :retired]
        end

        attribute :version, :integer do
          allow_nil? false
          public? true
          default 1
        end

        attribute :root_id, :uuid do
          public? true

          description "First version of this version chain; nil until the draft is persisted, then its own id."
        end

        attribute :supersedes_id, :uuid do
          public? true
          description "Immediate predecessor in the version chain, if any."
        end

        attribute :content_hash, :string do
          public? true

          description "SHA-256 over canonical field_rules JSON (AshMdm.Mapping.ContentHash). Batches pin this at open."
        end

        attribute :validation_findings, :map do
          public? true
          description "Last AshMdm.Mapping.Validator run: %{errors: [...], warnings: [...]}."
        end

        attribute :activation_note, :string do
          public? true
        end

        create_timestamp :inserted_at
        update_timestamp :updated_at
      end

      actions do
        read :read do
          primary? true
        end

        create :draft do
          description "A new mapping version chain, starting at version 1, status draft."

          accept [
            :direction,
            :source,
            :stream,
            :target_resource,
            :field_rules,
            :observed_schema,
            :activation_note
          ]

          change {AshMdm.Changes.SetContentHash, fields: [:field_rules]}
          change AshMdm.Changes.OpenVersionChain
        end

        create :create_version do
          description """
          A person-edited successor of an existing version: copies nothing
          silently — the caller supplies the new field_rules; the chain
          linkage (root, version+1, supersedes) is derived from the
          predecessor. Status draft; the predecessor is untouched.
          """

          argument :from_mapping_id, :uuid do
            allow_nil? false
          end

          accept [
            :direction,
            :source,
            :stream,
            :target_resource,
            :field_rules,
            :observed_schema,
            :activation_note
          ]

          change {AshMdm.Changes.SetContentHash, fields: [:field_rules]}
          change AshMdm.Changes.LinkVersionChain
        end

        update :validate do
          description "Runs the validator set; draft -> validated only when the findings carry no errors."
          accept []
          validate attribute_equals(:status, :draft)
          # RunValidation reads the target resource's attribute list and
          # writes findings — introspection, not a data transform.
          require_atomic? false
          change AshMdm.Changes.RunValidation
        end

        update :activate do
          description """
          Person-gated at the host (policy); here: validated -> active, and
          the previously active version of the same identity tuple retires.
          """

          accept [:activation_note]
          validate attribute_equals(:status, :validated)
          # Activation supersedes: retiring the predecessor is a sibling-row
          # write that cannot be an in-row expression.
          require_atomic? false
          change AshMdm.Changes.Activate
        end

        update :retire do
          description "active -> retired. A retired version keeps its chain position forever."
          accept []
          validate attribute_equals(:status, :active)
          change set_attribute(:status, :retired)
        end
      end

      postgres do
        repo(unquote(repo))
        table unquote(table)

        custom_indexes do
          index(unquote(Macro.escape(index_cols)),
            unique: true,
            where: "status = 'active'",
            name: unquote(to_string(index_name))
          )
        end
      end
    end
  end

  defmacro __using__({:match_rule_set, opts}) do
    opts = Keyword.validate!(opts, [:repo, :table, tenant?: false])
    repo = Keyword.fetch!(opts, :repo)
    table = Keyword.fetch!(opts, :table)
    tenant? = Keyword.fetch!(opts, :tenant?)

    index_cols =
      if tenant?,
        do: [:organization_id, :golden_resource, :scope],
        else: [:golden_resource, :scope]

    index_name = "#{table}_one_active"

    quote location: :keep do
      @doc false
      def __ash_mdm_kind__, do: :match_rule_set

      attributes do
        uuid_primary_key :id

        attribute :golden_resource, :string do
          allow_nil? false
          public? true
          constraints max_length: 256
        end

        attribute :scope, :string do
          allow_nil? false
          public? true
          default ""
          constraints max_length: 256, allow_empty?: true, trim?: false

          description """
          Which of a golden resource's several rule sets this is, such as the
          ingress mapping or source it serves. Activation retires only the
          active set with the same golden resource and scope, and the database
          allows one active set per (golden resource, scope). The default, the
          empty string, is the unscoped set: a host that never sets a scope
          keeps one active set per golden resource. Not part of `content_hash`.
          """
        end

        attribute :rules, {:array, :map} do
          allow_nil? false
          public? true
        end

        attribute :combine, :string do
          allow_nil? false
          public? true
          default "weighted_mean"
          constraints max_length: 64

          description """
          How the rules' evidence combines into one score (AshMdm.Match.score/4):
          weighted_mean, the default, or independent, under which each weight is
          a probability. Activation refuses any other value. Part of
          content_hash when it is not the default, so a set that never chose
          keeps the hash it had.
          """
        end

        attribute :status, :atom do
          allow_nil? false
          public? true
          default :draft
          constraints one_of: [:draft, :active, :retired]
        end

        attribute :version, :integer do
          allow_nil? false
          public? true
          default 1
        end

        attribute :root_id, :uuid do
          public? true
        end

        attribute :supersedes_id, :uuid do
          public? true
        end

        attribute :survivorship, :map do
          public? true

          description "Survivorship policy as data: %{default, attributes, source_rank} per AshMdm.Survivorship."
        end

        attribute :content_hash, :string do
          public? true

          description "SHA-256 over canonical JSON of rules, survivorship and a non-default combine (AshMdm.Mapping.ContentHash)."
        end

        create_timestamp :inserted_at
        update_timestamp :updated_at
      end

      actions do
        read :read do
          primary? true
        end

        create :draft do
          accept [:golden_resource, :scope, :rules, :survivorship, :combine]

          change {AshMdm.Changes.SetContentHash,
                  fields: [:rules, :survivorship, :combine], defaults: [combine: "weighted_mean"]}

          change AshMdm.Changes.OpenVersionChain
        end

        create :create_version do
          description "A successor with new rules, such as a tuning proposal. The predecessor is untouched."

          argument :from_rule_set_id, :uuid do
            allow_nil? false
          end

          argument :combine, :string do
            description "The successor's combine; the predecessor's when not given."
          end

          accept [:rules, :survivorship]

          # The chain is linked first: the hash covers the combine it inherits.
          change {AshMdm.Changes.LinkVersionChain,
                  argument: :from_rule_set_id,
                  inherit: [:golden_resource, :scope],
                  inherit_unless_given: [:combine]}

          change {AshMdm.Changes.SetContentHash,
                  fields: [:rules, :survivorship, :combine], defaults: [combine: "weighted_mean"]}
        end

        update :activate do
          accept []
          validate attribute_equals(:status, :draft)
          require_atomic? false
          # Unknown survivorship strategies are refused at activation, the
          # way unknown mapping operators are: a typo must not silently
          # merge with the default.
          validate AshMdm.Validations.ValidSurvivorship
          validate AshMdm.Validations.ValidMatchRules
          change {AshMdm.Changes.Activate, identity: [:golden_resource, :scope], from: :draft}
        end

        update :retire do
          accept []
          validate attribute_equals(:status, :active)
          change set_attribute(:status, :retired)
        end
      end

      postgres do
        repo(unquote(repo))
        table unquote(table)

        custom_indexes do
          index(unquote(Macro.escape(index_cols)),
            unique: true,
            where: "status = 'active'",
            name: unquote(index_name)
          )
        end
      end
    end
  end

  defmacro __using__({:match_candidate, _opts}) do
    quote location: :keep do
      @doc false
      def __ash_mdm_kind__, do: :match_candidate

      attributes do
        uuid_primary_key :id

        attribute :staged_record_id, :uuid do
          public? true

          description "Set on a staged-vs-golden candidate; nil on a golden pair. Exactly one of this and `other_golden_id` is set."
        end

        attribute :other_golden_id, :uuid do
          public? true

          description "The second golden of a golden pair, in the same golden_resource as `golden_id`; stored so `golden_id < other_golden_id`."
        end

        attribute :golden_resource, :string do
          allow_nil? false
          public? true
        end

        attribute :golden_id, :uuid do
          allow_nil? false
          public? true
        end

        attribute :score, :decimal do
          allow_nil? false
          public? true
        end

        attribute :explanation, :map do
          public? true
        end

        attribute :comparisons, :map do
          public? true

          description "How every field compared when the pair was scored (AshMdm.Match.Comparisons): outcomes, never a value."
        end

        attribute :rule_set_hash, :string do
          public? true
          description "The content_hash of the rule set that scored the pair."
        end

        attribute :band, :atom do
          public? true
          constraints one_of: [:admit, :review, :omit]
          description "Resolved by the host's band table — never by this package."
        end

        attribute :audit_of, :atom do
          public? true
          constraints one_of: [:admit, :omit]

          description "Set when the host drew the pair at random for a person to check: the band its table gave, which a person decides instead. Nil otherwise."
        end

        attribute :status, :atom do
          allow_nil? false
          public? true
          default :pending
          constraints one_of: [:pending, :auto_merged, :confirmed, :rejected, :superseded]
        end

        attribute :human_verdict_ref, :map do
          public? true
        end

        create_timestamp :inserted_at
        update_timestamp :updated_at
      end

      identities do
        identity :one_pair, [:staged_record_id, :golden_resource, :golden_id]

        identity :one_golden_pair, [:golden_resource, :golden_id, :other_golden_id] do
          where expr(not is_nil(unquote(Macro.var(:other_golden_id, nil))))
        end
      end

      actions do
        read :read do
          primary? true
        end

        create :create do
          accept [
            :staged_record_id,
            :golden_resource,
            :golden_id,
            :score,
            :explanation,
            :comparisons,
            :rule_set_hash
          ]

          validate AshMdm.Validations.ExactlyOnePairing
        end

        create :create_golden_pair do
          description "A candidate pairing two golden records. Stored in canonical order, so (a, b) and (b, a) are one candidate."

          accept [
            :golden_resource,
            :golden_id,
            :other_golden_id,
            :score,
            :explanation,
            :comparisons,
            :rule_set_hash
          ]

          validate present(:golden_id)
          validate present(:other_golden_id)
          validate AshMdm.Validations.DistinctGoldenPair
          validate AshMdm.Validations.ExactlyOnePairing, only_when_valid?: true
          change AshMdm.Changes.OrderGoldenPair
        end

        update :update do
          accept [:band, :status, :audit_of]

          # :confirmed/:rejected are a person's acts with their own gated
          # actions; the machine path (:update) may only set machine states —
          # banding writes :band, the pipeline writes :auto_merged/:superseded.
          validate attribute_does_not_equal(:status, :confirmed), where: [changing(:status)]
          validate attribute_does_not_equal(:status, :rejected), where: [changing(:status)]
        end

        update :rescore do
          description "Scores a waiting pair under the rules now in force. A decided pair keeps the score it was decided on."
          accept [:score, :explanation, :comparisons, :rule_set_hash, :band]
          validate attribute_equals(:status, :pending)
          # A person checks an audited pair on the score it was drawn on.
          validate attribute_equals(:audit_of, nil)
        end

        update :record_verdict_ref do
          description "Stamps the verdict/judgment pointers after a gated decision committed."
          accept [:human_verdict_ref]
        end
      end
    end
  end

  defmacro __using__({:match_rule_proposal, opts}) do
    opts = Keyword.validate!(opts, [:repo, :table, :rule_set, :source, tenant?: false])
    repo = Keyword.fetch!(opts, :repo)
    table = Keyword.fetch!(opts, :table)
    rule_set = Keyword.fetch!(opts, :rule_set)
    source = Keyword.fetch!(opts, :source)

    index_cols =
      if Keyword.fetch!(opts, :tenant?),
        do: [:organization_id, :base_rule_set_id, :status],
        else: [:base_rule_set_id, :status]

    quote location: :keep do
      @doc false
      def __ash_mdm_kind__, do: :match_rule_proposal

      attributes do
        uuid_primary_key :id

        attribute :status, :atom do
          allow_nil? false
          public? true
          default :proposed
          constraints one_of: [:proposed, :activated, :rejected]
        end

        attribute :golden_resource, :string do
          allow_nil? false
          public? true
          constraints max_length: 256
          description "The rule set's golden resource key."
        end

        attribute :scope, :string do
          allow_nil? false
          public? true
          default ""
          constraints max_length: 256, allow_empty?: true, trim?: false
          description "The rule set's scope."
        end

        attribute :base_rule_set_id, :uuid do
          allow_nil? false
          public? true
          description "The active rule set the proposal was learned from and replayed against."
        end

        attribute :rule_set_id, :uuid do
          allow_nil? false
          public? true
          description "The draft successor holding the proposed rules."
        end

        attribute :band_table_id, :uuid do
          public? true
          description "The host's band table the replay banded through, as its source named it."
        end

        attribute :proposer, :string do
          allow_nil? false
          public? true
          description "What learned the rules, and its version."
        end

        attribute :automatic, :boolean do
          allow_nil? false
          public? true
          default false
          description "Filed by the host's schedule rather than asked for by a person."
        end

        attribute :strategy, :string do
          public? true
          description "How the rules were learned: one of AshMdm.Learning.strategies/0."
        end

        attribute :change_key, :string do
          public? true

          description "What the proposal changes, whatever its exact weights (AshMdm.Learning.change_key/2). A declined key is not proposed again."
        end

        attribute :verdicts_digest, :string do
          allow_nil? false
          public? true
          description "SHA-256 over the sorted ids of the pairs the proposal learned from."
        end

        attribute :tuning, {:array, :map} do
          allow_nil? false
          public? true
          default []
          description "AshMdm.Tuning's report: per rule, its weights before and after."
        end

        attribute :replay, :map do
          allow_nil? false
          public? true

          description "What the replay counted (AshMdm.Learning.Replay), the split, and what was tried."
        end

        attribute :held_out_n, :integer do
          allow_nil? false
          public? true
          default 0
          constraints min: 0
          description "How many held-out pairs both versions were measured on."
        end

        attribute :held_out_evidence, :atom do
          allow_nil? false
          public? true
          default :insufficient
          constraints one_of: [:sufficient, :insufficient]

          description "Whether the held-out pairs reach the minimum; insufficient means no lift is reported."
        end

        attribute :changed_pairs, {:array, :map} do
          allow_nil? false
          public? true
          default []
          description "Each replayed pair whose band would move: ids, verdict, bands and scores."
        end

        attribute :flips, :integer do
          allow_nil? false
          public? true
          default 0
          description "Changed pairs that would land against the person's verdict."
        end

        create_timestamp :inserted_at
        update_timestamp :updated_at
      end

      actions do
        read :read do
          primary? true
        end

        create :propose do
          description "Learns better match rules from the judged pairs and proposes them. Changes no matching."
          accept [:golden_resource, :scope, :automatic]

          change {AshMdm.Changes.ProposeMatchRules,
                  rule_set: unquote(rule_set), source: unquote(source)}
        end

        update :activate do
          description "A person adopts the proposal: its rule set becomes the active version."
          accept []
          require_atomic? false

          validate attribute_equals(:status, :proposed) do
            message "only a proposed rule change can be activated"
          end

          change {AshMdm.Changes.ActivateProposedRules, rule_set: unquote(rule_set)}
          change set_attribute(:status, :activated)
        end

        update :reject do
          description "A person declines the proposal: the active rules stay as they are."
          accept []

          validate attribute_equals(:status, :proposed) do
            message "only a proposed rule change can be rejected"
          end

          change set_attribute(:status, :rejected)
        end
      end

      postgres do
        repo(unquote(repo))
        table unquote(table)

        custom_indexes do
          index(unquote(index_cols), name: unquote("#{table}_base_status_index"))
        end
      end
    end
  end

  defmacro __using__({:attribute_assertion, opts}) do
    opts =
      Keyword.validate!(opts, [
        :repo,
        :table,
        :digest_secret,
        tenant?: false,
        sensitive_value?: false
      ])

    repo = Keyword.fetch!(opts, :repo)
    table = Keyword.fetch!(opts, :table)
    tenant? = Keyword.fetch!(opts, :tenant?)
    sensitive_value? = Keyword.fetch!(opts, :sensitive_value?)
    digest_secret = digest_secret!(sensitive_value?, opts[:digest_secret])
    origin_kinds = AshMdm.Assertions.origin_kinds()

    index_cols =
      if tenant?,
        do: [:organization_id, :golden_resource, :golden_id, :attribute],
        else: [:golden_resource, :golden_id, :attribute]

    index_name = "#{table}_statements_of"

    quote location: :keep do
      @doc false
      def __ash_mdm_kind__, do: :attribute_assertion

      attributes do
        uuid_primary_key :id

        attribute :golden_resource, :string do
          allow_nil? false
          public? true
          constraints max_length: 256
        end

        attribute :golden_id, :uuid do
          allow_nil? false
          public? true

          description "The golden this statement is about. Deliberately no foreign key: a host's golden may live in a view it cannot reference."
        end

        attribute :attribute, :string do
          allow_nil? false
          public? true
          constraints max_length: 128
        end

        attribute :value, :map do
          public? true
          sensitive? unquote(sensitive_value?)

          description "The value, wrapped (AshMdm.Assertions.wrap_value/1). Nil only on a retraction."
        end

        attribute :origin_kind, :atom do
          allow_nil? false
          public? true
          constraints one_of: unquote(origin_kinds)
        end

        attribute :origin_ref, :map do
          allow_nil? false
          public? true

          description "What exactly said this: a mapping and landing, a decision version and its rules, an observation, a person's verdict."
        end

        attribute :source, :string do
          allow_nil? false
          public? true
          constraints max_length: 64

          description "The named source a survivorship source_rank compares."
        end

        attribute :band, :atom do
          public? true
          constraints one_of: [:admit, :review, :omit]

          description "Nil when no band applies. Only nil and :admit compete in the fold."
        end

        attribute :confidence, :decimal do
          public? true
          constraints min: 0, max: 1
        end

        attribute :observed_at, :utc_datetime_usec do
          allow_nil? false
          public? true
          description "When the origin said it, not when this row was written."
        end

        attribute :valid_until, :utc_datetime_usec do
          public? true
        end

        attribute :retracts_id, :uuid do
          public? true
          description "On a retraction, the assertion it withdraws."
        end

        attribute :content_digest, :string do
          allow_nil? false
          public? false
          sensitive? unquote(sensitive_value?)
          description "Identity of the statement's content, so a retried write is a no-op."
        end

        create_timestamp :inserted_at
      end

      identities do
        identity :one_statement, [:content_digest]
      end

      actions do
        read :read do
          primary? true
        end

        create :assert do
          description """
          Records one statement. There is no update: a correction is a new
          statement, a withdrawal is a retraction. Re-asserting identical
          content changes nothing.
          """

          accept [
            :golden_resource,
            :golden_id,
            :attribute,
            :origin_kind,
            :origin_ref,
            :source,
            :band,
            :confidence,
            :observed_at,
            :valid_until,
            :retracts_id
          ]

          argument :value, :term do
            sensitive? unquote(sensitive_value?)
          end

          upsert? true
          upsert_identity :one_statement
          upsert_fields []

          validate AshMdm.Validations.ValidAssertion
          change {AshMdm.Changes.SealAssertion, digest_secret: unquote(digest_secret)}
        end

        destroy :erase do
          description "Removes a statement for a host's erasure path. Never part of ordinary stewardship."
        end
      end

      postgres do
        repo(unquote(repo))
        table unquote(table)

        custom_indexes do
          index(unquote(Macro.escape(index_cols)), name: unquote(index_name))
        end
      end
    end
  end

  defmacro __using__({:completeness_profile, opts}) do
    opts = Keyword.validate!(opts, [:repo, :table, tenant?: false])
    repo = Keyword.fetch!(opts, :repo)
    table = Keyword.fetch!(opts, :table)
    tenant? = Keyword.fetch!(opts, :tenant?)

    index_cols =
      if tenant?,
        do: [:organization_id, :golden_resource, :purpose],
        else: [:golden_resource, :purpose]

    index_name = "#{table}_one_active"

    quote location: :keep do
      @doc false
      def __ash_mdm_kind__, do: :completeness_profile

      attributes do
        uuid_primary_key :id

        attribute :golden_resource, :string do
          allow_nil? false
          public? true
          constraints max_length: 256
        end

        attribute :purpose, :string do
          allow_nil? false
          public? true
          constraints max_length: 64
          description "What the golden is complete for. A host's own vocabulary."
        end

        attribute :requirements, {:array, :map} do
          allow_nil? false
          public? true
          description "One string-keyed entry per attribute; see AshMdm.Completeness."
        end

        attribute :status, :atom do
          allow_nil? false
          public? true
          default :draft
          constraints one_of: [:draft, :validated, :active, :retired]
        end

        attribute :version, :integer do
          allow_nil? false
          public? true
          default 1
        end

        attribute :root_id, :uuid do
          public? true
        end

        attribute :supersedes_id, :uuid do
          public? true
        end

        attribute :content_hash, :string do
          public? true
        end

        attribute :validation_findings, :map do
          public? true
        end

        attribute :activation_note, :string do
          public? true
        end

        create_timestamp :inserted_at
        update_timestamp :updated_at
      end

      actions do
        read :read do
          primary? true
        end

        create :draft do
          accept [:golden_resource, :purpose, :requirements, :activation_note]
          change {AshMdm.Changes.SetContentHash, fields: [:requirements]}
          change AshMdm.Changes.OpenVersionChain
        end

        create :create_version do
          description "A successor of an existing version. The predecessor is untouched."

          argument :from_profile_id, :uuid do
            allow_nil? false
          end

          accept [:requirements, :activation_note]
          change {AshMdm.Changes.SetContentHash, fields: [:requirements]}

          change {AshMdm.Changes.LinkVersionChain,
                  argument: :from_profile_id, inherit: [:golden_resource, :purpose]}
        end

        update :validate do
          description "Runs the validator; draft -> validated only when there are no errors."
          accept []
          validate attribute_equals(:status, :draft)
          require_atomic? false
          change AshMdm.Changes.RunCompletenessValidation
        end

        update :activate do
          description "Person-gated at the host; validated -> active, retiring the predecessor."
          accept [:activation_note]
          validate attribute_equals(:status, :validated)
          require_atomic? false
          change {AshMdm.Changes.Activate, identity: [:golden_resource, :purpose]}
        end

        update :retire do
          accept []
          validate attribute_equals(:status, :active)
          change set_attribute(:status, :retired)
        end
      end

      postgres do
        repo(unquote(repo))
        table unquote(table)

        custom_indexes do
          index(unquote(Macro.escape(index_cols)),
            unique: true,
            where: "status = 'active'",
            name: unquote(index_name)
          )
        end
      end
    end
  end

  defmacro __using__({:resolver, opts}) do
    opts = Keyword.validate!(opts, [:repo, :table, tenant?: false])
    repo = Keyword.fetch!(opts, :repo)
    table = Keyword.fetch!(opts, :table)
    tenant? = Keyword.fetch!(opts, :tenant?)

    index_cols =
      if tenant?,
        do: [:organization_id, :golden_resource, :name],
        else: [:golden_resource, :name]

    index_name = "#{table}_one_active"

    quote location: :keep do
      @doc false
      def __ash_mdm_kind__, do: :resolver

      attributes do
        uuid_primary_key :id

        attribute :golden_resource, :string do
          allow_nil? false
          public? true
          constraints max_length: 256
        end

        attribute :name, :string do
          allow_nil? false
          public? true
          constraints max_length: 128, min_length: 1
        end

        attribute :kind, :string do
          allow_nil? false
          public? true
          constraints max_length: 32
          description "One of AshMdm.Resolution.kinds/0; checked by the validator."
        end

        attribute :produces, {:array, :string} do
          allow_nil? false
          public? true
          description "Attribute names of the golden this resolver can supply."
        end

        attribute :requires, {:array, :string} do
          allow_nil? false
          public? true
          default []
          description "Attribute names that must be held, or produced earlier, first."
        end

        attribute :cost_rank, :integer do
          allow_nil? false
          public? true
          description "Positive; lower is tried first."
        end

        attribute :reference, :map do
          allow_nil? false
          public? true
          description "What actually runs this resolver. The host's vocabulary."
        end

        attribute :status, :atom do
          allow_nil? false
          public? true
          default :draft
          constraints one_of: [:draft, :validated, :active, :retired]
        end

        attribute :version, :integer do
          allow_nil? false
          public? true
          default 1
        end

        attribute :root_id, :uuid do
          public? true
        end

        attribute :supersedes_id, :uuid do
          public? true
        end

        attribute :content_hash, :string do
          public? true
        end

        attribute :validation_findings, :map do
          public? true
        end

        attribute :activation_note, :string do
          public? true
        end

        create_timestamp :inserted_at
        update_timestamp :updated_at
      end

      actions do
        read :read do
          primary? true
        end

        create :draft do
          accept [
            :golden_resource,
            :name,
            :kind,
            :produces,
            :requires,
            :cost_rank,
            :reference,
            :activation_note
          ]

          change {AshMdm.Changes.SetContentHash,
                  fields: [:kind, :produces, :requires, :cost_rank, :reference]}

          change AshMdm.Changes.OpenVersionChain
        end

        create :create_version do
          description "A successor of an existing version. The predecessor is untouched."

          argument :from_resolver_id, :uuid do
            allow_nil? false
          end

          accept [:kind, :produces, :requires, :cost_rank, :reference, :activation_note]

          change {AshMdm.Changes.SetContentHash,
                  fields: [:kind, :produces, :requires, :cost_rank, :reference]}

          change {AshMdm.Changes.LinkVersionChain,
                  argument: :from_resolver_id, inherit: [:golden_resource, :name]}
        end

        update :validate do
          description "Runs the validator; draft -> validated only when there are no errors."
          accept []
          validate attribute_equals(:status, :draft)
          require_atomic? false
          change AshMdm.Changes.RunResolverValidation
        end

        update :activate do
          description "Person-gated at the host; validated -> active, retiring the predecessor."
          accept [:activation_note]
          validate attribute_equals(:status, :validated)
          require_atomic? false
          change {AshMdm.Changes.Activate, identity: [:golden_resource, :name]}
        end

        update :retire do
          accept []
          validate attribute_equals(:status, :active)
          change set_attribute(:status, :retired)
        end
      end

      postgres do
        repo(unquote(repo))
        table unquote(table)

        custom_indexes do
          index(unquote(Macro.escape(index_cols)),
            unique: true,
            where: "status = 'active'",
            name: unquote(index_name)
          )
        end
      end
    end
  end

  defmacro __using__({:attribute_gap, opts}) do
    opts = Keyword.validate!(opts, [:repo, :table, tenant?: false])
    repo = Keyword.fetch!(opts, :repo)
    table = Keyword.fetch!(opts, :table)
    tenant? = Keyword.fetch!(opts, :tenant?)
    gap_kinds = AshMdm.Completeness.kinds()

    index_cols =
      if tenant?,
        do: [:organization_id, :golden_resource, :golden_id],
        else: [:golden_resource, :golden_id]

    index_name = "#{table}_of_golden"
    input = ~w(max_age_days accepted_origins has_value standing_origin observed_at valid_until)a

    written =
      input ++ [:assertion_id, :pending_count, :because, :material, :profile_version, :purpose]

    quote location: :keep do
      @doc false
      def __ash_mdm_kind__, do: :attribute_gap

      attributes do
        uuid_primary_key :id

        attribute :golden_resource, :string do
          allow_nil? false
          public? true
          constraints max_length: 256
        end

        attribute :golden_id, :uuid do
          allow_nil? false
          public? true
        end

        attribute :profile_id, :uuid do
          allow_nil? false
          public? true
        end

        attribute :profile_version, :integer do
          allow_nil? false
          public? true
        end

        attribute :purpose, :string do
          allow_nil? false
          public? true
          constraints max_length: 64
        end

        attribute :attribute, :string do
          allow_nil? false
          public? true
          constraints max_length: 128
        end

        attribute :because, :string do
          allow_nil? false
          public? true
        end

        attribute :material, :boolean do
          allow_nil? false
          public? true
          default false
        end

        attribute :max_age_days, :integer do
          public? true
        end

        attribute :accepted_origins, {:array, :string} do
          public? true
        end

        attribute :has_value, :boolean do
          allow_nil? false
          public? true
          default false
        end

        attribute :standing_origin, :string do
          public? true
        end

        attribute :observed_at, :utc_datetime_usec do
          public? true
        end

        attribute :valid_until, :utc_datetime_usec do
          public? true
        end

        attribute :assertion_id, :uuid do
          public? true
          description "Nil when the standing value is held outside the assertion table."
        end

        attribute :pending_count, :integer do
          allow_nil? false
          public? true
          default 0
          description "Statements about this attribute waiting on a person."
        end

        update_timestamp :refreshed_at
      end

      calculations do
        calculate :gap_kind, :atom, AshMdm.Completeness.GapKind do
          public? true
          constraints one_of: unquote(gap_kinds)
        end
      end

      identities do
        identity :one_requirement, [:golden_resource, :golden_id, :profile_id, :attribute]
      end

      actions do
        read :read do
          primary? true
        end

        create :project do
          description "Writes one assessment's inputs. Rebuildable; carries no value."

          accept unquote([:golden_resource, :golden_id, :profile_id, :attribute | written])
          upsert? true
          upsert_identity :one_requirement
          upsert_fields unquote(written)
        end

        destroy :clear do
          description "Removes a projected row, for a rebuild."
        end
      end

      postgres do
        repo(unquote(repo))
        table unquote(table)

        custom_indexes do
          index(unquote(Macro.escape(index_cols)), name: unquote(index_name))
        end
      end
    end
  end

  defmacro __using__(other) do
    raise ArgumentError, "AshMdm.Resources: unknown resource #{inspect(other)}"
  end

  defp digest_secret!(false, _secret), do: nil

  defp digest_secret!(_sensitive?, {:{}, _meta, [_module, function, args]} = secret)
       when is_atom(function) and is_list(args),
       do: secret

  defp digest_secret!(_sensitive?, _other) do
    raise ArgumentError,
          "AshMdm.Resources: sensitive_value?: true requires digest_secret: " <>
            "{Module, :function, args}, returning a binary secret that keys the content digest"
  end
end
