# SPDX-FileCopyrightText: 2026 Luke Galea
#
# SPDX-License-Identifier: MIT

defmodule AshMdm.ExplainMatchTest do
  @moduledoc "Why two records matched: the scoring and the values each rule compared, as keyed digests."

  use ExUnit.Case, async: true

  alias AshMdm.{Explain, Match}
  alias AshProvenance.{Explanation, Plan}
  alias AshProvenance.Export.ProvO

  @base "https://app.example.com/id"
  @candidate_id "cccccccc-cccc-cccc-cccc-cccccccccccc"
  @staged_id "55555555-5555-5555-5555-555555555555"
  @golden_id "11111111-1111-1111-1111-111111111111"
  @other_id "99999999-9999-9999-9999-999999999999"
  @scored_at ~U[2026-05-01 10:00:00.000000Z]
  @key "a key under one erasure scope"

  @rules [
    %{"name" => "email_exact", "kind" => "exact", "fields" => ["email"], "weight" => 1.0},
    %{
      "name" => "name_fuzzy",
      "kind" => "fuzzy",
      "field" => "name",
      "algorithm" => "jaro",
      "weight" => 0.5,
      "standardize" => ["unaccent"]
    }
  ]

  @rule_set %{
    id: "rs-1",
    golden_resource: "Example.Person",
    scope: "",
    version: 2,
    content_hash: String.duplicate("0f1e2d3c", 8),
    rules: @rules
  }

  @staged %{"email" => " Ada@Example.com ", "name" => "Adá Lovelace"}
  @golden %{"email" => "ada@example.com", "name" => "Ada Lovelace"}

  defp candidate(overrides \\ %{}) do
    {score, explanation} = Match.score(@rules, @staged, @golden)

    Map.merge(
      %{
        id: @candidate_id,
        staged_record_id: @staged_id,
        other_golden_id: nil,
        golden_resource: "Example.Person",
        golden_id: @golden_id,
        score: score,
        explanation: explanation,
        band: :admit,
        status: :pending,
        inserted_at: @scored_at
      },
      overrides
    )
  end

  defp keyed(value) do
    digest =
      :crypto.mac(:hmac, :sha256, @key, Jason.encode!(value)) |> Base.encode16(case: :lower)

    {:ok, %{scope: "scope-1", digest: digest}}
  end

  defp explain(links, opts \\ [], candidate \\ candidate()) do
    links = Map.merge(%{rule_set: @rule_set, staged: @staged, golden: @golden}, links)
    opts = opts |> Keyword.put_new(:base, @base) |> Keyword.put_new(:digest, &keyed/1)
    {:ok, explanation} = Explain.match(candidate, links, opts)
    explanation
  end

  defp everything(%Explanation{} = explanation) do
    inspect(explanation, limit: :infinity, printable_limit: :infinity) <>
      Jason.encode!(ProvO.to_jsonld(explanation))
  end

  defp used(explanation), do: Enum.filter(explanation.steps, &(&1.relation == :used))

  defp used_for(explanation, side, field) do
    Enum.find(used(explanation), fn step ->
      {"side", side} in step.entity.id and {"field", field} in step.entity.id
    end)
  end

  defp refute_plaintext(explanation) do
    text = everything(explanation)

    for fragment <- ["ada@example.com", "Ada@Example.com", "Lovelace", "lovelace", "Adá"] do
      refute text =~ fragment, "found #{inspect(fragment)} in the answer"
    end
  end

  describe "what the reader may not see, or what is not there" do
    test "an unreadable rule set is one unreadable gap" do
      explanation = explain(%{rule_set: :unreadable})

      assert explanation.steps == []
      assert [%{kind: :unreadable, summary: nil}] = explanation.gaps
    end

    test "a missing rule set leaves the scoring and says the rest is not recorded" do
      explanation = explain(%{rule_set: nil})

      assert [%{relation: :was_generated_by, plan: nil}] = explanation.steps
      assert [%{kind: :not_recorded}] = explanation.gaps
    end

    test "an unreadable staged record is a gap that names nothing of it" do
      explanation = explain(%{staged: :unreadable})

      assert [%{kind: :unreadable, summary: nil}] = explanation.gaps
      refute Enum.any?(used(explanation), &({"side", "staged"} in &1.entity.id))
      refute everything(explanation) =~ "staged_record/"
      refute_plaintext(explanation)
    end

    test "a missing golden record is not recorded" do
      explanation = explain(%{golden: nil})

      assert [%{kind: :not_recorded, summary: "the golden record is not available"}] =
               explanation.gaps

      refute Enum.any?(used(explanation), &({"side", "golden"} in &1.entity.id))
    end

    test "an erased record is an erased gap with its receipt" do
      explanation = explain(%{staged: {:erased, "person_erasure:e-1"}})

      assert [%{kind: :erased, receipt: "person_erasure:e-1"}] = explanation.gaps
    end

    test "a failed read is a failed gap and its reason is never copied" do
      explanation = explain(%{golden: {:error, "boom at db-secret-host"}})

      assert [%{kind: :failed}] = explanation.gaps
      refute everything(explanation) =~ "db-secret-host"
    end

    test "a hidden field is masked and never digested" do
      test_pid = self()

      digest = fn value ->
        send(test_pid, {:digested, value})
        keyed(value)
      end

      staged = %{@staged | "email" => %Ash.ForbiddenField{field: :email}}
      explanation = explain(%{staged: staged}, digest: digest)

      step = used_for(explanation, "staged", "email")
      assert step.value == :masked
      assert step.entity.content_digest == nil
      assert step.summary =~ "hidden"
      # Only the golden side's email is digested; the hidden staged one never is.
      assert_received {:digested, "ada@example.com"}
      refute_received {:digested, "ada@example.com"}
      refute_plaintext(explanation)
    end

    test "a field the host masked with :masked is treated the same" do
      explanation = explain(%{golden: %{@golden | "name" => :masked}})

      assert used_for(explanation, "golden", "name").value == :masked
    end

    test "a digest whose scope key is gone names the value without a digest, never as erased" do
      digest = fn
        "ada@example.com" -> {:erased, "person_erasure:e-2"}
        value -> keyed(value)
      end

      explanation = explain(%{}, digest: digest)

      # The records are intact; only the key is gone. No erased gap, no receipt.
      assert Enum.filter(explanation.gaps, &(&1.kind == :erased)) == []
      refute everything(explanation) =~ "person_erasure:e-2"

      for side <- ["staged", "golden"] do
        step = used_for(explanation, side, "email")
        assert step.entity.content_digest == nil
        assert step.value == nil
        assert step.summary =~ "cannot be named: its key went with the erased golden"
      end

      # The other compared values are keyed as before.
      assert %{digest: _} = used_for(explanation, "staged", "name").entity.content_digest
      refute_plaintext(explanation)

      bare = explain(%{}, digest: fn _ -> :erased end)
      assert bare.gaps == []
      assert [_ | _] = bare_used = used(bare)
      assert Enum.all?(bare_used, &(&1.entity.content_digest == nil))
    end

    test "a digest that fails is a failed gap" do
      explanation = explain(%{}, digest: fn _ -> {:error, "hsm unavailable at kms-secret"} end)

      assert Enum.all?(explanation.gaps, &(&1.kind == :failed))
      assert length(explanation.gaps) == 4
      refute everything(explanation) =~ "kms-secret"
    end

    test "an unkeyed or malformed digest is refused, never shown" do
      bare = fn _ -> {:ok, %{scope: "s", digest: "not-hex"}} end

      unscoped = fn _ ->
        {:ok, "e3b0c44298fc1c149afbf4c8996fb92427ae41e4649b934ca495991b7852b855"}
      end

      for digest <- [bare, unscoped] do
        explanation = explain(%{}, digest: digest)

        assert used(explanation) == []
        assert Enum.all?(explanation.gaps, &(&1.kind == :failed))
        refute everything(explanation) =~ "e3b0c442"
      end
    end

    test "no compared value or raw value reaches the answer" do
      refute_plaintext(explain(%{}))
      refute_plaintext(explain(%{}, digest: nil))
    end

    test "a record that is not a map is a failed gap" do
      assert [%{kind: :failed}] = explain(%{staged: ["not", "a", "map"]}).gaps
    end
  end

  describe "the scoring" do
    test "names the score, band, status, rule contributions and the rule set" do
      explanation = explain(%{})

      assert [scored | _] = explanation.steps
      assert scored.relation == :was_generated_by
      assert scored.entity == explanation.subject
      assert scored.entity.attribute == "score"
      assert scored.activity == "match_candidate:" <> @candidate_id
      assert scored.at == @scored_at
      assert Plan.format(scored.plan) == "Example.Person@2#0f1e2d3c"
      assert scored.summary =~ "band admit; status pending"
      assert scored.summary =~ "email_exact 1 of weight 1"
      assert scored.summary =~ "name_fuzzy"
      assert explanation.bounds.depth == 2
    end

    test "a rule the explanation recorded as missing says so" do
      {_score, explanation} = Match.score(@rules, %{"name" => "Ada"}, @golden)
      scored = hd(explain(%{}, [], candidate(%{explanation: explanation})).steps)

      assert scored.summary =~ "email_exact missing"
    end

    test "contributions stored as JSON strings are read" do
      json = %{"email_exact" => %{"w" => "1.0", "c" => "1"}}
      scored = hd(explain(%{}, [], candidate(%{explanation: json, score: "0.75"})).steps)

      assert scored.summary =~ "score 0.75"
      assert scored.summary =~ "email_exact 1 of weight 1"
    end

    test "no recorded contributions say so" do
      scored = hd(explain(%{}, [], candidate(%{explanation: nil, band: nil})).steps)

      assert scored.summary =~ "band none"
      assert scored.summary =~ "rule contributions not recorded"
    end

    test "an independent score says which rules a guard suppressed and which conflicts applied" do
      # Short names, so every rule fits the summary's budget.
      rules = [
        %{"name" => "email", "kind" => "exact", "fields" => ["email"], "weight" => 0.85},
        %{
          "name" => "ct",
          "kind" => "overlap",
          "field" => "contacts",
          "weight" => 0.85,
          "unless_agreed" => ["email"]
        },
        %{
          "name" => "addr",
          "kind" => "exact",
          "fields" => ["address"],
          "weight" => 0.7,
          "when_agreed" => [["phone", "name"]]
        },
        %{"name" => "state", "kind" => "conflict", "field" => "state", "factor" => 0.6}
      ]

      rule_set = Map.merge(@rule_set, %{rules: rules, combine: "independent"})
      staged = %{"email" => "a@x", "contacts" => ["c"], "address" => "1", "state" => "ON"}
      golden = %{"email" => "a@x", "contacts" => ["c"], "address" => "1", "state" => "QC"}

      {score, parts} = Match.score(rule_set, staged, golden)
      # email alone counts, times the state conflict: 0.85 × 0.6
      assert Decimal.eq?(score, "0.51")

      json = parts |> Jason.encode!() |> Jason.decode!()

      scored =
        hd(
          explain(
            %{rule_set: rule_set, staged: staged, golden: golden},
            [],
            candidate(%{explanation: json, score: score})
          ).steps
        )

      assert scored.summary =~ "score 0.51 (independent evidence)"
      assert scored.summary =~ "addr suppressed (when_agreed: none of phone+name agreed)"
      assert scored.summary =~ "ct suppressed (unless_agreed: email agreed)"
      assert scored.summary =~ "email 1 of weight 0.85"
      assert scored.summary =~ "state ×0.6 conflict"

      # The conflict's field is compared like any other rule's.
      assert used_for(
               explain(%{rule_set: rule_set, staged: staged, golden: golden}),
               "golden",
               "state"
             )
    end

    test "a conflict that did not apply, and one with a side missing, say so" do
      rules = [
        %{"name" => "c", "kind" => "conflict", "field" => "state", "factor" => 0.6},
        %{"name" => "d", "kind" => "conflict", "field" => "zone", "factor" => 0.6}
      ]

      {_score, parts} = Match.score(rules, %{"state" => "ON"}, %{"state" => "on", "zone" => "a"})
      scored = hd(explain(%{}, [], candidate(%{explanation: parts})).steps)

      assert scored.summary =~ "c no conflict"
      assert scored.summary =~ "d missing"
      refute scored.summary =~ "independent"
    end
  end

  describe "the compared values" do
    test "each rule's field on each side is a keyed digest, equal when the compared values are" do
      explanation = explain(%{})

      staged_email = used_for(explanation, "staged", "email")
      golden_email = used_for(explanation, "golden", "email")

      assert %{scope: "scope-1", digest: digest} = staged_email.entity.content_digest
      assert golden_email.entity.content_digest.digest == digest
      assert staged_email.activity == "match_candidate:" <> @candidate_id
      assert staged_email.entity.resource == "compared_value"

      assert staged_email.summary ==
               "email_exact (exact) compared email on the staged record: a keyed digest"

      assert used_for(explanation, "staged", "name").entity.content_digest.digest ==
               used_for(explanation, "golden", "name").entity.content_digest.digest
    end

    test "different compared values give different digests" do
      explanation = explain(%{golden: %{@golden | "email" => "someone@example.com"}})

      refute used_for(explanation, "staged", "email").entity.content_digest ==
               used_for(explanation, "golden", "email").entity.content_digest
    end

    test "each compared value is derived from its record's field, through the rule's standardizers" do
      explanation = explain(%{})

      derived =
        Enum.find(explanation.steps, fn step ->
          step.relation == :was_derived_from and {"side", "staged"} in step.entity.id and
            {"field", "name"} in step.entity.id
        end)

      assert derived.antecedent.type == "staged_record"
      assert derived.antecedent.id == @staged_id
      assert derived.antecedent.attribute == "name"
      assert derived.summary == "trimmed, lower-cased, then unaccent"
      assert Plan.format(derived.plan) == "Example.Person@2#0f1e2d3c"
    end

    test "an absent value is named with no digest" do
      explanation = explain(%{staged: %{"name" => "Ada"}})

      step = used_for(explanation, "staged", "email")
      assert step.entity.content_digest == nil
      assert step.summary =~ "absent"
    end

    test "without :digest a compared value is named with no digest" do
      step = used_for(explain(%{}, digest: nil), "staged", "email")

      assert step.entity.content_digest == nil
      assert step.summary =~ "present"
    end

    test "an overlap rule's list is digested as one compared value" do
      rules = [
        %{"name" => "meetings", "kind" => "overlap", "field" => "meeting_ids", "threshold" => 1}
      ]

      test_pid = self()

      digest = fn value ->
        send(test_pid, {:digested, value})
        keyed(value)
      end

      explain(
        %{
          rule_set: %{@rule_set | rules: rules},
          staged: %{"meeting_ids" => ["M2", "m1"]},
          golden: %{"meeting_ids" => ["m1"]}
        },
        digest: digest
      )

      assert_received {:digested, ["m1", "m2"]}
      assert_received {:digested, ["m1"]}
    end

    test "a rule of an unknown kind compares nothing" do
      rules = [%{"name" => "mystery", "kind" => "telepathy", "field" => "name"}]
      explanation = explain(%{rule_set: %{@rule_set | rules: rules}})

      assert used(explanation) == []
      assert explanation.bounds.depth == 1
    end

    test "a golden pair compares the golden and the other golden" do
      pair = candidate(%{staged_record_id: nil, other_golden_id: @other_id})

      explanation =
        explain(%{staged: nil, other_golden: @staged}, [], pair)

      assert explanation.gaps == []
      other = used_for(explanation, "other_golden", "email")

      assert other.entity.content_digest.digest ==
               used_for(explanation, "golden", "email").entity.content_digest.digest

      derived =
        Enum.find(
          explanation.steps,
          &(&1.relation == :was_derived_from and {"side", "other_golden"} in &1.entity.id)
        )

      assert derived.antecedent.type == "golden"
      assert derived.antecedent.id == @other_id
    end

    test "the answer exports to PROV-O JSON-LD with the keyed digests and no values" do
      explanation = explain(%{})
      json = Jason.encode!(ProvO.to_jsonld(explanation))

      assert json =~ "ap:contentDigest"
      refute_plaintext(explanation)
    end

    test "a long answer is cut and says so" do
      explanation = explain(%{}, max_steps: 2)

      assert explanation.bounds.cut?
      assert length(explanation.steps) == 2
    end
  end
end
