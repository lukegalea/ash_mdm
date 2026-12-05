# SPDX-FileCopyrightText: 2026 Luke Galea
#
# SPDX-License-Identifier: MIT

defmodule AshMdm.Tuning do
  @moduledoc """
  Proposes rule weights from pairs a person has already judged. Pure, and a
  proposal only: a host writes the result as a new draft rule set version, a
  person activates it, and the new content hash means the bands are earned
  again.

  Learn from the tune side of `AshMdm.Tuning.Split` and measure the proposal
  on its held-out side, so the weights are never scored on the pairs they
  were learned from.

  Each rule's weight is its Fellegi-Sunter agreement weight, `log2(m / u)`:

    * `m`: how often the rule agrees on pairs judged a match;
    * `u`: how often it agrees on pairs judged not a match.

  A rule "agrees" when its contribution is at least 0.85. A rule that had no
  data for a pair (the explanation's `"missing"`) says nothing about that
  pair. An explanation written before that flag existed reads as a
  disagreement, so pass pairs scored by the current rule set version.

  Each rate is smoothed by half a pair, so a rule that was never wrong still
  gets a finite weight. A rule with fewer than 10 labelled pairs of either
  kind keeps what it had: a weight learned from a handful of verdicts is
  worse than a stated one.

  A rule that agrees on non-matches as often as on matches earns a weight at
  or below zero. Scoring needs a positive weight, so it is floored at 0.01
  and reported `:floored`, which is a person's cue to look at that rule.

  When some rules are `:insufficient_labels` and others are tuned, the two
  sets would be on different scales, so the rules that earned a weight are
  rescaled to keep the combined share the tuned rules had before (the sum of
  all tuned rules' prior weights, a missing prior counting as 1.0, over the
  sum of the earned weights), and the floor applies afterwards. A floored rule
  stays at the floor: scaling it up would hand back the weight its labels just
  took away. When every rule is tuned, or none earned a weight, nothing is
  rescaled.
  Each report entry says which happened: `rescaled` and `scale`, the factor
  applied or nil.

  ## Under `independent`

  A rule set that combines evidence as independent probabilities
  (`combine: "independent"`, `AshMdm.Match.score/4`) reads each weight as the
  probability that the rule's agreement alone means one entity, so
  `propose/3` proposes that probability instead of a log-odds weight:

      p = (agreed matches + 0.5) / (agreed pairs + 1)

  the share of the labelled pairs the rule agreed on that a person judged a
  match, smoothed by half a pair as above so it lies strictly in (0, 1)
  (rounded to four places and kept within [0.0001, 0.9999]). A rule that
  agreed on fewer than 10 labelled pairs keeps what it had. Nothing is
  floored or rescaled: a probability is not relative to the other rules.

  The share is `P(match | agreed)` over the labelled pairs, so it depends on
  their mix. Label pairs as the blocker produced them, not a hand-picked
  balance of matches and non-matches, or every proposed probability moves
  with the balance.

  ## Conflicts and guards

  A conflict rule has a factor, not a weight: tuning leaves it as written,
  with the status `:not_tuned`. A rule its guard switched off on a pair (the
  explanation's `"suppressed"`) said nothing about that pair, like a missing
  one.
  """

  @agreement Decimal.new("0.85")
  @min_labels 10
  @floor 0.01

  @type labelled :: %{explanation: map(), verdict: atom()}

  @doc """
  Takes the current rules and judged pairs, and returns
  `%{rules: [...], report: [...]}` in rule order. Verdicts other than
  `:match` and `:non_match` are ignored. A report entry's `status` is
  `:proposed`, `:floored`,
  `:insufficient_labels` or `:not_tuned` (a conflict rule), and `rescaled`
  and `scale` say whether its weight was rescaled against rules that kept
  theirs. `agreed` counts the labelled pairs the rule agreed on.

  `combine:` is the rule set's combine; under `"independent"` the proposals
  are probabilities (see the module doc). Any other value than
  `"weighted_mean"` (the default, also for nil) and `"independent"` raises
  `ArgumentError`.
  """
  @spec propose([map()], [labelled()], keyword()) :: %{rules: [map()], report: [map()]}
  def propose(rules, labelled, opts \\ []) when is_list(rules) and is_list(labelled) do
    {matches, non_matches} =
      labelled
      |> Enum.filter(&(&1.verdict in [:match, :non_match]))
      |> Enum.split_with(&(&1.verdict == :match))

    {tune, rescale} =
      case Keyword.get(opts, :combine) do
        combine when combine in [nil, "weighted_mean"] -> {&tune/3, &rescale/1}
        "independent" -> {&tune_probability/3, & &1}
        other -> raise ArgumentError, "unknown combine #{inspect(other)}"
      end

    {proposed, report} =
      rules
      |> Enum.map(fn
        %{"kind" => "conflict"} = rule -> {rule, not_tuned(rule)}
        rule -> tune.(rule, tally(rule, matches), tally(rule, non_matches))
      end)
      |> rescale.()
      |> Enum.unzip()

    %{rules: proposed, report: report}
  end

  defp tally(rule, pairs) do
    observed =
      pairs
      |> Enum.map(& &1.explanation[rule["name"]])
      |> Enum.filter(&observed?/1)

    {Enum.count(observed, &agrees?/1), length(observed)}
  end

  defp observed?(%{"missing" => true}), do: false
  defp observed?(%{"suppressed" => true}), do: false
  defp observed?(entry), do: is_map(entry)

  defp agrees?(%{"c" => contribution}) do
    Decimal.compare(to_decimal(contribution), @agreement) != :lt
  end

  # Decimal in memory, a string once the explanation has been through JSON.
  defp to_decimal(%Decimal{} = value), do: value
  defp to_decimal(value) when is_binary(value), do: Decimal.new(value)
  defp to_decimal(value) when is_integer(value), do: Decimal.new(value)
  defp to_decimal(value) when is_float(value), do: Decimal.from_float(value)

  defp tune(rule, {_, match_count} = m, {_, non_match_count} = u)
       when match_count < @min_labels or non_match_count < @min_labels do
    {rule, entry(rule, :insufficient_labels, rule["weight"], m, u)}
  end

  defp tune(rule, m, u) do
    raw = :math.log2(rate(m) / rate(u))
    weight = max(raw, @floor) |> Float.round(4)
    status = if(raw < @floor, do: :floored, else: :proposed)

    {Map.put(rule, "weight", weight), entry(rule, status, weight, m, u)}
  end

  # P(match | agreed) over the labelled pairs, smoothed by half a pair.
  defp tune_probability(rule, {agreed_matches, _} = m, {agreed_non_matches, _} = u) do
    agreed = agreed_matches + agreed_non_matches

    if agreed < @min_labels do
      {rule, entry(rule, :insufficient_labels, rule["weight"], m, u)}
    else
      p = ((agreed_matches + 0.5) / (agreed + 1)) |> Float.round(4) |> max(0.0001) |> min(0.9999)

      {Map.put(rule, "weight", p), entry(rule, :proposed, p, m, u)}
    end
  end

  defp rescale(results) do
    weighted = Enum.reject(results, &not_tuned?/1)
    {kept, tuned} = Enum.split_with(weighted, &insufficient?/1)
    earned = Enum.reject(tuned, &floored?/1)

    if kept == [] or earned == [],
      do: results,
      else: Enum.map(results, &rescaled(&1, scale_of(tuned, earned)))
  end

  defp insufficient?({_rule, entry}), do: entry.status == :insufficient_labels

  defp not_tuned?({_rule, entry}), do: entry.status == :not_tuned

  defp floored?({_rule, entry}), do: entry.status == :floored

  defp scale_of(tuned, earned) do
    prior =
      tuned |> Enum.map(fn {_, entry} -> prior_weight(entry.weight_before) end) |> Enum.sum()

    new = earned |> Enum.map(fn {_, entry} -> entry.weight_after end) |> Enum.sum()

    prior / new
  end

  defp prior_weight(weight) when is_number(weight) and weight > 0, do: weight * 1.0
  defp prior_weight(_missing), do: 1.0

  defp rescaled({_rule, %{status: status}} = kept, _scale)
       when status in [:insufficient_labels, :floored, :not_tuned],
       do: kept

  defp rescaled({rule, entry}, scale) do
    scaled = entry.weight_after * scale
    weight = max(scaled, @floor) |> Float.round(4)
    status = if(scaled < @floor, do: :floored, else: entry.status)

    {Map.put(rule, "weight", weight),
     %{entry | status: status, weight_after: weight, rescaled: true, scale: scale}}
  end

  defp rate({agreed, observed}), do: (agreed + 0.5) / (observed + 1)

  defp entry(rule, status, weight_after, {agreed_m, matches} = m, {agreed_u, non_matches} = u) do
    %{
      rule: rule["name"],
      status: status,
      weight_before: rule["weight"],
      weight_after: weight_after,
      m: Float.round(rate(m), 4),
      u: Float.round(rate(u), 4),
      matches: matches,
      non_matches: non_matches,
      agreed: agreed_m + agreed_u,
      rescaled: false,
      scale: nil
    }
  end

  defp not_tuned(rule) do
    %{entry(rule, :not_tuned, rule["weight"], {0, 0}, {0, 0}) | m: nil, u: nil}
  end
end
