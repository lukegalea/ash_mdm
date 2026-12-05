# SPDX-FileCopyrightText: 2026 Luke Galea
#
# SPDX-License-Identifier: MIT

defmodule AshMdm.Tuning.Split do
  @moduledoc """
  Splits judged pairs into a tune set and a held-out set, and measures rule
  versions on the held-out set only.

  `AshMdm.Tuning.propose/3` learns weights from the pairs it is given. Scoring
  the proposal on those same pairs measures it on its own training data, so a
  host passes only the tune side to `propose/3` and measures the result on the
  held-out side (`measure/2`).

  ## The split

  The split is deterministic and needs no stored state. A pair's side is a
  function of its id: the first eight bytes of `SHA-256(seed <> ":" <> id)`,
  read as an unsigned big-endian integer, modulo 100. Below `held_out_percent`
  the pair is held out, otherwise it tunes. So a pair stays on the same side in
  every proposal made with the same seed and share, and a later proposal never
  learns from a pair an earlier one was measured on. Changing the seed or the
  share starts a new split, which is why `describe/1` returns both for the host
  to record beside the proposal.

  Options, accepted by every function here:

    * `:seed`: the string hashed before each id. Defaults to
      `#{inspect("ash_mdm.tuning.split.v1")}`. A host that already recorded
      proposals under its own seed passes that seed, and keeps its split.
    * `:held_out_percent`: the share held out, an integer from 1 to 99.
      Defaults to 30 (a 70/30 split).
    * `:minimum_held_out`: the fewest measured held-out pairs that count as
      evidence (`measure/2`). Defaults to 10.

  ## Measuring on the held-out set

  `measure/2` takes the held-out pairs a host could band under both rule
  versions, each with the person's verdict and its band (`:admit`, `:review`
  or `:omit`) before and after. Banding is the host's: the band table and its
  thresholds are not this package's. Per version:

    * `precision`: of the pairs it would admit, the share judged a match;
    * `recall`: of the pairs judged a match, the share it would admit;
    * `lift`: the after version's precision and recall minus the before one's.

  `:admit` agrees with a match and `:omit` with a non-match; the opposite
  disagrees, and `:review` defers to a person and is neither. A ratio is nil
  when its denominator is zero, and a lift is nil when either side is: no
  evidence is not a score. With fewer pairs than `:minimum_held_out` the
  evidence is `:insufficient` and there are no per-version measures and no
  lift at all, only the count.
  """

  @default_seed "ash_mdm.tuning.split.v1"
  @default_held_out_percent 30
  @default_minimum_held_out 10
  @method "sha256(seed:id), first 8 bytes mod 100 below held_out_percent"

  @typedoc "A judged pair. Only `:id` is read; the rest travels with it."
  @type pair :: %{required(:id) => String.t(), optional(atom()) => term()}

  @typedoc "One of `AshMdm`'s match bands."
  @type band :: :admit | :review | :omit

  @typedoc "A held-out pair banded under both versions."
  @type outcome :: %{
          required(:verdict) => :match | :non_match,
          required(:before) => band(),
          required(:after) => band(),
          optional(atom()) => term()
        }

  @typedoc "How one version fares on the held-out pairs."
  @type stats :: %{
          admit: non_neg_integer(),
          review: non_neg_integer(),
          omit: non_neg_integer(),
          agree: non_neg_integer(),
          disagree: non_neg_integer(),
          precision: Decimal.t() | nil,
          recall: Decimal.t() | nil
        }

  @typedoc "What `measure/2` returns."
  @type measure :: %{
          evidence: :sufficient | :insufficient,
          measured: non_neg_integer(),
          minimum: pos_integer(),
          before: stats() | nil,
          after: stats() | nil,
          lift: %{precision: Decimal.t() | nil, recall: Decimal.t() | nil} | nil
        }

  @doc "The side of the split `id` falls on."
  @spec side(String.t(), keyword()) :: :tune | :held_out
  def side(id, opts \\ []) when is_binary(id), do: side_of(id, options(opts))

  @doc "Splits `pairs` by their `:id`, keeping their order on each side."
  @spec split([pair()], keyword()) :: %{tune: [pair()], held_out: [pair()]}
  def split(pairs, opts \\ []) when is_list(pairs) do
    options = options(opts)
    {held_out, tune} = Enum.split_with(pairs, &(side_of(&1.id, options) == :held_out))
    %{tune: tune, held_out: held_out}
  end

  @doc """
  The split's parameters, JSON-safe (string keys), for a host to record beside
  a proposal so a reader can tell whether two proposals share a split.
  """
  @spec describe(keyword()) :: map()
  def describe(opts \\ []) do
    %{seed: seed, held_out_percent: percent, minimum_held_out: minimum} = options(opts)

    %{
      "method" => @method,
      "seed" => seed,
      "held_out_percent" => percent,
      "tune_percent" => 100 - percent,
      "minimum_held_out" => minimum
    }
  end

  @doc """
  Measures the before and after versions on held-out `outcomes` (see the
  module doc). Ratios are `Decimal`s rounded to four places; `measured` is the
  number of outcomes given.
  """
  @spec measure([outcome()], keyword()) :: measure()
  def measure(outcomes, opts \\ []) when is_list(outcomes) do
    %{minimum_held_out: minimum} = options(opts)
    measured = length(outcomes)
    base = %{measured: measured, minimum: minimum}

    if measured < minimum do
      Map.merge(base, %{evidence: :insufficient, before: nil, after: nil, lift: nil})
    else
      before = stats(outcomes, :before)
      after_stats = stats(outcomes, :after)

      Map.merge(base, %{
        evidence: :sufficient,
        before: before,
        after: after_stats,
        lift: %{
          precision: lift(before.precision, after_stats.precision),
          recall: lift(before.recall, after_stats.recall)
        }
      })
    end
  end

  defp side_of(id, %{seed: seed, held_out_percent: percent}) when is_binary(id) do
    <<bucket::unsigned-64, _rest::binary>> = :crypto.hash(:sha256, seed <> ":" <> id)
    if rem(bucket, 100) < percent, do: :held_out, else: :tune
  end

  defp stats(outcomes, version) do
    bands = Enum.frequencies_by(outcomes, &band!(&1, version))
    confirmed = Enum.count(outcomes, &(verdict!(&1) == :match))
    admitted = Map.get(bands, :admit, 0)

    true_admits =
      Enum.count(outcomes, &(&1.verdict == :match and Map.fetch!(&1, version) == :admit))

    %{
      admit: admitted,
      review: Map.get(bands, :review, 0),
      omit: Map.get(bands, :omit, 0),
      agree: Enum.count(outcomes, &agrees?(&1.verdict, Map.fetch!(&1, version))),
      disagree: Enum.count(outcomes, &disagrees?(&1.verdict, Map.fetch!(&1, version))),
      precision: ratio(true_admits, admitted),
      recall: ratio(true_admits, confirmed)
    }
  end

  defp band!(outcome, version) do
    case Map.fetch!(outcome, version) do
      band when band in [:admit, :review, :omit] -> band
      other -> raise ArgumentError, "unknown band #{inspect(other)}"
    end
  end

  defp verdict!(%{verdict: verdict}) when verdict in [:match, :non_match], do: verdict
  defp verdict!(outcome), do: raise(ArgumentError, "unknown verdict in #{inspect(outcome)}")

  defp agrees?(:match, band), do: band == :admit
  defp agrees?(:non_match, band), do: band == :omit

  defp disagrees?(:match, band), do: band == :omit
  defp disagrees?(:non_match, band), do: band == :admit

  defp ratio(_numerator, 0), do: nil
  defp ratio(numerator, denominator), do: rounded(Decimal.div(numerator, denominator))

  defp lift(nil, _after), do: nil
  defp lift(_before, nil), do: nil
  defp lift(before, after_value), do: rounded(Decimal.sub(after_value, before))

  defp rounded(decimal), do: Decimal.round(decimal, 4)

  defp options(opts) do
    seed = Keyword.get(opts, :seed, @default_seed)
    percent = Keyword.get(opts, :held_out_percent, @default_held_out_percent)
    minimum = Keyword.get(opts, :minimum_held_out, @default_minimum_held_out)

    unless is_binary(seed) and seed != "",
      do: raise(ArgumentError, ":seed must be a non-empty string, got #{inspect(seed)}")

    unless is_integer(percent) and percent in 1..99,
      do: raise(ArgumentError, ":held_out_percent must be 1..99, got #{inspect(percent)}")

    unless is_integer(minimum) and minimum > 0,
      do: raise(ArgumentError, ":minimum_held_out must be positive, got #{inspect(minimum)}")

    %{seed: seed, held_out_percent: percent, minimum_held_out: minimum}
  end
end
