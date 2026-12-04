# SPDX-FileCopyrightText: 2026 Luke Galea
#
# SPDX-License-Identifier: MIT

defmodule AshMdm.Digest do
  @moduledoc """
  A keyed digest of one value: lowercase hex HMAC-SHA256 of the value after
  normalisation, under a secret the host supplies. The mapping operator
  `digest` (`AshMdm.Mapping.Evaluator`) is this function; a host computing a
  digest outside a mapping, for a blocking key say, calls it too, so the two
  compare equal.

  Normalisations (`normalizations/0`):

    * `"email"`: trimmed, then lowercased;
    * `"phone"`: a leading `+` is kept and every other non-digit dropped;
    * `"none"`: unchanged.

  A `nil` input, or one that is blank once normalised, digests to `nil`: an
  absent value has no digest, and two absent values never compare equal.

  The secret is a `{module, function, args}` the host names. It is called
  every time a digest is computed and never kept, so a rotated secret takes
  effect at once. It must return a binary of at least 32 bytes; anything else
  is an error, never a silent unkeyed hash. An unkeyed hash of an email or a
  phone number can be reversed by guessing; a keyed one cannot without the
  secret. Rotating the secret changes every digest.
  """

  @normalizations ~w(email phone none)
  @min_secret_bytes 32

  @type secret :: {module(), atom(), list()}

  @doc "The closed set of normalisations, as stored in a mapping's JSON."
  @spec normalizations() :: [String.t()]
  def normalizations, do: @normalizations

  @doc """
  Digests `value` under `normalize` with the secret `{module, function, args}`
  returns.

  The secret is resolved first, even for a value with no digest, so a missing
  or short secret fails on the first run rather than on the first row that
  has data.

      iex> secret = {String, :duplicate, ["k", 32]}
      iex> AshMdm.Digest.hex("  Jane.Doe@Example.COM ", "email", secret)
      {:ok, "a7a5e5854a251683ffa032c41afbb970213105c294c3349b502d56ea32d89a42"}
      iex> AshMdm.Digest.hex("   ", "email", secret)
      {:ok, nil}
      iex> AshMdm.Digest.hex(nil, "email", {String, :duplicate, ["k", 31]})
      {:error, :digest_secret_too_short}
  """
  @spec hex(term(), String.t() | atom(), secret() | nil) ::
          {:ok, String.t() | nil} | {:error, term()}
  def hex(value, normalize, secret) do
    with {:ok, normalize} <- normalization(normalize),
         {:ok, key} <- secret(secret),
         {:ok, normalized} <- normalize(value, normalize) do
      {:ok,
       normalized && :crypto.mac(:hmac, :sha256, key, normalized) |> Base.encode16(case: :lower)}
    end
  end

  @doc """
  The normalised value `hex/3` keys, `nil` when there is nothing to digest.

      iex> AshMdm.Digest.normalize("+1 (555) 010-0199", "phone")
      {:ok, "+15550100199"}
      iex> AshMdm.Digest.normalize("555.010.0199 ext +2", "phone")
      {:ok, "55501001992"}
  """
  @spec normalize(term(), String.t()) :: {:ok, String.t() | nil} | {:error, term()}
  def normalize(nil, _normalize), do: {:ok, nil}

  # A phone number or an identifier can arrive as a number.
  def normalize(value, normalize) when is_integer(value),
    do: normalize(Integer.to_string(value), normalize)

  def normalize(value, normalize) when is_binary(value) do
    normalized =
      case normalize do
        "email" -> value |> String.trim() |> String.downcase()
        "phone" -> phone(value)
        "none" -> value
      end

    {:ok, if(String.trim(normalized) == "", do: nil, else: normalized)}
  end

  def normalize(value, _normalize), do: {:error, {:not_a_string, value}}

  # The `+` counts only before the first digit: "+1 555" keeps it, "555 +2"
  # does not.
  defp phone(value) do
    trimmed = String.trim(value)
    digits = String.replace(trimmed, ~r/\D/u, "")

    if String.starts_with?(trimmed, "+") and digits != "", do: "+" <> digits, else: digits
  end

  defp normalization(normalize) when is_atom(normalize) and not is_nil(normalize),
    do: normalization(Atom.to_string(normalize))

  defp normalization(normalize) when normalize in @normalizations, do: {:ok, normalize}
  defp normalization(other), do: {:error, {:unknown_normalization, other}}

  defp secret({module, function, args})
       when is_atom(module) and is_atom(function) and is_list(args) do
    case apply(module, function, args) do
      key when is_binary(key) and byte_size(key) >= @min_secret_bytes -> {:ok, key}
      key when is_binary(key) -> {:error, :digest_secret_too_short}
      _other -> {:error, :digest_secret_not_a_binary}
    end
  end

  defp secret(nil), do: {:error, :no_digest_secret}
  defp secret(_other), do: {:error, :bad_digest_secret}
end
