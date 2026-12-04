# SPDX-FileCopyrightText: 2026 Luke Galea
#
# SPDX-License-Identifier: MIT

defmodule AshMdm.MatchRuleActivationTest do
  @moduledoc "Activation refuses rules that would score wrongly without complaint."

  use ExUnit.Case, async: false

  alias AshMdm.Fixtures.MatchRuleSet

  @moduletag :db

  @exact %{"name" => "e", "kind" => "exact", "fields" => ["email"], "weight" => 1.0}
  @fuzzy %{"name" => "f", "kind" => "fuzzy", "field" => "name", "algorithm" => "jaro"}

  setup do
    Ecto.Adapters.SQL.Sandbox.checkout(AshMdm.Test.Repo)
    :ok
  end

  defp activate(rules, combine \\ nil) do
    MatchRuleSet
    |> Ash.Changeset.for_create(
      :draft,
      Map.merge(
        %{
          golden_resource: "golden-#{System.unique_integer([:positive])}",
          rules: rules,
          survivorship: %{}
        },
        if(combine, do: %{combine: combine}, else: %{})
      )
    )
    |> Ash.create!(authorize?: false)
    |> Ash.Changeset.for_update(:activate)
    |> Ash.update(authorize?: false)
  end

  test "accepts well-formed rules, weight optional" do
    assert {:ok, %{status: :active}} = activate([@exact, @fuzzy])
  end

  test "accepts known standardizers" do
    rule = Map.put(@fuzzy, "standardize", ["unaccent", "legal_suffix"])
    assert {:ok, %{status: :active}} = activate([rule])
  end

  test "accepts tokens last, with or without a known locale" do
    overlap = %{
      "name" => "words",
      "kind" => "overlap",
      "field" => "text",
      "standardize" => ["unaccent", "tokens"],
      "locale" => "en",
      "measure" => "jaccard",
      "threshold" => 0.6
    }

    plain = %{
      "name" => "plain",
      "kind" => "fuzzy",
      "field" => "text",
      "standardize" => ["tokens"]
    }

    assert {:ok, %{status: :active}} = activate([overlap, plain])
  end

  for {label, rule} <- [
        {"an unknown kind", %{"name" => "x", "kind" => "soundex", "field" => "name"}},
        {"no name", %{"kind" => "exact", "fields" => ["email"]}},
        {"exact with no fields", %{"name" => "x", "kind" => "exact", "fields" => []}},
        {"fuzzy with no field", %{"name" => "x", "kind" => "fuzzy"}},
        {"an unknown algorithm",
         %{"name" => "x", "kind" => "fuzzy", "field" => "n", "algorithm" => "soundex"}},
        {"a zero weight", %{"name" => "x", "kind" => "fuzzy", "field" => "n", "weight" => 0}},
        {"a text weight", %{"name" => "x", "kind" => "fuzzy", "field" => "n", "weight" => "1"}},
        {"an unknown standardizer",
         %{"name" => "x", "kind" => "fuzzy", "field" => "n", "standardize" => ["phonetic"]}},
        {"standardize not a list",
         %{"name" => "x", "kind" => "fuzzy", "field" => "n", "standardize" => "lei"}},
        {"a standardizer after tokens",
         %{"name" => "x", "kind" => "fuzzy", "field" => "n", "standardize" => ["tokens", "lei"]}},
        {"an unknown locale",
         %{
           "name" => "x",
           "kind" => "overlap",
           "field" => "n",
           "standardize" => ["tokens"],
           "locale" => "xx"
         }},
        {"a nil locale",
         %{
           "name" => "x",
           "kind" => "overlap",
           "field" => "n",
           "standardize" => ["tokens"],
           "locale" => nil
         }},
        {"a locale without tokens",
         %{"name" => "x", "kind" => "fuzzy", "field" => "n", "locale" => "en"}}
      ] do
    test "refuses #{label}" do
      assert {:error, _} = activate([unquote(Macro.escape(rule))])
    end
  end

  describe "combine, conflicts, guards and min" do
    @email %{"name" => "email", "kind" => "exact", "fields" => ["email"], "weight" => 0.85}
    @phone %{"name" => "phone", "kind" => "exact", "fields" => ["phone"], "weight" => 0.8}
    @conflict %{
      "name" => "state_conflict",
      "kind" => "conflict",
      "field" => "state",
      "factor" => 0.6
    }

    defp message({:error, error}), do: Exception.message(error)

    test "accepts an independent set with conflicts, guards, groups and min" do
      rules = [
        @email,
        @phone,
        %{
          "name" => "name_similar",
          "kind" => "fuzzy",
          "field" => "name",
          "min" => 0.88,
          "weight" => 0.4,
          "unless_agreed" => ["email"]
        },
        %{@conflict | "factor" => 1}
        |> Map.put("unless_agreed", [["email", "phone"], "phone"])
        |> Map.put("when_agreed", ["email"]),
        %{
          "name" => "contacts",
          "kind" => "overlap",
          "field" => "contact_emails",
          "weight" => 0.85
        }
      ]

      assert {:ok, %{status: :active, combine: "independent"}} = activate(rules, "independent")
    end

    test "a draft that never chose combines as the weighted mean" do
      assert {:ok, %{combine: "weighted_mean"}} = activate([@exact])
    end

    test "refuses an unknown combine" do
      assert message(activate([@exact], "noisy_or")) =~ ~s(unknown combine "noisy_or")
    end

    test "refuses a guard that names an unknown rule" do
      rules = [@email, Map.put(@phone, "unless_agreed", ["emial"])]
      assert message(activate(rules)) =~ ~s(unless_agreed names unknown rule "emial")
    end

    test "refuses an unknown rule inside a group" do
      rules = [@email, Map.put(@conflict, "unless_agreed", [["email", "fax"]])]
      assert message(activate(rules)) =~ ~s(unless_agreed names unknown rule "fax")
    end

    test "refuses a guard that names a rule with a guard of its own" do
      rules = [
        @email,
        Map.put(@phone, "when_agreed", ["email"]),
        Map.put(@conflict, "unless_agreed", ["phone"])
      ]

      assert message(activate(rules)) =~ ~s(names "phone", which has a guard of its own)
    end

    for {label, guard} <- [
          {"names the rule itself", ["phone"]},
          {"names a conflict rule", ["state_conflict"]},
          {"is empty", []},
          {"is not a list", "email"},
          {"holds an empty group", [[]]},
          {"holds a number", [1]}
        ] do
      test "refuses a guard that #{label}" do
        rules = [@email, @conflict, Map.put(@phone, "when_agreed", unquote(guard))]
        assert {:error, _} = activate(rules)
      end
    end

    for factor <- [0, -0.5, 1.5, "0.5", nil] do
      test "refuses a conflict factor of #{inspect(factor)}" do
        rules = [@email, %{@conflict | "factor" => unquote(factor)}]
        assert message(activate(rules)) =~ "factor must be above 0 and at most 1"
      end
    end

    test "refuses a conflict rule with no field or with a weight" do
      assert {:error, _} = activate([Map.delete(@conflict, "field")])
      assert message(activate([Map.put(@conflict, "weight", 1.0)])) =~ "a factor, not a weight"
    end

    for min <- [0, 1.2, "0.9"] do
      test "refuses a fuzzy min of #{inspect(min)}" do
        assert message(activate([Map.put(@fuzzy, "min", unquote(min))])) =~ "min must be above 0"
      end
    end

    test "refuses min or factor on a kind they do not apply to" do
      assert message(activate([Map.put(@exact, "min", 0.9)])) =~ "min does not apply to exact"

      assert message(activate([Map.put(@fuzzy, "factor", 0.5)])) =~
               "factor does not apply to fuzzy"
    end

    test "under independent, every evidence rule needs a weight in (0, 1]" do
      assert message(activate([Map.put(@email, "weight", 1.5)], "independent")) =~
               "under independent, weight must be above 0 and at most 1"

      assert message(activate([Map.delete(@email, "weight")], "independent")) =~
               "every evidence rule needs a weight"

      assert {:ok, _} = activate([Map.put(@email, "weight", 1), @conflict], "independent")
    end

    test "the weighted mean still takes weights above 1" do
      assert {:ok, _} = activate([Map.put(@email, "weight", 3.0)])
    end
  end

  describe "activation on a global-tenancy host" do
    alias AshMdm.Fixtures.TenantMatchRuleSet

    @golden "AshMdm.Fixtures.Person"

    defp tenant_draft!(tenant) do
      TenantMatchRuleSet
      |> Ash.Changeset.for_create(
        :draft,
        %{golden_resource: @golden, rules: [@exact], survivorship: %{}},
        tenant: tenant
      )
      |> Ash.create!(authorize?: false)
    end

    defp activate_with_no_tenant!(id) do
      TenantMatchRuleSet
      |> Ash.get!(id, authorize?: false)
      |> Ash.Changeset.for_update(:activate)
      |> Ash.update!(authorize?: false)
    end

    defp status_of(id), do: Ash.get!(TenantMatchRuleSet, id, authorize?: false).status

    test "leaves another tenant's active set alone" do
      theirs = tenant_draft!(Ecto.UUID.generate())
      ours = tenant_draft!(Ecto.UUID.generate())

      activate_with_no_tenant!(theirs.id)
      activate_with_no_tenant!(ours.id)

      assert status_of(theirs.id) == :active
      assert status_of(ours.id) == :active
    end

    test "still retires the same tenant's earlier set" do
      org = Ecto.UUID.generate()
      earlier = tenant_draft!(org)
      later = tenant_draft!(org)

      activate_with_no_tenant!(earlier.id)
      activate_with_no_tenant!(later.id)

      assert status_of(earlier.id) == :retired
      assert status_of(later.id) == :active
    end
  end

  describe "scoped rule sets" do
    defp scoped_draft!(golden, scope, overrides \\ %{}) do
      attrs = %{golden_resource: golden, rules: [@exact], survivorship: %{}}
      attrs = if scope, do: Map.put(attrs, :scope, scope), else: attrs

      MatchRuleSet
      |> Ash.Changeset.for_create(:draft, Map.merge(attrs, overrides))
      |> Ash.create!(authorize?: false)
    end

    defp activate!(set) do
      set |> Ash.Changeset.for_update(:activate) |> Ash.update!(authorize?: false)
    end

    defp status(id), do: Ash.get!(MatchRuleSet, id, authorize?: false).status

    test "a set with no scope is the unscoped set" do
      assert scoped_draft!("golden-#{System.unique_integer([:positive])}", nil).scope == ""
    end

    test "two scopes of one golden resource are active together" do
      golden = "golden-#{System.unique_integer([:positive])}"
      csv = golden |> scoped_draft!("csv_import") |> activate!()
      people = golden |> scoped_draft!("canonical_people") |> activate!()

      assert status(csv.id) == :active
      assert status(people.id) == :active
    end

    test "activation retires only the same scope's predecessor" do
      golden = "golden-#{System.unique_integer([:positive])}"
      csv = golden |> scoped_draft!("csv_import") |> activate!()
      other = golden |> scoped_draft!("canonical_people") |> activate!()
      unscoped = golden |> scoped_draft!(nil) |> activate!()
      successor = golden |> scoped_draft!("csv_import") |> activate!()

      assert status(csv.id) == :retired
      assert status(successor.id) == :active
      assert status(other.id) == :active
      assert status(unscoped.id) == :active
    end

    test "a successor version keeps its predecessor's scope" do
      golden = "golden-#{System.unique_integer([:positive])}"
      first = scoped_draft!(golden, "csv_import")

      next =
        MatchRuleSet
        |> Ash.Changeset.for_create(:create_version, %{
          from_rule_set_id: first.id,
          rules: [@exact],
          survivorship: %{}
        })
        |> Ash.create!(authorize?: false)

      assert next.scope == "csv_import"
      assert next.golden_resource == golden
    end

    test "the database refuses two active sets in one scope, and allows two scopes" do
      golden = "golden-#{System.unique_integer([:positive])}"

      insert = fn scope ->
        Ecto.Adapters.SQL.query(
          AshMdm.Test.Repo,
          """
          INSERT INTO mdm_match_rule_sets
            (id, golden_resource, scope, rules, status, inserted_at, updated_at)
          VALUES (gen_random_uuid(), $1, $2, '[]', 'active', now(), now())
          """,
          [golden, scope]
        )
      end

      assert {:ok, _} = insert.("a")
      assert {:ok, _} = insert.("b")
      assert {:error, %Postgrex.Error{postgres: %{code: :unique_violation}}} = insert.("a")
    end

    test "scope does not change the content hash" do
      golden = "golden-#{System.unique_integer([:positive])}"
      assert scoped_draft!(golden, "a").content_hash == scoped_draft!(golden, "b").content_hash
    end
  end

  describe "the one-active index" do
    defp insert_active(golden_resource) do
      Ecto.Adapters.SQL.query(
        AshMdm.Test.Repo,
        """
        INSERT INTO mdm_match_rule_sets
          (id, golden_resource, rules, status, inserted_at, updated_at)
        VALUES (gen_random_uuid(), $1, '[]', 'active', now(), now())
        """,
        [golden_resource]
      )
    end

    test "the database refuses two active sets for one golden resource" do
      golden = "golden-#{System.unique_integer([:positive])}"

      assert {:ok, _} = insert_active(golden)

      assert {:error, %Postgrex.Error{postgres: %{code: :unique_violation}}} =
               insert_active(golden)
    end

    test "another golden resource is free" do
      assert {:ok, _} = insert_active("golden-#{System.unique_integer([:positive])}")
      assert {:ok, _} = insert_active("golden-#{System.unique_integer([:positive])}")
    end
  end

  @overlap %{
    "name" => "o",
    "kind" => "overlap",
    "field" => "meeting_ids",
    "measure" => "count",
    "threshold" => 2
  }

  test "accepts overlap rules" do
    assert {:ok, %{status: :active}} = activate([@overlap])

    assert {:ok, %{status: :active}} =
             activate([%{@overlap | "measure" => "jaccard"} |> Map.put("threshold", 0.5)])
  end

  test "accepts an overlap rule with neither measure nor threshold: one shared value" do
    assert {:ok, %{status: :active}} =
             activate([Map.drop(@overlap, ["measure", "threshold"])])

    assert {:ok, %{status: :active}} = activate([Map.delete(@overlap, "measure")])
  end

  for {label, changes} <- [
        {"no field", %{"field" => nil}},
        {"an unknown measure", %{"measure" => "dice"}},
        {"a jaccard measure and no threshold", %{"measure" => "jaccard", "threshold" => nil}},
        {"a count threshold of zero", %{"threshold" => 0}},
        {"a fractional count threshold", %{"threshold" => 1.5}},
        {"a jaccard threshold above one", %{"measure" => "jaccard", "threshold" => 2}},
        {"a jaccard threshold of zero", %{"measure" => "jaccard", "threshold" => 0}}
      ] do
    test "refuses an overlap rule with #{label}" do
      assert {:error, _} = activate([Map.merge(@overlap, unquote(Macro.escape(changes)))])
    end
  end

  test "refuses two rules with one name" do
    assert {:error, _} = activate([@exact, %{@fuzzy | "name" => "e"}])
  end
end
