# SPDX-FileCopyrightText: 2026 Luke Galea
#
# SPDX-License-Identifier: MIT

defmodule AshMdm.MatchRuleProposalTest do
  use ExUnit.Case, async: false

  alias AshMdm.Errors.NothingToPropose
  alias AshMdm.Fixtures.{MatchCandidate, MatchRuleProposal, MatchRuleSet}
  alias AshMdm.Match

  @golden "Fixtures.Person"
  @rules [
    %{"name" => "email", "kind" => "exact", "fields" => ["email"], "weight" => 0.95},
    %{"name" => "name", "kind" => "exact", "fields" => ["name"], "weight" => 0.6}
  ]

  setup do
    Ecto.Adapters.SQL.Sandbox.checkout(AshMdm.Test.Repo)

    active =
      MatchRuleSet
      |> Ash.Changeset.for_create(:draft, %{
        golden_resource: @golden,
        rules: @rules,
        combine: "independent",
        survivorship: %{"default" => "most_recent"}
      })
      |> Ash.create!()
      |> Ash.Changeset.for_update(:activate, %{})
      |> Ash.update!()

    %{active: active}
  end

  # A phone number tells these people apart, and no rule reads it.
  defp judge_pairs(rule_set, range) do
    :rand.seed(:exsss, {7, Enum.min(range), 1})

    for n <- range do
      match? = rem(n, 2) == 0
      chance = if match?, do: [0.3, 0.8, 0.95], else: [0.0, 0.5, 0.01]

      {a, b} =
        ~w(email name phone)
        |> Enum.zip(chance)
        |> Enum.reduce({%{}, %{}}, fn {field, p}, {a, b} ->
          value = "#{field} #{:rand.uniform(1_000_000)}"
          other = if :rand.uniform() < p, do: value, else: "zq #{:rand.uniform(1_000_000)}"
          {Map.put(a, field, value), Map.put(b, field, other)}
        end)

      MatchCandidate
      |> Ash.Changeset.for_create(
        :create,
        Map.merge(Match.judge(rule_set, a, b), %{
          staged_record_id: Ash.UUID.generate(),
          golden_resource: @golden,
          golden_id: Ash.UUID.generate()
        })
      )
      |> Ash.create!()
      |> Ash.Changeset.for_update(:decide, %{
        status: if(match?, do: :confirmed, else: :rejected)
      })
      |> Ash.update!()
    end
  end

  defp propose(attrs \\ %{}) do
    MatchRuleProposal
    |> Ash.Changeset.for_create(:propose, Map.put(attrs, :golden_resource, @golden))
    |> Ash.create()
  end

  defp reason({:error, %Ash.Error.Invalid{errors: [%NothingToPropose{reason: reason}]} = error}) do
    assert NothingToPropose.nothing_to_propose?(error)
    reason
  end

  test "a schedule proposes, a person activates, and the rules are live", %{active: active} do
    judge_pairs(active, 1..160)

    assert {:ok, proposal} = propose(%{automatic: true})
    assert %{status: :proposed, strategy: "induce", automatic: true} = proposal
    assert proposal.base_rule_set_id == active.id

    # The source kept the walk, starting from the rules in force.
    active_id = active.id
    assert_received {:walked, @golden, "", ^active_id, %{evaluated: [_ | _]}}
    assert proposal.held_out_evidence == :sufficient

    draft = Ash.get!(MatchRuleSet, proposal.rule_set_id)
    assert %{status: :draft, combine: "independent", supersedes_id: from} = draft
    assert from == active.id
    assert draft.survivorship == active.survivorship

    # Nothing has changed yet, and it is not filed twice.
    assert Ash.reload!(active).status == :active
    assert reason(propose(%{automatic: true})) == :already_open

    assert Ash.load!(proposal, :changes_text).changes_text =~ ~r/^New: .*phone/m

    assert Ash.load!(proposal, :evidence_text).evidence_text =~
             ~r/^Learned from pairs people decided: \d+\.\nTested on /

    proposal |> Ash.Changeset.for_update(:activate, %{}) |> Ash.update!()
    assert Ash.reload!(active).status == :retired
    assert Ash.reload!(draft).status == :active

    assert {:error, %Ash.Error.Invalid{}} =
             proposal |> Ash.reload!() |> Ash.Changeset.for_update(:reject, %{}) |> Ash.update()
  end

  test "what a person declined is not proposed again until something else is", %{active: active} do
    judge_pairs(active, 1..160)
    {:ok, proposal} = propose(%{automatic: true})
    proposal |> Ash.Changeset.for_update(:reject, %{}) |> Ash.update!()

    assert reason(propose(%{automatic: true})) == :nothing_new

    judge_pairs(active, 161..172)

    case propose(%{automatic: true}) do
      {:ok, other} -> assert other.change_key != proposal.change_key
      refused -> assert reason(refused) in [:declined, :no_improvement]
    end
  end

  test "a proposal learned against rules no longer active is stale", %{active: active} do
    judge_pairs(active, 1..160)
    {:ok, proposal} = propose()

    MatchRuleSet
    |> Ash.Changeset.for_create(:create_version, %{from_rule_set_id: active.id, rules: @rules})
    |> Ash.create!()
    |> Ash.Changeset.for_update(:activate, %{})
    |> Ash.update!()

    assert {:error, error} =
             proposal |> Ash.Changeset.for_update(:activate, %{}) |> Ash.update()

    assert Exception.message(error) =~ "no longer active"
    assert Ash.reload!(proposal).status == :proposed
  end

  test "with nothing judged, or no active rules, it says so", %{active: active} do
    assert reason(propose()) == :no_verdicts

    active |> Ash.Changeset.for_update(:retire, %{}) |> Ash.update!()
    assert {:error, error} = propose()
    assert Exception.message(error) =~ "no active match rule set"
    refute NothingToPropose.nothing_to_propose?(error)
  end

  test "a waiting pair takes the new score, a decided one keeps its own", %{active: active} do
    [decided] = judge_pairs(active, 2..2)
    new_rules = Enum.map(@rules, &%{&1 | "weight" => 0.2})

    {:ok, {score, explanation}} =
      Match.rescore(%{rules: new_rules, combine: "independent"}, decided.explanation,
        scored_by: @rules
      )

    attrs = %{score: score, explanation: explanation, rule_set_hash: "new", band: :omit}

    assert {:error, %Ash.Error.Invalid{}} =
             decided |> Ash.Changeset.for_update(:rescore, attrs) |> Ash.update()

    waiting = decided |> Ash.Changeset.for_update(:decide, %{status: :pending}) |> Ash.update!()
    rescored = waiting |> Ash.Changeset.for_update(:rescore, attrs) |> Ash.update!()
    assert Decimal.equal?(rescored.score, score)
    assert rescored.rule_set_hash == "new"
    assert rescored.comparisons == decided.comparisons

    judged_again = Map.put(attrs, :comparisons, %{"email" => %{"same" => false}})
    again = rescored |> Ash.Changeset.for_update(:rescore, judged_again) |> Ash.update!()
    assert again.comparisons == %{"email" => %{"same" => false}}
  end

  test "a pair drawn for a random check keeps the score it was drawn on", %{active: active} do
    [decided] = judge_pairs(active, 2..2)
    waiting = decided |> Ash.Changeset.for_update(:decide, %{status: :pending}) |> Ash.update!()

    audited =
      waiting
      |> Ash.Changeset.for_update(:update, %{band: :review, audit_of: :admit})
      |> Ash.update!()

    assert audited.audit_of == :admit

    assert {:error, %Ash.Error.Invalid{}} =
             audited
             |> Ash.Changeset.for_update(:rescore, %{score: Decimal.new("0.1"), band: :omit})
             |> Ash.update()

    assert {:error, %Ash.Error.Invalid{}} =
             waiting
             |> Ash.Changeset.for_update(:update, %{audit_of: :review})
             |> Ash.update()
  end

  test "a pair and a rule set explain themselves", %{active: active} do
    pair = %{"email" => "a@x.org", "name" => "Ann"}
    judged = Match.judge(active, pair, %{pair | "name" => "Bob"})
    assert judged.rule_set_hash == active.content_hash

    candidate =
      MatchCandidate
      |> Ash.Changeset.for_create(
        :create,
        Map.merge(judged, %{
          staged_record_id: Ash.UUID.generate(),
          golden_resource: @golden,
          golden_id: Ash.UUID.generate()
        })
      )
      |> Ash.create!()
      |> Ash.load!(:why)

    assert candidate.why == "Agreed: the same email.\nDid not agree: the same name."

    assert Ash.load!(active, :rules_text).rules_text =~
             "The same email is 95% evidence on its own."
  end
end
