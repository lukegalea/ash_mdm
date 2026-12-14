# SPDX-FileCopyrightText: 2026 Luke Galea
#
# SPDX-License-Identifier: MIT

defmodule AshMdm.Match do
  @moduledoc """
  Deterministic entity-resolution scoring (ADR 0017 mechanics, kept
  verbatim by ADR 0050): rules are DATA, the score is a pure fold, and no
  threshold lives in code — bands are the host's DMN decision.
  """

  @moduledoc since: "0.1.0"

  alias AshMdm.Match.Comparisons

  @combines ~w(weighted_mean independent)
  @evidence_kinds ~w(exact fuzzy overlap)
  @guards ~w(unless_agreed when_agreed)

  @doc """
  How a rule set's evidence combines into one score: `"weighted_mean"` (the
  default) or `"independent"`. See `score/4`.
  """
  @spec combines() :: [String.t()]
  def combines, do: @combines

  @doc "The rule kinds whose agreement is evidence of a match, as opposed to `conflict`."
  @spec evidence_kinds() :: [String.t()]
  def evidence_kinds, do: @evidence_kinds

  @doc "The guard keys a rule may carry: `unless_agreed` and `when_agreed`."
  @spec guards() :: [String.t()]
  def guards, do: @guards

  @doc """
  Scores one pair against a rule set, reading its `rules` and `combine`:
  `score(rule_set, staged, golden)` is `score(rule_set.rules, staged,
  golden, combine: rule_set.combine)`. Passing the rule set is the safe
  form, since a scorer that forgets `combine` scores an `independent` set
  as a weighted mean.

  Given a list of rules, scores under the default weighted mean, exactly as
  `score/4` with no options.

  The second map need not be a golden record. Scoring reads only the fields
  the rules name from two plain maps, so the second may be any reference row,
  such as an item of a catalogue an incoming record is matched against.
  """
  @spec score([map()] | %{required(:rules) => [map()], optional(atom()) => term()}, map(), map()) ::
          {Decimal.t(), map()}
  def score(rules_or_rule_set, staged_map, golden_map)

  def score(rules, staged_map, golden_map) when is_list(rules),
    do: score(rules, staged_map, golden_map, [])

  def score(%{rules: rules} = rule_set, staged_map, golden_map),
    do: score(rules, staged_map, golden_map, combine: Map.get(rule_set, :combine))

  @doc """
  Scores one (staged, golden) pair against a rule set's rules and returns
  `{score, explanation}` where score ∈ [0, 1] and explanation maps rule name
  → contribution.

  Rule shapes (string-keyed JSON):

      %{"name" => "email_exact", "kind" => "exact", "fields" => ["email"], "weight" => 1.0}
      %{"name" => "name_fuzzy", "kind" => "fuzzy", "field" => "name",
        "algorithm" => "levenshtein" | "jaro", "weight" => 0.5,
        "standardize" => ["unaccent", "legal_suffix"]}

  `standardize` is optional and runs after trim and lowercase; see
  `AshMdm.Standardize`.

  ## Prose

  A rule whose `standardize` ends in `tokens` compares a field's words, not
  its characters. With `"locale"` (one of `AshMdm.Standardize.locales/0`) it
  drops that language's stop words and stems the rest:

      %{"name" => "question", "kind" => "overlap", "field" => "text",
        "standardize" => ["unaccent", "tokens"], "locale" => "en",
        "measure" => "jaccard", "threshold" => 0.6}
      %{"name" => "negated", "kind" => "conflict", "field" => "text",
        "standardize" => ["tokens"], "locale" => "en", "factor" => 0.2}

  An `overlap` rule compares the two word sets; two sentences that differ
  only in stop words and inflection share every word. Any other kind
  compares the sorted words as one value, so a `conflict` rule applies when
  the word sets differ at all, as they do when one sentence says `not`.
  Such a rule's entry carries `"tokens"`: for each field it compared, the
  `"staged"` and `"golden"` word lists, empty for a side with no value.

  ## How the evidence combines

  `combine:` is the rule set's `combine`, `"weighted_mean"` when nil:

    * `"weighted_mean"`: `Σ w·c / Σ w` over the rules that count, where `c`
      is a rule's comparison in [0, 1] and `w` its weight (1.0 when absent).
      A rule whose value is missing still counts, with `c` = 0, so a pair
      with one strong signal and nothing else scores low.
    * `"independent"`: each weight is the probability that the rule's
      agreement alone means the two records are one entity, and the rules
      are independent evidence: `1 − Π(1 − w·c)` over the rules that count.
      A missing value adds nothing, two medium signals outrank one, and one
      strong signal is enough. Weights must be in (0, 1], which activation
      checks (`AshMdm.Validations.ValidMatchRules`).

  Either way the result is then multiplied by the `factor` of every
  conflict rule that applied. Any other `combine` raises `ArgumentError`.

  ## Overlap

  An `overlap` rule compares a list-valued field as a set, for evidence such
  as two people attending the same meetings:

      %{"name" => "shared_contact", "kind" => "overlap", "field" => "contact_ids"}
      %{"name" => "shared_meetings", "kind" => "overlap", "field" => "meeting_ids",
        "measure" => "count", "threshold" => 2, "weight" => 1.0}
      %{"name" => "shared_threads", "kind" => "overlap", "field" => "thread_ids",
        "measure" => "jaccard", "threshold" => 0.5}

  Each item is trimmed, lowercased and standardized like a field value, blanks
  are dropped and duplicates collapse. `"measure"` is `"count"` (at least
  `threshold` items in common, a whole number of 1 or more) or `"jaccard"`
  (shared items over all items, at least `threshold`, a number above 0 and up
  to 1). With neither `measure` nor `threshold` the rule asks whether the two
  lists share at least one value (`count`, 1). The rule contributes 1 when the
  threshold is met and 0 when it is not, and its explanation entry carries
  `"detail"`: `"measure"`, `"threshold"`, `"shared"`, `"union"` and `"value"`.
  An empty or absent list on either side is `"missing"`: two people with no
  recorded meetings are not evidence of anything.

  ## Fuzzy `min`

  A fuzzy rule may carry `"min"`, in (0, 1]: a similarity below it
  contributes 0, so a weak resemblance is not evidence at all. Its entry's
  `"detail"` carries `"similarity"` and `"min"`.

  ## Conflict rules

      %{"name" => "region_conflict", "kind" => "conflict", "field" => "region",
        "factor" => 0.5}

  When both sides state the field and the compared values differ, the score
  is multiplied by `factor`, in (0, 1]. A value missing on either side is not
  a conflict. A conflict rule has no weight and is not evidence: it never
  counts towards the mean or the product, and a guard cannot name it. Its
  entry is `%{"factor" => f, "applied" => boolean}`, with `"missing" => true`
  when a side had no value. One its guard switched off adds `"differs"`,
  whether the values differed all the same.

  ## Guards

  Any rule may carry `"unless_agreed"` or `"when_agreed"` (or both), a list
  whose items are rule names or groups of rule names:

      %{"name" => "postal", ..., "unless_agreed" => ["street", "address_line"]}
      %{"name" => "name_conflict", ..., "unless_agreed" => [["email", "phone"]]}

  An item agreed when its rule agreed, a group when every rule in it agreed.
  The guarded rule counts only when no item of `unless_agreed` agreed, and
  when at least one item of `when_agreed` did. A rule agreed when it was not
  missing and its comparison reached 1, or for a fuzzy rule with `min`, at
  least `min`. Guards are one level deep: a guard names unguarded evidence
  rules only, which activation checks.

  A guarded rule's entry carries `"guard"`, with each guard's items and the
  ones that agreed. A rule its guard switched off carries `"suppressed" =>
  true` and `"suppressed_by"`, keeps its `"c"` for the reader, and adds
  nothing to the score: not to the mean's denominator, not to the product,
  and a suppressed conflict does not apply.

  ## Missing values

  Missing values on either side contribute 0 and the rule's entry gains
  `"missing" => true`, so a calibration can tell "no data" from "disagreed". An
  `exact` rule over several fields disagrees if any field both sides state
  differs, even if another is missing.
  Absence is never evidence of a match, and a blank or whitespace-only value,
  including one a standardizer has emptied, is absence.
  """
  @spec score([map()], map(), map(), keyword()) :: {Decimal.t(), map()}
  def score(rules, staged_map, golden_map, opts) when is_list(rules) and is_list(opts) do
    combine = combine!(Keyword.get(opts, :combine))

    rules
    |> Enum.map(&{&1, contribution(&1, staged_map, golden_map)})
    |> fold(combine, &with_tokens(&1, &2, staged_map, golden_map))
  end

  # The one fold of a pair's judgements into a score, whether they were just
  # computed from two records (`score/4`) or read back (`rescore/3`).
  defp fold(judged, combine, decorate) do
    agreed = agreed(judged)

    {total_weight, parts} =
      Enum.reduce(judged, {Decimal.new(0), %{}}, fn {rule, judgement}, {w, exp} ->
        {counted_weight, part} = entry(rule, judgement, agreed)

        {Decimal.add(w, counted_weight), Map.put(exp, rule["name"], decorate.(part, rule))}
      end)

    {parts |> combined(total_weight, combine) |> apply_conflicts(parts), parts}
  end

  @doc """
  Scores a pair and returns what a host stores on its match candidate:
  `%{score:, explanation:, comparisons:, rule_set_hash:}`.

  `score` and `explanation` are `score/3`'s. `comparisons`
  (`AshMdm.Match.Comparisons`) records how every field compared, whether or
  not a rule read it, and `rule_set_hash` names the rules that scored the
  pair. Together they let a later rule set be replayed over the pair
  (`rescore/3`) without its records, including a rule nobody had written yet.
  `opts` are `AshMdm.Match.Comparisons.compare/3`'s.
  """
  @spec judge(%{required(:rules) => [map()], optional(atom()) => term()}, map(), map(), keyword()) ::
          %{
            score: Decimal.t(),
            explanation: map(),
            comparisons: map(),
            rule_set_hash: String.t() | nil
          }
  def judge(%{rules: _rules} = rule_set, staged_map, golden_map, opts \\ []) do
    {score, explanation} = score(rule_set, staged_map, golden_map)

    %{
      score: score,
      explanation: explanation,
      comparisons: Comparisons.compare(staged_map, golden_map, opts),
      rule_set_hash: Map.get(rule_set, :content_hash)
    }
  end

  @doc """
  Scores an already judged pair under another rule set, from what was
  recorded when it was judged and not from its records, which may have
  changed or gone. Same fold as `score/3`, so `rescore(rule_set, explanation)`
  of the rule set that produced the explanation is exactly its score.

  Returns `{:ok, {score, explanation}}`, or `{:error, {:not_replayable,
  [rule name]}}` naming the rules whose comparison was never recorded. A
  pair is never replayed with a guess.

  A weight, a factor, a guard, a fuzzy `min` and an overlap `measure` or
  `threshold` may all differ from the rules that scored the pair: the
  explanation keeps what they need. A rule that compares something new is
  read from `:comparisons`.

  Options:

    * `:scored_by`: the rules that produced the explanation. With them an
      entry is reused only when the rule of that name still compares the same
      thing. Without them a rule's name is taken to identify its comparison,
      so pass them whenever the pair may come from an older rule set.
    * `:comparisons`: the pair's `AshMdm.Match.Comparisons`, as recorded.
  """
  @spec rescore(
          [map()] | %{required(:rules) => [map()], optional(atom()) => term()},
          map() | nil,
          keyword()
        ) :: {:ok, {Decimal.t(), map()}} | {:error, {:not_replayable, [String.t()]}}
  def rescore(rules_or_rule_set, explanation, opts \\ [])

  def rescore(%{rules: rules} = rule_set, explanation, opts),
    do: rescore(rules, explanation, Keyword.put(opts, :combine, Map.get(rule_set, :combine)))

  def rescore(rules, explanation, opts) when is_list(rules) do
    combine = combine!(Keyword.get(opts, :combine))
    scored_by = opts[:scored_by] && Map.new(opts[:scored_by], &{&1["name"], &1})
    comparisons = opts[:comparisons] || %{}

    judged =
      Enum.map(rules, &{&1, recorded(&1, explanation || %{}, scored_by, comparisons)})

    agreed = agreed(judged)

    case for {rule, :unknown} <- judged, unknown_matters?(rule, agreed), do: rule["name"] do
      [] -> {:ok, fold(judged, combine, fn part, _rule -> part end)}
      names -> {:error, {:not_replayable, Enum.sort(names)}}
    end
  end

  # What one rule found on the pair: from its own entry when that entry
  # compared the same thing, else from the pair's recorded comparisons.
  defp recorded(rule, explanation, scored_by, comparisons) do
    with true <- same_comparison?(rule, scored_by),
         entry when is_map(entry) <- explanation[rule["name"]],
         judgement when judgement != :unknown <- judgement_of(rule, entry) do
      judgement
    else
      _not_recorded -> Comparisons.judgement(rule, comparisons)
    end
  end

  defp same_comparison?(_rule, nil), do: true

  defp same_comparison?(rule, scored_by) do
    case scored_by[rule["name"]] do
      nil -> false
      scorer -> comparison_of(scorer) == comparison_of(rule)
    end
  end

  # What a rule compares, apart from how much that counts.
  defp comparison_of(rule) do
    rule
    |> Map.take(~w(kind field fields algorithm standardize locale))
    |> Map.reject(fn {_key, value} -> value in [nil, []] end)
    |> then(fn
      %{"kind" => "fuzzy"} = fuzzy -> Map.put_new(fuzzy, "algorithm", "levenshtein")
      other -> other
    end)
  end

  defp judgement_of(_rule, %{"missing" => true}), do: :missing

  # A conflict its guard switched off says `differs`; one recorded before
  # that was kept does not, and cannot be switched back on.
  defp judgement_of(%{"kind" => "conflict"}, %{"suppressed" => true} = entry) do
    case entry["differs"] do
      differs? when is_boolean(differs?) -> {:conflict, differs?}
      _not_recorded -> :unknown
    end
  end

  defp judgement_of(%{"kind" => "conflict"}, %{"applied" => applied?}) when is_boolean(applied?),
    do: {:conflict, applied?}

  defp judgement_of(%{"kind" => "fuzzy"} = rule, %{"detail" => %{"similarity" => similarity}}),
    do: similarity |> decimal() |> similar(rule)

  defp judgement_of(%{"kind" => "fuzzy"} = rule, %{"c" => c}), do: c |> decimal() |> similar(rule)

  defp judgement_of(%{"kind" => "overlap"} = rule, %{
         "detail" => %{"shared" => shared, "union" => union}
       }),
       do: overlap(rule, shared, union)

  defp judgement_of(%{"kind" => "exact"}, %{"c" => c}), do: decimal(c) || :unknown
  defp judgement_of(_rule, _entry), do: :unknown

  defp similar(nil, _rule), do: :unknown
  defp similar(similarity, rule), do: at_least_min(similarity, rule)

  # A comparison nobody recorded does not matter when the rule's guard
  # switches it off anyway. An evidence rule's always does: its entry is part
  # of the explanation a person reads.
  defp unknown_matters?(%{"kind" => "conflict"} = rule, agreed),
    do: not match?({:suppressed, _part}, guarded(rule, %{}, agreed))

  defp unknown_matters?(_evidence, _agreed), do: true

  @doc false
  # A rule's comparison as `score/4` judges it, for `Comparisons`, which must
  # reach the same judgement from what it recorded.
  def fuzzy_judgement(rule, similarity), do: at_least_min(similarity, rule)

  @doc false
  def overlap_judgement(rule, shared, union), do: overlap(rule, shared, union)

  @doc """
  Whether one entry of `score/3`'s explanation is a rule that agreed: an
  evidence rule whose comparison reached 1 — or, for a fuzzy rule with a
  `min`, at least that `min` — with no guard switched off and no conflict.

      iex> AshMdm.Match.agreed?(%{"w" => 1.0, "c" => Decimal.new(1)})
      true

      iex> AshMdm.Match.agreed?(%{"w" => 1.0, "c" => Decimal.new(0), "missing" => true})
      false

  A fuzzy rule with a `min` agreed at or above its `min`, below one:

      iex> AshMdm.Match.agreed?(%{
      ...>   "w" => 1.0, "c" => Decimal.new("0.9"),
      ...>   "detail" => %{"similarity" => Decimal.new("0.9"), "min" => 0.88}
      ...> })
      true

  An explanation stored as JSON on the pair has the comparison as a number
  or a numeric string; both read the same:

      iex> AshMdm.Match.agreed?(%{"w" => 1.0, "c" => "1"})
      true

  A rule a guard switched off adds nothing to the score, and a conflict rule
  is not evidence — neither is agreement, whatever its entry carries:

      iex> AshMdm.Match.agreed?(%{"w" => 1.0, "c" => Decimal.new(1), "suppressed" => true})
      false

      iex> AshMdm.Match.agreed?(%{"factor" => Decimal.new("0.5"), "applied" => true})
      false

  Anything else — a nil, an entry of another shape — is not agreement.
  """
  @spec agreed?(term()) :: boolean()
  def agreed?(%{"suppressed" => true}), do: false
  def agreed?(%{"applied" => _applied}), do: false
  def agreed?(%{"c" => c, "detail" => %{"min" => min}}), do: at_least?(c, min)
  def agreed?(%{"c" => c}), do: one?(c)
  def agreed?(_entry), do: false

  @doc """
  Reads one pair's explanation (`score/3`'s) as agreement: whether every rule
  that weighed on the score agreed, and which rules agreed and did not.

      iex> explanation = %{
      ...>   "email" => %{"w" => 1.0, "c" => Decimal.new(1)},
      ...>   "name" => %{"w" => 1.0, "c" => Decimal.new(0)}
      ...> }
      iex> AshMdm.Match.agreement(explanation)
      %{"agreed" => false, "agreeing" => ["email"], "disagreeing" => ["name"], "missing" => []}

  Returns `%{"agreed" => boolean, "agreeing" => [rule name], "disagreeing" =>
  [rule name]}`, the names sorted. A rule agreed when `agreed?/1` says its
  entry did; a rule that did not is `disagreeing` — a comparison below the
  mark, and a value missing on either side, absence never being evidence of
  a match. `"agreed"` is true only when at least one rule agreed and none
  disagreed: an explanation where nothing agreed is not an agreement.

  A rule a guard switched off (`"suppressed"`) and a conflict rule are in
  neither list: the first adds nothing to the score, and a conflict is not
  evidence — its entry's `"applied"` says whether it lowered the score. The
  explanation may be one stored as JSON on the pair (`agreed?/1`); a nil or
  empty explanation reads as nothing agreed.
  """
  @spec agreement(map() | nil) :: %{
          required(String.t()) => boolean() | [String.t()]
        }
  def agreement(explanation) when is_map(explanation) do
    weighed =
      for {name, entry} <- explanation,
          is_map(entry),
          not Map.has_key?(entry, "applied"),
          Map.get(entry, "suppressed") != true,
          do: {name, entry}

    agreeing = for {name, entry} <- weighed, agreed?(entry), do: name

    # "No data" is not "disagreed": an entry the pair said nothing about reads in its own
    # list, so a calibration can tell the two apart, as `score/3`'s moduledoc requires.
    missing =
      for {name, entry} <- weighed, Map.get(entry, "missing") == true, do: name

    disagreeing =
      for {name, entry} <- weighed,
          not agreed?(entry) and Map.get(entry, "missing") != true,
          do: name

    %{
      "agreed" => agreeing != [] and disagreeing == [] and missing == [],
      "agreeing" => Enum.sort(agreeing),
      "disagreeing" => Enum.sort(disagreeing),
      "missing" => Enum.sort(missing)
    }
  end

  def agreement(nil), do: nothing_agreed()

  defp nothing_agreed,
    do: %{"agreed" => false, "agreeing" => [], "disagreeing" => [], "missing" => []}

  defp one?(c) do
    case decimal(c) do
      %Decimal{} = d -> Decimal.eq?(d, 1)
      _not_a_number -> false
    end
  end

  defp at_least?(c, min) do
    case {decimal(c), decimal(min)} do
      {%Decimal{} = c, %Decimal{} = min} -> Decimal.compare(c, min) != :lt
      _not_numbers -> false
    end
  end

  # A comparison is a Decimal as scoring returns it, and a number or numeric
  # string once the explanation is stored as JSON on the pair.
  defp decimal(%Decimal{} = d), do: d
  defp decimal(c) when is_integer(c), do: Decimal.new(c)
  defp decimal(c) when is_float(c), do: Decimal.from_float(c)

  defp decimal(c) when is_binary(c) do
    case Decimal.parse(c) do
      {d, ""} -> d
      _not_a_number -> nil
    end
  end

  defp decimal(_c), do: nil

  defp with_tokens(part, rule, staged, golden) do
    if tokens?(rule) do
      tokens =
        Map.new(rule_fields(rule), fn field ->
          {field,
           %{
             "staged" => staged[field] |> item_set(rule) |> Enum.sort(),
             "golden" => golden[field] |> item_set(rule) |> Enum.sort()
           }}
        end)

      Map.put(part, "tokens", tokens)
    else
      part
    end
  end

  defp tokens?(rule), do: is_list(rule["standardize"]) and "tokens" in rule["standardize"]

  defp combine!(nil), do: "weighted_mean"
  defp combine!(combine) when combine in @combines, do: combine

  defp combine!(other),
    do:
      raise(
        ArgumentError,
        "unknown combine #{inspect(other)}; expected one of #{inspect(@combines)}"
      )

  # The weight an evidence part adds to the mean's denominator: none when its
  # guard switched it off.
  defp entry(%{"kind" => "conflict"} = rule, judgement, agreed) do
    part =
      case judgement do
        :missing -> %{"factor" => factor(rule), "applied" => false, "missing" => true}
        {:conflict, differ?} -> %{"factor" => factor(rule), "applied" => differ?}
        :unknown -> %{"factor" => factor(rule), "applied" => false}
      end

    case guarded(rule, part, agreed) do
      {:suppressed, part} -> {Decimal.new(0), switched_off(part, judgement)}
      {:counted, part} -> {Decimal.new(0), part}
    end
  end

  defp entry(rule, judgement, agreed) do
    weight = Decimal.from_float(rule_weight(rule) / 1)

    case guarded(rule, part(judgement, weight), agreed) do
      {:suppressed, part} -> {Decimal.new(0), part}
      {:counted, part} -> {weight, part}
    end
  end

  # A guard switched the conflict off. `differs` keeps what was found, so the
  # pair can be replayed under rules that would have counted it.
  defp switched_off(part, {:conflict, differ?}),
    do: Map.merge(part, %{"applied" => false, "differs" => differ?})

  defp switched_off(part, _missing_or_unknown), do: Map.put(part, "applied", false)

  defp combined(parts, total_weight, "weighted_mean") do
    if Decimal.eq?(total_weight, 0) do
      Decimal.new(0)
    else
      parts
      |> Enum.reduce(Decimal.new(0), fn {_name, part}, acc ->
        if counted_evidence?(part),
          do: Decimal.add(acc, Decimal.mult(part["w"], part["c"])),
          else: acc
      end)
      |> Decimal.div(total_weight)
    end
  end

  defp combined(parts, _total_weight, "independent") do
    none_of =
      Enum.reduce(parts, Decimal.new(1), fn {_name, part}, acc ->
        if counted_evidence?(part),
          do: Decimal.mult(acc, Decimal.sub(1, Decimal.mult(part["w"], part["c"]))),
          else: acc
      end)

    Decimal.sub(1, none_of)
  end

  defp counted_evidence?(%{"w" => _, "c" => _} = part), do: not Map.get(part, "suppressed", false)
  defp counted_evidence?(_conflict), do: false

  # Only conflicts that applied touch the score, so a rule set without them
  # keeps its exact score.
  defp apply_conflicts(score, parts) do
    Enum.reduce(parts, score, fn
      {_name, %{"factor" => factor, "applied" => true}}, acc -> Decimal.mult(acc, factor)
      _part, acc -> acc
    end)
  end

  defp factor(%{"factor" => f}) when is_number(f), do: Decimal.from_float(f / 1)
  defp factor(_rule), do: Decimal.new(1)

  # The rules whose agreement a guard may test: unguarded evidence rules
  # that agreed. A guarded rule is never among them, so guards cannot chain
  # whatever order the rules are in.
  defp agreed(judged) do
    for {rule, judgement} <- judged,
        rule["kind"] in @evidence_kinds,
        not guarded?(rule),
        agrees?(rule, judgement),
        into: MapSet.new(),
        do: rule["name"]
  end

  defp guarded?(rule), do: Enum.any?(@guards, &Map.has_key?(rule, &1))

  defp agrees?(_rule, unjudged) when unjudged in [:missing, :unknown], do: false
  defp agrees?(rule, {:detail, c, _detail}), do: agrees?(rule, c)

  defp agrees?(%{"kind" => "fuzzy", "min" => min}, %Decimal{} = c) when is_number(min),
    do: Decimal.compare(c, Decimal.from_float(min / 1)) != :lt

  defp agrees?(_rule, %Decimal{} = c), do: Decimal.eq?(c, 1)

  defp guarded(rule, part, agreed) do
    case Enum.filter(@guards, &Map.has_key?(rule, &1)) do
      [] ->
        {:counted, part}

      present ->
        tested = Map.new(present, &{&1, guard_test(rule[&1], agreed)})

        suppressed_by =
          Enum.filter(present, fn
            "unless_agreed" -> tested["unless_agreed"]["agreed"] != []
            "when_agreed" -> tested["when_agreed"]["agreed"] == []
          end)

        part = Map.put(part, "guard", tested)

        case suppressed_by do
          [] ->
            {:counted, part}

          by ->
            {:suppressed, Map.merge(part, %{"suppressed" => true, "suppressed_by" => by})}
        end
    end
  end

  defp guard_test(items, agreed) do
    items = List.wrap(items)

    %{
      "items" => items,
      "agreed" => Enum.filter(items, &item_agreed?(&1, agreed))
    }
  end

  defp item_agreed?(name, agreed) when is_binary(name), do: MapSet.member?(agreed, name)

  defp item_agreed?([_ | _] = group, agreed),
    do: Enum.all?(group, &(is_binary(&1) and MapSet.member?(agreed, &1)))

  defp item_agreed?(_malformed, _agreed), do: false

  defp rule_weight(%{"weight" => w}) when is_number(w) and w > 0, do: w * 1.0
  defp rule_weight(_), do: 1.0

  defp part(:missing, weight), do: %{"w" => weight, "c" => Decimal.new(0), "missing" => true}

  defp part({:detail, contribution, detail}, weight),
    do: %{"w" => weight, "c" => contribution, "detail" => detail}

  defp part(contribution, weight), do: %{"w" => weight, "c" => contribution}

  defp contribution(%{"kind" => "exact", "fields" => fields} = rule, staged, golden) do
    values = Enum.map(fields, &{normalized(staged[&1], rule), normalized(golden[&1], rule)})

    # A field both sides state and disagree on settles it, whatever else is
    # blank: "missing" is for a pair the rule could not judge.
    cond do
      Enum.any?(values, fn {s, g} -> present?(s) and present?(g) and s != g end) -> Decimal.new(0)
      Enum.any?(values, fn {s, g} -> is_nil(s) or is_nil(g) end) -> :missing
      true -> Decimal.new(1)
    end
  end

  defp contribution(%{"kind" => "fuzzy", "field" => field} = rule, staged, golden) do
    s = normalized(staged[field], rule)
    g = normalized(golden[field], rule)

    cond do
      is_nil(s) or is_nil(g) ->
        :missing

      s == g ->
        at_least_min(Decimal.new(1), rule)

      true ->
        s |> similarity(g, rule["algorithm"] || "levenshtein") |> at_least_min(rule)
    end
  end

  defp contribution(%{"kind" => "conflict"} = rule, staged, golden) do
    s = normalized(staged[rule["field"]], rule)
    g = normalized(golden[rule["field"]], rule)

    if is_nil(s) or is_nil(g), do: :missing, else: {:conflict, s != g}
  end

  defp contribution(%{"kind" => "overlap", "field" => field} = rule, staged, golden) do
    s = item_set(staged[field], rule)
    g = item_set(golden[field], rule)

    if MapSet.size(s) == 0 or MapSet.size(g) == 0 do
      :missing
    else
      shared = s |> MapSet.intersection(g) |> MapSet.size()
      overlap(rule, shared, MapSet.size(s) + MapSet.size(g) - shared)
    end
  end

  defp contribution(_unknown_kind, _staged, _golden), do: Decimal.new(0)

  defp overlap(rule, shared, union) do
    measure = rule["measure"] || "count"
    threshold = threshold(measure, rule["threshold"])
    value = if measure == "jaccard", do: shared / union, else: shared
    met? = value >= threshold

    {:detail, Decimal.new(if(met?, do: 1, else: 0)),
     %{
       "measure" => measure,
       "threshold" => threshold,
       "shared" => shared,
       "union" => union,
       "value" => value
     }}
  end

  defp threshold("count", nil), do: 1
  defp threshold(_measure, threshold), do: threshold

  defp at_least_min(similarity, %{"min" => min}) when is_number(min) do
    contribution =
      if Decimal.compare(similarity, Decimal.from_float(min / 1)) == :lt,
        do: Decimal.new(0),
        else: similarity

    {:detail, contribution, %{"similarity" => similarity, "min" => min}}
  end

  defp at_least_min(similarity, _rule), do: similarity

  # A `tokens` value is its words, so a list of sentences is the set of all
  # their words.
  defp item_set(value, rule) do
    items =
      value
      |> List.wrap()
      |> Enum.map(&compared_value(&1, rule))
      |> Enum.reject(&is_nil/1)

    items = if tokens?(rule), do: Enum.flat_map(items, &String.split(&1, " ")), else: items

    MapSet.new(items)
  end

  @doc """
  The value a rule compares for one raw field value: trimmed, lowercased,
  run through the rule's `standardize` list (`AshMdm.Standardize`, in the
  rule's `"locale"`), and `nil` when that leaves nothing. This is the exact value `score/3` compares,
  so a host can show what matching saw without re-deriving it.

      iex> AshMdm.Match.compared_value("  Acme Ltd. ", %{"standardize" => ["legal_suffix"]})
      "acme"

      iex> AshMdm.Match.compared_value("   ", %{})
      nil
  """
  @spec compared_value(term(), map()) :: String.t() | nil
  def compared_value(nil, _rule), do: nil

  def compared_value(value, rule) do
    value
    |> to_string()
    |> String.trim()
    |> String.downcase()
    |> AshMdm.Standardize.run(rule["standardize"] || [], locale: rule["locale"])
    |> blank_to_nil()
  end

  @doc """
  What each rule compares in one record: one entry per (rule, field), in
  rule order, with the raw value, the compared value (`compared_value/2`),
  the standardizers the rule names, and `"absent"` when the compared value
  is `nil` — the same absence `score/3` reports as `"missing"`.

      iex> AshMdm.Match.compared(
      ...>   [%{"name" => "name_fuzzy", "kind" => "fuzzy", "field" => "name",
      ...>      "standardize" => ["legal_suffix"]}],
      ...>   %{"name" => "Acme Ltd."}
      ...> )
      [%{"rule" => "name_fuzzy", "field" => "name", "raw" => "Acme Ltd.",
         "compared" => "acme", "standardize" => ["legal_suffix"], "absent" => false}]

  An `overlap` rule's compared value is its sorted list of distinct items,
  each word an item under `tokens`; a `conflict` rule compares its field
  like a fuzzy rule. A rule with a `"locale"` adds it to each entry.
  A rule of an unknown kind compares nothing and has no entry.
  """
  @spec compared([map()], map()) :: [map()]
  def compared(rules, record) when is_list(rules) do
    for rule <- rules, field <- rule_fields(rule) do
      raw = record[field]

      compared = compared_for(rule, raw)

      entry = %{
        "rule" => rule["name"],
        "field" => field,
        "raw" => raw,
        "compared" => compared,
        "standardize" => rule["standardize"] || [],
        "absent" => is_nil(compared)
      }

      if Map.has_key?(rule, "locale"), do: Map.put(entry, "locale", rule["locale"]), else: entry
    end
  end

  defp compared_for(%{"kind" => "overlap"} = rule, raw) do
    case item_set(raw, rule) |> Enum.sort() do
      [] -> nil
      items -> items
    end
  end

  defp compared_for(rule, raw), do: compared_value(raw, rule)

  defp rule_fields(%{"kind" => "exact", "fields" => fields}) when is_list(fields), do: fields
  defp rule_fields(%{"kind" => "fuzzy", "field" => field}), do: [field]
  defp rule_fields(%{"kind" => "overlap", "field" => field}), do: [field]
  defp rule_fields(%{"kind" => "conflict", "field" => field}), do: [field]
  defp rule_fields(_unknown_kind), do: []

  defp normalized(value, rule), do: compared_value(value, rule)

  defp present?(value), do: not is_nil(value)

  defp blank_to_nil(nil), do: nil
  defp blank_to_nil(value), do: if(String.trim(value) == "", do: nil, else: value)

  defp similarity(s, g, "jaro"), do: s |> String.jaro_distance(g) |> Decimal.from_float()

  # True Levenshtein: substitutions count once (a naive myers-script
  # insert/delete count charges two). Small DP fold — the blocker caps
  # pairs at its LIMIT, so quadratic is bounded per staged record.
  defp similarity(s, g, _levenshtein) do
    max_len = max(String.length(s), String.length(g))

    if max_len == 0 do
      Decimal.new(0)
    else
      Decimal.from_float(max(0.0, 1 - levenshtein(s, g) / max_len))
    end
  end

  @doc false
  def levenshtein_for_test(s, g), do: levenshtein(s, g)

  defp levenshtein(s, g) do
    gs = String.graphemes(g)

    initial = Enum.map(0..length(gs), & &1)

    Enum.reduce(String.graphemes(s), initial, fn ch, prev ->
      {_, rev} =
        Enum.reduce(Enum.with_index(gs, 1), {Enum.at(prev, 0) + 1, [Enum.at(prev, 0) + 1]}, fn
          {gc, j}, {_top, acc} ->
            cost = if ch == gc, do: 0, else: 1

            best =
              Enum.min([
                Enum.at(prev, j - 1) + cost,
                Enum.at(prev, j) + 1,
                hd(acc) + 1
              ])

            {best, [best | acc]}
        end)

      Enum.reverse(rev)
    end)
    |> List.last()
  end
end
