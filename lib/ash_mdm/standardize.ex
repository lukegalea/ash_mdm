# SPDX-FileCopyrightText: 2026 Luke Galea
#
# SPDX-License-Identifier: MIT

defmodule AshMdm.Standardize do
  @moduledoc """
  The closed vocabulary of standardizers a match rule can name. Each takes a
  lowercased, trimmed string and returns a string or nil, and they run in the
  order the rule lists them.

    * `unaccent` removes combining marks after a Latin base letter, so
      `Société` compares as `Societe`. Marks on other scripts are kept, since
      Devanagari, Thai and Japanese marks distinguish words.
    * `legal_suffix` removes trailing legal forms, so `Acme, Inc.` compares
      as `Acme`. Two different companies can share a stem, so a rule using
      this belongs in the review band rather than deciding a merge alone.
    * `lei` keeps a Legal Entity Identifier that passes its ISO 17442 check
      and returns nil for anything else. An invalid identifier is an absent
      one: it is never evidence of a match.

    * `tokens` turns prose into its distinct words, sorted and joined by one
      space, so two sentences with the same words in another order compare
      equal. Under the rule's `"locale"` it drops that language's stop words
      and reduces each word to its stem, so `The vendors encrypted data`
      and `Vendor encrypts the data` are both `data encrypt vendor`.
      Negations are not stop words: `not` survives, and `don't` becomes
      `do not`, so a negated sentence keeps a word that says so. A rule
      without a locale, or with one this module has no list for, only
      splits the words: it never guesses a language. A sentence of nothing
      but stop words is absent. `tokens` comes last in the list, and an
      `overlap` rule compares its words as a set.

  `locales/0` lists the locales `tokens` knows: `"en"` (the Snowball English
  stop list without its negations, and the Porter2 stemmer).

  A name that is nothing but a legal form keeps it, so `Limited` stays a name
  and doesn't become a blank that disagrees with every other record.

  The Italian `S.p.A.` strips only with its dots: bare `spa` is an English word
  in too many business names to be a legal form.
  """

  alias AshMdm.Standardize.English

  @standardizers ~w(unaccent legal_suffix lei tokens)
  @locales ~w(en)
  @dotted_spa "s.p.a"

  # Longest first, so a phrase is removed before any word inside it.
  @suffixes [
    ~w(limited liability company),
    ~w(limited liability partnership),
    ~w(public limited company),
    ~w(aktiengesellschaft),
    ~w(incorporated),
    ~w(corporation),
    ~w(company),
    ~w(limited),
    [@dotted_spa],
    ~w(gmbh),
    ~w(sarl),
    ~w(corp),
    ~w(ltee),
    ~w(ltée),
    ~w(pllc),
    ~w(llc),
    ~w(llp),
    ~w(ltd),
    ~w(inc),
    ~w(plc),
    ~w(pty),
    ~w(ulc),
    ~w(srl),
    ~w(ag),
    ~w(bv),
    ~w(co),
    ~w(lp),
    ~w(nv),
    ~w(oy),
    ~w(sa),
    ~w(ab)
  ]

  @doc "The closed vocabulary."
  def standardizers, do: @standardizers

  @doc "The locales the `tokens` standardizer has stop words and a stemmer for."
  @spec locales() :: [String.t()]
  def locales, do: @locales

  @doc """
  Runs the named standardizers in order. Nil stays nil.

  `locale:` is the language `tokens` reads its words in; see the module doc.

      iex> AshMdm.Standardize.run("do you enforce mfa for all administrators?", ["tokens"], locale: "en")
      "administr enforc mfa"
  """
  @spec run(String.t() | nil, [String.t()], keyword()) :: String.t() | nil
  def run(value, names, opts \\ []) when is_list(names) and is_list(opts) do
    Enum.reduce(names, value, fn
      _name, nil -> nil
      "tokens", acc -> tokens(acc, opts[:locale])
      name, acc -> standardize(name, acc)
    end)
  end

  # Letters, their marks and digits, with an apostrophe allowed inside a
  # word. Marks belong to the word: Devanagari vowel signs are marks.
  defp tokens(value, locale) do
    words =
      ~r/[\p{L}\p{M}\p{N}]+(?:'[\p{L}\p{M}\p{N}]+)*/u
      |> Regex.scan(String.replace(value, ["\u2019", "\u02BC"], "'"))
      |> List.flatten()

    words =
      case locale do
        "en" -> English.tokens(words)
        _no_list -> words
      end

    case words |> Enum.uniq() |> Enum.sort() do
      [] -> nil
      distinct -> Enum.join(distinct, " ")
    end
  end

  defp standardize("unaccent", value) do
    value
    |> String.normalize(:nfd)
    |> String.replace(~r/(\p{Latin})\p{Mn}+/u, "\\1")
    |> String.normalize(:nfc)
  end

  defp standardize("legal_suffix", value) do
    tokens = value |> String.split(~r/\s+/u, trim: true) |> Enum.map(&clean_token/1)

    case strip_suffixes(Enum.reverse(tokens)) do
      [] -> value
      kept -> kept |> Enum.reverse() |> Enum.map_join(" ", &undotted/1)
    end
  end

  defp standardize("lei", value) do
    lei = String.upcase(value)
    if valid_lei?(lei), do: lei, else: nil
  end

  # `l.l.c.` and `inc,` are the same tokens as `llc` and `inc`.
  defp clean_token(token) do
    if String.replace(token, ~r/[.,]+$/u, "") == @dotted_spa do
      @dotted_spa
    else
      token |> String.replace(".", "") |> String.trim_trailing(",")
    end
  end

  defp undotted(@dotted_spa), do: "spa"
  defp undotted(token), do: token

  defp strip_suffixes(["" | rest]), do: strip_suffixes(rest)
  defp strip_suffixes(["&" | rest]), do: strip_suffixes(rest)

  defp strip_suffixes(reversed) do
    case Enum.find(@suffixes, &suffix?(reversed, &1)) do
      nil -> reversed
      suffix -> reversed |> Enum.drop(length(suffix)) |> strip_suffixes()
    end
  end

  defp suffix?(reversed, suffix), do: Enum.take(reversed, length(suffix)) == Enum.reverse(suffix)

  defp valid_lei?(lei) do
    Regex.match?(~r/^[0-9A-Z]{18}[0-9]{2}$/, lei) and rem(lei_number(lei), 97) == 1
  end

  defp lei_number(lei) do
    lei
    |> String.to_charlist()
    |> Enum.map_join(&(&1 |> digit_value() |> Integer.to_string()))
    |> String.to_integer()
  end

  defp digit_value(char) when char in ?0..?9, do: char - ?0
  defp digit_value(char), do: char - ?A + 10
end
