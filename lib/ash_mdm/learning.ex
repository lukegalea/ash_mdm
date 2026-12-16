# SPDX-FileCopyrightText: 2026 Luke Galea
#
# SPDX-License-Identifier: MIT

defmodule AshMdm.Learning do
  @moduledoc """
  Proposes a better version of a match rule set from pairs people have judged.

  Pure, and a proposal only. Nothing here activates anything: a host stores
  the result (`use AshMdm.Resources, {:match_rule_proposal, ...}` does it) and
  a person adopts or declines it.

  ## What it tries

  Each strategy turns the current rules and some judged pairs into new rules:

    * `:reweigh`: the weights `AshMdm.Tuning` earns;
    * `:reweigh_and_drop`: the same, without the rules whose agreement proved
      to mean nothing (`:floored`);
    * `:induce`: rules nobody wrote. It searches small edits of the rule set:
      new evidence, new conflicts, guards, minimums and weights, over the
      fields recorded in each pair's `AshMdm.Match.Comparisons`, and rules
      that read two fields together, found by a separator search over the
      same comparisons (`AshMdm.Induction.Separate`). It needs the
      optional `ash_induction` dependency, and is left out without it.

  ## How it chooses, without fooling itself

  Pairs are split once by id into a tune side and a held-out side
  (`AshMdm.Tuning.Split`). Choosing happens on the tune side alone, by cross
  validation: the side is cut into five parts, each strategy learns from all
  but one and is judged on the part it did not see. A strategy qualifies when
  it costs less there than the current rules, and does so by moving the right
  pairs rather than by moving many (`:max_chance`, `chance/2`). Only then is the chosen one learned again from the whole
  tune side and measured, once, on the held-out side.

  "Better" is the cost of the bands it gives: by default a wrong merge costs
  20, a missed match 5 and a pair sent to a person 1 (`:costs`). A change that
  moves no pair between bands gains nothing, whatever it does to the scores.

  Where the bands lie is not this module's business. Rules that admit too much
  across the board are a band table to calibrate; what is learned here is how
  to tell pairs apart.

  The held-out measure is for the person. It does not decide whether there is
  a proposal: deciding by it night after night would be choosing on it.

  ## What it remembers

  `change_key/2` names a proposal by what it changes and in which direction,
  not by its exact weights, so one more verdict does not make a declined
  proposal look new. Pass the keys people declined as `:declined`.
  """

  alias AshMdm.Learning.Replay
  alias AshMdm.Mapping.ContentHash
  alias AshMdm.Tuning
  alias AshMdm.Tuning.Split
  alias AshMdm.Validations.ValidMatchRules

  # Compiled only with the optional `ash_induction` dependency; `inducer/0` asks.
  @compile {:no_warn_undefined, AshMdm.Induction}

  @folds 5
  @costs %{false_admit: 20, false_omit: 5, review: 1}
  @max_chance 0.01

  @typedoc "Why there is nothing to propose."
  @type refusal ::
          :no_verdicts | :no_change | :no_improvement | :declined | {:band, term()}

  @type proposal :: %{
          rules: [map()],
          strategy: atom(),
          change_key: String.t(),
          tuning: [map()],
          replay: map(),
          changed_pairs: [map()],
          flips: non_neg_integer(),
          held_out_n: non_neg_integer(),
          held_out_evidence: :sufficient | :insufficient,
          verdicts_digest: String.t()
        }

  @doc "The strategies available here, in the order ties are settled."
  @spec strategies() :: [atom()]
  def strategies do
    if inducer(), do: [:reweigh, :reweigh_and_drop, :induce], else: [:reweigh, :reweigh_and_drop]
  end

  @doc """
  Proposes new rules for `rule_set` (a map or struct with `:rules` and
  `:combine`) from judged `pairs` (`t:AshMdm.Learning.Replay.pair/0`).

  Returns `{:ok, proposal}`, every part of it but `:rules` ready to store, or
  `{:error, reason}`:

    * `:no_verdicts`: no judged pair can be replayed under the current rules;
    * `:no_change`: no strategy would change the rules;
    * `:no_improvement`: some would, none by more than luck explains;
    * `:declined`: what is left was already declined;
    * `{:band, reason}`: the band table failed. A pair that cannot be banded
      is an error, never a guess.

  Options:

    * `:band` (required): see `AshMdm.Learning.Replay`.
    * `:split`: `AshMdm.Tuning.Split`'s options. A host keeps its seed.
    * `:strategies`: which to try. Defaults to `strategies/0`.
    * `:max_chance`: the most likely a strategy's gain may be under luck
      alone (`chance/2`, over the pairs it did not learn from). Defaults to
      #{@max_chance}.
      `nil` asks for the best change there is whatever the evidence, for a
      person who asked to see one.
    * `:costs`: overrides of `#{inspect(@costs)}`.
    * `:declined`: the `change_key/2`s of proposals a person declined.
    * `:induction`: options for `AshMdm.Induction.search/4`.
    * `:on_walk`: an arity-1 function given the `:induce` search's resumable
      snapshot after each generation (`AshInduction.Search`'s
      `:on_generation`), so a host can keep the walk and read its candidates
      back, as a review of what to ask a person next does. Only the search
      over the whole tune side calls it, never the cross-validation ones, and
      whether or not anything is proposed. The last call holds the finished
      walk, and only it has `:stop_reason`. Every snapshot carries
      `:verdicts_digest`, the digest of the pairs walked over, which a
      proposal of the same run stores too. Held-out pairs are never in it.
  """
  @spec propose(map(), [Replay.pair()], keyword()) :: {:ok, proposal()} | {:error, refusal()}
  def propose(%{rules: rules} = rule_set, pairs, opts) when is_list(rules) and is_list(pairs) do
    set = %{rules: rules, combine: Map.get(rule_set, :combine) || "weighted_mean"}
    split_options = Keyword.get(opts, :split, [])

    Replay.memoized(Keyword.fetch!(opts, :band), fn band ->
      ctx = %{
        set: set,
        band: band,
        costs: Map.merge(@costs, Map.new(Keyword.get(opts, :costs, []))),
        seed: Split.describe(split_options)["seed"],
        induction: Keyword.get(opts, :induction, [])
      }

      with {:ok, judged, skipped} <- judged(pairs, ctx),
           %{tune: [_ | _]} = split <- split(judged, split_options),
           {:ok, chosen, tried} <- choose(split.tune, ctx, opts),
           now = %{set | rules: chosen.rules},
           {:ok, replay} <- Replay.run(set, now, split, band, split_options) do
        {:ok, proposal(chosen, tried, replay, split, skipped, split_options)}
      else
        %{tune: []} -> {:error, :no_verdicts}
        {:error, reason} -> {:error, reason}
      end
    end)
  catch
    {:band, reason} -> {:error, {:band, reason}}
  end

  @doc """
  What `rules` change about `rule_set`, as a key: which rules are added,
  removed, altered, strengthened or weakened. Two proposals that differ only
  in how far they move a weight have the same key, and a move of under a tenth
  is no move. Opaque, and only comparable with a key of the same rule set.
  """
  @spec change_key(map(), [map()]) :: String.t()
  def change_key(%{rules: before} = rule_set, rules) do
    old = Map.new(before, &{&1["name"], &1})
    new = Map.new(rules, &{&1["name"], &1})

    changes =
      for name <- Enum.sort(Enum.uniq(Map.keys(old) ++ Map.keys(new))),
          change = change(old[name], new[name]),
          do: change

    ContentHash.hash!(%{
      "from" => %{"rules" => before, "combine" => Map.get(rule_set, :combine)},
      "changes" => changes
    })
  end

  defp change(nil, new), do: ["add", shape(new)]
  defp change(old, nil), do: ["drop", shape(old)]

  defp change(old, new) do
    cond do
      shape(old) != shape(new) -> ["alter", shape(old), shape(new)]
      moved = moved(old["weight"], new["weight"]) -> ["weight", moved, shape(new)]
      moved = moved(old["factor"], new["factor"]) -> ["factor", moved, shape(new)]
      true -> nil
    end
  end

  # A rule without how much it counts, nor the name somebody gave it.
  defp shape(rule), do: Map.drop(rule, ~w(name weight factor))

  defp moved(before, now) do
    before = before || 1.0
    now = now || 1.0

    cond do
      now > before * 1.1 -> "up"
      now < before * 0.9 -> "down"
      true -> nil
    end
  end

  # --- pairs ------------------------------------------------------------------------

  # Every judged pair the current rules can be replayed on, with the band they
  # give it: what any change is compared with.
  defp judged(pairs, ctx) do
    pairs
    |> Enum.filter(&(&1.verdict in [:match, :non_match]))
    |> Enum.reduce_while({:ok, [], 0}, fn pair, {:ok, kept, skipped} ->
      case Replay.judge(ctx.set, pair, ctx.band) do
        {:ok, {band, _score}} ->
          {:cont, {:ok, [Map.put(pair, :current_band, band) | kept], skipped}}

        {:error, {:not_replayable, _}} ->
          {:cont, {:ok, kept, skipped + 1}}

        {:error, {:band, _}} = error ->
          {:halt, error}
      end
    end)
    |> case do
      {:ok, [], _skipped} -> {:error, :no_verdicts}
      {:ok, kept, skipped} -> {:ok, Enum.sort_by(kept, & &1.id), skipped}
      error -> error
    end
  end

  defp split(pairs, split_options) do
    {measurable, taught} = Enum.split_with(pairs, &(Map.get(&1, :measure?, true) != false))
    split = Split.split(measurable, split_options)
    %{split | tune: split.tune ++ taught}
  end

  # --- choosing ---------------------------------------------------------------------

  defp choose(tune, ctx, opts) do
    declined = MapSet.new(Keyword.get(opts, :declined, []))
    max_chance = Keyword.get(opts, :max_chance, @max_chance)
    folds = Enum.group_by(tune, &fold(&1.id, ctx.seed))
    walked = Map.put(ctx, :on_walk, on_walk(Keyword.get(opts, :on_walk), tune))

    changed =
      for strategy <- Keyword.get(opts, :strategies, strategies()),
          %{rules: rules, report: report} = learn(strategy, tune, walked),
          rules != ctx.set.rules do
        %{
          strategy: strategy,
          rules: rules,
          report: report,
          change_key: change_key(ctx.set, rules),
          validation: validate(strategy, folds, ctx)
        }
      end

    tried = Enum.map(changed, &Map.put(&1.validation, "strategy", Atom.to_string(&1.strategy)))
    fresh = Enum.reject(changed, &(&1.change_key in declined))
    better = Enum.filter(fresh, &better?(&1.validation, max_chance))

    cond do
      changed == [] -> {:error, :no_change}
      fresh == [] -> {:error, :declined}
      better == [] -> {:error, :no_improvement}
      true -> {:ok, Enum.max_by(better, & &1.validation["gain"]), tried}
    end
  end

  # Every snapshot names the pairs it was walked over, as the proposal does.
  defp on_walk(nil, _tune), do: nil

  defp on_walk(on_walk, tune) do
    verdicts_digest = digest(tune)
    &on_walk.(Map.put(&1, :verdicts_digest, verdicts_digest))
  end

  defp better?(_validation, nil), do: true
  defp better?(%{"gain" => gain, "chance" => chance}, max), do: gain > 0 and chance <= max

  defp learn(:reweigh, pairs, ctx) do
    %{rules: rules, report: report} =
      Tuning.propose(ctx.set.rules, pairs, combine: ctx.set.combine)

    %{rules: valid(rules, ctx), report: report}
  end

  defp learn(:reweigh_and_drop, pairs, ctx) do
    %{rules: rules, report: report} = learn(:reweigh, pairs, ctx)
    floored = for %{status: :floored, rule: name} <- report, do: name

    case Enum.reject(rules, &(&1["name"] in floored)) do
      # Nothing dropped is `:reweigh` again; nothing left scores nothing.
      ^rules -> %{rules: ctx.set.rules, report: report}
      [] -> %{rules: ctx.set.rules, report: report}
      kept -> %{rules: valid(kept, ctx), report: report}
    end
  end

  defp learn(:induce, pairs, ctx) do
    judge = fn rules, pair -> cost(band(rules, pair, ctx), pair.verdict, ctx.costs) end
    %{report: report} = learn(:reweigh, pairs, ctx)

    case inducer() do
      nil ->
        raise ArgumentError, ":induce needs the ash_induction dependency"

      inducer ->
        induction =
          case ctx[:on_walk] do
            nil -> ctx.induction
            on_walk -> Keyword.put(ctx.induction, :on_generation, on_walk)
          end

        %{rules: valid(inducer.search(ctx.set, pairs, judge, induction), ctx), report: report}
    end
  end

  defp inducer do
    if Code.ensure_loaded?(AshMdm.Induction), do: AshMdm.Induction
  end

  # Rules activation would refuse are not proposed: dropping a rule a guard
  # names, for one.
  defp valid(rules, ctx) do
    if ValidMatchRules.problems(rules, ctx.set.combine) == [], do: rules, else: ctx.set.rules
  end

  # Out-of-fold: what each strategy does to the pairs it did not learn from.
  defp validate(strategy, folds, ctx) do
    moves =
      Enum.flat_map(folds, fn {fold, unseen} ->
        seen = for {other, pairs} <- folds, other != fold, pair <- pairs, do: pair
        %{rules: rules} = learn(strategy, seen, ctx)
        Enum.map(unseen, &gain(rules, &1, ctx))
      end)

    moved = Enum.reject(moves, fn {_saved, if_match, if_not} -> if_match == 0 and if_not == 0 end)
    pairs = Enum.flat_map(folds, &elem(&1, 1))
    match_rate = Enum.count(pairs, &(&1.verdict == :match)) / length(pairs)

    %{
      "pairs" => length(moves),
      "gain" => Enum.sum_by(moves, &elem(&1, 0)),
      "better" => Enum.count(moves, &(elem(&1, 0) > 0)),
      "worse" => Enum.count(moves, &(elem(&1, 0) < 0)),
      "chance" => moved |> chance(match_rate) |> Float.round(4)
    }
  end

  defp fold(id, seed) do
    <<bucket::unsigned-64, _rest::binary>> = :crypto.hash(:sha256, "#{seed}:fold:#{id}")
    rem(bucket, @folds)
  end

  # What the rules save on a pair, and what they would save on either verdict.
  defp gain(rules, pair, ctx) do
    band = band(rules, pair, ctx)
    saved = &(cost(pair.current_band, &1, ctx.costs) - cost(band, &1, ctx.costs))
    {saved.(pair.verdict), saved.(:match), saved.(:non_match)}
  end

  # A pair the new rules cannot be replayed on keeps the band it has, so a
  # rule earns nothing from pairs nobody can check it on.
  defp band(rules, pair, ctx) do
    case Replay.judge(%{ctx.set | rules: rules}, pair, ctx.band) do
      {:ok, {band, _score}} -> band
      {:error, {:not_replayable, _}} -> pair.current_band
      # Caught by `propose/3`: there is no cost to give a pair with no band.
      {:error, {:band, _reason} = failed} -> throw(failed)
    end
  end

  defp cost(:review, _verdict, costs), do: costs.review
  defp cost(:admit, :non_match, costs), do: costs.false_admit
  defp cost(:omit, :match, costs), do: costs.false_omit
  defp cost(_right, _verdict, _costs), do: 0

  @doc """
  How likely a change is to do this well when the verdicts say nothing about
  which pairs it moved.

  `moves` is one `{saved, if_match, if_not}` per pair: what the change saved on
  it, and what it would have saved had the verdict been a match or not one.
  The answer is the chance that the same moves save at least as much in total
  with every verdict drawn at random, a match as often as `match_rate`. Exact,
  and 1.0 when nothing moved.

  Sending every doubtful pair to a person saves something whatever the verdicts
  are, so saving is not enough: the change has to have moved the *right* pairs.

      iex> AshMdm.Learning.chance([{1, 1, -1}, {1, 1, -1}, {1, -1, 1}], 0.5)
      0.125

      iex> AshMdm.Learning.chance([{4, 4, -1}, {-1, 4, -1}], 0.5)
      0.75

      iex> AshMdm.Learning.chance([], 0.5)
      1.0
  """
  @spec chance([{number(), number(), number()}], float()) :: float()
  def chance(moves, match_rate) do
    seen = Enum.sum_by(moves, &elem(&1, 0))

    moves
    |> Enum.reduce(%{0 => 1.0}, fn {_saved, if_match, if_not}, totals ->
      Enum.reduce(totals, %{}, fn {total, likely}, acc ->
        acc
        |> Map.update(total + if_match, likely * match_rate, &(&1 + likely * match_rate))
        |> Map.update(
          total + if_not,
          likely * (1 - match_rate),
          &(&1 + likely * (1 - match_rate))
        )
      end)
    end)
    |> Enum.filter(fn {total, _likely} -> total >= seen end)
    |> Enum.sum_by(&elem(&1, 1))
    |> min(1.0)
  end

  # --- the proposal -----------------------------------------------------------------

  defp proposal(chosen, tried, replay, split, skipped, split_options) do
    held_out = replay.summary["held_out"]

    # A pair the current rules could not be replayed on was judged all the same.
    summary =
      replay.summary
      |> Map.update!("verdicts", &(&1 + skipped))
      |> Map.update!("skipped", &(&1 + skipped))
      |> Map.put("tried", Replay.json(tried))
      |> Map.put(
        "split",
        Map.merge(Split.describe(split_options), %{
          "tune" => length(split.tune),
          "held_out" => length(split.held_out),
          "held_out_digest" => digest(split.held_out)
        })
      )

    %{
      rules: chosen.rules,
      strategy: chosen.strategy,
      change_key: chosen.change_key,
      tuning: Replay.json(chosen.report),
      replay: summary,
      changed_pairs: replay.changed,
      flips: replay.summary["flips"],
      held_out_n: held_out["replayed"],
      held_out_evidence:
        if(held_out["evidence"] == "sufficient", do: :sufficient, else: :insufficient),
      verdicts_digest: digest(split.tune)
    }
  end

  defp digest(pairs) do
    ids = pairs |> Enum.map(& &1.id) |> Enum.sort() |> Enum.join("\n")
    :sha256 |> :crypto.hash(ids) |> Base.encode16(case: :lower)
  end
end
