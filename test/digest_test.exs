# SPDX-FileCopyrightText: 2026 Luke Galea
#
# SPDX-License-Identifier: MIT

defmodule AshMdm.DigestTest do
  @moduledoc """
  The keyed digest: lowercase hex HMAC-SHA256 of the normalised value, under
  a secret the host's `{module, function, args}` returns each time.
  """

  # async: false: two tests set the package's :digest_secret.
  use ExUnit.Case, async: false

  alias AshMdm.Digest
  alias AshMdm.Mapping.{Evaluator, Validator}

  doctest AshMdm.Digest

  @secret {String, :duplicate, ["k", 32]}

  # The shared vectors: the same inputs, secret and digests appear in every
  # package that implements this digest, so their digests compare equal.
  @vectors [
    {"email", "  Ada.Lovelace@Example.COM ", "ada.lovelace@example.com",
     "48c7baaa99cafc22f408325107a7daaad36b25b3804086d5403c19ecff9a4835"},
    {"phone", "+1 (555) 010-0199", "+15550100199",
     "d9f95a9f02f3b6347da530976fc2ee5496d032b4aaaf2ec200cfcc2e5b64beea"},
    {"none", "Acme-0042", "Acme-0042",
     "fb999e03e23ec380910248af2b01d2fc9031b967c46ea69935d7b084813b4253"}
  ]

  defmodule Secrets do
    @moduledoc false

    def counted(pid) do
      send(pid, :secret_read)
      String.duplicate("s", 32)
    end

    def value(value), do: value
  end

  describe "hex/3" do
    for {normalize, input, normalized, digest} <- @vectors do
      test "the #{normalize} vector" do
        assert Digest.normalize(unquote(input), unquote(normalize)) == {:ok, unquote(normalized)}
        assert Digest.hex(unquote(input), unquote(normalize), @secret) == {:ok, unquote(digest)}
      end
    end

    test "is HMAC-SHA256 of the normalised value, lowercase hex" do
      expected =
        :crypto.mac(:hmac, :sha256, String.duplicate("k", 32), "ada.lovelace@example.com")
        |> Base.encode16(case: :lower)

      assert Digest.hex("ADA.LOVELACE@EXAMPLE.COM", "email", @secret) == {:ok, expected}
    end

    test "an atom normalisation reads as its string" do
      assert Digest.hex("Acme-0042", :none, @secret) == Digest.hex("Acme-0042", "none", @secret)
    end

    test "phone keeps only a leading plus" do
      assert Digest.normalize(" +44 20 7946 0000", "phone") == {:ok, "+442079460000"}
      assert Digest.normalize("(020) 7946-0000 +1", "phone") == {:ok, "020794600001"}
      assert Digest.normalize("+ext", "phone") == {:ok, nil}
    end

    test "none leaves the value as it is, so case and spacing matter" do
      refute Digest.hex("Acme-0042", "none", @secret) == Digest.hex("acme-0042", "none", @secret)
      refute Digest.hex("Acme-0042 ", "none", @secret) == Digest.hex("Acme-0042", "none", @secret)
    end

    test "a nil or blank input has no digest, and no secret is read for it" do
      no_secret = {Secrets, :counted, [self()]}

      for {value, normalize} <- [
            {nil, "email"},
            {"", "email"},
            {"  ", "phone"},
            {"- ()", "phone"},
            {" ", "none"}
          ] do
        assert Digest.hex(value, normalize, no_secret) == {:ok, nil}
      end

      refute_received :secret_read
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

    test "an unknown normalisation or a non-string value is an error" do
      assert Digest.hex("a@b.c", "domain", @secret) ==
               {:error, {:unknown_normalization, "domain"}}

      assert Digest.hex(5_550_100_199, "phone", @secret) ==
               {:error, {:not_a_string, 5_550_100_199}}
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

    @payload %{"Contact" => %{"Email" => "  Ada.Lovelace@Example.COM "}}

    test "writes the digest under the secret the run names" do
      assert Evaluator.run([rule("email")], @payload, digest_secret: @secret) ==
               {:ok,
                %{
                  "email_digest" =>
                    "48c7baaa99cafc22f408325107a7daaad36b25b3804086d5403c19ecff9a4835"
                }}
    end

    test "falls back to the package's configured secret, read at run time" do
      Application.put_env(:ash_mdm, :digest_secret, @secret)
      on_exit(fn -> Application.delete_env(:ash_mdm, :digest_secret) end)

      assert {:ok, %{"email_digest" => "48c7" <> _}} = Evaluator.run([rule("email")], @payload)

      Application.put_env(
        :ash_mdm,
        :digest_secret,
        {Secrets, :value, [String.duplicate("z", 32)]}
      )

      assert {:ok, %{"email_digest" => other}} = Evaluator.run([rule("email")], @payload)
      refute String.starts_with?(other, "48c7")
    end

    test "with no secret anywhere the rule fails" do
      Application.delete_env(:ash_mdm, :digest_secret)

      assert {:error, {:rule, _, :no_digest_secret}} = Evaluator.run([rule("email")], @payload)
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
