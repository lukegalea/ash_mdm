# SPDX-FileCopyrightText: 2026 Luke Galea
#
# SPDX-License-Identifier: MIT

defmodule AshMdm.Learning.Replay do
  @moduledoc """
  Judged pairs, scored and banded under two versions of a rule set.

  A pair is re-scored from what was recorded when it was judged
  (`AshMdm.Match.rescore/3`), never from its records, so a replay says what
  each version would have done with the evidence a person saw. A pair either
  version cannot be replayed on is left out and counted as skipped.

  Everything returned is string-keyed and JSON-safe, so a host stores it on
  its proposal as it stands. It holds pair ids, bands, scores and counts, and
  never a compared value.

  ## A pair

    * `:id`, `:explanation`, `:verdict` (`:match` or `:non_match`): required.
    * `:comparisons`: its `AshMdm.Match.Comparisons`, when they were recorded.
      Without them a rule that compares something new cannot be replayed on it.
    * `:scored_by`: the rules that scored it, when the host knows them
      (the candidate's `rule_set_hash` names the set).
    * `:measure?`: `false` keeps the pair out of the held-out measure
      whatever its id says. For a pair nobody picked at random, such as a
      merge someone had to undo: it teaches, but measuring on it would make
      every version look worse than it is.

  ## Bands

  `band` is `{inputs, decide}`. `inputs` turns a score, its explanation and
  the pair into whatever the host's band table reads, and `decide` turns that
  into `{:ok, :admit | :review | :omit}` or `{:error, reason}`. They are apart
  so that a question already answered is not asked again (`memoized/1`).
  """

  alias AshMdm.Match
  alias AshMdm.Tuning.Split

  @order %{omit: 0, review: 1, admit: 2}

  @type pair :: %{
          required(:id) => String.t(),
          required(:explanation) => map(),
          required(:verdict) => :match | :non_match,
          optional(:comparisons) => map() | nil,
          optional(:scored_by) => [map()] | nil,
          optional(:measure?) => boolean(),
          optional(atom()) => term()
        }
  @type decide :: (term() -> {:ok, Split.band()} | {:error, term()})
  @type band :: {(Decimal.t(), map(), pair() -> term()), decide()}

  @doc "The band `pair` gets under `rule_set`, with its score."
  @spec judge(map(), pair(), band()) ::
          {:ok, {Split.band(), Decimal.t()}}
          | {:error, {:not_replayable, [String.t()]} | {:band, term()}}
  def judge(rule_set, pair, {inputs, decide}) do
    opts = [scored_by: pair[:scored_by], comparisons: pair[:comparisons]]

    with {:ok, {score, explanation}} <- Match.rescore(rule_set, pair.explanation, opts) do
      case decide.(inputs.(score, explanation, pair)) do
        {:ok, band} when is_map_key(@order, band) -> {:ok, {band, score}}
        {:error, reason} -> {:error, {:band, reason}}
        other -> {:error, {:band, {:not_a_band, other}}}
      end
    end
  end

  @doc """
  Runs `fun` with a band that remembers its answers, and forgets them after.
  """
  @spec memoized(band(), (band() -> result)) :: result when result: term()
  def memoized({inputs, decide}, fun) do
    table = :ets.new(__MODULE__, [:set, :public])

    remembering = fn question ->
      case :ets.lookup(table, question) do
        [{_question, answer}] ->
          answer

        [] ->
          answer = decide.(question)
          :ets.insert(table, {question, answer})
          answer
      end
    end

    try do
      fun.({inputs, remembering})
    after
      :ets.delete(table)
    end
  end

  @doc """
  Replays both sides of a split under `before` and `now`.

  Returns `{:ok, %{summary: map, changed: [map]}}`, or the first error the
  band table gave. `summary` counts what was replayed, what would move and
  which way, and how many moves would undo a person's decision (`"flips"`: a
  confirmed match now omitted, or a rejected pair now admitted). Its
  `"held_out"` is `AshMdm.Tuning.Split.measure/2` over the held-out pairs
  only. `changed` lists each pair whose band would move, on either side.
  """
  @spec run(map(), map(), %{tune: [pair()], held_out: [pair()]}, band(), keyword()) ::
          {:ok, %{summary: map(), changed: [map()]}} | {:error, {:band, term()}}
  def run(before, now, %{tune: tune, held_out: held_out}, band, split_options \\ []) do
    tagged = Enum.map(tune, &{"tune", &1}) ++ Enum.map(held_out, &{"held_out", &1})

    with {:ok, replayed} <- replay(tagged, before, now, band) do
      changed = replayed |> Enum.reject(&(&1.before == &1.after)) |> Enum.map(&change/1)
      measured = Enum.filter(replayed, &(&1.set == "held_out"))

      {:ok,
       %{
         changed: changed,
         summary: %{
           "verdicts" => length(tagged),
           "replayed" => length(replayed),
           "skipped" => length(tagged) - length(replayed),
           "changed" => length(changed),
           "toward_admit" => Enum.count(changed, &(&1["direction"] == "toward_admit")),
           "toward_omit" => Enum.count(changed, &(&1["direction"] == "toward_omit")),
           "flips" => Enum.count(changed, & &1["flip"]),
           "held_out" => held_out_measure(held_out, measured, split_options)
         }
       }}
    end
  end

  defp replay(tagged, before, now, band) do
    Enum.reduce_while(tagged, {:ok, []}, fn {set, pair}, {:ok, acc} ->
      with {:ok, {band_before, score_before}} <- judge(before, pair, band),
           {:ok, {band_after, score_after}} <- judge(now, pair, band) do
        replayed = %{
          id: pair.id,
          set: set,
          verdict: pair.verdict,
          before: band_before,
          after: band_after,
          score_before: score_before,
          score_after: score_after
        }

        {:cont, {:ok, [replayed | acc]}}
      else
        {:error, {:not_replayable, _rules}} -> {:cont, {:ok, acc}}
        {:error, {:band, _reason}} = error -> {:halt, error}
      end
    end)
    |> case do
      {:ok, replayed} -> {:ok, Enum.reverse(replayed)}
      error -> error
    end
  end

  defp change(pair) do
    toward_admit? = @order[pair.after] > @order[pair.before]

    %{
      "candidate_id" => pair.id,
      "set" => pair.set,
      "verdict" => Atom.to_string(pair.verdict),
      "before" => Atom.to_string(pair.before),
      "after" => Atom.to_string(pair.after),
      "score_before" => rounded(pair.score_before),
      "score_after" => rounded(pair.score_after),
      "direction" => if(toward_admit?, do: "toward_admit", else: "toward_omit"),
      "flip" => against?(pair.verdict, pair.after) and not against?(pair.verdict, pair.before)
    }
  end

  defp against?(:match, band), do: band == :omit
  defp against?(:non_match, band), do: band == :admit

  defp held_out_measure(verdicts, measured, split_options) do
    measure = Split.measure(measured, split_options)

    %{
      "verdicts" => length(verdicts),
      "replayed" => measure.measured,
      "skipped" => length(verdicts) - measure.measured,
      "minimum" => measure.minimum,
      "evidence" => Atom.to_string(measure.evidence),
      "before" => json(measure.before),
      "after" => json(measure.after),
      "lift" => json(measure.lift)
    }
  end

  defp rounded(score), do: score |> Decimal.round(4) |> Decimal.to_string(:normal)

  @doc false
  def json(%Decimal{} = value), do: Decimal.to_string(value, :normal)

  def json(%{} = map), do: Map.new(map, fn {key, value} -> {to_string(key), json(value)} end)
  def json(list) when is_list(list), do: Enum.map(list, &json/1)
  def json(value) when value in [nil, true, false], do: value
  def json(value) when is_atom(value), do: Atom.to_string(value)
  def json(value), do: value
end
