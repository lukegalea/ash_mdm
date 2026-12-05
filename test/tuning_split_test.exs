# SPDX-FileCopyrightText: 2026 Luke Galea
#
# SPDX-License-Identifier: MIT

defmodule AshMdm.Tuning.SplitTest do
  @moduledoc "The held-out split of judged pairs and the held-out-only measure."

  use ExUnit.Case, async: true

  alias AshMdm.Tuning.Split

  @ids for i <- 1..12,
           do: "00000000-0000-4000-8000-" <> String.pad_leading(Integer.to_string(i), 12, "0")

  defp bucket(seed, id) do
    <<bucket::unsigned-64, _::binary>> = :crypto.hash(:sha256, seed <> ":" <> id)
    rem(bucket, 100)
  end

  defp outcome(verdict, before, after_band),
    do: %{verdict: verdict, before: before, after: after_band}

  describe "side/2 and split/2" do
    test "the default split is pinned: these ids land on these sides" do
      # Changing the hash, the byte order or the default seed moves pairs
      # between sides and silently re-splits every host's history.
      held_out = ~w(000000000004 000000000005 000000000011)

      for id <- @ids do
        expected = if String.slice(id, -12, 12) in held_out, do: :held_out, else: :tune
        assert Split.side(id) == expected, id
      end
    end

    test "a pair's side is the first eight bytes of sha256(seed:id) mod 100, below the share" do
      seed = "example.split.v7"

      for id <- @ids, percent <- [10, 30, 50, 90] do
        expected = if bucket(seed, id) < percent, do: :held_out, else: :tune
        assert Split.side(id, seed: seed, held_out_percent: percent) == expected
      end
    end

    test "the seed starts a new split" do
      sides = fn seed -> Enum.map(@ids, &Split.side(&1, seed: seed)) end
      refute sides.("one") == sides.("two")
      assert sides.("one") == sides.("one")
    end

    test "the default share holds out about 30 percent" do
      ids = for i <- 1..2000, do: "pair-#{i}"
      held = Enum.count(ids, &(Split.side(&1) == :held_out))
      assert held in 540..660
    end

    test "split/2 keeps each side's order and every pair" do
      pairs = Enum.map(@ids, &%{id: &1, verdict: :match})
      %{tune: tune, held_out: held_out} = Split.split(pairs, seed: "example.split.v7")

      assert Enum.all?(tune, &(Split.side(&1.id, seed: "example.split.v7") == :tune))
      assert Enum.all?(held_out, &(Split.side(&1.id, seed: "example.split.v7") == :held_out))
      assert Enum.sort_by(tune ++ held_out, & &1.id) == pairs
      assert tune == Enum.filter(pairs, &(&1 in tune))
      assert Split.split([]) == %{tune: [], held_out: []}
    end

    test "options are checked" do
      assert_raise ArgumentError, ~r/:seed/, fn -> Split.side("a", seed: "") end

      assert_raise ArgumentError, ~r/:held_out_percent/, fn ->
        Split.side("a", held_out_percent: 0)
      end

      assert_raise ArgumentError, ~r/:held_out_percent/, fn ->
        Split.split([], held_out_percent: 100)
      end

      assert_raise ArgumentError, ~r/:minimum_held_out/, fn ->
        Split.measure([], minimum_held_out: 0)
      end
    end
  end

  describe "describe/1" do
    test "records the defaults" do
      assert Split.describe() == %{
               "method" => "sha256(seed:id), first 8 bytes mod 100 below held_out_percent",
               "seed" => "ash_mdm.tuning.split.v1",
               "held_out_percent" => 30,
               "tune_percent" => 70,
               "minimum_held_out" => 10
             }
    end

    test "records the options given" do
      assert %{
               "seed" => "s",
               "held_out_percent" => 20,
               "tune_percent" => 80,
               "minimum_held_out" => 5
             } =
               Split.describe(seed: "s", held_out_percent: 20, minimum_held_out: 5)
    end
  end

  describe "measure/2" do
    test "below the minimum there is no measure and no lift, only the count" do
      outcomes = List.duplicate(outcome(:match, :review, :admit), 9)

      assert Split.measure(outcomes) == %{
               evidence: :insufficient,
               measured: 9,
               minimum: 10,
               before: nil,
               after: nil,
               lift: nil
             }

      assert %{evidence: :insufficient, measured: 0, lift: nil} = Split.measure([])
    end

    test "at the minimum, precision, recall and lift per version" do
      outcomes =
        List.duplicate(outcome(:match, :review, :admit), 4) ++
          [outcome(:match, :admit, :admit), outcome(:match, :omit, :review)] ++
          List.duplicate(outcome(:non_match, :omit, :omit), 3) ++
          [outcome(:non_match, :admit, :admit)]

      assert %{evidence: :sufficient, measured: 10, minimum: 10} =
               measure = Split.measure(outcomes)

      # before: admits 2 (1 match), confirms 6 → precision 0.5, recall 1/6
      assert measure.before == %{
               admit: 2,
               review: 4,
               omit: 4,
               agree: 4,
               disagree: 2,
               precision: Decimal.new("0.5000"),
               recall: Decimal.new("0.1667")
             }

      # after: admits 6 (5 matches) → precision 5/6, recall 5/6
      assert measure.after == %{
               admit: 6,
               review: 1,
               omit: 3,
               agree: 8,
               disagree: 1,
               precision: Decimal.new("0.8333"),
               recall: Decimal.new("0.8333")
             }

      assert measure.lift == %{precision: Decimal.new("0.3333"), recall: Decimal.new("0.6666")}
      assert Decimal.to_string(measure.lift.recall, :normal) == "0.6666"
    end

    test "a ratio with no denominator is nil, and so is a lift from it" do
      outcomes =
        List.duplicate(outcome(:non_match, :review, :admit), 5) ++
          List.duplicate(outcome(:non_match, :omit, :omit), 5)

      measure = Split.measure(outcomes, minimum_held_out: 10)

      assert measure.before.precision == nil
      assert measure.before.recall == nil
      assert measure.after.precision == Decimal.new("0.0000")
      assert measure.after.recall == nil
      assert measure.lift == %{precision: nil, recall: nil}
    end

    test "the minimum is an option" do
      assert %{evidence: :sufficient, minimum: 1} =
               Split.measure([outcome(:match, :review, :admit)], minimum_held_out: 1)
    end

    test "an unknown band or verdict is refused" do
      outcomes = List.duplicate(outcome(:match, :maybe, :admit), 10)
      assert_raise ArgumentError, ~r/unknown band/, fn -> Split.measure(outcomes) end

      outcomes = List.duplicate(outcome(:unsure, :admit, :admit), 10)
      assert_raise ArgumentError, ~r/unknown verdict/, fn -> Split.measure(outcomes) end
    end
  end
end
