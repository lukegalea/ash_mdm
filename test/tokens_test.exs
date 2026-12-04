# SPDX-FileCopyrightText: 2026 Luke Galea
#
# SPDX-License-Identifier: MIT

defmodule AshMdm.TokensTest do
  @moduledoc "The `tokens` standardizer, and match rules that compare prose by its words."

  use ExUnit.Case, async: true

  alias AshMdm.Match
  alias AshMdm.Standardize
  alias AshMdm.Validations.ValidMatchRules

  doctest AshMdm.Standardize

  @overlap %{
    "name" => "words",
    "kind" => "overlap",
    "field" => "text",
    "standardize" => ["tokens"],
    "locale" => "en",
    "measure" => "jaccard",
    "threshold" => 1.0
  }

  @negated %{
    "name" => "negated",
    "kind" => "conflict",
    "field" => "text",
    "standardize" => ["tokens"],
    "locale" => "en",
    "factor" => 0.2
  }

  defp tokens(text, locale \\ "en"), do: Standardize.run(text, ["tokens"], locale: locale)

  describe "the tokens standardizer" do
    test "drops stop words, stems, and sorts the distinct words" do
      assert tokens("the vendor encrypts all customer data at rest") ==
               "custom data encrypt rest vendor"
    end

    test "keeps negations, and splits a contraction into its verb and not" do
      assert tokens("we do not encrypt backups") == "backup encrypt not"
      assert tokens("we don't encrypt backups") == "backup encrypt not"
      assert tokens("we don’t encrypt backups") == "backup encrypt not"
      assert tokens("we cannot encrypt backups") == "backup can encrypt not"
      assert tokens("we can't encrypt backups") == "backup can encrypt not"
      assert tokens("no backups are never encrypted") == "backup encrypt never no"
    end

    test "a sentence of nothing but stop words is absent" do
      assert tokens("is it the one?") == "one"
      assert tokens("is it?") == nil
      assert tokens("?!") == nil
    end

    test "nil stays nil" do
      assert Standardize.run(nil, ["tokens"], locale: "en") == nil
    end

    test "without a locale it only splits the words" do
      assert Standardize.run("the vendors encrypted the data", ["tokens"]) ==
               "data encrypted the vendors"
    end

    for locale <- ["fr", "EN", "en-GB", "", 42] do
      test "falls back to plain words for a locale it has no list for: #{inspect(locale)}" do
        assert tokens("the vendors encrypted the data", unquote(locale)) ==
                 "data encrypted the vendors"
      end
    end

    test "keeps letters and digits of any script" do
      assert tokens("société générale 2fa", nil) == "2fa générale société"
      assert tokens("हिन्दी कोश", nil) == "कोश हिन्दी"
    end

    test "runs after the other standardizers" do
      assert Standardize.run("société générale", ["unaccent", "tokens"], locale: "en") ==
               "general societ"
    end

    # A sample of Snowball's English reference vocabulary; the stemmer gives
    # the reference output for all of it.
    for {word, stem} <- [
          {"consign", "consign"},
          {"consigned", "consign"},
          {"consignment", "consign"},
          {"generously", "generous"},
          {"generalization", "general"},
          {"communication", "communic"},
          {"hopping", "hop"},
          {"hoped", "hope"},
          {"added", "add"},
          {"cries", "cri"},
          {"ties", "tie"},
          {"gas", "gas"},
          {"kiwis", "kiwi"},
          {"dying", "die"},
          {"skies", "sky"},
          {"news", "news"},
          {"exceed", "exceed"},
          {"evenings", "evening"},
          {"international", "internat"},
          {"emergency", "emergenc"},
          {"psychologist", "psycholog"},
          {"organization", "organiz"},
          {"pasted", "paste"},
          {"authentication", "authent"},
          {"privileged", "privileg"},
          {"administrative", "administr"},
          {"vying", "vie"},
          {"eyed", "eye"},
          {"ugly", "ugli"},
          {"by", "by"}
        ] do
      test "stems #{word} as #{stem}" do
        assert AshMdm.Standardize.English.stem(unquote(word)) == unquote(stem)
      end
    end
  end

  describe "an overlap rule over tokens" do
    test "two sentences that differ only in stop words and inflection overlap fully" do
      {score, %{"words" => entry}} =
        Match.score(
          [@overlap],
          %{"text" => "The vendor encrypts all customer data at rest."},
          %{"text" => "Vendors encrypted their customers' data at rest"}
        )

      assert Decimal.eq?(score, 1)
      assert entry["detail"]["shared"] == entry["detail"]["union"]
      assert entry["detail"]["value"] == 1.0
    end

    test "the entry carries both token sets" do
      {_score, %{"words" => entry}} =
        Match.score(
          [@overlap],
          %{"text" => "Do you enforce MFA for all administrative access?"},
          %{"text" => "MFA is enforced for administrators"}
        )

      assert entry["tokens"] == %{
               "text" => %{
                 "staged" => ["access", "administr", "enforc", "mfa"],
                 "golden" => ["administr", "enforc", "mfa"]
               }
             }

      assert entry["detail"]["shared"] == 3
      assert entry["detail"]["union"] == 4
    end

    test "a list of sentences is the set of all their words" do
      {score, %{"words" => entry}} =
        Match.score(
          [@overlap],
          %{"text" => ["Backups are encrypted.", "Keys rotate yearly"]},
          %{"text" => "The keys are rotated yearly and backups encrypted"}
        )

      assert Decimal.eq?(score, 1)
      assert entry["tokens"]["text"]["staged"] == ["backup", "encrypt", "key", "rotat", "year"]
    end

    test "a side with no words is missing, and its token list is empty" do
      {score, %{"words" => entry}} =
        Match.score([@overlap], %{"text" => "is it?"}, %{"text" => "Backups are encrypted"})

      assert Decimal.eq?(score, 0)
      assert entry["missing"] == true
      assert entry["tokens"]["text"]["staged"] == []

      {_score, %{"words" => absent}} = Match.score([@overlap], %{}, %{"text" => "backups"})
      assert absent["missing"] == true
      assert absent["tokens"]["text"] == %{"staged" => [], "golden" => ["backup"]}
    end

    test "a locale it has no list for compares plain words, never stems" do
      rule = Map.put(@overlap, "locale", "fr")

      {score, %{"words" => entry}} =
        Match.score(
          [rule],
          %{"text" => "the vendor encrypts data"},
          %{"text" => "vendors encrypted the data"}
        )

      assert Decimal.eq?(score, 0)
      assert entry["tokens"]["text"]["staged"] == ["data", "encrypts", "the", "vendor"]
    end

    test "compared/2 lists the words an overlap rule compares" do
      assert [%{"compared" => ["administr", "mfa"], "locale" => "en", "absent" => false}] =
               Match.compared([@overlap], %{"text" => "MFA for the administrators"})

      assert [%{"compared" => nil, "absent" => true}] =
               Match.compared([@overlap], %{"text" => "for the"})
    end
  end

  describe "a conflict rule over tokens" do
    @staged %{"text" => "Do you enforce MFA for administrative access?"}

    test "does not apply to sentences with the same words" do
      {score, parts} =
        Match.score(
          [@overlap, @negated],
          @staged,
          %{"text" => "MFA is enforced for all administrative access"}
        )

      assert Decimal.eq?(score, 1)
      assert parts["negated"]["applied"] == false
    end

    test "catches a negated sentence" do
      {score, parts} =
        Match.score(
          [Map.put(@overlap, "threshold", 0.8), @negated],
          @staged,
          %{"text" => "MFA is not enforced for administrative access"}
        )

      assert parts["words"]["c"] == Decimal.new(1)
      assert parts["negated"]["applied"] == true
      assert Decimal.eq?(score, Decimal.new("0.2"))

      assert parts["negated"]["tokens"]["text"]["golden"] ==
               ["access", "administr", "enforc", "mfa", "not"]
    end
  end

  describe "rules without tokens" do
    test "score and explain exactly as before" do
      overlap = %{"name" => "ids", "kind" => "overlap", "field" => "ids"}
      fuzzy = %{"name" => "name", "kind" => "fuzzy", "field" => "name"}

      {_score, parts} =
        Match.score([overlap, fuzzy], %{"ids" => ["a", "b"], "name" => "acme"}, %{
          "ids" => ["b"],
          "name" => "acme"
        })

      assert parts["ids"] == %{
               "w" => Decimal.from_float(1.0),
               "c" => Decimal.new(1),
               "detail" => %{
                 "measure" => "count",
                 "threshold" => 1,
                 "shared" => 1,
                 "union" => 2,
                 "value" => 1
               }
             }

      refute Map.has_key?(parts["name"], "tokens")

      assert [entry] = Match.compared([fuzzy], %{"name" => "Acme"})
      refute Map.has_key?(entry, "locale")
    end

    test "a sentence item stays one item" do
      overlap = %{"name" => "ids", "kind" => "overlap", "field" => "ids"}

      assert [%{"compared" => ["backups are encrypted"]}] =
               Match.compared([overlap], %{"ids" => "Backups are encrypted"})
    end
  end

  describe "activation checks" do
    test "accepts tokens last, with a known locale or none" do
      assert ValidMatchRules.problems([@overlap, @negated]) == []

      plain = @overlap |> Map.delete("locale") |> Map.put("standardize", ["unaccent", "tokens"])
      assert ValidMatchRules.problems([plain]) == []
    end

    for {label, change, message} <- [
          {"an unknown locale", %{"locale" => "fr"}, "unknown locale \"fr\""},
          {"a regional tag", %{"locale" => "en-GB"}, "unknown locale \"en-GB\""},
          {"a nil locale", %{"locale" => nil}, "unknown locale nil"},
          {"a number for a locale", %{"locale" => 1}, "unknown locale 1"},
          {"a locale without tokens", %{"standardize" => ["unaccent"]},
           "locale applies only with the tokens standardizer"},
          {"a locale with no standardize", %{"standardize" => nil},
           "locale applies only with the tokens standardizer"},
          {"a standardizer after tokens", %{"standardize" => ["tokens", "unaccent"]},
           "tokens must be the last standardizer"}
        ] do
      test "refuses #{label}" do
        rule = Map.merge(@overlap, unquote(Macro.escape(change)))
        assert [problem] = ValidMatchRules.problems([rule])
        assert problem =~ unquote(message)
      end
    end
  end
end
