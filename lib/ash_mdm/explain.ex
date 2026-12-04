# SPDX-FileCopyrightText: 2026 Luke Galea
#
# SPDX-License-Identifier: MIT

defmodule AshMdm.Explain do
  @moduledoc """
  Where a golden value and a match score came from, on the `ash_provenance`
  contract.

  ## A golden value

  `statement/4` explains one attribute of a golden record from the attribute
  assertions behind it, folded exactly as `AshMdm.Assertions.standing/3`
  folds them:

      golden#attribute --was_generated_by--> survivorship   (plan: the rule set, key@version#hash8)
      golden#attribute --was_derived_from--> the standing statement
      the standing statement --had_primary_source / was_derived_from--> what its origin_ref names
      survivorship --used--> every other statement that competed
      a statement --was_invalidated_by--> the retraction that withdrew it

  The standing step names the survivorship strategy that chose the value. A
  competing statement is shown by its origin kind, source and date, never its
  value. What an `origin_ref` names is read through `AshMdm.OriginRef`.

  ## A match score

  `match/3` explains a match candidate's `score`: the scoring the candidate
  records, under its rule set, and each value a rule compared, as
  `AshMdm.Match.compared/2` computes it:

      candidate#score --was_generated_by--> the scoring the candidate records   (plan: the rule set)
      the scoring --used--> a compared value                 (a keyed digest, never the value)
      a compared value --was_derived_from--> the record's field

  A compared value is never in the answer. With the `:digest` option it is
  named by a digest the host keys under the golden's erasure scope, carried
  as the compared value's `content_digest`, so two equal compared values show
  equal digests until that scope's key is destroyed. Key both sides of a
  candidate under that one scope, or equal values will not show equal digests.
  Once the key is destroyed, a compared value on a record that is still there
  is named without a digest, and its step says it cannot be named because its
  key went with the erased golden: the record and its value are intact, so it
  is not an `:erased` gap. An erased record is passed as `{:erased, receipt}`
  (below), and that is the `:erased` gap.
  The compared values are those of the records as passed, which may have
  changed since the candidate was scored; the score and the rule
  contributions are as recorded.

  ## What each link may be

  Both functions read nothing. The caller reads each record as the reader,
  with their actor, tenant and field policies, and passes it in `links` as:

    * the record itself;
    * `:unreadable`, when the reader may not see it: a `:unreadable` gap that
      carries no identifier;
    * `nil`, when the row is not there: a `:not_recorded` gap;
    * `{:erased, receipt}`, when its content was erased: an `:erased` gap,
      carrying `receipt` (a trace reference, or `nil`) for a reader who may
      read it;
    * `{:error, reason}`, when the read failed: a `:failed` gap. `reason` is
      never copied.

  A field the reader may not see is passed as `%Ash.ForbiddenField{}` or
  `:masked`. In `match/3` its compared value is shown as masked and never
  digested. In `statement/4` a statement whose value is hidden cannot be
  folded faithfully, so the whole answer is a `:unreadable` gap, and a hidden
  `origin_ref` is a `:unreadable` gap where its sources would be.

  ## Options

    * `:base` - the address base, an absolute http(s) URI. Required.
    * `:types` - overrides for the address type tokens. Keys and defaults:
      `golden: "golden"`, `assertion: "attribute_assertion"`,
      `survivorship: "survivorship"`, `candidate: "match_candidate"`,
      `compared: "compared_value"`, `source_record: "source_record"`,
      `source_object: "source_object"`, `staged_record: "staged_record"`.
    * `:max_steps` - the step cap, default 200. A longer answer is cut and
      says so in `bounds`.

  `statement/4` also takes:

    * `:policy` - the survivorship policy when there is no rule set, or the
      rule set has none; default `%{}`.
    * `:depths`, `:incumbent` - passed to `AshMdm.Assertions.standing/3`.
    * `:readable?` - `(AshProvenance.Address.t() -> true | false | {:error, reason})`,
      whether the reader may read a record an `origin_ref` names. `true` lets it
      through; `{:error, reason}`, when the read itself failed (not refused,
      not missing), is a `:failed` gap, and `reason` is never copied; anything
      else is a `:unreadable` gap. Default: every one is readable.

  `match/3` also takes:

    * `:digest` - `(compared_value -> result)`, called for each present
      compared value, where `result` is `{:ok, %{scope: scope, digest: hex}}`
      (a 64-character lower-case hex digest keyed under the golden's erasure
      scope), `:erased` or `{:erased, receipt}` (the scope's key is gone: the
      value is named without a digest, and its step says its key went with the
      erased golden), or `{:error, reason}` (a `:failed` gap). Without it a
      compared value is named with no digest.
  """

  alias AshMdm.{Assertions, Match, OriginRef}
  alias AshProvenance.{Address, EntityRef, Explanation, Gap, Plan, Step}

  @types %{
    golden: "golden",
    assertion: "attribute_assertion",
    survivorship: "survivorship",
    candidate: "match_candidate",
    compared: "compared_value",
    source_record: "source_record",
    source_object: "source_object",
    staged_record: "staged_record"
  }
  @default_max_steps 200
  @rules_budget 160

  @type link :: map() | :unreadable | nil | {:erased, binary() | nil} | {:error, term()}

  @doc """
  Explains `attribute` of the golden `golden_id` from `links`:

    * `:assertions` - every attribute assertion the golden's fold reads (all
      attributes, through the merge chain), or a link marker;
    * `:rule_set` - the active match rule set whose `survivorship` the fold
      runs under, `nil` when none is active (the fold then runs under
      `:policy`), or `:unreadable`.
  """
  @spec statement(term(), String.t() | atom(), %{optional(atom()) => term()}, keyword()) ::
          {:ok, Explanation.t()} | {:error, term()}
  def statement(golden_id, attribute, links, opts) do
    ctx = context(opts)
    attribute = to_string(attribute)
    subject = address(ctx, :golden, golden_id, attribute)

    {steps, gaps, depth} =
      with {:ok, assertions} <-
             link(
               Map.get(links, :assertions),
               subject,
               "the statements about this value are not available"
             ),
           :ok <- values_readable(assertions, subject),
           {:ok, rule_set} <- rule_set_link(Map.get(links, :rule_set), subject) do
        standing_walk(subject, golden_id, attribute, assertions, rule_set, ctx)
      else
        {:gap, gap} -> {[], [gap], 0}
      end

    explanation(subject, steps, gaps, depth, 3, opts)
  end

  @doc """
  Explains `candidate`'s `score` from `links`:

    * `:rule_set` - the rule set the candidate was scored under;
    * `:golden` - the golden record, as the string-keyed map the rules read;
    * `:staged` - the staged record, on a staged-vs-golden candidate;
    * `:other_golden` - the second golden, on a golden pair.

  Each is the record or a link marker.
  """
  @spec match(map(), %{optional(atom()) => term()}, keyword()) ::
          {:ok, Explanation.t()} | {:error, term()}
  def match(candidate, links, opts) do
    ctx = context(opts)
    subject = address(ctx, :candidate, candidate.id, "score")

    {steps, gaps, depth} =
      case rule_set_link(Map.get(links, :rule_set), subject) do
        {:gap, gap} -> {[], [gap], 0}
        {:ok, rule_set} -> match_walk(subject, candidate, rule_set, links, ctx)
      end

    explanation(subject, steps, gaps, depth, 2, opts)
  end

  # -- A golden value ---------------------------------------------------------

  defp standing_walk(subject, golden_id, attribute, assertions, rule_set, ctx) do
    policy = (rule_set && Map.get(rule_set, :survivorship)) || Keyword.get(ctx.opts, :policy, %{})

    standing =
      Assertions.standing(policy, assertions, Keyword.take(ctx.opts, [:depths, :incumbent]))

    invalidations = invalidation_steps(assertions, attribute, ctx)

    case Map.get(standing.statements, attribute) do
      nil ->
        gap = gap(:not_recorded, subject, "no statement stands for this value")
        {invalidations, [gap], if(invalidations == [], do: 0, else: 1)}

      winner ->
        competing = Map.get(standing.competing, attribute, [])
        entry = Map.get(standing.provenance, attribute, %{})
        activity = trace_ref(ctx, :survivorship, golden_id)
        plan = rule_set_plan(rule_set)

        generated =
          Step.new!(
            relation: :was_generated_by,
            entity: subject,
            activity: activity,
            plan: plan,
            granularity: :value,
            summary: standing_summary(entry, length(competing), rule_set)
          )

        {derived, origin_steps, origin_gaps} = standing_statement(subject, winner, plan, ctx)
        competitors = competitor_steps(competing, winner, activity, ctx)
        depth = if origin_steps == [], do: 2, else: 3

        {[generated | derived] ++ origin_steps ++ competitors ++ invalidations, origin_gaps,
         depth}
    end
  end

  defp standing_statement(subject, winner, plan, ctx) do
    case assertion_address(ctx, winner) do
      nil ->
        {[], [], [gap(:not_recorded, subject, "the standing value is not a recorded statement")]}

      winner_address ->
        derived =
          Step.new!(
            relation: :was_derived_from,
            entity: subject,
            antecedent: winner_address,
            plan: plan,
            at: observed_at(winner),
            granularity: :value,
            summary: clip("the standing statement: " <> speaker(winner))
          )

        {steps, gaps} = origin(subject, winner_address, winner, ctx)
        {[derived], steps, gaps}
    end
  end

  defp standing_summary(entry, competing_count, rule_set) do
    strategy = Map.get(entry, "strategy") || "non_null"
    noun = if competing_count == 1, do: "statement", else: "statements"
    policy = if rule_set, do: "", else: "; no rule set, the default policy"
    clip("#{strategy} chose among #{competing_count} competing #{noun}#{policy}")
  end

  defp competitor_steps(competing, winner, activity, ctx) do
    winner_id = Map.get(winner, :id)

    competing
    |> Enum.reject(&(Map.get(&1, :id) == winner_id))
    |> Enum.flat_map(fn statement ->
      case assertion_address(ctx, statement) do
        nil ->
          []

        address ->
          [
            Step.new!(
              relation: :used,
              entity: address,
              activity: activity,
              at: observed_at(statement),
              granularity: :record,
              summary: clip("competed: " <> speaker(statement))
            )
          ]
      end
    end)
  end

  defp origin(_subject, entity, %{origin_kind: :human}, _ctx) do
    step =
      Step.new!(
        relation: :was_attributed_to,
        entity: entity,
        agent_label: "a person",
        granularity: :record,
        summary: "stated by a person"
      )

    {[step], []}
  end

  defp origin(subject, entity, statement, ctx) do
    origin_ref = Map.get(statement, :origin_ref)

    if is_map(origin_ref) and not is_struct(origin_ref) do
      {source_steps, source_gaps} = source_steps(subject, entity, origin_ref, ctx)
      projector = projector_steps(entity, origin_ref)
      steps = source_steps ++ projector

      gaps =
        cond do
          OriginRef.held?(origin_ref) ->
            [
              gap(
                :not_recorded,
                subject,
                "a value the golden held before statements were recorded; its origin was not recorded"
              )
              | source_gaps
            ]

          source_steps == [] and source_gaps == [] ->
            [gap(:not_recorded, subject, "the source behind this statement was not recorded")]

          true ->
            source_gaps
        end

      {steps, gaps}
    else
      {[], [Gap.new!(kind: :unreadable, of: subject)]}
    end
  end

  defp source_steps(subject, entity, origin_ref, ctx) do
    origin_ref
    |> OriginRef.antecedents()
    |> Enum.reduce({[], []}, fn {relation, type, id}, {steps, gaps} ->
      antecedent = address(ctx, type, id, nil)

      case ctx.readable?.(antecedent) do
        true ->
          step =
            Step.new!(
              relation: relation,
              entity: entity,
              antecedent: antecedent,
              granularity: :record
            )

          {[step | steps], gaps}

        # The read failed: not "not yours", and the reason is never copied.
        {:error, _reason} ->
          failed =
            gap(:failed, subject, "a record this statement's origin names could not be read")

          {steps, [failed | gaps]}

        _refused_or_missing ->
          {steps, [Gap.new!(kind: :unreadable, of: subject) | gaps]}
      end
    end)
    |> then(fn {steps, gaps} -> {Enum.reverse(steps), Enum.reverse(gaps)} end)
  end

  defp projector_steps(entity, origin_ref) do
    case OriginRef.projector(origin_ref) do
      nil ->
        []

      name ->
        [
          Step.new!(
            relation: :was_attributed_to,
            entity: entity,
            agent_label: name,
            granularity: :record,
            summary: "written by this projector"
          )
        ]
    end
  end

  defp invalidation_steps(assertions, attribute, ctx) do
    on_attribute =
      assertions
      |> Enum.filter(&(&1.attribute == attribute and not is_nil(Map.get(&1, :id))))
      |> Map.new(&{Map.get(&1, :id), &1})

    assertions
    |> Assertions.withdrawals()
    |> Enum.filter(fn {target_id, _retraction} -> Map.has_key?(on_attribute, target_id) end)
    |> Enum.sort_by(fn {target_id, retraction} ->
      {micros(observed_at(retraction)), to_string(Map.get(retraction, :id)), to_string(target_id)}
    end)
    |> Enum.flat_map(fn {target_id, retraction} ->
      case Map.get(retraction, :id) do
        nil ->
          []

        retraction_id ->
          [
            Step.new!(
              relation: :was_invalidated_by,
              entity: address(ctx, :assertion, target_id, "value"),
              activity: trace_ref(ctx, :assertion, retraction_id),
              at: observed_at(retraction),
              granularity: :record,
              summary: clip("withdrawn by a retraction: " <> speaker(retraction))
            )
          ]
      end
    end)
  end

  # A statement whose value the reader may not see would fold as blank and drop
  # out of the competition, so a fold over it would explain a different value.
  defp values_readable(assertions, subject) when is_list(assertions) do
    if Enum.all?(assertions, &value_readable?/1),
      do: :ok,
      else: {:gap, Gap.new!(kind: :unreadable, of: subject)}
  end

  defp values_readable(_not_a_list, subject),
    do: {:gap, gap(:failed, subject, "the statements behind this value could not be read")}

  defp value_readable?(%{origin_kind: :retraction}), do: true
  defp value_readable?(assertion), do: match?(%{"v" => _}, Map.get(assertion, :value))

  defp assertion_address(ctx, statement) do
    case Map.get(statement, :id) do
      nil -> nil
      id -> address(ctx, :assertion, id, "value")
    end
  end

  defp speaker(statement) do
    "#{Map.get(statement, :origin_kind)} from #{label(Map.get(statement, :source))}"
  end

  defp label(source) when is_binary(source) and source != "", do: source
  defp label(_source), do: "an unnamed source"

  # -- A match score ----------------------------------------------------------

  defp match_walk(subject, candidate, rule_set, links, ctx) do
    activity = trace_ref(ctx, :candidate, candidate.id)
    plan = rule_set_plan(rule_set)

    scored =
      Step.new!(
        relation: :was_generated_by,
        entity: subject,
        activity: activity,
        plan: plan,
        at: Map.get(candidate, :inserted_at),
        granularity: :value,
        summary: score_summary(candidate, rule_set)
      )

    case rule_set do
      nil ->
        gap =
          gap(
            :not_recorded,
            subject,
            "the rule set this candidate was scored under is not available"
          )

        {[scored], [gap], 1}

      rule_set ->
        scoring = %{
          subject: subject,
          candidate: candidate,
          activity: activity,
          plan: plan,
          rules: Map.get(rule_set, :rules) || []
        }

        {steps, gaps} =
          candidate
          |> sides()
          |> Enum.reduce({[], []}, fn side, {steps, gaps} ->
            {side_steps, side_gaps} = side(scoring, side, Map.get(links, side.link), ctx)
            {steps ++ side_steps, gaps ++ side_gaps}
          end)

        {[scored | steps], gaps, if(steps == [], do: 1, else: 2)}
    end
  end

  defp sides(%{staged_record_id: staged_id} = candidate) when not is_nil(staged_id) do
    [
      %{name: "staged", link: :staged, type: :staged_record, id: staged_id},
      %{name: "golden", link: :golden, type: :golden, id: candidate.golden_id}
    ]
  end

  defp sides(candidate) do
    [
      %{name: "golden", link: :golden, type: :golden, id: candidate.golden_id},
      %{
        name: "other_golden",
        link: :other_golden,
        type: :golden,
        id: Map.get(candidate, :other_golden_id)
      }
    ]
  end

  defp side(scoring, side, link, ctx) do
    case link(link, scoring.subject, "the #{side.name} record is not available") do
      {:gap, gap} ->
        {[], [gap]}

      {:ok, record} when is_map(record) and not is_struct(record) ->
        hidden = for {field, value} <- record, masked?(value), into: MapSet.new(), do: field
        plain = Map.new(record, fn {f, v} -> {f, if(masked?(v), do: nil, else: v)} end)

        scoring.rules
        |> Match.compared(plain)
        |> Enum.reduce({[], []}, fn entry, {steps, gaps} ->
          {entry_steps, entry_gaps} = compared(scoring, side, entry, hidden, ctx)
          {steps ++ entry_steps, gaps ++ entry_gaps}
        end)

      {:ok, _not_a_map} ->
        {[], [gap(:failed, scoring.subject, "the #{side.name} record is not a map")]}
    end
  end

  defp compared(scoring, side, entry, hidden, ctx) do
    field = to_string(entry["field"])
    rule = Enum.find(scoring.rules, &(&1["name"] == entry["rule"])) || %{}

    state =
      cond do
        MapSet.member?(hidden, entry["field"]) -> :masked
        entry["absent"] -> :absent
        true -> digest(ctx.digest, entry["compared"])
      end

    id = [
      {"candidate", to_string(scoring.candidate.id)},
      {"side", side.name},
      {"rule", to_string(entry["rule"])},
      {"field", field}
    ]

    case compared_ref(ctx, id, state) do
      {:ok, ref} ->
        {compared_steps(scoring, side, ref, field, rule, entry, state, ctx), []}

      :failed ->
        {[], [digest_failed(scoring.subject, side, field)]}
    end
  end

  defp compared_ref(ctx, id, state) do
    digest =
      case state do
        {:digest, d} -> d
        _ -> nil
      end

    case state do
      :failed ->
        :failed

      _ ->
        case EntityRef.new(resource: ctx.types.compared, id: id, content_digest: digest) do
          {:ok, ref} -> {:ok, ref}
          {:error, _} -> :failed
        end
    end
  end

  defp compared_steps(scoring, side, ref, field, rule, entry, state, ctx) do
    used =
      Step.new!(
        relation: :used,
        entity: ref,
        activity: scoring.activity,
        granularity: :value,
        value: if(state == :masked, do: :masked),
        summary: clip(compared_summary(rule, entry, field, side, state))
      )

    derived =
      Step.new!(
        relation: :was_derived_from,
        entity: ref,
        antecedent: address(ctx, side.type, side.id, field),
        plan: scoring.plan,
        granularity: :value,
        summary: clip(standardize_summary(entry["standardize"], entry["locale"]))
      )

    [used, derived]
  end

  defp compared_summary(rule, entry, field, side, state) do
    kind = rule["kind"] || "unknown"

    "#{entry["rule"]} (#{kind}) compared #{field} on the #{side.name} record: " <>
      case state do
        :masked -> "hidden"
        :absent -> "absent"
        {:digest, nil} -> "present"
        {:digest, _} -> "a keyed digest"
        :key_erased -> "present, but it cannot be named: its key went with the erased golden"
      end
  end

  defp standardize_summary([_ | _] = standardizers, locale) when is_binary(locale),
    do: standardize_summary(standardizers, nil) <> " (locale #{locale})"

  defp standardize_summary([_ | _] = standardizers, _no_locale),
    do: "trimmed, lower-cased, then " <> Enum.join(standardizers, ", ")

  defp standardize_summary(_none, _locale), do: "trimmed and lower-cased"

  defp digest(nil, _compared), do: {:digest, nil}

  defp digest(fun, compared) when is_function(fun, 1) do
    case fun.(compared) do
      {:ok, %{scope: _, digest: _} = digest} -> {:digest, digest}
      # The key is gone, the record is not: named without a digest, never
      # reported as an erased value.
      :erased -> :key_erased
      {:erased, _receipt} -> :key_erased
      _error -> :failed
    end
  end

  defp digest_failed(subject, side, field) do
    gap(:failed, subject, "the #{field} value on the #{side.name} record could not be digested")
  end

  defp masked?(%Ash.ForbiddenField{}), do: true
  defp masked?(:masked), do: true
  defp masked?(_value), do: false

  defp score_summary(candidate, rule_set) do
    clip(
      "score #{number(Map.get(candidate, :score))}#{combined_as(rule_set)}; " <>
        "band #{Map.get(candidate, :band) || "none"}; " <>
        "status #{Map.get(candidate, :status) || "pending"}; " <>
        contributions(Map.get(candidate, :explanation))
    )
  end

  defp combined_as(%{combine: "independent"}), do: " (independent evidence)"
  defp combined_as(_weighted_mean), do: ""

  defp contributions(explanation) when is_map(explanation) and map_size(explanation) > 0 do
    parts =
      explanation
      |> Enum.sort_by(fn {name, _} -> to_string(name) end)
      |> Enum.map(fn {name, part} -> "#{name} #{contribution(part)}" end)

    "rules: " <> within_budget(parts)
  end

  defp contributions(_none), do: "rule contributions not recorded"

  # A suppressed rule first: it said something, and its guard silenced it.
  defp contribution(%{"suppressed" => true} = part),
    do: "suppressed (#{suppression(part["suppressed_by"], part["guard"])})"

  defp contribution(%{"factor" => f, "applied" => true}), do: "×#{number(f)} conflict"
  defp contribution(%{"factor" => _, "missing" => true}), do: "missing"
  defp contribution(%{"factor" => _, "applied" => false}), do: "no conflict"
  defp contribution(%{"missing" => true}), do: "missing"
  defp contribution(%{"c" => c, "w" => w}), do: "#{number(c)} of weight #{number(w)}"
  defp contribution(_part), do: "not recorded"

  defp suppression(by, guard) when is_list(by) and is_map(guard) do
    Enum.map_join(by, "; ", fn
      "unless_agreed" = g -> "#{g}: #{items(get_in(guard, [g, "agreed"]))} agreed"
      "when_agreed" = g -> "#{g}: none of #{items(get_in(guard, [g, "items"]))} agreed"
      other -> to_string(other)
    end)
  end

  defp suppression(_by, _guard), do: "by a guard"

  defp items(items) when is_list(items) do
    Enum.map_join(items, ", ", fn
      group when is_list(group) -> Enum.join(group, "+")
      name -> to_string(name)
    end)
  end

  defp items(_none), do: "not recorded"

  defp number(%Decimal{} = d),
    do: d |> Decimal.round(3) |> Decimal.normalize() |> Decimal.to_string(:normal)

  defp number(n) when is_integer(n), do: Integer.to_string(n)
  defp number(n) when is_float(n), do: n |> Decimal.from_float() |> number()

  defp number(n) when is_binary(n) do
    case Decimal.parse(n) do
      {d, ""} -> number(d)
      _ -> "not recorded"
    end
  end

  defp number(_n), do: "not recorded"

  # Parts are listed while they fit the budget, so the count of the rest
  # survives the summary's byte cap.
  defp within_budget(parts) do
    {shown, rest} =
      Enum.reduce(parts, {[], []}, fn part, {shown, rest} ->
        used = shown |> Enum.map(&(byte_size(&1) + 2)) |> Enum.sum()

        if rest == [] and (shown == [] or used + byte_size(part) <= @rules_budget),
          do: {[part | shown], rest},
          else: {shown, [part | rest]}
      end)

    Enum.join(Enum.reverse(shown), ", ") <>
      if(rest == [], do: "", else: " (+#{length(rest)} more)")
  end

  # -- Shared -----------------------------------------------------------------

  defp context(opts) do
    %{
      base: Keyword.fetch!(opts, :base),
      types: Map.merge(@types, Map.new(opts[:types] || [])),
      readable?: Keyword.get(opts, :readable?, fn _address -> true end),
      digest: opts[:digest],
      opts: opts
    }
  end

  defp link(:unreadable, subject, _summary), do: {:gap, Gap.new!(kind: :unreadable, of: subject)}
  defp link(nil, subject, summary), do: {:gap, gap(:not_recorded, subject, summary)}

  defp link({:erased, receipt}, subject, _summary),
    do: {:gap, Gap.new!(kind: :erased, of: subject, receipt: receipt)}

  defp link({:error, _reason}, subject, _summary),
    do: {:gap, gap(:failed, subject, "a record behind this value could not be read")}

  defp link(record, _subject, _summary) when is_map(record) or is_list(record), do: {:ok, record}

  defp link(_other, subject, _summary),
    do: {:gap, gap(:failed, subject, "a record behind this value could not be read")}

  defp rule_set_link(nil, _subject), do: {:ok, nil}

  defp rule_set_link(rule_set, _subject)
       when is_map(rule_set) and not is_struct(rule_set, Ash.ForbiddenField),
       do: {:ok, rule_set}

  defp rule_set_link(other, subject) do
    case link(other, subject, "the rule set is not available") do
      {:gap, gap} -> {:gap, gap}
      {:ok, _not_a_rule_set} -> {:gap, gap(:failed, subject, "the rule set could not be read")}
    end
  end

  defp rule_set_plan(nil), do: nil

  defp rule_set_plan(rule_set) do
    key =
      case Map.get(rule_set, :scope) do
        scope when is_binary(scope) and scope != "" ->
          "#{Map.get(rule_set, :golden_resource)}/#{scope}"

        _unscoped ->
          to_string(Map.get(rule_set, :golden_resource))
      end

    with version when not is_nil(version) <- Map.get(rule_set, :version),
         {:ok, plan} <-
           Plan.new(
             key: key,
             version: to_string(version),
             hash8: hash8(Map.get(rule_set, :content_hash))
           ) do
      plan
    else
      _ -> nil
    end
  end

  defp hash8(hash) when is_binary(hash) do
    hex = hash |> String.replace_prefix("sha256:", "") |> String.downcase()
    if Regex.match?(~r/\A[0-9a-f]{8}/, hex), do: String.slice(hex, 0, 8)
  end

  defp hash8(_hash), do: nil

  defp address(ctx, kind, id, attribute) do
    Address.new!(
      base: ctx.base,
      type: Map.fetch!(ctx.types, kind),
      id: to_string(id),
      attribute: attribute
    )
  end

  defp trace_ref(ctx, kind, id), do: ctx |> address(kind, id, nil) |> Address.to_trace_ref()

  defp gap(kind, of, summary), do: Gap.new!(kind: kind, of: of, summary: summary)

  defp observed_at(statement) do
    case Map.get(statement, :observed_at) do
      %DateTime{} = at -> at
      _ -> nil
    end
  end

  defp micros(%DateTime{} = at), do: DateTime.to_unix(at, :microsecond)
  defp micros(_), do: 0

  defp explanation(subject, steps, gaps, depth, max_depth, opts) do
    max_steps = opts[:max_steps] || @default_max_steps
    kept = Enum.take(steps, max_steps)

    Explanation.new(
      subject: subject,
      steps: kept,
      gaps: gaps,
      bounds: %{
        max_depth: max_depth,
        max_steps: max_steps,
        depth: depth,
        step_count: length(kept),
        cut?: length(kept) < length(steps)
      }
    )
  end

  defp clip(text) when byte_size(text) <= 280, do: text
  defp clip(text), do: text |> String.slice(0, String.length(text) - 1) |> clip()
end
