# SPDX-FileCopyrightText: 2026 Luke Galea
#
# SPDX-License-Identifier: MIT

defmodule AshMdm.ExplainStatementTest do
  @moduledoc "A golden value explained from its attribute assertions."

  use ExUnit.Case, async: true

  alias AshMdm.{Assertions, Explain}
  alias AshProvenance.{Address, Explanation, Plan}
  alias AshProvenance.Export.ProvO

  @base "https://app.example.com/id"
  @golden "11111111-1111-1111-1111-111111111111"
  @early ~U[2026-01-01 00:00:00.000000Z]
  @mid ~U[2026-03-01 00:00:00.000000Z]
  @late ~U[2026-06-01 00:00:00.000000Z]
  @hash String.duplicate("ab12cd34", 8)
  @rule_set %{
    id: "rs-1",
    golden_resource: "Example.Person",
    scope: "",
    version: 3,
    content_hash: @hash,
    survivorship: %{"default" => "source_rank", "source_rank" => ["crm", "erp"]}
  }

  defp assertion(id, attribute, value, overrides \\ %{}) do
    Map.merge(
      %{
        id: id,
        golden_id: @golden,
        attribute: attribute,
        value: Assertions.wrap_value(value),
        origin_kind: :import,
        origin_ref: %{"source_record_id" => "sr-" <> id},
        source: "crm",
        band: nil,
        observed_at: @early,
        retracts_id: nil
      },
      overrides
    )
  end

  defp retraction(id, retracts_id, attribute, observed_at) do
    assertion(id, attribute, nil, %{
      value: nil,
      origin_kind: :retraction,
      origin_ref: %{"source" => "steward"},
      source: "steward",
      retracts_id: retracts_id,
      observed_at: observed_at
    })
  end

  defp explain(assertions, opts \\ [], rule_set \\ @rule_set) do
    {:ok, explanation} =
      Explain.statement(
        @golden,
        "name",
        %{assertions: assertions, rule_set: rule_set},
        Keyword.put_new(opts, :base, @base)
      )

    explanation
  end

  defp everything(%Explanation{} = explanation) do
    inspect(explanation, limit: :infinity, printable_limit: :infinity) <>
      Jason.encode!(ProvO.to_jsonld(explanation))
  end

  defp relations(explanation), do: Enum.map(explanation.steps, & &1.relation)

  describe "what the reader may not see, or what is not there" do
    test "unreadable statements are one unreadable gap that names nothing" do
      explanation = explain(:unreadable)

      assert explanation.steps == []
      assert [%{kind: :unreadable, summary: nil, receipt: nil, at: nil} = gap] = explanation.gaps
      assert gap.of == explanation.subject
    end

    test "missing statements are not recorded" do
      assert %{steps: [], gaps: [%{kind: :not_recorded}]} = explain(nil)
    end

    test "a failed read is a failed gap and its reason is never copied" do
      explanation = explain({:error, "connection to db-secret-host refused"})

      assert [%{kind: :failed}] = explanation.gaps
      refute everything(explanation) =~ "db-secret-host"
    end

    test "erased statements are an erased gap carrying the receipt" do
      assert %{steps: [], gaps: [%{kind: :erased, receipt: "person_erasure:e-1"}]} =
               explain({:erased, "person_erasure:e-1"})

      assert %{gaps: [%{kind: :erased, receipt: nil}]} = explain({:erased, nil})
    end

    test "a statement whose value is hidden makes the whole answer unreadable" do
      hidden = %{assertion("a", "name", "x") | value: %Ash.ForbiddenField{field: :value}}

      explanation = explain([hidden, assertion("b", "name", "Visible Name", %{source: "erp"})])

      assert explanation.steps == []
      assert [%{kind: :unreadable}] = explanation.gaps
      refute everything(explanation) =~ "sr-"
      refute everything(explanation) =~ "Visible Name"
    end

    test "a hidden value on another attribute also stops the fold" do
      hidden = %{assertion("e", "email", "x") | value: %Ash.ForbiddenField{field: :value}}

      assert %{steps: [], gaps: [%{kind: :unreadable}]} =
               explain([assertion("a", "name", "Ada"), hidden])
    end

    test "an unreadable rule set is one unreadable gap" do
      assert %{steps: [], gaps: [%{kind: :unreadable}]} =
               explain([assertion("a", "name", "Ada")], [], :unreadable)
    end

    test "a failed rule set read is a failed gap" do
      assert %{steps: [], gaps: [%{kind: :failed}]} =
               explain([assertion("a", "name", "Ada")], [], {:error, :timeout})
    end

    test "no statements on the attribute is not recorded" do
      explanation = explain([assertion("e", "email", "a@example.com")])

      assert explanation.steps == []

      assert [%{kind: :not_recorded, summary: "no statement stands for this value"}] =
               explanation.gaps
    end

    test "a hidden origin_ref is an unreadable gap where its sources would be" do
      hidden = %{
        assertion("a", "name", "Ada")
        | origin_ref: %Ash.ForbiddenField{field: :origin_ref}
      }

      explanation = explain([hidden])

      assert :was_generated_by in relations(explanation)
      refute :had_primary_source in relations(explanation)
      assert [%{kind: :unreadable}] = explanation.gaps
    end

    test "a source the reader may not read is an unreadable gap with no identifier" do
      explanation = explain([assertion("a", "name", "Ada")], readable?: fn _address -> false end)

      refute :had_primary_source in relations(explanation)
      assert [%{kind: :unreadable, summary: nil}] = explanation.gaps
      refute everything(explanation) =~ "sr-a"
    end

    test "a source whose read failed is a failed gap, not unreadable, and copies no reason" do
      explanation =
        explain([assertion("a", "name", "Ada")],
          readable?: fn _address -> {:error, "db timeout at pg-secret-host"} end
        )

      refute :had_primary_source in relations(explanation)
      assert [%{kind: :failed, summary: summary}] = explanation.gaps
      assert summary =~ "could not be read"
      refute everything(explanation) =~ "pg-secret-host"
      refute everything(explanation) =~ "sr-a"
    end

    test "only a readable? that answers true lets a source through" do
      explanation = explain([assertion("a", "name", "Ada")], readable?: fn _address -> :yes end)

      assert [%{kind: :unreadable}] = explanation.gaps
    end

    test "keys outside the vocabulary are never copied" do
      ref = %{"source_record_id" => "sr-1", "api_token" => "tok-very-secret", "note" => "private"}

      text = everything(explain([assertion("a", "name", "Ada", %{origin_ref: ref})]))

      refute text =~ "tok-very-secret"
      refute text =~ "private"
      refute text =~ "api_token"
    end

    test "no value, standing or competing, reaches the answer" do
      explanation =
        explain([
          assertion("a", "name", "Ada Lovelace"),
          assertion("b", "name", "Augusta King", %{source: "erp", observed_at: @late})
        ])

      text = everything(explanation)
      refute text =~ "Ada"
      refute text =~ "Augusta"
    end

    test "statements that are not a list are a failed gap" do
      assert %{steps: [], gaps: [%{kind: :failed}]} =
               explain(%{"a" => assertion("a", "name", "Ada")})
    end

    test "a malformed id in origin_ref is not a source" do
      explanation =
        explain([assertion("a", "name", "Ada", %{origin_ref: %{"source_record_id" => 42}})])

      refute :had_primary_source in relations(explanation)
      assert [%{kind: :not_recorded}] = explanation.gaps
    end
  end

  describe "the standing value" do
    test "names the strategy and the rule set as key@version#hash8" do
      explanation = explain([assertion("a", "name", "Ada")])

      assert [generated | _] = explanation.steps
      assert generated.relation == :was_generated_by
      assert generated.entity == explanation.subject
      assert generated.activity == "survivorship:" <> @golden
      assert Plan.format(generated.plan) == "Example.Person@3#ab12cd34"
      assert generated.summary =~ "source_rank chose among 1 competing statement"
      assert generated.granularity == :value

      assert Address.to_iri(explanation.subject) == "#{@base}/golden/#{@golden}#name"
    end

    test "a scoped rule set names its scope in the plan key" do
      explanation = explain([assertion("a", "name", "Ada")], [], %{@rule_set | scope: "vendors"})

      assert Plan.format(hd(explanation.steps).plan) == "Example.Person/vendors@3#ab12cd34"
    end

    test "is derived from the statement the policy chose" do
      explanation =
        explain([
          assertion("a", "name", "Ada", %{source: "erp"}),
          assertion("b", "name", "Augusta", %{source: "crm", observed_at: @late})
        ])

      derived = Enum.find(explanation.steps, &(&1.relation == :was_derived_from))
      assert derived.entity == explanation.subject
      assert derived.antecedent.type == "attribute_assertion"
      assert derived.antecedent.id == "b"
      assert derived.antecedent.attribute == "value"
      assert derived.at == @late
      assert derived.summary == "the standing statement: import from crm"
    end

    test "competitors appear by origin, source and date only" do
      explanation =
        explain([
          assertion("a", "name", "Ada", %{source: "erp", observed_at: @mid}),
          assertion("b", "name", "Augusta")
        ])

      assert [used] = Enum.filter(explanation.steps, &(&1.relation == :used))
      assert used.entity.id == "a"
      assert used.activity == "survivorship:" <> @golden
      assert used.at == @mid
      assert used.summary == "competed: import from erp"
      assert used.value == nil
    end

    test "without a rule set the fold runs under the given policy and has no plan" do
      explanation =
        explain(
          [
            assertion("a", "name", "Ada"),
            assertion("b", "name", "Bea", %{observed_at: @late, source: "erp"})
          ],
          [policy: %{"default" => "most_recent"}],
          nil
        )

      [generated | _] = explanation.steps
      assert generated.plan == nil
      assert generated.summary =~ "most_recent chose among 2"
      assert generated.summary =~ "no rule set"

      assert Enum.find(explanation.steps, &(&1.relation == :was_derived_from)).antecedent.id ==
               "b"
    end

    test "passes depths and incumbent through to the fold" do
      held = assertion("h", "name", "Held", %{origin_ref: %{"held" => true}, observed_at: @late})
      old = assertion("o", "name", "Old", %{source: "erp"})

      explanation =
        explain([old, held], [policy: %{}, incumbent: &(&1.origin_ref == %{"held" => true})], nil)

      assert Enum.find(explanation.steps, &(&1.relation == :was_derived_from)).antecedent.id ==
               "h"

      assert [%{kind: :not_recorded, summary: summary}] = explanation.gaps
      assert summary =~ "held before statements were recorded"
    end
  end

  describe "the origin_ref vocabulary" do
    test "a source record is the primary source" do
      explanation = explain([assertion("a", "name", "Ada")])

      source = Enum.find(explanation.steps, &(&1.relation == :had_primary_source))
      assert source.entity.id == "a"
      assert source.antecedent.type == "source_record"
      assert source.antecedent.id == "sr-a"
      assert explanation.gaps == []
      assert explanation.bounds.depth == 3
    end

    test "a staged record, a source object and a projector each say their part" do
      ref = %{
        "staged_record_id" => "st-1",
        "source_object_id" => "obj-9",
        "projector" => "crm_contacts",
        "correlation_id" => "c-1"
      }

      explanation =
        explain([assertion("a", "name", "Ada", %{origin_ref: ref})],
          types: [source_object: "crm_object"]
        )

      assert %{antecedent: %{type: "crm_object", id: "obj-9"}} =
               Enum.find(explanation.steps, &(&1.relation == :had_primary_source))

      assert %{antecedent: %{type: "staged_record", id: "st-1"}} =
               Enum.find(
                 explanation.steps,
                 &(&1.relation == :was_derived_from and &1.entity.id == "a")
               )

      assert %{agent_label: "crm_contacts"} =
               Enum.find(explanation.steps, &(&1.relation == :was_attributed_to))

      refute everything(explanation) =~ "c-1"
    end

    test "an import that names no source is not recorded" do
      explanation =
        explain([assertion("a", "name", "Ada", %{origin_ref: %{"source" => "crm"}})])

      assert [
               %{
                 kind: :not_recorded,
                 summary: "the source behind this statement was not recorded"
               }
             ] =
               explanation.gaps

      assert explanation.bounds.depth == 2
    end

    test "a person's statement is attributed to a person, by no name" do
      explanation =
        explain([
          assertion("a", "name", "Ada", %{origin_kind: :human, origin_ref: %{"verdict" => "v-1"}})
        ])

      assert %{agent_label: "a person", entity: %{id: "a"}} =
               Enum.find(explanation.steps, &(&1.relation == :was_attributed_to))

      assert explanation.gaps == []
      refute everything(explanation) =~ "v-1"
    end

    test "the vocabulary is closed and listed" do
      assert AshMdm.OriginRef.keys() ==
               ~w(correlation_id held projector source source_object_id source_record_id staged_record_id)
    end
  end

  describe "retractions" do
    test "a withdrawn statement was invalidated by the retraction" do
      explanation =
        explain([
          assertion("a", "name", "Ada"),
          assertion("b", "name", "Bea", %{source: "erp"}),
          retraction("r", "a", "name", @late)
        ])

      assert [invalidated] = Enum.filter(explanation.steps, &(&1.relation == :was_invalidated_by))
      assert invalidated.entity.id == "a"
      assert invalidated.activity == "attribute_assertion:r"
      assert invalidated.at == @late
      assert invalidated.summary == "withdrawn by a retraction: retraction from steward"

      assert Enum.find(explanation.steps, &(&1.relation == :was_derived_from)).antecedent.id ==
               "b"
    end

    test "every statement withdrawn leaves no standing value, and says why" do
      explanation = explain([assertion("a", "name", "Ada"), retraction("r", "a", "name", @late)])

      assert [:was_invalidated_by] = relations(explanation)
      assert [%{kind: :not_recorded}] = explanation.gaps
      assert explanation.bounds.depth == 1
    end

    test "a retracted retraction restores its target, and is itself invalidated" do
      explanation =
        explain([
          assertion("a", "name", "Ada"),
          retraction("r1", "a", "name", @mid),
          retraction("r2", "r1", "name", @late)
        ])

      assert [%{entity: %{id: "r1"}, activity: "attribute_assertion:r2"}] =
               Enum.filter(explanation.steps, &(&1.relation == :was_invalidated_by))

      assert Enum.find(explanation.steps, &(&1.relation == :was_derived_from)).antecedent.id ==
               "a"
    end

    test "a retraction on another attribute is not part of this answer" do
      explanation =
        explain([
          assertion("a", "name", "Ada"),
          assertion("e", "email", "a@example.com"),
          retraction("r", "e", "email", @late)
        ])

      refute :was_invalidated_by in relations(explanation)
    end

    test "withdrawals/1 matches what the fold leaves out" do
      r1 = retraction("r1", "a", "name", @mid)
      r2 = retraction("r2", "r1", "name", @late)
      review = %{retraction("r3", "b", "name", @late) | band: :review}

      assert Assertions.withdrawals([r1, r2, review]) == %{"r1" => r2}
      assert Assertions.withdrawals([r1]) == %{"a" => r1}
    end
  end

  describe "bounds and export" do
    test "a long answer is cut and says so" do
      competing =
        for n <- 1..6,
            do: assertion("s#{n}", "name", "Name #{n}", %{source: "src#{n}"})

      explanation = explain(competing, max_steps: 3)

      assert explanation.bounds.cut?
      assert explanation.bounds.step_count == 3
      assert length(explanation.steps) == 3
    end

    test "the answer exports to PROV-O JSON-LD" do
      explanation =
        explain([
          assertion("a", "name", "Ada"),
          assertion("b", "name", "Bea", %{source: "erp"}),
          retraction("r", "b", "name", @late)
        ])

      jsonld = ProvO.to_jsonld(explanation)
      assert is_map(jsonld)
      assert Jason.encode!(jsonld) =~ "survivorship"
    end

    test "standing/3 lists every competing statement, newest first" do
      a = assertion("a", "name", "Ada")
      b = assertion("b", "name", "Bea", %{source: "erp", observed_at: @late})

      assert %{competing: %{"name" => [%{id: "b"}, %{id: "a"}]}} =
               Assertions.standing(%{}, [a, b])

      assert %{competing: %{}} = Assertions.standing(%{}, [])
      refute Map.has_key?(Assertions.fold(%{}, [a, b]), :competing)
    end
  end
end
