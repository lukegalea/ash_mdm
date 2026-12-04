# SPDX-FileCopyrightText: 2026 Luke Galea
#
# SPDX-License-Identifier: MIT

defmodule AshMdm.Standardize.English do
  @moduledoc false
  # The English half of the `tokens` standardizer: the stop words it drops and
  # the Porter2 (Snowball English) stemmer it reduces the rest with. The
  # stemmer gives the reference output for every word of Snowball's English
  # test vocabulary (snowballstem/snowball-data, english/voc.txt).
  #
  # Negations are not stop words, so "not" survives for a conflict rule to
  # see, and a contraction such as "don't" becomes "do" and "not".

  @vowels ~c"aeiouy"
  @doubles ~w(bb dd ff gg mm nn pp rr tt)c
  @li_endings ~c"cdeghkmnrt"

  # The Snowball English stop list without its negations.
  @stop_words ~w(
    i me my myself we our ours ourselves you your yours yourself yourselves
    he him his himself she her hers herself it its itself they them their
    theirs themselves what which who whom this that these those am is are was
    were be been being have has had having do does did doing would should
    could ought i'm you're he's she's it's we're they're i've you've we've
    they've i'd you'd he'd she'd we'd they'd i'll you'll he'll she'll we'll
    they'll let's that's who's what's here's there's when's where's why's
    how's a an the and but if or because as until while of at by for with
    about against between into through during before after above below to
    from up down in out on off over under again further then once here there
    when where why how all any both each few more most other some such only
    own same so than too very
  ) |> MapSet.new()

  @negated_bases %{"ca" => "can", "wo" => "will", "sha" => "shall", "ai" => "is"}

  @exception1 %{
    "skis" => "ski",
    "skies" => "sky",
    "idly" => "idl",
    "gently" => "gentl",
    "ugly" => "ugli",
    "early" => "earli",
    "only" => "onli",
    "singly" => "singl",
    "dying" => "die",
    "lying" => "lie",
    "tying" => "tie",
    "pasted" => "paste",
    "pasting" => "paste",
    "sky" => "sky",
    "news" => "news",
    "howe" => "howe",
    "atlas" => "atlas",
    "cosmos" => "cosmos",
    "bias" => "bias",
    "andes" => "andes"
  }

  @exception2 ~w(inning outing canning herring earring evening paste proceed exceed succeed)c

  @r1_prefixes ~w(gener commun arsen past univers later emerg organ inter)c

  @step2 [
    {~c"ization", ~c"ize"},
    {~c"ational", ~c"ate"},
    {~c"fulness", ~c"ful"},
    {~c"ousness", ~c"ous"},
    {~c"iveness", ~c"ive"},
    {~c"tional", ~c"tion"},
    {~c"biliti", ~c"ble"},
    {~c"lessli", ~c"less"},
    {~c"ogist", :ogi},
    {~c"entli", ~c"ent"},
    {~c"ation", ~c"ate"},
    {~c"alism", ~c"al"},
    {~c"aliti", ~c"al"},
    {~c"ousli", ~c"ous"},
    {~c"iviti", ~c"ive"},
    {~c"fulli", ~c"ful"},
    {~c"enci", ~c"ence"},
    {~c"anci", ~c"ance"},
    {~c"abli", ~c"able"},
    {~c"izer", ~c"ize"},
    {~c"ator", ~c"ate"},
    {~c"alli", ~c"al"},
    {~c"bli", ~c"ble"},
    {~c"ogi", :ogi},
    {~c"li", :li}
  ]

  @step3 [
    {~c"ational", ~c"ate"},
    {~c"tional", ~c"tion"},
    {~c"alize", ~c"al"},
    {~c"icate", ~c"ic"},
    {~c"iciti", ~c"ic"},
    {~c"ative", :r2},
    {~c"ical", ~c"ic"},
    {~c"ness", ~c""},
    {~c"ful", ~c""}
  ]

  @step4 ~w(ement ance ence able ible ment ant ent ism ate iti ous ive ize ion al er ic)c

  @doc false
  @spec tokens([String.t()]) :: [String.t()]
  def tokens(words) do
    words
    |> Enum.flat_map(&expand_negation/1)
    |> Enum.reject(&MapSet.member?(@stop_words, &1))
    |> Enum.map(&stem/1)
  end

  defp expand_negation("cannot"), do: ["can", "not"]

  defp expand_negation(word) do
    if String.ends_with?(word, "n't") do
      base = String.slice(word, 0..-4//1)
      [Map.get(@negated_bases, base, base), "not"]
    else
      [word]
    end
  end

  @doc false
  @spec stem(String.t()) :: String.t()
  def stem(word) do
    cond do
      Map.has_key?(@exception1, word) -> @exception1[word]
      String.length(word) < 3 -> word
      true -> word |> String.to_charlist() |> prelude() |> steps() |> postlude()
    end
  end

  defp prelude(word) do
    word =
      case word do
        [?' | rest] -> rest
        _ -> word
      end

    case word do
      [?y | rest] -> [?Y | mark_y(?Y, rest)]
      [first | rest] -> [first | mark_y(first, rest)]
      [] -> []
    end
  end

  # A y after a vowel is a consonant, written Y so no step mistakes it for one.
  defp mark_y(_prev, []), do: []

  defp mark_y(prev, [?y | rest]) when prev in @vowels, do: [?Y | mark_y(?Y, rest)]
  defp mark_y(_prev, [c | rest]), do: [c | mark_y(c, rest)]

  defp postlude(word), do: word |> Enum.map(&if(&1 == ?Y, do: ?y, else: &1)) |> List.to_string()

  defp steps(word) do
    {p1, p2} = regions(word)
    word = word |> step0() |> step1a()

    if word in @exception2 do
      word
    else
      word
      |> step1b(p1)
      |> step1c()
      |> step2(p1)
      |> step3(p1, p2)
      |> step4(p2)
      |> step5(p1, p2)
    end
  end

  defp regions(word) do
    p1 =
      case Enum.find(@r1_prefixes, &List.starts_with?(word, &1)) do
        nil -> after_vowel_consonant(word, 0)
        prefix -> length(prefix)
      end

    {p1, after_vowel_consonant(word, p1)}
  end

  # The position after the first non-vowel that follows a vowel, from `from`.
  defp after_vowel_consonant(word, from) do
    rest = Enum.drop(word, from)

    with v when is_integer(v) <- Enum.find_index(rest, &vowel?/1),
         c when is_integer(c) <-
           rest |> Enum.drop(v + 1) |> Enum.find_index(&(not vowel?(&1))) do
      from + v + 1 + c + 1
    else
      nil -> length(word)
    end
  end

  defp vowel?(c), do: c in @vowels

  defp ends?(word, suffix), do: :lists.suffix(suffix, word)

  defp chop(word, suffix), do: Enum.take(word, length(word) - length(suffix))

  defp start(word, suffix), do: length(word) - length(suffix)

  defp longest(word, suffixes), do: Enum.find(suffixes, &ends?(word, elem(&1, 0)))

  defp step0(word) do
    case Enum.find([~c"'s'", ~c"'s", ~c"'"], &ends?(word, &1)) do
      nil -> word
      suffix -> chop(word, suffix)
    end
  end

  defp step1a(word) do
    cond do
      ends?(word, ~c"sses") ->
        chop(word, ~c"es")

      ends?(word, ~c"ied") or ends?(word, ~c"ies") ->
        stem = chop(word, ~c"ies")
        if length(stem) > 1, do: stem ++ ~c"i", else: stem ++ ~c"ie"

      ends?(word, ~c"us") or ends?(word, ~c"ss") ->
        word

      ends?(word, ~c"s") ->
        stem = chop(word, ~c"s")
        if stem |> Enum.drop(-1) |> Enum.any?(&vowel?/1), do: stem, else: word

      true ->
        word
    end
  end

  defp step1b(word, p1) do
    case Enum.find(~w(eedly ingly edly eed ing ed)c, &ends?(word, &1)) do
      nil ->
        word

      suffix when suffix in [~c"eedly", ~c"eed"] ->
        if start(word, suffix) >= p1, do: chop(word, suffix) ++ ~c"ee", else: word

      suffix ->
        stem = chop(word, suffix)

        cond do
          suffix == ~c"ing" and match?([c, ?y] when c not in @vowels, stem) -> [hd(stem) | ~c"ie"]
          Enum.any?(stem, &vowel?/1) -> restore_e(stem, p1)
          true -> word
        end
    end
  end

  defp restore_e(stem, p1) do
    cond do
      Enum.any?(~w(at bl iz)c, &ends?(stem, &1)) -> stem ++ ~c"e"
      Enum.any?(@doubles, &ends?(stem, &1)) -> undouble(stem)
      length(stem) == p1 and short_syllable?(stem) -> stem ++ ~c"e"
      true -> stem
    end
  end

  # "add", "ebb" and "err" keep their double: a vowel and a double letter
  # are the whole word.
  defp undouble([v, _, _] = stem) when v in @vowels, do: stem
  defp undouble(stem), do: Enum.drop(stem, -1)

  # Ends in a vowel between non-vowels (the last not w, x or Y), or is a
  # vowel then a non-vowel and nothing else.
  defp short_syllable?(word) do
    case Enum.reverse(word) do
      [c, v, n | _] -> short_end?(c, v) and c not in ~c"wxY" and not vowel?(n)
      [c, v] -> short_end?(c, v)
      _ -> false
    end
  end

  defp short_end?(c, v), do: not vowel?(c) and vowel?(v)

  defp step1c(word) do
    case Enum.reverse(word) do
      [y, c, _ | _] when y in ~c"yY" ->
        if vowel?(c), do: word, else: Enum.drop(word, -1) ++ ~c"i"

      _ ->
        word
    end
  end

  defp step2(word, p1) do
    case longest(word, @step2) do
      {suffix, replacement} ->
        if start(word, suffix) >= p1, do: step2_apply(word, suffix, replacement), else: word

      nil ->
        word
    end
  end

  defp step2_apply(word, suffix, :ogi) do
    stem = chop(word, suffix)
    if List.last(stem) == ?l, do: stem ++ ~c"og", else: word
  end

  defp step2_apply(word, suffix, :li) do
    stem = chop(word, suffix)
    if List.last(stem) in @li_endings, do: stem, else: word
  end

  defp step2_apply(word, suffix, replacement), do: chop(word, suffix) ++ replacement

  defp step3(word, p1, p2) do
    case longest(word, @step3) do
      {suffix, :r2} ->
        if start(word, suffix) >= p2, do: chop(word, suffix), else: word

      {suffix, replacement} ->
        if start(word, suffix) >= p1, do: chop(word, suffix) ++ replacement, else: word

      nil ->
        word
    end
  end

  defp step4(word, p2) do
    case Enum.find(@step4, &ends?(word, &1)) do
      nil ->
        word

      suffix ->
        stem = chop(word, suffix)

        cond do
          start(word, suffix) < p2 -> word
          suffix == ~c"ion" -> if List.last(stem) in ~c"st", do: stem, else: word
          true -> stem
        end
    end
  end

  defp step5(word, p1, p2) do
    case Enum.reverse(word) do
      [?e | _] ->
        stem = Enum.drop(word, -1)
        at = length(stem)
        if at >= p2 or (at >= p1 and not short_syllable?(stem)), do: stem, else: word

      [?l, ?l | _] ->
        if length(word) - 1 >= p2, do: Enum.drop(word, -1), else: word

      _ ->
        word
    end
  end
end
