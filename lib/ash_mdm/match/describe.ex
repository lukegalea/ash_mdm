# SPDX-FileCopyrightText: 2026 Luke Galea
#
# SPDX-License-Identifier: MIT

defmodule AshMdm.Match.Describe do
  @moduledoc """
  Match rules in plain sentences, for the person who has to approve them.

  Every sentence is computed from the rules, never written by a model, so what
  a person reads is what will run. Five readings:

    * `rules/2`: what each rule counts for;
    * `consequences/3`: what the rules add up to: which agreements are enough,
      and what a pair can never be admitted without. These come from scoring
      every pattern of agreement with `AshMdm.Match.score/3` and banding it,
      because weights alone do not show them;
    * `changes/3`: what one rule set does differently from another;
    * `pair/3`: why one pair scored what it did;
    * `proposal/2`: what a proposed rule set was learned from and tested on.

  Each returns a list of sentences; `text/1` joins them.

      iex> rules = [
      ...>   %{"name" => "e", "kind" => "exact", "fields" => ["email"], "weight" => 3},
      ...>   %{"name" => "n", "kind" => "fuzzy", "field" => "name", "min" => 0.9, "weight" => 1}
      ...> ]
      iex> AshMdm.Match.Describe.rules(%{rules: rules, combine: "weighted_mean"})
      [
        "The same email counts for 75% of the score.",
        "A name at least 90% alike counts for 25% of the score.",
        "Evidence missing on either record counts as no agreement."
      ]

  ## Options

  Accepted by every function:

    * `:labels`: a map from a field name to the words for it, such as
      `%{"email_digest" => "email"}`. A field with none is its name with the
      underscores read as spaces.
    * `:translate`: `(key, bindings, english -> sentence)`, for a host in
      another language. `templates/0` is every key with its English, for a
      translation catalogue. Phrases inside a sentence are translated first
      and arrive in its bindings.
  """

  alias AshMdm.Match

  @templates %{
    # What a rule looks for.
    same: "the same %{fields}",
    alike: "a similar %{field}",
    alike_min: "a %{field} at least %{min} alike",
    shared: "a shared %{field}",
    shared_count: "at least %{count} shared %{field} values",
    shared_part: "at least %{part} of %{field} values shared",
    different: "a different %{field}",
    unknown_rule: "the rule %{name}",
    # What it counts for.
    share: "%{evidence} counts for %{share} of the score.",
    share_at_most: "%{evidence} counts for %{share} of the score when every rule counts.",
    probability: "%{evidence} is %{share} evidence on its own.",
    factor: "%{evidence} cuts the score to %{factor} of what it was.",
    only_when: "%{sentence} Only when there is also %{items}.",
    not_when: "%{sentence} Not when there is also %{items}.",
    mean_note: "Evidence missing on either record counts as no agreement.",
    independent_note:
      "Pieces of evidence add up, and evidence missing on either record changes nothing.",
    # What the rules add up to.
    enough: "Enough to admit a pair: %{patterns}.",
    enough_more: "Enough to admit a pair: %{patterns}, and %{count} other combinations.",
    reviewed_alone: "On its own, each of these sends a pair to a person: %{fields}.",
    omitted_alone: "On its own, none of these is a match: %{fields}.",
    never_admitted: "No agreement is enough to admit a pair.",
    needs: "A pair is never admitted without the same %{field}: it reaches %{score} at most.",
    conflict_review: "With everything else agreeing, %{evidence} sends the pair to a person.",
    conflict_omit: "With everything else agreeing, %{evidence} makes the pair not a match.",
    # What changed.
    added: "New: %{sentence}",
    removed: "Removed: %{evidence} no longer counts.",
    more: "%{evidence} counts for more: %{before} before, %{after} now.",
    less: "%{evidence} counts for less: %{before} before, %{after} now.",
    reads: "%{before} becomes %{after}.",
    guard_changed: "When it counts has changed. %{sentence}",
    combine_changed: "The evidence is combined differently. %{note}",
    unchanged: "Nothing changes.",
    # Why a pair scored what it did.
    agreed: "Agreed: %{items}.",
    disagreed: "Did not agree: %{items}.",
    missing: "Nothing to compare: %{items}.",
    lowered: "Lowered the score: %{items}.",
    switched_off: "Not counted, because of other evidence: %{items}.",
    lowered_item: "%{evidence} (to %{factor})",
    nothing: "No rule found anything to compare.",
    # What a proposal rests on.
    learned: "Learned from pairs people decided: %{count}.",
    tested: "Tested on decided pairs it did not learn from: %{count}.",
    decide_before:
      "Today's rules decide %{agree} of those as people did, decide %{disagree} against them and leave %{review} to a person.",
    decide_after:
      "The proposed rules decide %{agree} as people did, decide %{disagree} against them and leave %{review} to a person.",
    untested:
      "Too few decided pairs to test it on (%{count}, and %{minimum} are needed), so no improvement is claimed.",
    moves: "Decided pairs that move toward a match: %{toward}. Away from one: %{away}.",
    moves_none: "No decided pair moves.",
    undoes: "Decisions people made that it would undo: %{count}.",
    undoes_none: "It would undo no decision people made.",
    # Joining words.
    and_last: "%{items} and %{last}",
    or_last: "%{items} or %{last}",
    together: "%{items} together"
  }

  @max_fields 10

  @doc "Every sentence and phrase this module can say, by key, in English."
  @spec templates() :: %{atom() => String.t()}
  def templates, do: @templates

  @doc "The sentences as one text, one per line."
  @spec text([String.t()]) :: String.t()
  def text(sentences), do: Enum.join(sentences, "\n")

  @doc "What each rule of a rule set counts for, in rule order."
  @spec rules(map(), keyword()) :: [String.t()]
  def rules(%{rules: rules} = rule_set, opts \\ []) do
    combine = combine(rule_set)
    Enum.map(rules, &rule(&1, rules, combine, opts)) ++ [note(combine, opts)]
  end

  @doc """
  What a rule set adds up to, as sentences: the smallest sets of fields whose
  agreement admits a pair, what one field alone does, what a pair is never
  admitted without, and what each conflict does to a pair that otherwise
  agrees.

  `band` is the host's band table as a function of the score and the
  explanation, `(Decimal.t(), map() -> :admit | :review | :omit)`. Any other
  answer raises.

  Each pattern is two synthetic records equal on some fields and blank on the
  rest, scored by `AshMdm.Match.score/3`. Every combination is tried up to
  `:max_fields` (default #{@max_fields}) fields, since each field more doubles the work. Beyond
  that only single fields and pairs are, and nothing is said about what a pair
  needs, because it would not be known.
  """
  @spec consequences(map(), (Decimal.t(), map() -> :admit | :review | :omit), keyword()) ::
          [String.t()]
  def consequences(%{rules: rules} = rule_set, band, opts \\ []) when is_function(band, 2) do
    fields = evidence_fields(rules)
    exhaustive? = length(fields) <= Keyword.get(opts, :max_fields, @max_fields)

    outcomes =
      fields
      |> patterns(exhaustive?)
      |> Map.new(&{&1, outcome(rule_set, &1, [], band)})

    admitting = for {pattern, {:admit, _}} <- outcomes, do: pattern
    smallest = smallest(admitting)

    enough(smallest, exhaustive?, opts) ++
      alone(fields, outcomes, opts) ++
      if(exhaustive? and admitting != [], do: needs(fields, outcomes, admitting, opts), else: []) ++
      conflicts(rule_set, fields, band, opts)
  end

  @doc "What `after_set` does differently from `before_set`, in rule order."
  @spec changes(map(), map(), keyword()) :: [String.t()]
  def changes(%{rules: before} = before_set, %{rules: now} = after_set, opts \\ []) do
    combine = combine(after_set)
    old = Map.new(before, &{&1["name"], &1})
    kept = MapSet.new(now, & &1["name"])

    combined =
      if combine(before_set) == combine,
        do: [],
        else: [say(:combine_changed, [note: note(combine, opts)], opts)]

    changed =
      Enum.flat_map(now, fn rule ->
        case old[rule["name"]] do
          nil -> [say(:added, [sentence: rule(rule, now, combine, opts)], opts)]
          ^rule -> []
          was -> changed(was, rule, {before, now}, {combine(before_set), combine}, opts)
        end
      end)

    removed =
      for rule <- before, rule["name"] not in kept do
        say(:removed, [evidence: evidence(rule, opts)], opts)
      end

    case combined ++ changed ++ removed do
      [] -> [say(:unchanged, [], opts)]
      sentences -> sentences
    end
  end

  @doc """
  Why a pair scored what it did, from its stored explanation
  (`AshMdm.Match.score/3`'s) and the rules that scored it. A rule no longer in
  `rules` is named by its name. Never shows a compared value.
  """
  @spec pair([map()] | map(), map() | nil, keyword()) :: [String.t()]
  def pair(rules, explanation, opts \\ [])
  def pair(%{rules: rules}, explanation, opts), do: pair(rules, explanation, opts)

  def pair(rules, explanation, opts) when is_list(rules) and is_map(explanation) do
    known = Map.new(rules, &{&1["name"], &1})
    order = rules |> Enum.with_index() |> Map.new(fn {rule, i} -> {rule["name"], i} end)

    entries =
      explanation
      |> Enum.filter(fn {_name, entry} -> is_map(entry) end)
      |> Enum.sort_by(fn {name, _entry} -> {Map.get(order, name, map_size(order)), name} end)
      |> Enum.group_by(
        fn {_name, entry} -> finding(entry) end,
        fn {name, entry} -> {phrase(known[name], name, opts), entry} end
      )

    lowered =
      for {phrase, %{"factor" => factor}} <- Map.get(entries, :lowered, []),
          do: say(:lowered_item, [evidence: phrase, factor: percent(factor)], opts)

    # Two rules may look for the same thing, one of them under a guard.
    agreed = names(entries, :agreed)

    [
      listed(:agreed, agreed, opts),
      listed(:lowered, lowered, opts),
      listed(:disagreed, names(entries, :disagreed), opts),
      listed(:missing, names(entries, :missing), opts),
      listed(:switched_off, names(entries, :switched_off) -- agreed, opts)
    ]
    |> Enum.reject(&is_nil/1)
    |> case do
      [] -> [say(:nothing, [], opts)]
      sentences -> sentences
    end
  end

  def pair(_rules, _none, opts), do: [say(:nothing, [], opts)]

  @doc """
  What a proposed rule set was learned from, how it does on the decided pairs
  it did not learn from beside the rules in force, and what it would change,
  from a proposal's stored `replay` (`AshMdm.Learning.propose/3`). Where too few pairs were held
  out it says so, and gives no measure.
  """
  @spec proposal(%{:replay => map(), optional(atom()) => term()}, keyword()) :: [String.t()]
  def proposal(proposal, opts \\ [])

  def proposal(%{replay: %{"split" => split, "held_out" => held_out} = replay}, opts) do
    [say(:learned, [count: to_string(split["tune"])], opts)] ++
      tested(held_out, opts) ++ [moves(replay, opts), undoes(replay["flips"], opts)]
  end

  defp tested(%{"evidence" => "sufficient"} = held_out, opts) do
    [
      say(:tested, [count: to_string(held_out["replayed"])], opts),
      say(:decide_before, decisions(held_out["before"]), opts),
      say(:decide_after, decisions(held_out["after"]), opts)
    ]
  end

  defp tested(held_out, opts) do
    counts = [count: to_string(held_out["replayed"]), minimum: to_string(held_out["minimum"])]
    [say(:untested, counts, opts)]
  end

  defp decisions(stats),
    do: for(key <- ~w(agree disagree review)a, do: {key, to_string(stats[to_string(key)])})

  defp moves(%{"changed" => 0}, opts), do: say(:moves_none, [], opts)

  defp moves(%{"toward_admit" => toward, "toward_omit" => away}, opts),
    do: say(:moves, [toward: to_string(toward), away: to_string(away)], opts)

  defp undoes(0, opts), do: say(:undoes_none, [], opts)
  defp undoes(flips, opts), do: say(:undoes, [count: to_string(flips)], opts)

  # --- one pair ---------------------------------------------------------------------

  # A conflict that found no difference says nothing worth reading.
  defp finding(%{"suppressed" => true} = entry) do
    if entry["missing"] == true or entry["differs"] == false, do: :quiet, else: :switched_off
  end

  defp finding(%{"applied" => true}), do: :lowered
  defp finding(%{"applied" => _}), do: :quiet
  defp finding(%{"missing" => true}), do: :missing
  defp finding(entry), do: if(Match.agreed?(entry), do: :agreed, else: :disagreed)

  defp names(entries, finding),
    do: entries |> Map.get(finding, []) |> Enum.map(&elem(&1, 0)) |> Enum.uniq()

  defp listed(_key, [], _opts), do: nil
  defp listed(key, items, opts), do: say(key, [items: Enum.join(items, ", ")], opts)

  defp phrase(nil, name, opts), do: say(:unknown_rule, [name: name], opts)
  defp phrase(rule, _name, opts), do: evidence(rule, opts)

  # --- one rule ---------------------------------------------------------------------

  defp rule(%{"kind" => "conflict"} = rule, rules, _combine, opts) do
    :factor
    |> say([evidence: evidence(rule, opts), factor: percent(rule["factor"] || 1)], opts)
    |> guarded(rule, rules, opts)
  end

  defp rule(rule, rules, "independent", opts) do
    :probability
    |> say([evidence: evidence(rule, opts), share: percent(weight(rule))], opts)
    |> guarded(rule, rules, opts)
  end

  defp rule(rule, rules, _weighted_mean, opts) do
    key = if Enum.any?(rules, &guarded_evidence?/1), do: :share_at_most, else: :share

    key
    |> say([evidence: evidence(rule, opts), share: percent(share(rule, rules))], opts)
    |> guarded(rule, rules, opts)
  end

  defp guarded_evidence?(rule),
    do: rule["kind"] != "conflict" and Enum.any?(Match.guards(), &Map.has_key?(rule, &1))

  defp guarded(sentence, rule, rules, opts) do
    Enum.reduce([{"when_agreed", :only_when}, {"unless_agreed", :not_when}], sentence, fn
      {guard, key}, sentence ->
        case rule[guard] do
          [_ | _] = items ->
            items = items |> Enum.map(&guard_item(&1, rules, opts)) |> join(:or_last, opts)
            say(key, [sentence: sentence, items: items], opts)

          _none ->
            sentence
        end
    end)
  end

  defp guard_item(group, rules, opts) when is_list(group) do
    say(
      :together,
      [items: group |> Enum.map(&guard_item(&1, rules, opts)) |> join(:and_last, opts)],
      opts
    )
  end

  defp guard_item(name, rules, opts),
    do: rules |> Enum.find(&(&1["name"] == name)) |> phrase(name, opts)

  defp evidence(%{"kind" => "exact", "fields" => fields}, opts),
    do: say(:same, [fields: fields |> Enum.map(&label(&1, opts)) |> join(:and_last, opts)], opts)

  defp evidence(%{"kind" => "fuzzy", "field" => field, "min" => min}, opts) when is_number(min),
    do: say(:alike_min, [field: label(field, opts), min: percent(min)], opts)

  defp evidence(%{"kind" => "fuzzy", "field" => field}, opts),
    do: say(:alike, [field: label(field, opts)], opts)

  defp evidence(%{"kind" => "overlap", "measure" => "jaccard"} = rule, opts),
    do:
      say(
        :shared_part,
        [field: label(rule["field"], opts), part: percent(rule["threshold"])],
        opts
      )

  defp evidence(%{"kind" => "overlap", "field" => field} = rule, opts) do
    case rule["threshold"] || 1 do
      1 -> say(:shared, [field: label(field, opts)], opts)
      count -> say(:shared_count, [field: label(field, opts), count: to_string(count)], opts)
    end
  end

  defp evidence(%{"kind" => "conflict", "field" => field}, opts),
    do: say(:different, [field: label(field, opts)], opts)

  defp evidence(rule, opts), do: say(:unknown_rule, [name: to_string(rule["name"])], opts)

  defp note("independent", opts), do: say(:independent_note, [], opts)
  defp note(_weighted_mean, opts), do: say(:mean_note, [], opts)

  # --- what changed -----------------------------------------------------------------

  defp changed(was, rule, {before, now}, {combine_before, combine}, opts) do
    phrase = evidence(rule, opts)

    moved =
      cond do
        evidence(was, opts) != phrase ->
          [say(:reads, [before: evidence(was, opts), after: phrase], opts)]

        # A conflict cuts the score to its factor, so a lower one counts for more.
        rule["kind"] == "conflict" ->
          moved(phrase, was["factor"] || 1, rule["factor"] || 1, :less, :more, opts)

        combine_before == combine ->
          moved(phrase, size(was, before, combine), size(rule, now, combine), :more, :less, opts)

        true ->
          []
      end

    guards =
      if Map.take(was, Match.guards()) == Map.take(rule, Match.guards()),
        do: [],
        else: [say(:guard_changed, [sentence: rule(rule, now, combine, opts)], opts)]

    moved ++ guards
  end

  defp moved(phrase, before, now, up, down, opts) do
    {was, is} = {percent(before), percent(now)}

    cond do
      was == is ->
        []

      Decimal.compare(decimal(now), decimal(before)) == :gt ->
        [say(up, [evidence: phrase, before: was, after: is], opts)]

      true ->
        [say(down, [evidence: phrase, before: was, after: is], opts)]
    end
  end

  defp size(rule, _rules, "independent"), do: weight(rule)
  defp size(rule, rules, _weighted_mean), do: share(rule, rules)

  # --- what the rules add up to -----------------------------------------------------

  defp enough([], true, opts), do: [say(:never_admitted, [], opts)]
  defp enough([], false, _opts), do: []

  defp enough(patterns, _exhaustive?, opts) do
    {shown, rest} = Enum.split(patterns, 6)

    shown =
      Enum.map_join(shown, "; ", fn pattern ->
        say(:same, [fields: pattern |> Enum.map(&label(&1, opts)) |> join(:and_last, opts)], opts)
      end)

    case rest do
      [] -> [say(:enough, [patterns: shown], opts)]
      more -> [say(:enough_more, [patterns: shown, count: to_string(length(more))], opts)]
    end
  end

  defp alone(fields, outcomes, opts) do
    by_band = Enum.group_by(fields, &elem(Map.fetch!(outcomes, [&1]), 0), &label(&1, opts))

    for {band, key} <- [review: :reviewed_alone, omit: :omitted_alone],
        [_ | _] = labels <- [Map.get(by_band, band, [])],
        do: say(key, [fields: Enum.join(labels, ", ")], opts)
  end

  defp needs(fields, outcomes, admitting, opts) do
    for field <- fields, Enum.all?(admitting, &(field in &1)) do
      best =
        outcomes
        |> Enum.reject(fn {pattern, _} -> field in pattern end)
        |> Enum.map(fn {_pattern, {_band, score}} -> score end)
        |> Enum.max(Decimal)

      say(:needs, [field: label(field, opts), score: percent(best)], opts)
    end
  end

  defp conflicts(%{rules: rules} = rule_set, fields, band, opts) do
    {base, _score} = outcome(rule_set, fields, [], band)

    for %{"kind" => "conflict", "field" => field} = rule <- rules,
        {found, _} = outcome(rule_set, fields -- [field], [field], band),
        found != base,
        found in [:review, :omit],
        key = if(found == :review, do: :conflict_review, else: :conflict_omit),
        do: say(key, [evidence: evidence(rule, opts)], opts)
  end

  defp outcome(%{rules: rules} = rule_set, equal, different, band) do
    values = Map.new(equal, &{&1, sample(&1, rules)})
    a = Map.merge(values, Map.new(different, &{&1, "one"}))
    b = Map.merge(values, Map.new(different, &{&1, "other"}))

    {score, explanation} = Match.score(rule_set, a, b)

    case band.(score, explanation) do
      band when band in [:admit, :review, :omit] -> {band, score}
      other -> raise ArgumentError, "expected a band, got #{inspect(other)}"
    end
  end

  # A list long enough for every overlap rule that counts it, else one value.
  defp sample(field, rules) do
    case for(%{"kind" => "overlap", "field" => ^field} = rule <- rules, do: rule) do
      [] -> "same"
      overlaps -> Enum.map(1..most_shared(overlaps), &"same#{&1}")
    end
  end

  defp most_shared(overlaps) do
    overlaps
    |> Enum.map(fn rule ->
      if rule["measure"] == "jaccard", do: 1, else: rule["threshold"] || 1
    end)
    |> Enum.max()
  end

  defp evidence_fields(rules) do
    rules
    |> Enum.reject(&(&1["kind"] == "conflict"))
    |> Enum.flat_map(&List.wrap(&1["fields"] || &1["field"]))
    |> Enum.uniq()
  end

  defp patterns(fields, true), do: subsets(fields)

  defp patterns(fields, false) do
    Enum.map(fields, &[&1]) ++
      for({a, i} <- Enum.with_index(fields), b <- Enum.drop(fields, i + 1), do: [a, b])
  end

  defp subsets([]), do: [[]]

  defp subsets([field | rest]) do
    without = subsets(rest)
    Enum.map(without, &[field | &1]) ++ without
  end

  # The patterns no smaller admitting pattern is part of, shortest first.
  defp smallest(patterns) do
    patterns
    |> Enum.sort_by(&{length(&1), &1})
    |> Enum.reduce([], fn pattern, kept ->
      if Enum.any?(kept, &(&1 -- pattern == [])), do: kept, else: kept ++ [pattern]
    end)
  end

  # --- words ------------------------------------------------------------------------

  defp combine(rule_set), do: Map.get(rule_set, :combine) || "weighted_mean"

  defp weight(%{"weight" => w}) when is_number(w) and w > 0, do: w
  defp weight(_rule), do: 1.0

  defp share(rule, rules) do
    total = for(r <- rules, r["kind"] != "conflict", do: weight(r)) |> Enum.sum()
    weight(rule) / total
  end

  defp label(field, opts) do
    case opts[:labels] do
      %{^field => label} -> label
      _none -> field |> to_string() |> String.replace("_", " ")
    end
  end

  defp join([], _key, _opts), do: ""
  defp join([one], _key, _opts), do: one

  defp join(items, key, opts) do
    {front, [last]} = Enum.split(items, -1)
    say(key, [items: Enum.join(front, ", "), last: last], opts)
  end

  # One decimal at most, so 0.5714 reads 57.1% and 0.6 reads 60%.
  defp percent(number) do
    value = number |> decimal() |> Decimal.mult(100) |> Decimal.round(1) |> Decimal.normalize()
    Decimal.to_string(value, :normal) <> "%"
  end

  defp decimal(%Decimal{} = d), do: d
  defp decimal(n) when is_integer(n), do: Decimal.new(n)
  defp decimal(n) when is_float(n), do: Decimal.from_float(n)
  defp decimal(n) when is_binary(n), do: Decimal.new(n)

  @phrases ~w(same alike alike_min shared shared_count shared_part different unknown_rule
    lowered_item and_last or_last together)a

  defp say(key, bindings, opts) do
    bindings = Map.new(bindings)
    english = interpolate(Map.fetch!(@templates, key), bindings)

    said =
      case opts[:translate] do
        nil -> english
        translate when is_function(translate, 3) -> translate.(key, bindings, english)
      end

    if key in @phrases, do: said, else: capitalized(said)
  end

  defp interpolate(template, bindings),
    do:
      Enum.reduce(bindings, template, fn {key, value}, acc ->
        String.replace(acc, "%{#{key}}", value)
      end)

  defp capitalized(<<first::utf8, rest::binary>>), do: String.upcase(<<first::utf8>>) <> rest
  defp capitalized(""), do: ""
end
