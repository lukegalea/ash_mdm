# SPDX-FileCopyrightText: 2026 Luke Galea
#
# SPDX-License-Identifier: MIT

defmodule AshMdm.DigestTest do
  @moduledoc """
  The keyed digest: lowercase hex HMAC-SHA256 of the normalised value, under
  a secret the host's `{module, function, args}` returns each time.
  """

  # async: false: the tests set the digest secrets and the default country
  # code, which are application env.
  use ExUnit.Case, async: false

  alias AshDiscreteBusinessEvents.Mappings.Digest, as: Contract
  alias AshMdm.Digest
  alias AshMdm.Mapping.{Evaluator, Validator}

  doctest AshMdm.Digest

  @secret {String, :duplicate, ["k", 32]}

  # The shared vectors of the digest contract, as the landing package's
  # test/digest_test.exs states them: the same inputs, secret and digests
  # hold in every package that digests, so their digests compare equal.
  @vectors [
    {"email", "  Jane.Doe@Example.COM ", "jane.doe@example.com",
     "a7a5e5854a251683ffa032c41afbb970213105c294c3349b502d56ea32d89a42"},
    {"phone", " +1 (555) 010-0199 ", "+15550100199",
     "d9f95a9f02f3b6347da530976fc2ee5496d032b4aaaf2ec200cfcc2e5b64beea"},
    {"none", "Synthetic Value 42", "Synthetic Value 42",
     "f2784317156bec33396ff2924df4d8803eee912671d4b50c402cecc22446fa9b"}
  ]

  # Default country code "1" for the national spellings.
  @nanp_digest "a65dced4a97c1b0a4cd2298d8d92952a6083e48746549b665f7c3a03702544c0"
  @nanp_spellings [
    "+1 416 555 0199",
    "416-555-0199",
    "1-416-555-0199",
    "+1 416 555 0199 ext. 12",
    "416.555.0199 x12",
    "+1-416-555-0199;ext=12"
  ]

  # Default country code "44".
  @uk_digest "290cd181a149eb35649a39089f65cdcb82438248a6c643ca0d1acd18158e6521"

  @env [
    {:ash_mdm, :digest_secret},
    {:ash_discrete_business_events, :digest_secret},
    {:ash_discrete_business_events, :default_country_code}
  ]

  # Every test starts with no secret and no default country code configured,
  # and puts the application env back as it found it.
  setup do
    previous = for {app, key} <- @env, do: {app, key, Application.fetch_env(app, key)}
    Enum.each(@env, fn {app, key} -> Application.delete_env(app, key) end)

    on_exit(fn ->
      for {app, key, value} <- previous do
        case value do
          {:ok, value} -> Application.put_env(app, key, value)
          :error -> Application.delete_env(app, key)
        end
      end
    end)
  end

  defp put_env(app, key, value), do: Application.put_env(app, key, value)

  defmodule Secrets do
    @moduledoc false

    def counted(pid) do
      send(pid, :secret_read)
      String.duplicate("s", 32)
    end

    def value(value), do: value
  end

  describe "the shared vectors" do
    for {normalize, input, normalized, digest} <- @vectors do
      test "the #{normalize} vector" do
        assert Digest.normalize(unquote(input), unquote(normalize)) == {:ok, unquote(normalized)}
        assert Digest.hex(unquote(input), unquote(normalize), @secret) == {:ok, unquote(digest)}
      end
    end

    test "every spelling of one phone number is one E.164 value and one digest" do
      put_env(:ash_discrete_business_events, :default_country_code, "1")

      for input <- @nanp_spellings do
        assert Digest.normalize(input, "phone") == {:ok, "+14165550199"}, inspect(input)
        assert Digest.hex(input, "phone", @secret) == {:ok, @nanp_digest}, inspect(input)
      end
    end

    test "the national trunk zero is not part of the number" do
      put_env(:ash_discrete_business_events, :default_country_code, "44")

      for input <- ["+44 (0)20 7946 0000", "020 7946 0000"] do
        assert Digest.hex(input, "phone", @secret) == {:ok, @uk_digest}, inspect(input)
      end
    end

    test "agree with the landing package's digest under the same secret" do
      put_env(:ash_discrete_business_events, :digest_secret, @secret)
      put_env(:ash_discrete_business_events, :default_country_code, "1")

      inputs =
        Enum.map(@vectors, fn {normalize, input, _, _} -> {normalize, input} end) ++
          Enum.map(@nanp_spellings, &{"phone", &1})

      for {normalize, input} <- inputs do
        assert Digest.hex(input, normalize, @secret) ==
                 Contract.digest(input, String.to_existing_atom(normalize)),
               inspect(input)
      end
    end
  end

  describe "hex/3" do
    test "an atom normalisation reads as its string" do
      assert Digest.hex("Acme-0042", :none, @secret) == Digest.hex("Acme-0042", "none", @secret)
    end

    test "a national phone number with no default country code is refused, never guessed" do
      assert {:error, message} = Digest.hex("416-555-0199", "phone", @secret)
      assert message =~ ":default_country_code"
      refute message =~ "555"
    end

    test "an integer is read as a national number" do
      put_env(:ash_discrete_business_events, :default_country_code, "1")

      assert Digest.hex(4_165_550_199, "phone", @secret) == {:ok, @nanp_digest}
    end

    test "the secret is checked even for a value with no digest" do
      assert Digest.hex(nil, "email", nil) == {:error, :no_digest_secret}

      assert Digest.hex(" ", "phone", {Secrets, :value, ["short"]}) ==
               {:error, :digest_secret_too_short}
    end

    test "the secret is read on every call, never kept" do
      secret = {Secrets, :counted, [self()]}

      assert {:ok, _} = Digest.hex("a@b.c", "email", secret)
      assert {:ok, _} = Digest.hex("a@b.c", "email", secret)

      assert_received :secret_read
      assert_received :secret_read
    end

    test "a missing, short or non-binary secret is an error, never an unkeyed hash" do
      assert Digest.hex("a@b.c", "email", nil) == {:error, :no_digest_secret}

      assert Digest.hex("a@b.c", "email", {Secrets, :value, [String.duplicate("k", 31)]}) ==
               {:error, :digest_secret_too_short}

      assert Digest.hex("a@b.c", "email", {Secrets, :value, [nil]}) ==
               {:error, :digest_secret_not_a_binary}

      assert Digest.hex("a@b.c", "email", "a secret in plain sight") ==
               {:error, :bad_digest_secret}
    end

    test "an unknown normalisation or a value that is neither string nor integer is an error" do
      assert Digest.hex("a@b.c", "domain", @secret) ==
               {:error, {:unknown_normalization, "domain"}}

      assert Digest.normalize("a@b.c", nil) == {:error, {:unknown_normalization, nil}}

      assert {:error, message} = Digest.hex(1.5, "phone", @secret)
      assert message =~ "must be a string"
    end
  end

  describe "hex/2, under the configured secret" do
    @email "  Jane.Doe@Example.COM "
    @email_digest "a7a5e5854a251683ffa032c41afbb970213105c294c3349b502d56ea32d89a42"

    test "reads the key the landing package reads" do
      put_env(:ash_discrete_business_events, :digest_secret, @secret)

      assert Digest.hex(@email, "email") == {:ok, @email_digest}
    end

    test "falls back to the package's own key" do
      put_env(:ash_mdm, :digest_secret, @secret)

      assert Digest.hex(@email, "email") == {:ok, @email_digest}
    end

    test "accepts both keys naming the same secret, and refuses two different ones" do
      put_env(:ash_discrete_business_events, :digest_secret, @secret)
      put_env(:ash_mdm, :digest_secret, @secret)

      assert Digest.hex(@email, "email") == {:ok, @email_digest}

      put_env(:ash_mdm, :digest_secret, {Secrets, :value, [String.duplicate("z", 32)]})

      assert Digest.hex(@email, "email") == {:error, :conflicting_digest_secrets}
    end

    test "with neither key set there is no digest, even for a blank value" do
      assert Digest.hex(" ", "email") == {:error, :no_digest_secret}
    end

    test "an unknown normalisation is an error under either key" do
      put_env(:ash_discrete_business_events, :digest_secret, @secret)

      assert Digest.hex("a@b.c", "domain") == {:error, {:unknown_normalization, "domain"}}
    end
  end

  describe "the digest mapping operator" do
    defp rule(normalize),
      do: %{
        "path" => "Contact.Email",
        "target" => "email_digest",
        "op" => "digest",
        "args" => %{"normalize" => normalize}
      }

    @payload %{"Contact" => %{"Email" => "  Jane.Doe@Example.COM "}}

    test "writes the digest under the secret the run names" do
      assert Evaluator.run([rule("email")], @payload, digest_secret: @secret) ==
               {:ok,
                %{
                  "email_digest" =>
                    "a7a5e5854a251683ffa032c41afbb970213105c294c3349b502d56ea32d89a42"
                }}
    end

    test "reads the configured secret at run time: the shared key, else the package's own" do
      put_env(:ash_discrete_business_events, :digest_secret, @secret)
      assert {:ok, %{"email_digest" => "a7a5" <> _}} = Evaluator.run([rule("email")], @payload)

      Application.delete_env(:ash_discrete_business_events, :digest_secret)
      put_env(:ash_mdm, :digest_secret, @secret)
      assert {:ok, %{"email_digest" => "a7a5" <> _}} = Evaluator.run([rule("email")], @payload)

      put_env(:ash_mdm, :digest_secret, {Secrets, :value, [String.duplicate("z", 32)]})
      assert {:ok, %{"email_digest" => other}} = Evaluator.run([rule("email")], @payload)
      refute String.starts_with?(other, "a7a5")
    end

    test "the run's secret wins over the configured one" do
      put_env(:ash_discrete_business_events, :digest_secret, {Secrets, :value, ["short"]})

      assert {:ok, %{"email_digest" => "a7a5" <> _}} =
               Evaluator.run([rule("email")], @payload, digest_secret: @secret)
    end

    test "with no secret anywhere the rule fails" do
      assert {:error, {:rule, _, :no_digest_secret}} = Evaluator.run([rule("email")], @payload)
    end

    test "a refused phone number fails the rule without repeating it" do
      phone = %{rule("phone") | "path" => "Contact.Phone"}

      assert {:error, {:rule, _, message}} =
               Evaluator.run([phone], %{"Contact" => %{"Phone" => "416-555-0199"}},
                 digest_secret: @secret
               )

      refute message =~ "555"
    end

    test "a short secret fails the rule" do
      short = {Secrets, :value, ["short"]}

      assert {:error, {:rule, _, :digest_secret_too_short}} =
               Evaluator.run([rule("email")], @payload, digest_secret: short)
    end

    test "a nil or blank value writes nothing" do
      for payload <- [%{"Contact" => %{"Email" => nil}}, %{"Contact" => %{"Email" => "   "}}] do
        assert Evaluator.run([rule("email")], payload, digest_secret: @secret) == {:ok, %{}}
      end

      assert {:error, {:rule, _, :no_digest_secret}} =
               Evaluator.run([rule("email")], %{"Contact" => %{"Email" => nil}})
    end

    test "digest is in the closed vocabulary" do
      assert "digest" in Evaluator.ops()
    end

    test "the validator refuses a digest without a known normalisation" do
      for normalize <- [nil, "domain", "EMAIL"] do
        mapping = %{
          direction: :ingress,
          target_resource: "AshMdm.Fixtures.Person",
          observed_schema: %{},
          field_rules: [rule(normalize)]
        }

        assert %{check: :bad_digest_normalize, normalize: normalize, target: "email_digest"} in Validator.findings(
                 mapping
               ).errors
      end
    end

    test "the validator accepts each known normalisation" do
      for normalize <- Digest.normalizations() do
        mapping = %{
          direction: :ingress,
          target_resource: "AshMdm.Fixtures.Person",
          observed_schema: %{},
          field_rules: [rule(normalize)]
        }

        refute Enum.any?(Validator.findings(mapping).errors, &(&1.check == :bad_digest_normalize))
      end
    end
  end
end
