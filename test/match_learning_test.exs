# SPDX-FileCopyrightText: 2026 Luke Galea
#
# SPDX-License-Identifier: MIT

defmodule AshMdm.MatchLearningTest do
  use ExUnit.Case, async: true

  alias AshMdm.{Learning, Match}
  alias AshMdm.Learning.Replay
  alias AshMdm.Tuning.Split

  doctest AshMdm.Learning

  # Synthetic people: a match agrees on most things, a non-match on few. What
  # each test plants is which field tells them apart.
  defp pairs(rule_set, count, seed, chances) do
    :rand.seed(:exsss, {seed, 1, 1})

    for n <- 1..count do
      verdict = if rem(n, 2) == 0, do: :match, else: :non_match
      {a, b} = records(chances, verdict)
      judged = Match.judge(rule_set, a, b)

      %{
        id: "pair-#{seed}-#{n}",
        verdict: verdict,
        explanation: judged.explanation |> Jason.encode!() |> Jason.decode!(),
        comparisons: judged.comparisons |> Jason.encode!() |> Jason.decode!(),
        scored_by: rule_set.rules,
        records: {a, b}
      }
    end
  end

  defp records(chances, verdict) do
    Enum.reduce(chances, {%{}, %{}}, fn {field, chance}, {a, b} ->
      agree? = :rand.uniform() < Keyword.fetch!(chance, verdict)
      value = "#{field} #{:rand.uniform(1_000_000)}"
      other = if agree?, do: value, else: "zq#{:rand.uniform(1_000_000)} wx"
      {Map.put(a, to_string(field), value), Map.put(b, to_string(field), other)}
    end)
  end

  defp band do
    {fn score, _explanation, _pair -> score end,
     fn score ->
       cond do
         Decimal.compare(score, "0.9") != :lt -> {:ok, :admit}
         Decimal.compare(score, "0.5") != :lt -> {:ok, :review}
         true -> {:ok, :omit}
       end
     end}
  end

  @independent %{
    combine: "independent",
    rules: [
      %{"name" => "email", "kind" => "exact", "fields" => ["email"], "weight" => 0.95},
      %{"name" => "name", "kind" => "exact", "fields" => ["name"], "weight" => 0.6}
    ]
  }

  describe "Match rules learned from verdicts" do
    test "a rule nobody wrote is found when the records hold one" do
      pairs =
        pairs(@independent, 240, 1,
          email: [match: 0.3, non_match: 0.0],
          name: [match: 0.8, non_match: 0.5],
          # Nothing scores it; it tells matches from non-matches almost alone.
          phone: [match: 0.95, non_match: 0.01]
        )

      assert {:ok, proposal} = learn(pairs)
      assert proposal.strategy == :induce

      assert Enum.any?(proposal.rules, fn rule ->
               rule["kind"] != "conflict" and
                 "phone" in List.wrap(rule["fields"] || rule["field"])
             end)

      assert proposal.held_out_evidence == :sufficient
      held_out = proposal.replay["held_out"]
      assert Decimal.gt?(held_out["lift"]["recall"], "0.2")
      assert proposal.replay["split"]["seed"] == "ash_mdm.tuning.split.v1"

      # What it would do to each pair is what scoring the records again says.
      after_set = %{@independent | rules: proposal.rules}
      for pair <- pairs, do: assert_no_drift(after_set, pair)
    end

    test "a conflict nobody wrote is found when a difference means two people" do
      pairs =
        @independent
        |> pairs(300, 2,
          email: [match: 0.98, non_match: 0.5],
          name: [match: 0.9, non_match: 0.5],
          region: [match: 0.99, non_match: 0.03]
        )

      assert {:ok, proposal} = learn(pairs)
      after_set = %{@independent | rules: proposal.rules}

      assert Enum.any?(proposal.rules, &match?(%{"kind" => "conflict", "field" => "region"}, &1))
      assert Decimal.gt?(proposal.replay["held_out"]["lift"]["precision"], "0.2")
      for pair <- pairs, do: assert_no_drift(after_set, pair)
    end

    test "the same holds under a weighted mean" do
      rule_set = %{
        combine: "weighted_mean",
        rules: [
          %{"name" => "email", "kind" => "exact", "fields" => ["email"], "weight" => 3.0},
          %{"name" => "name", "kind" => "exact", "fields" => ["name"], "weight" => 2.0}
        ]
      }

      pairs =
        rule_set
        |> pairs(240, 3,
          email: [match: 0.3, non_match: 0.0],
          name: [match: 0.8, non_match: 0.5],
          phone: [match: 0.95, non_match: 0.01]
        )

      assert {:ok, proposal} = Learning.propose(rule_set, pairs, band: band())

      assert Enum.any?(
               proposal.rules,
               &("phone" in List.wrap(&1["fields"] || &1["field"]))
             )
    end

    test "a rule that reads two fields together is found when neither field tells alone" do
      # Two people often share a street or a postcode, almost never both.
      pairs =
        for n <- 1..300 do
          verdict = if rem(n, 2) == 0, do: :match, else: :non_match
          :rand.seed(:exsss, {7, n, 1})

          {street?, zip?} =
            case verdict do
              :match -> {:rand.uniform() < 0.95, :rand.uniform() < 0.95}
              :non_match -> if :rand.uniform() < 0.5, do: {true, false}, else: {false, true}
            end

          agreed = [
            email: :rand.uniform() < if(verdict == :match, do: 0.3, else: 0.0),
            name: :rand.uniform() < if(verdict == :match, do: 0.8, else: 0.5),
            street: street?,
            zip: zip?
          ]

          pair_of(@independent, "pair-7-#{n}", verdict, records_agreeing(agreed))
        end

      assert {:ok, proposal} = learn(pairs)
      assert proposal.strategy == :induce

      assert Enum.any?(proposal.rules, &reads_both?(&1, proposal.rules, "street", "zip")),
             inspect(proposal.rules, pretty: true)

      assert Decimal.gt?(proposal.replay["held_out"]["lift"]["recall"], "0.2")
      after_set = %{@independent | rules: proposal.rules}
      for pair <- pairs, do: assert_no_drift(after_set, pair)
    end

    test "labels that mean nothing propose nothing" do
      chances = [
        email: [match: 0.3, non_match: 0.3],
        name: [match: 0.6, non_match: 0.6],
        phone: [match: 0.5, non_match: 0.5],
        region: [match: 0.5, non_match: 0.5]
      ]

      # The rules in force do no harm here, so any change is a change for nothing.
      rule_set = %{
        @independent
        | rules: [
            %{"name" => "email", "kind" => "exact", "fields" => ["email"], "weight" => 0.6},
            %{"name" => "name", "kind" => "exact", "fields" => ["name"], "weight" => 0.55}
          ]
      }

      for seed <- 100..109 do
        pairs = rule_set |> pairs(100, seed, chances)

        result =
          Learning.propose(rule_set, pairs,
            band: band(),
            strategies: [:induce],
            induction: [max_evaluations: 150]
          )

        assert {:error, reason} = result
        assert reason in [:no_improvement, :no_change], "seed #{seed}: #{inspect(result)}"
      end
    end
  end

  describe "choosing" do
    setup do
      pairs =
        @independent
        |> pairs(240, 1,
          email: [match: 0.3, non_match: 0.0],
          name: [match: 0.8, non_match: 0.5],
          phone: [match: 0.95, non_match: 0.01]
        )

      %{pairs: pairs}
    end

    test "is deterministic, and ignores the order of the pairs", %{pairs: pairs} do
      assert learn(pairs) ==
               learn(Enum.reverse(pairs))
    end

    test "never reads a held-out verdict", %{pairs: pairs} do
      {:ok, honest} = learn(pairs)

      flipped =
        Enum.map(pairs, fn pair ->
          if Split.side(pair.id) == :held_out,
            do: %{pair | verdict: if(pair.verdict == :match, do: :non_match, else: :match)},
            else: pair
        end)

      {:ok, again} = learn(flipped)
      assert again.rules == honest.rules
      assert again.verdicts_digest == honest.verdicts_digest
      assert again.replay["held_out"] != honest.replay["held_out"]
    end

    test "a declined change is not proposed again, one more verdict or not", %{pairs: pairs} do
      {:ok, proposal} =
        Learning.propose(@independent, pairs,
          band: band(),
          strategies: [:induce],
          induction: [max_evaluations: 150]
        )

      assert {:error, :declined} =
               Learning.propose(@independent, pairs,
                 band: band(),
                 strategies: [:induce],
                 induction: [max_evaluations: 150],
                 declined: [proposal.change_key]
               )

      nudged = Enum.map(proposal.rules, &nudge/1)
      assert Learning.change_key(@independent, nudged) == proposal.change_key
    end

    test "a pair nobody picked at random teaches but is not measured", %{pairs: pairs} do
      {:ok, all} = learn(pairs)
      held_out = Enum.filter(pairs, &(Split.side(&1.id) == :held_out))
      undone = hd(held_out)

      marked =
        Enum.map(pairs, &if(&1.id == undone.id, do: Map.put(&1, :measure?, false), else: &1))

      {:ok, proposal} = learn(marked)
      assert proposal.held_out_n == all.held_out_n - 1
      assert proposal.replay["split"]["tune"] == all.replay["split"]["tune"] + 1
    end

    test "a band table that fails is an error, not a guess", %{pairs: pairs} do
      {inputs, _} = band()
      broken = {inputs, fn _ -> {:error, :no_table} end}
      assert Learning.propose(@independent, pairs, band: broken) == {:error, {:band, :no_table}}

      # It fails on a score only a new rule set reaches.
      known =
        MapSet.new(pairs, fn p ->
          elem(Match.rescore(@independent, p.explanation), 1) |> elem(0)
        end)

      {_, decide} = band()
      late = {inputs, fn s -> if s in known, do: decide.(s), else: {:error, :no_table} end}
      assert Learning.propose(@independent, pairs, band: late) == {:error, {:band, :no_table}}
    end

    test "with no verdicts there is nothing to say" do
      assert Learning.propose(@independent, [], band: band()) == {:error, :no_verdicts}
    end

    test "dropping a rule that means nothing is tried" do
      rule_set = %{
        combine: "weighted_mean",
        rules: [
          %{"name" => "email", "kind" => "exact", "fields" => ["email"], "weight" => 1.0},
          %{"name" => "name", "kind" => "exact", "fields" => ["name"], "weight" => 1.0},
          %{"name" => "noise", "kind" => "exact", "fields" => ["noise"], "weight" => 1.0}
        ]
      }

      pairs =
        rule_set
        |> pairs(200, 5,
          email: [match: 0.97, non_match: 0.03],
          name: [match: 0.97, non_match: 0.1],
          noise: [match: 0.4, non_match: 0.7]
        )

      assert {:ok, proposal} =
               Learning.propose(rule_set, pairs, band: band(), strategies: [:reweigh_and_drop])

      assert Enum.map(proposal.rules, & &1["name"]) == ["email", "name"]
      assert Enum.any?(proposal.tuning, &(&1["status"] == "floored" and &1["rule"] == "noise"))
    end
  end

  test "chance asks whether the right pairs moved, not whether moving paid" do
    to_review = fn verdict -> {if(verdict == :match, do: 4, else: -1), 4, -1} end

    # Omitted pairs sent to a person, matches as often as anywhere: it saves, by luck.
    as_usual = List.duplicate(:match, 20) ++ List.duplicate(:non_match, 20)
    assert Learning.chance(Enum.map(as_usual, to_review), 0.5) > 0.4

    # Mostly matches: it found them.
    found = List.duplicate(:match, 35) ++ List.duplicate(:non_match, 5)
    assert Learning.chance(Enum.map(found, to_review), 0.5) < 0.001
  end

  test "a replay skips what it cannot check and says so" do
    [pair | _] =
      pairs(@independent, 2, 9, email: [match: 1, non_match: 1], name: [match: 1, non_match: 1])

    pair = pair |> Map.put(:comparisons, nil)

    phone = %{"name" => "phone", "kind" => "exact", "fields" => ["phone"], "weight" => 0.5}
    now = %{@independent | rules: [phone | @independent.rules]}

    assert {:ok, %{summary: summary, changed: []}} =
             Replay.run(@independent, now, %{tune: [pair], held_out: []}, band())

    assert %{"verdicts" => 1, "replayed" => 0, "skipped" => 1} = summary
  end

  describe "the walk" do
    test "a host is given the search over the whole tune side, and only that one" do
      pairs =
        pairs(@independent, 240, 1,
          email: [match: 0.3, non_match: 0.0],
          name: [match: 0.8, non_match: 0.5],
          phone: [match: 0.95, non_match: 0.01]
        )

      me = self()

      {:ok, proposal} =
        Learning.propose(@independent, pairs,
          band: band(),
          strategies: [:induce],
          induction: [max_evaluations: 150, max_generations: 3],
          on_walk: &send(me, {:walk, &1})
        )

      walks = collect_walks([])
      # Five cross-validation searches would have called it up to fifteen times more.
      assert length(walks) in 1..3

      finished = List.last(walks)
      assert [_ | _] = finished.evaluated
      assert finished.stop_reason in [:budget_exhausted, :early_stop, :generations_exhausted]
      refute Enum.any?(Enum.drop(walks, -1), &Map.has_key?(&1, :stop_reason))
      assert Enum.all?(walks, &(&1.verdicts_digest == proposal.verdicts_digest))
      assert Enum.any?(finished.evaluated, &(&1.candidate == proposal.rules))

      # It is plain data a host can store.
      assert finished == finished |> :erlang.term_to_binary() |> :erlang.binary_to_term()
    end

    test "it is given whether or not there is anything to propose" do
      pairs =
        pairs(@independent, 100, 100,
          email: [match: 0.3, non_match: 0.3],
          name: [match: 0.6, non_match: 0.6]
        )

      me = self()

      assert {:error, _nothing} =
               Learning.propose(@independent, pairs,
                 band: band(),
                 strategies: [:induce],
                 induction: [max_evaluations: 60, max_generations: 2],
                 on_walk: &send(me, {:walk, &1})
               )

      assert [_ | _] = collect_walks([])
    end
  end

  defp collect_walks(walks) do
    receive do
      {:walk, walk} -> collect_walks([walk | walks])
    after
      0 -> Enum.reverse(walks)
    end
  end

  # Records that agree on exactly the fields `agreed` says.
  defp records_agreeing(agreed) do
    Enum.reduce(agreed, {%{}, %{}}, fn {field, agree?}, {a, b} ->
      value = "#{field} #{:rand.uniform(1_000_000)}"
      other = if agree?, do: value, else: "zq#{:rand.uniform(1_000_000)} wx"
      {Map.put(a, to_string(field), value), Map.put(b, to_string(field), other)}
    end)
  end

  defp pair_of(rule_set, id, verdict, {a, b}) do
    judged = Match.judge(rule_set, a, b)

    %{
      id: id,
      verdict: verdict,
      explanation: judged.explanation |> Jason.encode!() |> Jason.decode!(),
      comparisons: judged.comparisons |> Jason.encode!() |> Jason.decode!(),
      scored_by: rule_set.rules,
      records: {a, b}
    }
  end

  # One rule over both fields, or a rule on one that counts only when the
  # rule on the other agreed.
  defp reads_both?(rule, rules, one, other) do
    fields = &List.wrap(&1["fields"] || &1["field"])
    named = Map.new(rules, &{&1["name"], &1})

    cond do
      rule["kind"] == "conflict" ->
        false

      Enum.sort(fields.(rule)) == Enum.sort([one, other]) ->
        true

      guard = rule["when_agreed"] ->
        mine = fields.(rule)

        Enum.any?(List.flatten(guard), fn name ->
          Enum.sort(mine ++ fields.(named[name] || %{})) == Enum.sort([one, other])
        end)

      true ->
        false
    end
  end

  # A smaller search than the default: these tests plant one thing to find.
  defp learn(pairs),
    do: Learning.propose(@independent, pairs, band: band(), induction: [max_evaluations: 150])

  defp nudge(%{"weight" => w} = rule), do: %{rule | "weight" => min(w * 1.03, 0.9999)}
  defp nudge(rule), do: rule

  defp assert_no_drift(rule_set, %{records: {a, b}} = pair) do
    {live, explanation} = Match.score(rule_set, a, b)

    assert {:ok, {replayed, ^explanation}} =
             Match.rescore(rule_set, pair.explanation,
               scored_by: pair.scored_by,
               comparisons: pair.comparisons
             )

    assert Decimal.equal?(live, replayed)
  end
end
