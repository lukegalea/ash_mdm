# SPDX-FileCopyrightText: 2026 Luke Galea
#
# SPDX-License-Identifier: MIT

defmodule AshMdm.MatchEvidenceTest do
  @moduledoc """
  Worked examples for independent evidence, conflict rules, guards, the bare
  overlap and fuzzy `min`: each score can be read off its explanation.
  """

  use ExUnit.Case, async: true

  alias AshMdm.Match

  @email %{"name" => "email", "kind" => "exact", "fields" => ["email"], "weight" => 0.85}
  @phone %{"name" => "phone", "kind" => "exact", "fields" => ["phone"], "weight" => 0.8}
  @address %{"name" => "address", "kind" => "exact", "fields" => ["address"], "weight" => 0.7}
  @name_exact %{"name" => "name_exact", "kind" => "exact", "fields" => ["name"], "weight" => 0.55}
  @name_similar %{
    "name" => "name_similar",
    "kind" => "fuzzy",
    "field" => "name",
    "min" => 0.8,
    "weight" => 0.4
  }

  defp independent(rules, staged, golden),
    do: Match.score(rules, staged, golden, combine: "independent")

  defp assert_score(score, expected), do: assert(Decimal.eq?(score, expected), "got #{score}")

  describe "combine: independent" do
    test "two agreeing rules combine as 1 − Π(1 − p)" do
      {score, parts} =
        independent([@email, @phone], %{"email" => "a@x.io", "phone" => "1"}, %{
          "email" => "A@x.io ",
          "phone" => "1"
        })

      # 1 − (1 − 0.85)(1 − 0.8) = 1 − 0.15 × 0.2
      assert_score(score, "0.97")
      assert Decimal.eq?(parts["email"]["c"], 1)
      assert Decimal.eq?(parts["email"]["w"], "0.85")
    end

    test "one strong signal with nothing else is enough, where the mean scores it low" do
      staged = %{"email" => "a@x.io"}
      golden = %{"email" => "a@x.io", "phone" => "2"}

      {independent, parts} = independent([@email, @phone], staged, golden)
      {mean, _} = Match.score([@email, @phone], staged, golden)

      assert_score(independent, "0.85")
      assert parts["phone"]["missing"] == true
      # 0.85 / (0.85 + 0.8)
      assert Decimal.lt?(mean, "0.52")
    end

    test "two medium signals outrank one strong one" do
      a = %{"name" => "a", "kind" => "exact", "fields" => ["a"], "weight" => 0.65}
      b = %{"name" => "b", "kind" => "exact", "fields" => ["b"], "weight" => 0.65}
      strong = %{"name" => "strong", "kind" => "exact", "fields" => ["s"], "weight" => 0.85}
      rules = [a, b, strong]

      {two_medium, _} = independent(rules, %{"a" => "1", "b" => "1"}, %{"a" => "1", "b" => "1"})
      {one_strong, _} = independent(rules, %{"s" => "1"}, %{"s" => "1"})

      # 1 − 0.35² against 0.85
      assert_score(two_medium, "0.8775")
      assert Decimal.gt?(two_medium, one_strong)
    end

    test "a graded comparison scales its probability" do
      {score, parts} =
        independent([@name_similar], %{"name" => "Jonathan"}, %{"name" => "Jonathon"})

      # similarity 1 − 1/8 = 0.875; 0.4 × 0.875
      assert_score(parts["name_similar"]["c"], "0.875")
      assert_score(score, "0.35")
    end

    test "no agreeing rule scores 0" do
      {score, _} = independent([@email, @phone], %{"email" => "a"}, %{"email" => "b"})
      assert_score(score, 0)
    end

    test "a rule set map carries its combine" do
      staged = %{"email" => "a@x.io"}

      {via_set, _} =
        Match.score(%{rules: [@email, @phone], combine: "independent"}, staged, staged)

      {via_opts, _} = independent([@email, @phone], staged, staged)

      assert via_set == via_opts
    end

    test "an unknown combine raises" do
      assert_raise ArgumentError, ~r/unknown combine "noisy_or"/, fn ->
        Match.score([@email], %{}, %{}, combine: "noisy_or")
      end
    end
  end

  describe "conflict rules" do
    @state_conflict %{
      "name" => "state_conflict",
      "kind" => "conflict",
      "field" => "state",
      "factor" => 0.6
    }

    test "both sides state the field and differ: the score is multiplied by the factor" do
      {score, parts} =
        independent([@email, @state_conflict], %{"email" => "a", "state" => "ON"}, %{
          "email" => "a",
          "state" => "QC"
        })

      # 0.85 × 0.6
      assert_score(score, "0.51")
      assert parts["state_conflict"]["applied"] == true
      assert Decimal.eq?(parts["state_conflict"]["factor"], "0.6")
    end

    test "the same value is no conflict" do
      {score, parts} =
        independent([@email, @state_conflict], %{"email" => "a", "state" => " on"}, %{
          "email" => "a",
          "state" => "ON"
        })

      assert_score(score, "0.85")
      assert parts["state_conflict"]["applied"] == false
    end

    test "a value missing on either side is not a conflict" do
      for {staged, golden} <- [{%{"state" => "ON"}, %{}}, {%{"state" => " "}, %{"state" => "QC"}}] do
        {score, parts} =
          independent(
            [@email, @state_conflict],
            Map.put(staged, "email", "a"),
            Map.put(golden, "email", "a")
          )

        assert_score(score, "0.85")
        assert %{"applied" => false, "missing" => true} = parts["state_conflict"]
      end
    end

    test "under the weighted mean a conflict multiplies the mean and adds no weight" do
      email = Map.put(@email, "weight", 1.0)
      phone = Map.put(@phone, "weight", 1.0)

      {score, _} =
        Match.score(
          [email, phone, @state_conflict],
          %{"email" => "a", "phone" => "1", "state" => "ON"},
          %{"email" => "a", "phone" => "2", "state" => "QC"}
        )

      # (1 + 0) / 2 × 0.6
      assert_score(score, "0.3")
    end

    test "several conflicts multiply" do
      country = %{
        @state_conflict
        | "name" => "country_conflict",
          "field" => "country",
          "factor" => 0.5
      }

      {score, _} =
        independent(
          [@email, @state_conflict, country],
          %{"email" => "a", "state" => "ON", "country" => "CA"},
          %{"email" => "a", "state" => "NY", "country" => "US"}
        )

      # 0.85 × 0.6 × 0.5
      assert_score(score, "0.255")
    end
  end

  describe "guards" do
    test "unless_agreed: a rule is suppressed when a named rule agreed, and shows why" do
      similar = Map.put(@name_similar, "unless_agreed", ["name_exact"])

      {score, parts} =
        independent([@name_exact, similar], %{"name" => "Acme"}, %{"name" => "acme"})

      # name_exact alone: name_similar's agreement on the same name is not counted again
      assert_score(score, "0.55")

      assert %{
               "suppressed" => true,
               "suppressed_by" => ["unless_agreed"],
               "guard" => %{
                 "unless_agreed" => %{"items" => ["name_exact"], "agreed" => ["name_exact"]}
               }
             } = parts["name_similar"]

      assert Decimal.eq?(parts["name_similar"]["c"], 1)
    end

    test "unless_agreed: the rule counts when no named rule agreed" do
      similar = Map.put(@name_similar, "unless_agreed", ["name_exact"])

      {score, parts} =
        independent([@name_exact, similar], %{"name" => "Jonathan"}, %{"name" => "Jonathon"})

      assert_score(score, "0.35")
      refute Map.has_key?(parts["name_similar"], "suppressed")
      assert parts["name_similar"]["guard"]["unless_agreed"]["agreed"] == []
    end

    test "when_agreed: a rule counts only when at least one named rule agreed" do
      address = Map.put(@address, "when_agreed", ["name_exact", "email"])
      rules = [@email, @name_exact, address]

      {alone, parts} =
        independent(rules, %{"address" => "1 Main", "name" => "A"}, %{
          "address" => "1 main",
          "name" => "B"
        })

      assert_score(alone, 0)

      assert %{"suppressed" => true, "suppressed_by" => ["when_agreed"]} = parts["address"]
      assert parts["address"]["guard"]["when_agreed"]["agreed"] == []

      {with_name, parts} =
        independent(rules, %{"address" => "1 Main", "name" => "A"}, %{
          "address" => "1 main",
          "name" => "a"
        })

      # 1 − 0.45 × 0.3
      assert_score(with_name, "0.865")
      assert parts["address"]["guard"]["when_agreed"]["agreed"] == ["name_exact"]
    end

    test "a group agrees only when every rule in it agreed" do
      name_conflict = %{
        "name" => "name_conflict",
        "kind" => "conflict",
        "field" => "name",
        "factor" => 0.75,
        "unless_agreed" => [["email", "phone"], ["email", "address"]]
      }

      rules = [@email, @phone, @address, name_conflict]
      staged = %{"name" => "Acme", "email" => "a", "phone" => "1", "address" => "x"}

      {email_only, parts} =
        independent(rules, staged, %{
          "name" => "Apex",
          "email" => "a",
          "phone" => "2",
          "address" => "y"
        })

      # 0.85 × 0.75: neither group agreed whole
      assert_score(email_only, "0.6375")
      assert parts["name_conflict"]["applied"] == true
      assert parts["name_conflict"]["guard"]["unless_agreed"]["agreed"] == []

      {renamed, parts} =
        independent(rules, staged, %{
          "name" => "Apex",
          "email" => "a",
          "phone" => "1",
          "address" => "y"
        })

      # 1 − 0.15 × 0.2, the conflict suppressed by the email-and-phone group
      assert_score(renamed, "0.97")

      assert %{"suppressed" => true, "applied" => false} = parts["name_conflict"]
      assert parts["name_conflict"]["guard"]["unless_agreed"]["agreed"] == [["email", "phone"]]
    end

    test "under the weighted mean a suppressed rule leaves the denominator" do
      address = %{"name" => "address", "kind" => "exact", "fields" => ["address"]}

      postal = %{
        "name" => "postal",
        "kind" => "exact",
        "fields" => ["postal"],
        "unless_agreed" => ["address"]
      }

      {score, parts} =
        Match.score([address, postal], %{"address" => "1 Main", "postal" => "A1"}, %{
          "address" => "1 Main",
          "postal" => "B2"
        })

      # 1 / 1, not (1 + 0) / 2
      assert_score(score, 1)
      assert parts["postal"]["suppressed"] == true
    end

    test "a fuzzy rule with min agrees at min; without one, only on an equal value" do
      guarded = %{"name" => "g", "kind" => "exact", "fields" => ["g"], "weight" => 0.5}
      without_min = Map.delete(@name_similar, "min")

      for {similar, name, agrees?} <- [
            {@name_similar, "Jonathon", true},
            {@name_similar, "Jon", false},
            {without_min, "Jonathon", false},
            {without_min, "Jonathan", true}
          ] do
        rules = [similar, Map.put(guarded, "when_agreed", ["name_similar"])]

        {_score, parts} =
          independent(rules, %{"name" => "Jonathan", "g" => "1"}, %{"name" => name, "g" => "1"})

        assert Map.has_key?(parts["g"], "suppressed") == not agrees?
      end
    end

    test "a guard never sees a guarded rule agree, whatever the rule order" do
      a = %{
        "name" => "a",
        "kind" => "exact",
        "fields" => ["a"],
        "weight" => 0.5,
        "when_agreed" => ["x"]
      }

      b = %{
        "name" => "b",
        "kind" => "exact",
        "fields" => ["b"],
        "weight" => 0.5,
        "when_agreed" => ["a"]
      }

      record = %{"a" => "1", "b" => "1"}

      for rules <- [[a, b], [b, a]] do
        {_score, parts} = independent(rules, record, record)
        assert parts["b"]["suppressed"] == true
      end
    end
  end

  describe "overlap with no measure" do
    @contacts %{
      "name" => "contacts",
      "kind" => "overlap",
      "field" => "contact_emails",
      "weight" => 0.85
    }

    test "two lists that share one value agree" do
      {score, parts} =
        independent([@contacts], %{"contact_emails" => ["a@x", "b@x"]}, %{
          "contact_emails" => ["B@x", "c@x"]
        })

      assert_score(score, "0.85")

      assert %{"measure" => "count", "threshold" => 1, "shared" => 1} =
               parts["contacts"]["detail"]
    end

    test "two lists with nothing in common do not" do
      {score, _} =
        independent([@contacts], %{"contact_emails" => ["a@x"]}, %{"contact_emails" => ["c@x"]})

      assert_score(score, 0)
    end
  end

  describe "fuzzy min" do
    test "a similarity below min contributes 0 and the entry shows it" do
      {score, parts} = independent([@name_similar], %{"name" => "Jon"}, %{"name" => "Jan"})

      assert_score(score, 0)
      assert Decimal.eq?(parts["name_similar"]["c"], 0)
      assert parts["name_similar"]["detail"]["min"] == 0.8
      assert Decimal.lt?(parts["name_similar"]["detail"]["similarity"], "0.8")
    end

    test "a similarity at or above min contributes the similarity" do
      {_score, parts} =
        Match.score([@name_similar], %{"name" => "Jonathan"}, %{"name" => "Jonathon"})

      assert Decimal.eq?(parts["name_similar"]["c"], "0.875")
    end

    test "the same pair scores 0.875 under the mean with no min" do
      {score, _} =
        Match.score([Map.delete(@name_similar, "min")], %{"name" => "Jonathan"}, %{
          "name" => "Jonathon"
        })

      assert Decimal.eq?(score, "0.875")
    end
  end

  test "compared/2 names a conflict rule's field" do
    assert [%{"rule" => "state_conflict", "field" => "state", "compared" => "on"}] =
             Match.compared(
               [
                 %{
                   "name" => "state_conflict",
                   "kind" => "conflict",
                   "field" => "state",
                   "factor" => 0.5
                 }
               ],
               %{"state" => " ON "}
             )
  end
end
